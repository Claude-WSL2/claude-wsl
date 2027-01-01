"""Notification protocol on a private session bus. Linux runs it directly, Windows through a deployed Claude-WSL."""
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
# The portal and its companions sit side by side in /usr/local/libexec.
SOURCES = ('work/linux/claude-native-dialogs', 'work/linux/claude-clipboard-files',
           'shared/file-transfer/linux/claude_file_transfer.py',
           'modules/native-dialogs/linux/claude_dialog_transfer.py',
           'modules/input-method/linux/claude-native-input.py', 'modules/tray/linux/preview-notify.py')
CHECK = """
import os, runpy, tempfile, threading, time
from pathlib import Path
with tempfile.TemporaryDirectory() as folder:
    for name, source in %r.items():
        (Path(folder)/name).write_text(source, encoding='utf-8')
    api=runpy.run_path(folder+'/claude-native-dialogs')
    Gio,GLib,PORTAL=api['Gio'],api['GLib'],api['PORTAL']
    notifications=runpy.run_path(folder+'/preview-notify.py',init_globals={
        name: api[name] for name in ('Gio','GLib','BUS','PORTAL','prompt','require')})['preview_notifications']
bus=Gio.bus_get_sync(Gio.BusType.SESSION)
portal=api['Portal'](bus)
notifications(portal)
class Fake:
    pid=os.getpid()
    def poll(self): return None
portal.app=Fake()
loop=GLib.MainLoop()
result=[]
def notify():
    return bus.call_sync('org.freedesktop.Notifications','/org/freedesktop/Notifications',
        'org.freedesktop.Notifications','Notify',GLib.Variant('(susssasa{sv}i)',('Claude',0,'','SECRET','SECRET',[],{},0)),None,0,2000,None)
def request():
    try:
        result.append(notify().unpack())
        portal.busy=True
        bus.call_sync('org.freedesktop.portal.Desktop',PORTAL,'org.freedesktop.portal.Notification',
            'AddNotification',GLib.Variant('(sa{sv})',('opaque',{'body':GLib.Variant('s','SECRET')})),None,0,2000,None)
        assert portal.busy
        portal.busy=False
        time.sleep(.6)
        portal.app.pid=1
        try:
            notify()
        except GLib.Error as error:
            result.append('AccessDenied' in error.message)
    finally:
        GLib.idle_add(loop.quit)
threading.Thread(target=request).start()
loop.run()
assert result==[(1,),True],result
"""

if __name__ == '__main__':
    sources = {Path(name).name: (ROOT / name).read_text(encoding='utf-8') for name in SOURCES}
    command = ['/usr/bin/dbus-run-session', '--', '/usr/bin/python3', '-IB', '-']
    if sys.platform == 'win32':
        command = ['wsl.exe', '-d', 'Claude-WSL', '-u', 'root', '--cd', '/', '--exec', '/usr/bin/unshare', '--net',
                   '/usr/sbin/runuser', '-u', 'claude', '--'] + command
    r = subprocess.run(command, input=(CHECK % sources).encode(), stdout=subprocess.PIPE, check=True)
    assert r.stdout.splitlines() == [b'chooser {"action": "notify"}'] * 2, r.stdout
    print('notification: private bus, sender identity, no content passed')
