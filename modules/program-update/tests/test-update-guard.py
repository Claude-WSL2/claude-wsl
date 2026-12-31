"""Exercise the real PS5.1 updater and its stdin guest code without WSL or network."""
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from unittest.mock import patch


def fake_wsl(args):
    case, repo, sha = (os.environ[k] for k in ('CASE', 'REPO', 'SHA'))
    trace = Path('trace')

    def record(event):
        with trace.open('a') as f:
            f.write(event)

    if args == ['--list', '--running', '--quiet']:
        record('L')
        name = 'Claude-WSL-old' if case == 'stopped' else 'Claude-WSL'
        sys.stdout.buffer.write((name + '\r\n').encode('utf-16le'))
        sys.exit(7 if case == 'list-error' else 0)

    record('G')
    assert args[:-4] == ['-d', 'Claude-WSL', '-u', 'root', '--exec', '/usr/bin/python3', '-IB', '-c']
    loader = args[-4]
    source = sys.stdin.buffer.read()
    guard = source[:int(args[-3])].decode('utf8')
    assert guard.startswith('import ') and '# 输入' in guard
    assert guard == Path('verified-egress.py').read_bytes().decode('utf8')
    assert b'def verified(' not in source[int(args[-3]):]
    if case == 'timeout':
        time.sleep(30)
    gateway, pin = '192.0.2.1', '203.0.113.1'
    probes = [dict(endpoint=url, ip=pin, ok=True)
              for url in ('https://api.ipify.org', 'https://ipv4.icanhazip.com')]
    if case == 'duplicate':
        probes[1] = probes[0]
    if case == 'mismatch':
        probes.append(dict(endpoint='third', ip='203.0.113.2', ok=False))
    files = {'/etc/claude-workspace/expected-egress-ip': pin, '/run/claude-workspace/gateway': gateway}
    lease = """table inet claude_egress {
        set application_lease {
            type ipv4_addr
            timeout 12s
            elements = { 192.0.2.1 expires 11s28ms }
        }
    }
    """
    explicit = lease.replace('expires 11s28ms', 'timeout 12s expires 870ms')
    active = explicit if args[-1] == '300' else lease

    def read(cmd, timeout):
        if cmd == ('/usr/sbin/ip', '-j', 'route'):
            return json.dumps([dict(dst='default', gateway=gateway)])
        assert cmd == ('/usr/local/sbin/claude-egress-guard', 'status')
        record('V')
        return json.dumps(dict(open=case != 'closed', monitor_alive=case != 'dead', reason='verified',
                               gateway=gateway, expected_ip=pin, probes=probes,
                               verified_at=time.time() - (20 if case == 'stale' else 0),
                               kernel_lease='' if case == 'expired' else active))

    def transfer(cmd, stderr, timeout):
        record('T')
        check = args[-1] == '20'
        url = (f'https://api.github.com/repos/{repo}/commits/main' if check
               else f'https://codeload.github.com/{repo}/zip/{sha}')
        assert cmd[:16] == ['/usr/sbin/ip', 'netns', 'exec', 'claude-work', '/usr/sbin/runuser',
                            '-u', 'claude', '--', '/usr/bin/env', '-i', '/usr/bin/curl', '-q',
                            '--fail', '--silent', '--proto', '=https']
        assert cmd[16:] == ['--proxy', 'http://127.0.0.1:3128', '--noproxy', '', '--max-time',
                            '20' if check else '300', '--user-agent', 'claude-wsl-setup',
                            '--write-out', '%{stderr}%{http_code}', '--url', url]
        if case == 'changed':
            files['/run/claude-workspace/gateway'] = '192.0.2.2'
        data = dict(sha=sha, commit=dict(committer=dict(date='2026-01-01T12:00:00Z')))
        sys.stdout.buffer.write(json.dumps(data).encode() if check else Path('release.zip').read_bytes())
        return subprocess.CompletedProcess(cmd, 7 if case == 'proxy' else 0,
                                           stderr=b'302' if case == 'redirect' else b'200')

    sys.argv = ['-c', *args[-3:]]
    sys.stdin = io.TextIOWrapper(io.BytesIO(source), encoding='utf8')
    with patch.object(Path, 'read_text', lambda p: files[p.as_posix()]), \
            patch.object(subprocess, 'check_output', read), patch.object(subprocess, 'run', transfer):
        namespace = {}
        exec(loader, namespace)
        valid = namespace['valid_lease']
        assert valid(explicit.replace('timeout 12s', '', 1), gateway)
        assert not valid(lease.replace('timeout 12s', ''), gateway)
        for remaining in ('870ms', '1ms', '12s', '11s999ms'):
            sample = lease.replace('11s28ms', remaining)
            assert valid(sample, gateway)
            assert valid(sample.replace('type ipv4_addr', 'type ipv4_addr\nflags timeout'), gateway)
        for old, new in [('claude_egress', 'other'), ('application_lease', 'other'),
                         ('type ipv4_addr', 'type ipv6_addr'), ('timeout 12s', 'timeout 13s'),
                         (gateway, gateway + '0'), (gateway, gateway + ', ' + gateway),
                         ('expires', 'timeout 11s expires'), (gateway + ' expires 11s28ms', '')]:
            assert not valid(lease.replace(old, new), gateway)
        for remaining in ('0s', '0ms', '0s0ms', '13s', '12s1ms', '11s1000ms', '-1ms', ''):
            assert not valid(lease.replace('11s28ms', remaining), gateway)
        assert not valid(lease + lease, gateway)
    if case == 'exit':
        sys.exit(42)


