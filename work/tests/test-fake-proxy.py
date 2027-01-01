"""The package relay must deliver a whole file although the archive closes while apt asks for more. Offline."""
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time

SIZE = 3_000_000


def archive(listener):
    connection, _ = listener.accept()
    with connection:
        connection.recv(100)
        connection.sendall(b'x' * SIZE)
        connection.shutdown(socket.SHUT_WR)
        while connection.recv(4096):
            pass


with tempfile.TemporaryDirectory() as temp, socket.create_server(('127.0.0.1', 0)) as listener:
    temp = Path(temp)
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-subj', '/CN=test',
                    '-keyout', temp / 'tls.key', '-out', temp / 'tls.crt'], check=True, capture_output=True)
    (temp / 'packages').touch()
    source = Path(__file__).with_name('fake-proxy.py').read_text()
    assert source.count('(host, 443)') == 1
    (temp / 'proxy.py').write_text(source.replace('(host, 443)', str(listener.getsockname())))
    threading.Thread(target=archive, args=(listener,), daemon=True).start()
    proxy = subprocess.Popen([sys.executable, temp / 'proxy.py', '127.0.0.1', temp, 'dynamic'])
    try:
        for _ in range(100):
            if (temp / 'port').exists() and (temp / 'port').read_text():
                break
            time.sleep(0.1)
        with socket.create_connection(('127.0.0.1', int((temp / 'port').read_text())), timeout=10) as client:
            client.sendall(b'CONNECT archive.ubuntu.com:443 HTTP/1.1\r\n\r\n')
            reply = b''
            while not reply.endswith(b'\r\n\r\n'):
                reply += client.recv(1)
            assert reply.startswith(b'HTTP/1.1 200 ')
            client.sendall(b'first')
            received = 0
            while data := client.recv(20_000):
                received += len(data)
                client.sendall(b'next')  # Still asking while the file arrives.
                time.sleep(0.001)
        assert received == SIZE, f'{received} of {SIZE} bytes'
    finally:
        proxy.kill()
        proxy.wait()
print('ok   the package relay delivers the whole file before it closes')
