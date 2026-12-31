import subprocess, sys
from pathlib import Path
root=Path(__file__).resolve().parents[2]
subprocess.run([sys.executable,'-B',str(root/'modules/projects/tests/test-preview-imports.py')],check=True)
cmd=['wsl.exe','-d','Claude-WSL','-u','root','--cd','/','--exec','/usr/bin/unshare','--net','/usr/sbin/runuser','-u','claude','--']
portal=(root/'work/linux/preview-notify.py').read_text()+'\n'+(root/'work/linux/claude-native-dialogs').read_text().split("if __name__")[0]
portal=portal.replace('Path(__file__).with_name', "Path('/usr/local/libexec/claude-native-dialogs').with_name")
portal+="""
bus=Gio.bus_get_sync(Gio.BusType.SESSION)
portal=Portal(bus)
preview_notifications(portal)
class Fake:
    pid=os.getpid()
    def poll(self): return None
portal.app=Fake()
loop=GLib.MainLoop()
result=[]
def request():
    try:
        value=bus.call_sync('org.freedesktop.Notifications','/org/freedesktop/Notifications',
            'org.freedesktop.Notifications','Notify',GLib.Variant('(susssasa{sv}i)',('Claude',0,'','SECRET','SECRET',[],{},0)),None,0,2000,None)
        result.append(value.unpack())
        portal.busy=True
        bus.call_sync('org.freedesktop.portal.Desktop',PORTAL,'org.freedesktop.portal.Notification',
            'AddNotification',GLib.Variant('(sa{sv})',('opaque',{'body':GLib.Variant('s','SECRET')})),None,0,2000,None)
        assert portal.busy
        portal.busy=False
        time.sleep(.6)
    finally:
        GLib.idle_add(loop.quit)
threading.Thread(target=request).start()
loop.run()
assert result==[(1,)]
"""
r=subprocess.run(cmd+['/usr/bin/dbus-run-session','--','/usr/bin/python3','-IB','-'],input=portal.encode(),stdout=subprocess.PIPE,check=True)
assert r.stdout.splitlines()==[b'chooser {"action": "notify"}']*2
print('notification: private bus, sender identity, no content passed')
