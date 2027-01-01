from pathlib import Path
import subprocess
root=Path(__file__).resolve().parents[3]
client="""
import gi
import os
assert os.environ.get('GTK_IM_MODULE') == 'fcitx'
assert 'CLAUDE_DESKTOP_ALERTS' not in os.environ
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
def clear():
    box.remove(btn)
    return False
GLib.timeout_add(9300,start)
GLib.timeout_add(10500,clear)
GLib.timeout_add(12700,Gtk.main_quit)
Gtk.main()
"""
# Use the shipped portal and its runpy companions together on a private bus.
names = ('claude-native-dialogs', 'claude-clipboard-files')
sources = {name: (root/'work/linux'/name).read_text(encoding='utf8') for name in names}
for name in ('preview-notify.py', 'preview-attention.py'):
    sources[name] = (root/'modules/tray/linux'/name).read_text(encoding='utf8')
sources['claude-native-input.py'] = (root/'modules/input-method/linux/claude-native-input.py').read_text(encoding='utf8')
sources['claude_file_transfer.py'] = (root/'shared/file-transfer/linux/claude_file_transfer.py').read_text(encoding='utf8')
sources['claude_dialog_transfer.py'] = (root/'modules/native-dialogs/linux/claude_dialog_transfer.py').read_text(encoding='utf8')
driver = """
import os, socket, sys
from pathlib import Path
assert os.getuid() and socket.if_nameindex() == [(1, 'lo')]
assert Path.home().parent == Path('/tmp')
# Only the disconnected fixture's namespace is valid in this disposable copy.
marker = "Path('/run/claude-workspace/netns-id').read_text().strip()"
for name, source in %r.items():
    if name == 'claude-native-dialogs':
        assert source.count(marker) == 1
        source = source.replace(marker, repr(os.readlink('/proc/self/ns/net')))
    (Path.home()/name).write_text(source)
os.environ['CLAUDE_DESKTOP_ALERTS'] = 'auto'
os.execv(sys.executable, [sys.executable, '-IB', str(Path.home()/'claude-native-dialogs'),
                          sys.executable, '-IB', '-c', %r])
""" % (sources, client)
suite=(root/'work/tests/test-xfce-desktop.py').read_text(encoding='utf8').split('if __name__')[0]
outer="__file__='/tmp/work/tests/test-xfce-desktop.py'\n"+suite+"\nprivate_session([sys.executable,'-IB','-c',"+repr(driver)+"])"
r=subprocess.run(['wsl.exe','-d','Claude-WSL','-u','root','--cd','/','--exec','/usr/bin/unshare','--net','/usr/sbin/runuser','-u','claude','--','/usr/bin/python3','-IB','-'],input=outer.encode(),stdout=subprocess.PIPE,check=True)
import json
actions=[json.loads(line[8:])['action'] for line in r.stdout.splitlines() if line.startswith(b'chooser ')]
assert actions==['observer-ready','generating','notify','generating','notify','generating','notify','generating'],actions
print('PASS deployed portal, Fcitx, button and subtree changes, Chinese voice input, no empty-tree alert')
