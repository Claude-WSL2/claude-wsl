"""Run with Linux Python. Exercise real locks without opening a desktop."""
import fcntl
import json
import os
from pathlib import Path
import select
import socket
import subprocess
import sys
import tempfile
import threading
import time

source = (Path(__file__).resolve().parents[3] / 'work/linux/claude-trial-desktop').read_text()
compile(source, 'claude-trial-desktop', 'exec')
with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    base = root / 'input-method'
    base.mkdir()
    (root / 'netns-id').write_text(os.readlink('/proc/self/ns/net'))
    # Keep every test artifact and abstract socket out of the live session.
    source = source.replace('/run/claude-workspace', folder).replace('os.geteuid() == 0 or ', '')
    source = source.replace('/tmp/.X', folder + '/.X')
    source = source.replace('/mnt/wslg', folder + '/wslg')
    source = source.replace('/usr/local/libexec/claude-clipboard-bridge', folder + '/legacy-bridge')
    script = root / 'launcher'
    script.write_text(source)
    for name, command in {
        'xauth': 'pass',
        'xfwm4': 'pass',
        'xfce4-panel': 'pass',
        'xfdesktop': 'pass',
        'legacy-bridge': 'import json; print(json.dumps(dict(kind="ready")), flush=True); raise SystemExit(1)',
        'Xephyr': """import os, pathlib, socket, sys, time
mode = os.getenv('TEST_EXIT')
once = pathlib.Path(__file__).parent / 'once'
if mode == 'early' or mode == 'flaky' and not once.exists():
    once.touch()
    sys.exit(17)
if mode == 'flaky':
    mode = '0'
if mode == 'wslg':
    pathlib.Path(__file__).with_name('wslg').joinpath('stderr.log').write_text('/usr/bin/weston terminated by signal 11.\\n')
    mode = '1'
sock = socket.socket(socket.AF_UNIX)
sock.bind('\\0' + __file__.rsplit('/', 1)[0] + '/.X11-unix/X' + sys.argv[1][1:])
sock.listen()
if mode:
    ready = pathlib.Path(__file__).parent / 'input-method/trial-desktop/ready'
    deadline = time.monotonic() + 3
    while not ready.exists():
        assert time.monotonic() < deadline
        time.sleep(.02)
    if mode == 'signal':
        os.kill(os.getpid(), 15)
    sys.exit(int(mode))
time.sleep(20)""",
        'dbus-run-session': 'import os,time,pathlib; assert os.environ["CLAUDE_XFCE_TRIAL"] == "1"; time.sleep(.45); pathlib.Path(os.environ["XDG_RUNTIME_DIR"], "mapped").touch(); time.sleep(20)',
    }.items():
        binary = root / name
        binary.write_text('#!/usr/bin/python3\n' + command + '\n')
        binary.chmod(0o700)
    # WSLg's display server: answers a connection like an X server, unless it hangs.
    (root / 'wslg').mkdir()
    (root / '.X11-unix').mkdir()
    host = root / '.X11-unix/X0'
    hanging = threading.Event()

    def serve(server):
        clients = []
        while True:
            try:
                client, _ = server.accept()
            except OSError:
                return
            clients.append(client)
            if not hanging.is_set():
                client.recv(12)
                client.sendall(b'\1')

    def start_host():
        server = socket.socket(socket.AF_UNIX)
        server.bind(str(host))
        server.listen()
        threading.Thread(target=serve, args=(server,), daemon=True).start()
        return server

    # The waits for WSLg are as long as real computers need. The tests shorten them.
    assert source.count('wait_for_host(30)') == 2
    source = source.replace('wait_for_host(30)', 'wait_for_host(1.5)').replace('timeout=3)', 'timeout=.5)')
    script.write_text(source)
    args = [sys.executable, str(script)]
    env = {'HOME': folder, 'PATH': folder}
    def attempt():
        return subprocess.run(args, env=env, capture_output=True, text=True, timeout=4)

    with (base / 'desktop-mode.lock').open('a') as other:
        fcntl.flock(other, fcntl.LOCK_EX)
        result = attempt()
        assert result.returncode == 79 and 'Another desktop mode' in result.stderr, result
    result = attempt()
    assert result.returncode == 75 and 'not running' in result.stderr, result
    (root / 'wslg').rmdir()
    started = time.monotonic()
    result = attempt()
    assert result.returncode == 75 and 'no WSLg' in result.stderr and time.monotonic() - started < 1.4, result
    (root / 'wslg').mkdir()
    (root / 'xfwm4').rename(root / 'xfwm4-away')
    result = attempt()
    assert result.returncode == 78 and 'xfwm4' in result.stderr, result
    (root / 'xfwm4-away').rename(root / 'xfwm4')
    server = start_host()
    hanging.set()
    result = attempt()
    assert result.returncode == 76 and 'does not answer' in result.stderr, result
    hanging.clear()

    runtime = base / 'trial-desktop'
    ready = runtime / 'ready'
    previous = '0' * 32
    desktop = root / 'Desktop'
    desktop.mkdir(exist_ok=True)
    (desktop / 'trial-claude.desktop').write_text('custom')
    (desktop / '桌面使用说明.txt').write_text('mine')
    for count in range(2):
        trial = dict(env, CLAUDE_CLIPBOARD_STDIO='1')
        if count:
            trial['CLAUDE_CLIPBOARD_MODE'] = 'attach-v1'
        with subprocess.Popen(args, env=trial, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
            try:
                assert select.select([child.stdout], [], [], 4)[0]
                greeting = json.loads(child.stdout.readline())
                assert not ready.exists()
                if count:
                    assert greeting['kind'] == 'session'
                    endpoint = '\0claude-trial-' + greeting['id']

                    def connect():
                        client = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
                        client.settimeout(3)
                        client.connect(endpoint)
                        return client

                    with connect() as first:
                        display = first.recv(16)
                        assert display.startswith(b':')
                        with connect() as duplicate:
                            assert duplicate.recv(16) == b''
                    # Losing a clipboard process leaves the original server up.
                    with connect() as retry:
                        assert retry.recv(16) == display
                    assert child.poll() is None
                else:
                    assert greeting == {'kind': 'ready'}
                for _ in range(240):
                    if ready.exists() and ready.stat().st_size:
                        break
                    assert child.poll() is None
                    time.sleep(.05)
                token = ready.read_text().strip()
                assert len(token) == 32 and token != previous
                stale = runtime / ('close-' + previous)
                stale.mkdir()
                time.sleep(.3)
                assert attempt().returncode == 73
                assert child.poll() is None
                stale.rmdir()
                (runtime / ('close-' + token)).mkdir()
                assert child.wait(timeout=4) == 0
                assert not ready.exists()
                assert not (runtime / 'xfce-status').exists()
                assert (desktop / 'trial-claude.desktop').read_text() == 'custom'
                assert not (desktop / 'trial-firefox.desktop').exists()
                assert (desktop / '桌面使用说明.txt').read_text() == 'mine'
                if count:
                    assert json.loads(child.stdout.readline()) == {'kind': 'closing'}
                    try:
                        connect()
                    except ConnectionRefusedError:
                        pass
                    else:
                        raise AssertionError('old session still accepts clipboard attachments')
                previous = token
            finally:
                if child.poll() is None:
                    child.terminate()
    # Force all listener creation attempts to fail. The desktop still maps
    # and accepts a session-specific close request.
    script.write_text(source.replace("candidate.bind(", "raise OSError(); candidate.bind("))
    with subprocess.Popen(args, env=trial, stdout=subprocess.PIPE) as child:
        try:
            assert select.select([child.stdout], [], [], 6)[0]
            assert json.loads(child.stdout.readline()) == {'kind': 'unavailable'}
            for _ in range(40):
                if (runtime / 'xfce-status').exists() and ready.exists():
                    break
                time.sleep(.05)
            assert (runtime / 'xfce-status').read_text() == 'ready offline'
            (runtime / ('close-' + ready.read_text().strip())).mkdir()
            assert child.wait(timeout=4) == 0
        finally:
            if child.poll() is None:
                child.terminate()
    script.write_text(source)
    # Even a killed session takes its window along and does not block the next one.
    with subprocess.Popen(args, env=env, stdout=subprocess.DEVNULL) as child:
        for _ in range(100):
            if ready.exists():
                break
            time.sleep(.05)
        assert ready.exists()
        child.kill()
    for _ in range(40):
        with socket.socket(socket.AF_UNIX) as probe:
            try:
                probe.connect('\0' + folder + '/.X11-unix/X90')
            except ConnectionRefusedError:
                break
        time.sleep(.05)
    else:
        raise AssertionError('the window outlasts its session')
    for name in 'Xauthority-c', 'Xauthority-l':
        (runtime / name).touch()
    log = runtime / 'desktop.log'
    for mode, expected, detail in [
        ('early', 1, 'before ready: exit code 17'),
        ('73', 74, 'after ready: exit code 73'),
        ('signal', 74, 'after ready: signal 15 (SIGTERM)'),
        ('0', 0, None),
        ('flaky', 0, None),
        ('wslg', 77, 'after ready: exit code 1'),
    ]:
        offset = log.stat().st_size
        result = subprocess.run(args, env=dict(env, TEST_EXIT=mode), capture_output=True, text=True, timeout=6)
        assert result.returncode == expected, result
        assert not ready.exists()
        for output in (result.stderr, log.read_bytes()[offset:].decode()):
            if detail:
                assert 'Xephyr exited unexpectedly ' + detail in output, output
            else:
                assert 'unexpectedly' not in output, output

    script.write_text(source)
    (root / 'dbus-run-session').write_text('#!/usr/bin/python3\nraise SystemExit(1)\n')
    assert 'Xfce session exited unexpectedly' in attempt().stderr
    assert not ready.exists()
print('Xfce session checks passed')
