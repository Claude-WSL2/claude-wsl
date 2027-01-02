"""CONNECT proxy whose HTTPS sites report the address in DIRECTORY/reply, or hang.

DIRECTORY/reply-HOST overrides the answer of one site. DIRECTORY/reply-new is the answer on connections
opened while it exists; older ones keep theirs, like a proxy that changed its exit. DIRECTORY/delay holds every new
connection for that many seconds, like a slow chain of proxies.
"""
import os
import pathlib
import select
import socket
import ssl
import sys
import threading
import time

address, directory = sys.argv[1], pathlib.Path(sys.argv[2])
tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(directory / 'tls.crt', directory / 'tls.key')


def request(connection):
    data = b''
    while b'\r\n\r\n' not in data:
        chunk = connection.recv(4096)
        if not chunk:
            raise ConnectionError
        data += chunk
    return data


def tunnel(connection, host):
    # Only Ubuntu archives, only HTTPS. The guest validates Ubuntu TLS and apt signatures.
    # The simulated Windows side loses DNS during deployment. Reuse the outer
    # Docker bridge fixture by numeric address in that namespace.
    proxy = os.environ['APT_FIXTURE'] if len(sys.argv) == 3 else None
    if proxy:
        address, port = proxy.removeprefix('http://').split(':')
    with socket.create_connection((address, int(port)) if proxy else (host, 443), timeout=15) as upstream:
        if proxy:
            upstream.sendall(f'CONNECT {host}:443 HTTP/1.1\r\nHost: {host}\r\n\r\n'.encode())
            if not request(upstream).startswith(b'HTTP/1.1 200 '):
                return
        connection.sendall(b'HTTP/1.1 200 OK\r\n\r\n')
        # The archive ends a connection after a number of files, while apt has already asked for more.
        # Closing with these requests unread would reset the connection and lose the file on its way.
        reading = [connection, upstream]
        while reading:
            ready, _, _ = select.select(reading, [], [], 30)
            if not ready:
                return
            for src in ready:
                other = upstream if src is connection else connection
                data = src.recv(65536)
                if not data:
                    reading.remove(src)
                    other.shutdown(socket.SHUT_WR)
                elif src is upstream or upstream in reading:
                    other.sendall(data)


def serve(connection):
    try:
        target = request(connection).split()[1].decode()
        if target in ('archive.ubuntu.com:443', 'security.ubuntu.com:443') and (directory / 'packages').exists():
            return tunnel(connection, target.split(':')[0])
        if len(sys.argv) > 3 and target not in ('api.ipify.org:443', 'ipv4.icanhazip.com:443', 'checkip.amazonaws.com:443'):
            return
        host = target.rsplit(':', 1)[0]
        changed = (directory / 'reply-new').read_text() if (directory / 'reply-new').exists() else None
        connection.sendall(b'HTTP/1.1 200 OK\r\n\r\n')
        if (directory / 'delay').exists():
            time.sleep(float((directory / 'delay').read_text()))
        connection = tls.wrap_socket(connection, server_side=True)
        while True:
            request(connection)
            override = directory / f'reply-{host}'
            reply = (changed or (override if override.exists() else directory / 'reply').read_text()).strip()
            if reply == 'hang':
                time.sleep(6)
                return
            connection.sendall(f'HTTP/1.1 200 OK\r\nContent-Length: {len(reply)}\r\n\r\n{reply}'.encode())
    except OSError:
        pass
    finally:
        connection.close()


listener = socket.create_server((address, 0 if len(sys.argv) > 3 else 17897))
(directory / 'port').write_text(str(listener.getsockname()[1]))
while True:
    client, _ = listener.accept()
    threading.Thread(target=serve, args=(client,), daemon=True).start()
