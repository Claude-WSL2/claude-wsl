"""Resize a nested Xephyr and check that its RandR bounds follow. Never touches the live workspace.
Xephyr recalculates them only when a client asks, so this test only reads the --current values."""
import ctypes as C
import os
from pathlib import Path
import re
import secrets
import subprocess as sp
import sys
import tempfile
import time

HELPER = Path(__file__).resolve().parents[1] / 'linux/claude-trial-geometry-sync'
QUIET = dict(stdout=sp.DEVNULL, stderr=sp.DEVNULL)


def wait(check, what):
    deadline = time.monotonic() + 10
    while not check():
        if time.monotonic() > deadline:
            raise SystemExit('FAIL ' + what)
        time.sleep(.1)


def bounds(env):
    text = sp.run(['xrandr', '--current'], env=env, text=True, stdout=sp.PIPE, stderr=sp.DEVNULL).stdout
    found = re.search(r' connected (?:primary )?(\d+)x(\d+)', text)
    return found and (int(found[1]), int(found[2]))


def test(root, outer, inner):
    host = dict(PATH='/usr/bin:/bin', HOME=str(root), LANG='C.UTF-8', DISPLAY=outer,
                XAUTHORITY=str(root / 'auth'), GDK_BACKEND='x11')
    guest = dict(host, DISPLAY=inner, XDG_RUNTIME_DIR=str(root))
    for name in (outer, inner):
        sp.run(['xauth', '-f', host['XAUTHORITY'], 'add', name, '.', secrets.token_hex(16)], check=True, **QUIET)
    children = []
    def start(command, env, **output):
        children.append(sp.Popen(command, env=env, **(output or QUIET)))
        return children[-1]
    try:
        start(['Xtigervnc', outer, '-geometry', '1600x1200', '-rfbport', '-1', '-rfbunixpath', str(root / 'vnc'),
               '-rfbunixmode', '0600', '-nolisten', 'tcp', '-auth', host['XAUTHORITY']], host)
        wait((root / 'vnc').is_socket, 'outer display')
        xephyr = start(['Xephyr', inner, '-screen', '800x600', '-resizeable', '-noreset', '-nolisten', 'tcp',
                        '-auth', host['XAUTHORITY']], host)
        wait(lambda: bounds(guest) == (800, 600), 'nested display')

        x = C.CDLL('libX11.so.6')
        x.XOpenDisplay.restype = C.c_void_p
        x.XDefaultRootWindow.restype = C.c_ulong
        os.environ['XAUTHORITY'] = host['XAUTHORITY']
        display = C.c_void_p(x.XOpenDisplay(outer.encode()))
        above, parent, windows, count = C.c_ulong(), C.c_ulong(), C.POINTER(C.c_ulong)(), C.c_uint()
        assert x.XQueryTree(display, C.c_ulong(x.XDefaultRootWindow(display)), C.byref(above), C.byref(parent),
                            C.byref(windows), C.byref(count))
        def resize(*sizes):
            # The outer display has no window manager, so its only size-changing window is Xephyr.
            for size in sizes:
                x.XResizeWindow(display, C.c_ulong(windows[count.value - 1]), *size)
                x.XSync(display, 0)
                time.sleep(.03)

        resize((900, 700))
        time.sleep(1)
        assert bounds(guest) == (800, 600), 'Xephyr no longer needs this helper'
        with (root / 'sync.log').open('w') as log:
            helper = start([sys.executable, str(HELPER)], guest, stdout=log, stderr=log)
            wait(lambda: bounds(guest) == (900, 700), 'initial bounds')
            assert sp.run([sys.executable, str(HELPER)], env=guest, timeout=10, **QUIET).returncode == 0  # Only one runs.
            for burst in ([(1000, 750)], [(700 + 20 * n, 500 + 20 * n) for n in range(6)],
                          [(1100, 800), (640, 480), (1100, 800)]):
                resize(*burst)
                wait(lambda: bounds(guest) == burst[-1], f'bounds after {burst}')
            xephyr.terminate()
            helper.wait(timeout=10)  # Leaves with its display.
    finally:
        for child in reversed(children):
            child.terminate()
            child.wait(timeout=10)


if os.geteuid() == 0:
    raise SystemExit('Use an unprivileged test account')
with tempfile.TemporaryDirectory() as folder:
    first = 2000 + secrets.randbelow(20000)
    test(Path(folder), f':{first}', f':{first + 1}')
print('Xephyr bounds follow single resizes and quick bursts')
