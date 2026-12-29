"""Run a private Fcitx D-Bus frontend on the same session bus as Electron."""
from contextlib import contextmanager
import os
from pathlib import Path
import subprocess
import tempfile
import time

@contextmanager
def preview_session():
    from contextlib import ExitStack
    import shutil
    if os.geteuid()==0 or os.readlink('/proc/self/ns/net')!=Path('/run/claude-workspace/netns-id').read_text().strip():
        raise SystemExit(1)
    with ExitStack() as stack:
        tmp=Path(stack.enter_context(tempfile.TemporaryDirectory(prefix='claude-ime-')))
        folder=tmp/'fcitx5'
        folder.mkdir(mode=0o700)
        for name in ('config','profile'):
            src=Path.home()/'.config/fcitx5'/name
            if src.is_file() and not src.is_symlink():
                shutil.copyfile(src,folder/name)
        env=dict(os.environ,XDG_CONFIG_HOME=str(tmp))
        # Shared Fcitx owns XIM. This instance serves only Claude's private session.
        daemon=subprocess.Popen(['/usr/bin/fcitx5','--disable=wayland,cloudpinyin,xim'],
            env=env,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        try:
            bus=Gio.bus_get_sync(Gio.BusType.SESSION)
            for _ in range(40):
                if daemon.poll() is not None:
                    break
                if bus.call_sync(BUS,'/org/freedesktop/DBus',BUS,'NameHasOwner',
                        GLib.Variant('(s)',('org.fcitx.Fcitx5',)),None,0,1000,None).unpack()[0]:
                    os.environ['GTK_IM_MODULE']='fcitx'
                    break
                time.sleep(.05)
            else:
                os.environ['GTK_IM_MODULE']='xim'
            if daemon.poll() is not None:
                os.environ['GTK_IM_MODULE']='xim'
            yield
        finally:
            if daemon.poll() is None:
                daemon.terminate()
                try:
                    daemon.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    daemon.kill()
                    daemon.wait()
