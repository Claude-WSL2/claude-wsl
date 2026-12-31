"""Run both legacy PowerShell entry points with a private home and local Python."""
import base64
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

root = Path(__file__).resolve().parents[3]


def adapt(path, start, end, replacement):
    text = path.read_text('utf-8-sig')
    first = text.index(start)
    last = text.index(end, first)
    path.write_bytes((text[:first] + replacement + text[last:]).encode('utf-8-sig'))


with tempfile.TemporaryDirectory(prefix='项目 传输 ') as tmp:
    # Runner TEMP can contain an 8.3 alias (RUNNER~1) or a junction. Canonicalize
    # only the fixture root, leaving the receiver's import-directory check intact.
    base = Path(tmp).resolve(strict=True)
    home = base / 'home'
    home.mkdir()
    outputs = base / 'outputs'
    outputs.mkdir()
    for name in ('Import-to-WSL.ps1', 'Manage-Projects.ps1', 'Native-Process.ps1'):
        shutil.copy(root / 'outputs' / name, outputs)
    for part in ('windows', 'linux'):
        rel = 'modules/projects/' + part
        shutil.copytree(root / rel, base / rel)
    # Keep the real binary streams and native quoting, substitute only the executable boundary.
    native = outputs / 'Native-Process.ps1'
    adapt(native, '    $utf8 =', '    $utf8 =', """
    if ($File -ne (Join-Path $env:SystemRoot 'System32/wsl.exe') -or
        ($Arguments[0..7] -join '|') -cne '-d|Claude-WSL|-u|claude|--exec|/usr/bin/python3|-I|-c') {
        throw 'Unexpected WSL arguments'
    }
    $File = $env:TEST_PYTHON
    $Arguments = @('-X', 'utf8') + $Arguments[6..($Arguments.Count - 1)]
    [IO.File]::AppendAllText($env:TEST_LOG, 'x')
""")
    # Windows pipe tell/seek can report success without rewinding. Model a Linux pipe.
    adapt(base / 'modules/projects/linux/export.py', 'with zipfile.', 'with zipfile.', """
def pipe_position():
    raise OSError('unseekable pipe')
sys.stdout.buffer.tell = pipe_position
""")
    manage_script = base / 'modules/projects/windows/Manage-Projects.ps1'
    adapt(manage_script, r'Local\ClaudeWSL-FilePaste', "')", r'Local\ClaudeWSL-Test-' + str(os.getpid()))
    script = base / 'modules/projects/windows/Import-to-WSL.ps1'
    adapt(script, '    Add-Type', 'function Read-Clipboard', """    exit 0
}
""")
    adapt(script, '    Add-Type', 'function Get-Tree', """    $env:TEST_PASTE
}
""")
    adapt(script, '        Add-Type', "        Write-Host '路径已复制", """        [IO.File]::WriteAllLines($env:TEST_PATHS, [string[]]$paths)
""")
    assert 'Clipboard]' not in script.read_text('utf-8-sig')
    project = base / '中文 demo'
    project.mkdir()
    original = project / '文件 a.bin'
    data = b'\0\r\n\xff'
    original.write_bytes(data)
    (project / 'node_modules').mkdir()
    (project / 'node_modules/skip').write_bytes(b'skip')
    log = base / 'calls'
    paths = base / 'paths'
    env = dict(os.environ, USERPROFILE=str(home), HOME=str(home), TEST_PYTHON=sys.executable,
               TEST_LOG=str(log), TEST_PATHS=str(paths), TEST_PASTE=str(original), CLAUDE_WSL_HOLD='')

    def invoke(*args, manage=False, fail=False, answer=b''):
        file = outputs / ('Manage-Projects.ps1' if manage else 'Import-to-WSL.ps1')
        result = subprocess.run(['powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
                                 file, *args], input=answer, capture_output=True, env=env, cwd=base, timeout=30)
        assert result.returncode == int(fail), (result.stdout, result.stderr)

    invoke('-Folder')
    invoke('-Path', project, fail=True)
    assert not log.exists()
    invoke('-Project', '-Path', project)
    saved = home / 'projects' / project.name
    assert (saved / original.name).read_bytes() == data and not (saved / 'node_modules').exists()
    original.write_bytes(b'changed')
    invoke('-Project', '-Path', project, fail=True)
    assert (saved / original.name).read_bytes() == data
    invoke('-Path', original)
    first = Path(paths.read_text('utf-8').strip())
    invoke('-Clipboard')
    second = Path(paths.read_text('utf-8').strip())
    batches = home / 'Downloads/Imports'
    assert first != second and first.parent.parent == second.parent.parent == batches
    assert first.read_bytes() == second.read_bytes() == b'changed'
    # Break the second file after a complete first one. Nothing should be published.
    receiver = (base / 'modules/projects/linux/receive.py').read_text('utf-8')
    # A junction below the fixture root must still be rejected before publication.
    linked_home = base / 'linked-home'
    linked_home.mkdir()
    subprocess.run(['node', '-e', "require('node:fs').symlinkSync('../home/Downloads', 'Downloads', 'junction')"],
                   cwd=linked_home, check=True)
    result = subprocess.run([sys.executable, '-I', '-X', 'utf8', '-c', receiver,
                             '20261230-000000-abcd', 'files'], cwd=base, input=b'E\n',
                            env=dict(env, HOME=str(linked_home), USERPROFILE=str(linked_home)),
                            capture_output=True, timeout=10)
    assert result.returncode and b'The import directory must not be a symbolic link' in result.stderr
    assert set(batches.iterdir()) == {first.parent, second.parent}
    for name, size in [('second', 10), ('../outside', 1), ('first', 1)]:
        stream = b'F 1 ' + base64.b64encode(b'first') + b'\na'
        stream += f'F {size} '.encode() + base64.b64encode(name.encode()) + b'\nbE\n'
        result = subprocess.run([sys.executable, '-I', '-X', 'utf8', '-c', receiver,
                                 '20261230-000000-abcd', 'files'], env=env, cwd=base,
                                input=stream, capture_output=True, timeout=10)
        assert result.returncode and set(batches.iterdir()) == {first.parent, second.parent}
    invoke('-Action', 'Export', '-Name', project.name, '-Destination', base, manage=True)
    archive, = base.glob('*.zip')
    with zipfile.ZipFile(archive) as z:
        assert z.read(project.name + '/' + original.name) == data
    invoke('-Action', 'Export', '-Name', '..', '-Destination', base, manage=True, fail=True)
    assert not list(base.glob('*.partial')) and list(base.glob('*.zip')) == [archive]
    invoke('-Action', 'Clean', manage=True, answer=b'n\r\n')
    assert first.exists() and second.exists()
    invoke('-Action', 'Clean', '-Yes', manage=True)
    assert not list(batches.iterdir()) and (saved / original.name).read_bytes() == data
    assert original.read_bytes() == b'changed' and (project / 'node_modules/skip').read_bytes() == b'skip'
    print('ok   Windows project transfers, cancellation and cleanup')
