"""Offline fixtures. Optionally smoke-test a verified Windows package."""
import hashlib
import http.client
import json
import os
from pathlib import Path
import queue
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import unittest
import zipfile

import bootstrap as b


class ArchiveTests(unittest.TestCase):
    @unittest.skipUnless(os.name == 'nt', 'Windows process tree')
    def test_timeout_releases_probe_directory(self):
        with tempfile.TemporaryDirectory(prefix='bootstrap timeout ') as d:
            root = Path(d)
            # The child keeps a file open even after its parent exits.
            (root / 'Claude-WSL.cmd').write_text(
                '@echo off\n"%SystemRoot%\\System32\\WindowsPowerShell\\v1.0\\powershell.exe" '
                '-NoProfile -NonInteractive -Command "$f=[IO.File]::Create(\'held\'); '
                '[Threading.Thread]::Sleep(60000)"\n', encoding='ascii')
            with self.assertRaises(subprocess.TimeoutExpired):
                launch_probe(root, windows_environment(root, str(Path(os.environ['SystemRoot']) / 'System32')), timeout=4)
            (root / 'held').unlink()

    def test_windows_paths(self):
        for names in [['a', 'A'], ['a', 'A/b'], ['../a'], ['a//b'], ['/a'], ['a\\b'],
                      ['C:relative'], ['aux.txt'], ['file.'], ['a:b']]:
            with self.subTest(names=names), self.assertRaises(ValueError):
                b.unique(names)

    def test_untrusted_zip(self):
        sums = {'LICENSE': hashlib.sha256(b'original').hexdigest()}
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'fixture.zip'
            for case in ['original', 'missing', 'changed', 'link', 'extra', 'index']:
                with zipfile.ZipFile(path, 'w') as z:
                    entry = zipfile.ZipInfo('LICENSE')
                    if case == 'link':
                        entry.external_attr = stat.S_IFLNK << 16
                    if case != 'missing':
                        z.writestr(entry, b'changed' if case == 'changed' else b'original')
                    if case == 'extra':
                        z.writestr('runtime/proxy/exit.json', b'fixture')
                    z.writestr(b.INDEX, b'{}' if case == 'index' else b.index(sums))
                if case == 'original':
                    b.verify(path, sums)
                else:
                    with self.subTest(case=case), self.assertRaises(ValueError):
                        b.verify(path, sums)

    def test_failed_pack(self):
        with tempfile.TemporaryDirectory() as d:
            folder = Path(d)
            target = folder / 'new.zip'
            old = folder / 'previous.zip'
            old.write_bytes(b'keep')
            with self.assertRaises(FileExistsError):
                b.run(old, folder)
            with self.assertRaises(FileNotFoundError):
                b.run(target, folder)
            self.assertEqual(old.read_bytes(), b'keep')
            self.assertEqual(list(folder.iterdir()), [old])


def runner_node():
    # Hosted images may default to a different major. Never provision over the network.
    candidates = []
    if cache := os.environ.get('RUNNER_TOOL_CACHE'):
        candidates.extend((Path(cache) / 'node').glob('22.*/x64/node.exe'))
    if installed := shutil.which('node.exe'):
        candidates.append(Path(installed))
    for candidate in candidates:
        if subprocess.check_output([candidate, '-p', 'process.versions.node.split(".")[0]+process.arch']).strip() == b'22x64':
            return candidate
    raise RuntimeError('Expected a trusted local Node 22 x64 in the runner cache or PATH')


def windows_environment(root, search):
    # Keep Windows PowerShell's system and profile locations, without passing
    # runner credentials, proxies, Node hooks or the full host search path.
    windows = {k: os.environ[k] for k in (
        'SystemRoot', 'windir', 'ComSpec', 'PATHEXT', 'ProgramData', 'ProgramFiles',
        'ProgramFiles(x86)', 'CommonProgramFiles', 'USERPROFILE', 'LOCALAPPDATA',
        'APPDATA', 'HOMEDRIVE', 'HOMEPATH', 'USERNAME', 'PROCESSOR_ARCHITECTURE'
    ) if k in os.environ}
    return {**windows, 'TEMP': str(root), 'TMP': str(root), 'PATH': search}


