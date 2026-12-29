"""Watch only stop-button transitions on the app's own private session bus."""
from contextlib import contextmanager
import os
import subprocess
import sys
import threading
import time

@contextmanager
def attention_session(portal):
    daemon=None
    hooks=[]
    bus=portal.bus
    try:
        try:
            # Do not connect to or publish a desktop-wide accessibility bus.
            os.environ['AT_SPI_BUS_ADDRESS']=os.environ['DBUS_SESSION_BUS_ADDRESS']
            # Chromium requests the address via org.a11y.Bus even when GTK honors the environment.
            info=Gio.DBusNodeInfo.new_for_xml(
                '<node><interface name="org.a11y.Bus"><method name="GetAddress">'
                '<arg type="s" direction="out"/></method></interface>'
                '<interface name="org.a11y.Status">'
                '<property name="IsEnabled" type="b" access="read"/>'
                '<property name="ScreenReaderEnabled" type="b" access="read"/>'
                '</interface></node>')
            def address(conn,sender,path,interface,method,args,call):
                call.return_value(GLib.Variant('(s)',(os.environ['AT_SPI_BUS_ADDRESS'],)))
            bus.register_object('/org/a11y/bus',info.interfaces[0],address,None,None)
            bus.register_object('/org/a11y/bus',info.interfaces[1],None,lambda *_:GLib.Variant('b',True),None)
            if portal.dbus('RequestName','(su)',('org.a11y.Bus',4))!=1:
                raise RuntimeError()
            daemon=subprocess.Popen(['/usr/libexec/at-spi2-registryd'],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            for _ in range(30):
                if portal.dbus('NameHasOwner','(s)',('org.a11y.atspi.Registry',)):
                    break
                time.sleep(.05)
            else:
                raise RuntimeError()
            hooks=watch_buttons(portal)
            os.environ.pop('NO_AT_BRIDGE',None)
            if len(sys.argv)>1 and sys.argv[1]=='/usr/lib/claude-desktop/claude-desktop':
                sys.argv.append('--force-renderer-accessibility')
        except (OSError,GLib.Error,RuntimeError,KeyError):
            os.environ.pop('AT_SPI_BUS_ADDRESS',None)
            prompt('observer-off')
        yield
    finally:
        for hook in hooks:
            bus.signal_unsubscribe(hook)
        if daemon and daemon.poll() is None:
            daemon.terminate()
            try:
                daemon.wait(timeout=2)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait()

def watch_buttons(portal):
    bus=portal.bus
    registry='org.a11y.atspi.Registry'
    for event in ('object:children-changed','object:property-change:accessible-name'):
        bus.call_sync(registry,'/org/a11y/atspi/registry',registry,'RegisterEvent',
            GLib.Variant('(sass)',(event,[],'')),None,0,1200,None)
    # Electron swaps a whole toolbar. Its individual buttons often have no
    # name-change or child-added event. Inspect the live tree after a burst.
    stop_labels={'stop responding','stop generating response','stop response','stop generating','stop generation','stop streaming',
                 '停止回答','停止生成回复','停止回复','停止生成','停止响应','停止回應','停止回覆'}
    send_labels={'send message','send','发送信息','发送消息','发送','傳送訊息','傳送'}
    voice_labels={'语音输入','語音輸入','voice input','dictate'}
    owner=None
    connected=False
    active=False
    scheduled=False
    running=False
    dirty=False
    empty_since=None
    def scan(sender):
        def get(path,method):
            return bus.call_sync(sender,path,'org.a11y.atspi.Accessible',method,
                                 None,None,0,300,None).unpack()[0]
        state=None
        try:
            todo=['/org/a11y/atspi/accessible/root']
            seen=set()
            voice=False
            incomplete=False
            until=time.monotonic()+1.5
            while todo and len(seen)<1800 and time.monotonic()<until:
                path=todo.pop()
                if path in seen:
                    continue
                seen.add(path)
                try:
                    role=get(path,'GetRoleName')
                    if role=='push button':
                        label=bus.call_sync(sender,path,'org.freedesktop.DBus.Properties','Get',
                            GLib.Variant('(ss)',('org.a11y.atspi.Accessible','Name')),
                            None,0,300,None).unpack()[0].strip().lower()
                        label=label.split(' (',1)[0].split('（',1)[0].strip()
                        if label in stop_labels:
                            state='stop'
                            break
                        if label in voice_labels:
                            voice=True
                        if label in send_labels:
                            state='send'
                    elif role not in ('static','text','entry','paragraph','image','link','article'):
                        todo.extend(child for name,child in get(path,'GetChildren') if name==sender)
                except GLib.Error:
                    incomplete=True
                    continue
            if state!='stop' and (todo or incomplete):
                state=None
            elif state is None and not todo and seen:
                # Voice input stays visible while streaming. Only accept it after
                # the complete scan has ruled out a stop button.
                state='send' if voice else 'absent'
        finally:
            GLib.idle_add(commit,state)
    def commit(state):
        nonlocal running,active,dirty,empty_since,connected,unknown_since
        running=False
        if portal.app.poll() is not None:
            return False
        if not connected and state in ('send','stop') and not portal.busy:
            connected=True
            prompt('observer-ready')
        if state in ('stop','send'):
            unknown_since=None
        if state=='stop':
            if not active and not portal.busy:
                prompt('generating')
            active=True
            empty_since=None
        elif active and state=='send':
            if empty_since is None:
                empty_since=time.monotonic()
            elif time.monotonic()-empty_since>=.45:
                active=False
                empty_since=None
                portal.queue_notice()
        elif active:
            # An empty or truncated accessibility tree is not a completion signal.
            empty_since=None
            if unknown_since is None:
                unknown_since=time.monotonic()
            elif time.monotonic()-unknown_since>5:
                active=False
        again=dirty
        dirty=False
        if active or again:
            schedule(250 if again else 650)
        return False
    unknown_since=None
    # Some Chromium builds register multiple connections. Only bind the
    # connection that actually exports the application accessibility root.
    def discover():
        nonlocal owner
        if owner or not hasattr(portal,'app') or portal.app.poll() is not None:
            return False
        try:
            for sender in portal.dbus('ListNames','()',()):
                if not sender.startswith(':'):
                    continue
                try:
                    if portal.dbus('GetConnectionUnixProcessID','(s)',(sender,))!=portal.app.pid:
                        continue
                    role=bus.call_sync(sender,'/org/a11y/atspi/accessible/root',
                        'org.a11y.atspi.Accessible','GetRoleName',None,None,0,150,None).unpack()[0]
                    if role=='application':
                        owner=sender
                        schedule(10)
                        return False
                except GLib.Error:
                    continue
        except GLib.Error:
            return False
        return time.monotonic()<deadline
    def start():
        nonlocal running,scheduled
        scheduled=False
        if portal.app.poll() is None:
            running=True
            threading.Thread(target=scan,args=(owner,),daemon=True).start()
        return False
    def schedule(delay):
        nonlocal scheduled,dirty
        if running:
            dirty=True
        elif not scheduled:
            scheduled=True
            GLib.timeout_add(delay,start)
    def changed(conn,sender,path,interface,member,args):
        nonlocal owner
        if not hasattr(portal,'app') or portal.app.poll() is not None:
            return
        try:
            if owner is None:
                if portal.dbus('GetConnectionUnixProcessID','(s)',(sender,))!=portal.app.pid:
                    return
                if bus.call_sync(sender,'/org/a11y/atspi/accessible/root','org.a11y.atspi.Accessible',
                                 'GetRoleName',None,None,0,150,None).unpack()[0]!='application':
                    return
                owner=sender
            if sender==owner:
                schedule(45 if not active else 180)
        except GLib.Error:
            pass
    deadline=time.monotonic()+25
    GLib.timeout_add(1500,discover)
    return [bus.signal_subscribe(None,'org.a11y.atspi.Event.Object',member,None,None,
                                 Gio.DBusSignalFlags.NONE,changed)
            for member in ('ChildrenChanged','PropertyChange')]
