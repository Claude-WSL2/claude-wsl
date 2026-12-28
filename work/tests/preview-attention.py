from pathlib import Path
import subprocess
root=Path(__file__).resolve().parents[2]
client="""
import gi
gi.require_version('Gtk','3.0')
from gi.repository import Gtk,GLib
w=Gtk.Window()
btn=Gtk.Button(label='Send')
box=Gtk.Box()
w.add(box)
box.add(btn)
w.show_all()
def start():
    btn.set_label('Stop response')
    btn.get_accessible().set_name('Stop response')
    return False
def stop():
    btn.set_label('Send')
    btn.get_accessible().set_name('Send')
    return False
GLib.timeout_add(1200,start)
GLib.timeout_add(2300,stop)
group=Gtk.Box()
nested=Gtk.Button(label='Stop response')
group.add(nested)
def add_group():
    group.show_all()
    box.add(group)
    return False
def remove_group():
    box.remove(group)
    return False
GLib.timeout_add(3400,add_group)
GLib.timeout_add(4600,remove_group)
def voice():
    btn.set_label('语音输入')
    btn.get_accessible().set_name('语音输入')
    return False
GLib.timeout_add(6100,start)
GLib.timeout_add(7200,voice)
GLib.timeout_add(9300,Gtk.main_quit)
Gtk.main()
"""
source='\n'.join((root/'work/linux'/f).read_text(encoding='utf8') for f in ('preview-attention.py','preview-notify.py','claude-native-dialogs'))
source=source.split("if __name__")[0]
driver="""__file__='/usr/local/libexec/claude-native-dialogs'
"""+source+"""
portal=Portal(Gio.bus_get_sync(Gio.BusType.SESSION))
preview_notifications(portal)
loop=GLib.MainLoop()
with attention_session(portal):
    with subprocess.Popen([sys.executable,'-IB','-c',%r]) as app:
        portal.app=app
        def check():
            if app.poll() is not None:
                loop.quit()
                return False
            return True
        GLib.timeout_add(100,check)
        loop.run()
        assert app.returncode==0
"""%client
suite=(root/'work/tests/test-xfce-desktop.py').read_text(encoding='utf8').split('if __name__')[0]
outer="__file__='/tmp/work/tests/test-xfce-desktop.py'\n"+suite+"\nprivate_session([sys.executable,'-IB','-c',"+repr(driver)+"])"
r=subprocess.run(['wsl.exe','-d','Claude-WSL','-u','root','--cd','/','--exec','/usr/bin/unshare','--net','/usr/sbin/runuser','-u','claude','--','/usr/bin/python3','-IB','-'],input=outer.encode(),stdout=subprocess.PIPE,check=True)
import json
actions=[json.loads(line[8:])['action'] for line in r.stdout.splitlines() if line.startswith(b'chooser ')]
assert actions==['observer-ready','generating','notify','generating','notify','generating','notify'],actions
print('PASS isolated button change, subtree replacement, Chinese voice input, one signal each')
