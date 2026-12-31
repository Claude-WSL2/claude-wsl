"""Compare GTK IM paths on an offline, disposable Xtigervnc display."""
import subprocess, pathlib
root=pathlib.Path(__file__).resolve().parents[2]
def source(name):
    return (root/name).read_text(encoding='utf8')
test=r"""
import os,time,ctypes as C,gi
gi.require_version('Gtk','3.0')
from gi.repository import Gtk,Gdk,GdkX11
assert int(os.environ['DISPLAY'][1:])>=4000 and os.environ['HOME'].startswith('/tmp/')
window=Gtk.Window()
entry=Gtk.Entry()
window.add(entry)
window.show_all()
entry.grab_focus()
def wait(delay):
    until=time.monotonic()+delay
    while time.monotonic()<until:
        while Gtk.events_pending(): Gtk.main_iteration()
        time.sleep(.005)
wait(.35)
x=C.CDLL('libX11.so.6')
x.XOpenDisplay.restype=C.c_void_p
d=C.c_void_p(x.XOpenDisplay(None))
xt=C.CDLL('libXtst.so.6')
x.XSetInputFocus(d,C.c_ulong(window.get_window().get_xid()),2,0)
x.XSync(d,0)
wait(.35)
def key(symbol,state):
    code=x.XKeysymToKeycode(d,symbol)
    assert code and xt.XTestFakeKeyEvent(d,code,state,0)
    x.XSync(d,0)
    wait(.045)
def tap(symbol):
    key(symbol,1)
    key(symbol,0)
key(0xffe3,1)
tap(32)
key(0xffe3,0)
wait(.35)
for ch in 'nihao': tap(ord(ch))
wait(.35)
tap(32)
wait(.4)
print(os.environ['GTK_IM_MODULE'],repr(entry.get_text()),flush=True)
assert entry.get_text() == '你好'
"""
private = """
from gi.repository import Gio, GLib
from pathlib import Path
import runpy, sys, socket, os, subprocess
assert os.getuid() and socket.if_nameindex() == [(1, 'lo')]
module = Path.home()/'claude-native-input.py'
module.write_text(%r)
class Portal:
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    def dbus(self, method, signature, args):
        name = 'org.freedesktop.DBus'
        return self.bus.call_sync(name, '/org/freedesktop/DBus', name, method,
                                  GLib.Variant(signature, args), None, 0, 2500, None).unpack()[0]
with runpy.run_path(str(module))['input_method'](Portal()) as name:
    assert name == 'fcitx'
    subprocess.run([sys.executable, '-IB', '-c', %r], env=dict(os.environ, GTK_IM_MODULE=name), check=True, timeout=12)
""" % (source('modules/input-method/linux/claude-native-input.py'), test)
driver="""
from pathlib import Path
import subprocess,os,sys,time
conf=Path.home()/'.config/fcitx5'
conf.mkdir(parents=True)
(conf/'profile').write_text(%r)
(conf/'config').write_text(%r)
os.environ['XMODIFIERS']='@im=fcitx'
app=subprocess.Popen(['fcitx5','--disable=wayland,cloudpinyin'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
try:
    time.sleep(1.5)
    assert app.poll() is None
    subprocess.run(['dbus-run-session','--',sys.executable,'-IB','-c',%r],check=True,timeout=20)
    os.environ['GTK_IM_MODULE']='xim'
    subprocess.run(['dbus-run-session','--',sys.executable,'-IB','-c',%r],check=True,timeout=12)
finally:
    app.terminate()
    app.wait(timeout=4)
"""%(source('modules/input-method/linux/fcitx5-profile'),source('modules/input-method/linux/fcitx5-config'),private,test)
outer="__file__='/tmp/work/tests/test-xfce-desktop.py'\n"+source("work/tests/test-xfce-desktop.py").split("if __name__")[0]+"\nprivate_session([sys.executable,'-IB','-c',"+repr(driver)+"])"
subprocess.run(['wsl.exe','-d','Claude-WSL','-u','root','--cd','/','--exec','/usr/bin/unshare','--net','/usr/sbin/runuser','-u','claude','--','/usr/bin/python3','-IB','-'],input=outer.encode(),check=True)