# On hosted Windows the first PowerShell child can spend over 20 seconds
# starting before Window.ps1 runs. Bound just that process tree separately
# from the panel's HTTP and readiness timeouts.
def launch_probe(root, env, timeout=90):
    system = Path(env['SystemRoot']) / 'System32'
    args = [system / 'cmd.exe', '/d', '/c', 'Claude-WSL.cmd', 'panel']
    # run(timeout=...) kills cmd alone. Its PowerShell child then holds the
    # working directory open, masking the timeout with WinError 32.
    with subprocess.Popen(args, cwd=root, env=env, stdin=subprocess.DEVNULL,
                          creationflags=subprocess.CREATE_NO_WINDOW) as process:
        try:
            code = process.wait(timeout)
        except subprocess.TimeoutExpired:
            try:
                subprocess.run([system / 'taskkill.exe', '/PID', str(process.pid), '/T', '/F'],
                               timeout=10, check=True, stdout=subprocess.DEVNULL)
            finally:
                if process.poll() is None:
                    process.kill()
                process.wait()
            raise
        if code:
            raise subprocess.CalledProcessError(code, args)


def smoke(path=None):
    if path:
        b.run(path)
    with tempfile.TemporaryDirectory(prefix='bootstrap test ') as d:
        root = Path(d)
        node = root / 'runtime/node/node.exe'
        if path:
            with zipfile.ZipFile(path) as z:
                for entry in z.infolist():
                    if not entry.filename.startswith(('runtime/bootstrap/', 'runtime/proxy/')):
                        z.extract(entry, d)
        else:
            for name, data in b.committed().items():
                target = root / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(data)
            node.parent.mkdir()
            shutil.copyfile(runner_node(), node)

        # Substitute only the GUI boundary in this disposable tree. The real CMD
        # must expose the private executable before any system Node on PATH.
        probe = root / 'outputs/Window.ps1'
        probe.write_text("""param([switch]$Detach)
if (!$Detach) { exit 2 }
$ErrorActionPreference = 'Stop'
Write-Output 'Window probe reached'
$selected = & node.exe -p 'process.execPath'
if ($LASTEXITCODE -ne 0 -or !$selected) { exit 3 }
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'selected'), $selected)
""", encoding='ascii')
        system = Path(os.environ['SystemRoot']) / 'System32'
        env = {'SystemRoot': os.environ['SystemRoot'], 'PATH': str(system), 'TEMP': d, 'TMP': d,
               'USERPROFILE': d, 'CLAUDE_WSL_WINDOW': str(os.getpid())}
        alternate = root / 'system-node'
        alternate.mkdir()
        shutil.copyfile(node, alternate / 'node.exe')
        for label, search in [('private only', str(system)), ('competing Node', f'{alternate};{system}')]:
            print('Testing CMD with', label, flush=True)
            launch_probe(root, windows_environment(root, search))
            result = root / 'outputs/selected'
            selected = Path(result.read_text('utf-8-sig'))
            result.unlink()
            if selected != node:
                raise RuntimeError('Launcher did not select the private Node')
        env['PATH'] = ''
        version = subprocess.check_output([selected, '-v'], env=env, cwd=d).decode().strip()
        locked = json.loads((root / b.LOCK).read_bytes())['node']['version']
        if not version.startswith('v22.') or (path and version != 'v' + locked):
            raise RuntimeError('Unexpected Node version')
        with subprocess.Popen([selected, 'panel/server.cjs'], cwd=d, env=env, stdout=subprocess.PIPE) as panel:
            try:
                address = queue.Queue()
                threading.Thread(target=lambda: address.put(panel.stdout.readline()), daemon=True).start()
                match = re.match(rb'http://127\.0\.0\.1:(\d+)/#', address.get(timeout=20))
                if not match:
                    raise RuntimeError('No local panel URL')
                client = http.client.HTTPConnection('127.0.0.1', int(match[1]), timeout=10)
                try:
                    client.request('GET', '/')
                    response = client.getresponse()
                    if response.status != 200 or b'Claude-WSL' not in response.read():
                        raise RuntimeError('Invalid panel response')
                finally:
                    client.close()
            finally:
                panel.terminate()
        print(version, 'PATH empty, local panel HTTP 200')


if __name__ == '__main__':
    if sys.argv[1:] == ['--runner']:
        smoke()
    elif len(sys.argv) == 2 and sys.argv[1].endswith('.zip'):
        smoke(Path(sys.argv[1]))
    else:
        unittest.main()
