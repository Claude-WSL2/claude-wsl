"""Accept standard desktop and sandbox portal notifications on Claude's private bus."""
def preview_notifications(portal):
    name='org.freedesktop.Notifications'
    path='/org/freedesktop/Notifications'
    methods={'GetCapabilities':([],['as']), 'GetServerInformation':([],['s']*4),
             'Notify':(['s','u','s','s','s','as','a{sv}','i'],['u']), 'CloseNotification':(['u'],[])}
    xml='<node><interface name="'+name+'">'
    for method,(ins,outs) in methods.items():
        xml+='<method name="'+method+'">'
        for direction,types in [('in',ins),('out',outs)]:
            xml+=''.join(f'<arg type="{t}" direction="{direction}"/>' for t in types)
        xml+='</method>'
    info=Gio.DBusNodeInfo.new_for_xml(xml+'</interface></node>')
    sandbox=Gio.DBusNodeInfo.new_for_xml(
        '<node><interface name="org.freedesktop.portal.Notification">'
        '<property name="version" type="u" access="read"/>'
        '<method name="AddNotification"><arg type="s" direction="in"/>'
        '<arg type="a{sv}" direction="in"/></method>'
        '<method name="RemoveNotification"><arg type="s" direction="in"/></method>'
        '</interface></node>')
    pending=False
    def deliver():
        nonlocal pending
        if portal.app.poll() is not None:
            return False
        if portal.busy:
            return True
        pending=False
        prompt('notify')
        return False
    def enqueue():
        nonlocal pending
        if not pending:
            if portal.busy:
                pending=True
                GLib.timeout_add(300,deliver)
            else:
                deliver()
    portal.queue_notice=enqueue
    def handler(conn,sender,path,interface,method,args,call):
        try:
            require(portal.app.poll() is None and portal.dbus('GetConnectionUnixProcessID','(s)',(sender,))==portal.app.pid)
            if method in ('Notify','AddNotification'):
                enqueue()
            result={'GetCapabilities':GLib.Variant('(as)',(['body'],)),
                    'GetServerInformation':GLib.Variant('(ssss)',('Claude-WSL','Local','1','1.2')),
                    'Notify':GLib.Variant('(u)',(1,)), 'CloseNotification':None,
                    'AddNotification':None, 'RemoveNotification':None}
            call.return_value(result[method])
        except Exception:
            call.return_dbus_error('org.freedesktop.DBus.Error.AccessDenied','Unavailable')
    portal.bus.register_object(path,info.interfaces[0],handler,None,None)
    portal.bus.register_object(PORTAL,sandbox.interfaces[0],handler,lambda *_: GLib.Variant('u',1),None)
    require(portal.dbus('RequestName','(su)',(name,4))==1)
