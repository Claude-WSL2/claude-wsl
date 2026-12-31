import base64, json, subprocess
from pathlib import Path
root=Path(__file__).resolve().parents[2]
source=(root/'work/linux/preview-imports.py').read_text().split("if __name__")[0]
source+="""
import tempfile
with tempfile.TemporaryDirectory() as d:
    base=Path(d)
    outside=base/'original'
    outside.write_text('keep')
    imports=base/'Imports'
    batch=imports/('20261228-121212-'+'f'*32)
    batch.mkdir(parents=True)
    (batch/'link').symlink_to(outside)
    (batch/'sub').symlink_to(base)
    (batch/'hard').hardlink_to(outside)
    (imports/'unmanaged').write_text('other')
    short=imports/'20261228-121215-12345678'
    short.mkdir()
    b=short/'中文.png'
    b.write_text('123')
    with directory(None,imports) as fd:
        row,=inventory(fd,set())
        assert row['batch']==short.name
    import io
    from contextlib import redirect_stdout
    real_directory=directory
    def directory(parent,name):
        return real_directory(parent,base if parent is None and name=='/home/claude' else name)
    def call(ids,confirmed,locked):
        global busy
        busy=lambda: locked
        sys.stdin=io.StringIO(json.dumps(dict(ids=ids,confirmed=confirmed)))
        output=io.StringIO()
        with redirect_stdout(output):
            main()
        return json.loads(output.getvalue())
    assert call([],False,False)['rows']==[]
    (base/'Downloads').mkdir()
    imports.rename(base/'Downloads'/'Imports')
    imports=base/'Downloads'/'Imports'
    batch=imports/batch.name
    b=imports/short.name/b.name
    for ids,confirmed,locked in [([row['id']],False,False),([row['id']],True,True),(['stale'],True,False)]:
        try:
            call(ids,confirmed,locked)
        except PermissionError:
            pass
        else:
            raise AssertionError('unsafe deletion')
        assert b.exists()
    assert call([row['id']],True,False)['rows']==[] and not b.exists()
    print('PASS empty inventory, short batch, confirmation, active lock, stale ID, manual deletion')
    a=batch/'中文.png'
    a.write_text('123')
    with directory(None,imports) as fd:
        record,=inventory(fd,set())
        assert record['size']==3
        a.write_text('changed')
        inventory(fd,{record['id']},True)
        assert a.exists()
        record,=inventory(fd,set())
        inventory(fd,{record['id']},True)
        assert not a.exists() and outside.read_text()=='keep' and (imports/'unmanaged').exists()
print('inventory: stale selection, links, unrelated files, selected deletion passed')
"""
cmd=['wsl.exe','-d','Claude-WSL','-u','root','--cd','/','--exec','/usr/bin/unshare','--net','/usr/sbin/runuser','-u','claude','--']
subprocess.run(cmd+['/usr/bin/python3','-IB','-'],input=source.encode(),check=True)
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
