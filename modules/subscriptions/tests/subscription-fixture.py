"""Execute both actual stdin loaders with synthetic status, DNS, TLS and HTTP."""
import contextlib
import http.client
import io
import json
from pathlib import Path
import signal
import socket
import ssl
import subprocess
import sys
import time
from types import SimpleNamespace
from unittest.mock import patch

mode, loader, *sizes = sys.argv[1:]
gateway = '192.0.2.1'
checks = transfers = connections = 0


def status(cmd, timeout):
    global checks
    if cmd == ('/usr/sbin/ip', '-j', 'route'):
        return json.dumps([dict(dst='default', gateway=gateway)])
    assert cmd == ('/usr/local/sbin/claude-egress-guard', 'status')
    checks += 1
    endpoints = ['https://api.ipify.org', 'https://ipv4.icanhazip.com']
    if mode == 'one-probe':
        endpoints[1] = endpoints[0]
    lease = ('table inet claude_egress { set application_lease { type ipv4_addr '
             'flags timeout timeout 12s elements = { 192.0.2.1 expires 8s500ms } } }')
    return json.dumps(dict(open=mode != 'closed', monitor_alive=not (mode == 'post' and checks == 2),
                           reason='verified', verified_at=time.time() - (20 if mode == 'stale' else 0),
                           gateway='192.0.2.2' if mode == 'gateway' else gateway, expected_ip=pin(),
                           probes=[dict(endpoint=e, ok=True, ip=pin()) for e in endpoints],
                           kernel_lease='' if mode == 'lease' else lease))


def pin():
    return '198.51.100.2' if mode == 'changed' and transfers else '198.51.100.1'


def lookup(host, port, family, kind):
    assert (host, port, family, kind) == ('sub.example', 443, socket.AF_INET, socket.SOCK_STREAM)
    ips = ['1.1.1.1']
    if mode in ('private', 'mixed'):
        ips = (ips if mode == 'mixed' else []) + ['10.0.0.1']
    return [(family, kind, 0, '', (ip, port)) for ip in ips]


class Tunnel:
    def __init__(self, host, port, timeout):
        global connections
        connections += 1
        assert (host, port) == ('127.0.0.1', 3128) and timeout <= 20

    def set_tunnel(self, host, port):
        assert (host, port) == ('1.1.1.1', 443)

    def connect(self):
        self.sock = 'plain'

    def request(self, method, path, headers):
        assert self.sock == 'tls' and headers['Host'] == 'sub.example'
        assert (method, path) == ('GET', '/path?private-marker=1&x=2')

    def getresponse(self):
        body = io.BytesIO(b'response-marker')
        body.status = 302 if mode == 'redirect' else 200
        body.length = 100 if mode == 'truncated' else None
        if mode == 'oversize':
            body.read = lambda size: b'x' * size
        return body

    def close(self):
        pass


def transfer(cmd, input, stdout, stderr, timeout):
    global transfers
    transfers += 1
    assert checks == 1 and timeout == 22
    assert cmd[:-2] == ['/usr/sbin/ip', 'netns', 'exec', 'claude-work', '/usr/sbin/runuser',
                        '-u', 'claude', '--', '/usr/bin/env', '-i', '/usr/bin/python3', '-IB', '-c']
    assert 'private-marker' not in str(cmd)
    output = io.BytesIO()
    code = 0
    with patch.object(sys, 'argv', ['-c', cmd[-1]]), patch.object(sys, 'stdin', SimpleNamespace(buffer=io.BytesIO(input))), \
            patch.object(sys, 'stdout', SimpleNamespace(buffer=output)):
        try:
            exec(cmd[-2], {'__name__': '__main__'})
        except SystemExit as exc:
            code = exc.code
    return SimpleNamespace(returncode=code, stdout=output.getvalue())


def wrap(sock, server_hostname):
    assert sock == 'plain' and server_hostname == 'sub.example'
    return 'tls'


captured = io.BytesIO()
sys.argv = ['-c', *sizes]
with patch.object(subprocess, 'check_output', status), patch.object(subprocess, 'run', transfer), \
        patch.object(Path, 'read_text', lambda p: gateway if p.name == 'gateway' else pin()), \
        patch.object(socket, 'getaddrinfo', lookup), patch.object(http.client, 'HTTPConnection', Tunnel), \
        patch.object(ssl, 'create_default_context', lambda: SimpleNamespace(wrap_socket=wrap)), \
        patch.object(signal, 'alarm', create=True), contextlib.redirect_stdout(SimpleNamespace(buffer=captured)):
    try:
        exec(loader, {'__name__': '__main__'})
    except SystemExit as exc:
        assert exc.code == 1
early = mode in ('closed', 'one-probe', 'stale', 'gateway', 'lease')
assert checks == (1 if early else 2)
assert transfers == (0 if early else 1)
assert connections == (0 if early or mode in ('private', 'mixed') else 1)
if mode in ('ok', 'timeout'):
    assert captured.getvalue() == b'response-marker'
    sys.stdout.buffer.write(captured.getvalue())
else:
    assert not captured.getvalue()
    sys.stderr.write('private-marker response-marker')
