# Executed with an empty environment inside claude-work. DNS here uses the
# workspace's proxy-backed resolver. Pin CONNECT to the checked IPv4 address
# while retaining the subscription hostname for TLS verification and HTTP.
import http.client
import ipaddress
import signal
import socket
import ssl
import sys
from urllib.parse import urlsplit

LIMIT = 20 * 1024 * 1024


def download(url):
    target = urlsplit(url)
    host = target.hostname
    if (target.scheme != 'https' or target.username is not None or not host or target.port == 0
            or host.rstrip('.').split('.')[-1] in ('localhost', 'local', 'internal', 'lan')):
        raise ValueError()
    port = target.port or 443
    answers = socket.getaddrinfo(host, port, socket.AF_INET, socket.SOCK_STREAM)
    addresses = [ipaddress.IPv4Address(item[4][0]) for item in answers]
    if not addresses or any(not ip.is_global or ip.is_multicast or ip.is_reserved for ip in addresses):
        raise ValueError()

    conn = http.client.HTTPConnection('127.0.0.1', 3128, timeout=15)
    try:
        conn.set_tunnel(str(addresses[0]), port)
        conn.connect()
        conn.sock = ssl.create_default_context().wrap_socket(conn.sock, server_hostname=host)
        path = target.path or '/'
        if target.query:
            path += '?' + target.query
        conn.request('GET', path, headers={'Host': target.netloc, 'User-Agent': 'clash.meta'})
        with conn.getresponse() as response:
            if response.status != 200 or (response.length is not None and response.length > LIMIT):
                raise ValueError()
            expected = response.length
            data = response.read(LIMIT + 1)
            if not data or len(data) > LIMIT or (expected is not None and len(data) != expected):
                raise ValueError()
            return data
    finally:
        conn.close()


if __name__ == '__main__':
    signal.alarm(20)
    try:
        sys.stdout.buffer.write(download(sys.stdin.buffer.read().decode('ascii')))
    except Exception:
        raise SystemExit(1) from None