def test(repo, sha, zip_path, installed):
    root = Path(__file__).resolve().parents[3]
    work = Path(zip_path).parent
    script = work / 'updater.ps1'
    source = (root / 'outputs/Update-Project.ps1').read_text(encoding='utf-8-sig')
    source = source.replace(r"Join-Path $env:SystemRoot 'System32\wsl.exe'", '$env:FAKE_WSL')
    assert 'wsl.exe' not in source and '$env:FAKE_WSL' in source
    source = source.replace('Arguments = $Arguments', """Arguments = '-B "' + $env:DRIVER + '" fake ' + $Arguments""")
    guard = work / 'verified-egress.py'
    shared = (root / 'outputs/verified-egress.py').read_text(encoding='utf8')
    assert 'def verified(' not in source and 'def valid_lease(' not in source
    source = source.replace('function Invoke-UpdateWsl', '''[Console]::InputEncoding = [Text.Encoding]::Unicode
function Invoke-UpdateWsl''', 1)
    source = source.replace('$stdin = $child', '''if ([Console]::InputEncoding.CodePage -ne 1200) { throw 'encoding' }
        $stdin = $child''')
    assert 'DRIVER' in source and 'Invoke-WebRequest' not in source and 'Invoke-RestMethod' not in source
    script.write_text(source, encoding='utf-8-sig')
    trace = work / 'trace'

    def run(case, events, apply=False):
        trace.write_bytes(b'')
        env = dict(os.environ, TEMP=str(work), TMP=str(work), CASE=case, REPO=repo, SHA=sha,
                   DRIVER=str(Path(__file__).resolve()), FAKE_WSL='missing.exe' if case == 'missing' else sys.executable)
        cmd = ['powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', str(script),
               '-Root', installed, '-Repository', repo, '-Sha', sha, '-Action', 'Apply' if apply else 'Check']
        r = subprocess.run(cmd, cwd=work, env=env, capture_output=True, timeout=90 if apply else 15)
        assert trace.read_text() == events, (case, trace.read_text(), r.stderr)
        assert not list(work.glob('claude-wsl-update-*')), case
        if case == 'ok':
            assert r.returncode == 0, r.stderr
            if not apply:
                assert r.stdout.strip() == (sha + ' 2026-01-01').encode(), r.stdout
        else:
            assert r.returncode == 1 and '重试' in r.stderr.decode('utf8'), (case, r.stderr)
            assert (Path(installed) / 'panel/server.cjs').read_bytes() == b'old'

    # The updater must not consult -Root, even if it contains a stale helper.
    decoy = Path(installed) / 'outputs/verified-egress.py'
    decoy.parent.mkdir(exist_ok=True)
    decoy.write_text("raise RuntimeError('wrong copy')", encoding='utf8')
    run('no-helper', '')
    run('no-helper', '', apply=True)
    guard.write_bytes(b'')
    run('empty-helper', '')
    guard.write_text(shared + '\n# 输入\n', encoding='utf8')
    run('missing', '')
    for case in ('stopped', 'list-error'):
        run(case, 'L')
    for case in ('closed', 'dead', 'stale', 'expired', 'duplicate', 'mismatch'):
        run(case, 'LGV')
    for case in ('redirect', 'proxy', 'exit', 'changed'):
        run(case, 'LGVTV', apply=case in ('exit', 'changed'))
    run('ok', 'LGVTV')
    script.write_text(source.replace('$Seconds * 1000', '1500'), encoding='utf-8-sig')
    run('timeout', 'LG')
    script.write_text(source, encoding='utf-8-sig')
    run('ok', 'LGVTV', apply=True)
    assert decoy.read_text(encoding='utf8') == shared


if __name__ == '__main__':
    if sys.argv[1] == 'fake':
        fake_wsl(sys.argv[2:])
    else:
        test(*sys.argv[1:])
