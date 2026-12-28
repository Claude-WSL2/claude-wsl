"""Read the selected Windows Gateway. The real key never goes into an Electron profile."""
from contextlib import contextmanager
import hashlib
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import ssl
import threading
import uuid

HERE = Path(__file__).resolve().parent


def target(url):
    if not isinstance(url, str) or '?' in url or '#' in url:
        raise ValueError('Gateway URL')
    host, path = runpy.run_path(str(HERE.parent / 'linux/claude-desktop-drop'))['https_target'](url)
    path = path.rstrip('/')
    return host, path + ('/models' if path.endswith('/v1') else '/v1/models')


def selected(local):
    def read(path):
        return json.loads(path.read_bytes())
    if read(local / 'Claude/claude_desktop_config.json').get('deploymentMode') != '3p':
        raise ValueError('No active third-party profile')
    root = local / 'Claude-3p/configLibrary'
    meta = read(root / '_meta.json')
    ident = str(uuid.UUID(meta['appliedId']))
    if not any(row.get('id') == ident for row in meta['entries']):
        raise ValueError('Unknown profile')
    config = read(root / (ident + '.json'))
    scheme = config.get('inferenceGatewayAuthScheme', 'bearer')
    if config['inferenceProvider'] != 'gateway' or scheme not in ('bearer', 'x-api-key'):
        raise ValueError('Unsupported Gateway')
    base = config['inferenceGatewayBaseUrl']
    target(base)
    binding = hashlib.sha256(json.dumps([ident, base, scheme]).encode()).digest()
    return base, scheme, binding


def protect(raw, binding, encrypt):
    """Windows DPAPI, current user, UI disabled. Bind the override to profile + URL + auth."""
    import ctypes as ct
    from ctypes import wintypes

    class Blob(ct.Structure):
        _fields_ = [('size', wintypes.DWORD), ('data', ct.c_void_p)]

    def blob(data):
        return Blob(len(data), ct.cast(ct.create_string_buffer(data), ct.c_void_p))

    dll = ct.WinDLL('crypt32', use_last_error=True)
    call = dll.CryptProtectData if encrypt else dll.CryptUnprotectData
    out = Blob()
    if not call(ct.byref(blob(raw)), None, ct.byref(blob(binding)), None, None, 1, ct.byref(out)):
        raise ct.WinError(ct.get_last_error())
    try:
        return ct.string_at(out.data, out.size)
    finally:
        ct.memset(out.data, 0, out.size)
        ct.windll.kernel32.LocalFree(ct.c_void_p(out.data))


def credentials(configure=False):
    local = Path(os.environ['LOCALAPPDATA'])
    base, scheme, binding = selected(local)
    path = local / 'Claude-WSL-TestGateway' / (binding.hex() + '.bin')
    if configure:
        import getpass
        if not sys.stdin.isatty():
            raise ValueError('Interactive console required')
        print('测试目标', target(base)[0], '，请确认是你信任的网关。取消请按 Ctrl+C。')
        key = getpass.getpass('专用 Gateway API Key（不回显）> ')
        if not valid_key(key):
            raise ValueError('Invalid key')
        data = protect(key.encode(), binding, True)
        path.parent.mkdir(exist_ok=True)
        tmp = path.with_suffix('.' + uuid.uuid4().hex)
        tmp.write_bytes(data)
        os.replace(tmp, path)
    # Never send an opaque Desktop storage value or silently switch credentials.
    key = protect(path.read_bytes(), binding, False).decode()
    if not valid_key(key):
        raise ValueError('Missing key')
    return [base, scheme, key]


def valid_key(key):
    return isinstance(key, str) and bool(re.fullmatch(r'[!-~]{1,8192}', key))


def request(base, scheme, key, message=None):
    """Use only the namespace proxy. No redirects, retries or user-supplied prompts."""
    host, path = target(base)
    if scheme not in ('bearer', 'x-api-key') or not valid_key(key):
        raise ValueError('Invalid auth')
    headers = {'anthropic-version': '2023-06-01', 'Accept': 'application/json'}
    if scheme == 'bearer':
        headers['Authorization'] = 'Bearer ' + key
    else:
        headers['x-api-key'] = key
    conn = http.client.HTTPSConnection('127.0.0.1', 3128, timeout=12, context=ssl.create_default_context())
    try:
        conn.set_tunnel(host, 443)
        if message is None:
            conn.request('GET', path, headers=headers)
        else:
            headers['Content-Type'] = 'application/json'
            conn.request('POST', path.removesuffix('models') + 'messages', body=message, headers=headers)
        response = conn.getresponse()
        if response.status != 200:
            print('CW_GATEWAY_HTTP', response.status, flush=True)
            raise SystemExit(2)
        raw = response.read(1048577)
        if len(raw) > 1048576:
            raise ValueError('Oversized response')
        return json.loads(raw)
    finally:
        conn.close()


def models(auth):
    rows = request(*auth)['data']
    ids = [row['id'] for row in rows if isinstance(row, dict)
           and re.fullmatch(r'[a-zA-Z0-9._:/@-]{1,200}', row.get('id', ''))
           and 'claude' in row['id'].lower() and auth[2] not in row['id']]
    if not ids:
        print('CW_NO_MODELS', flush=True)
        raise SystemExit(2)
    return json.dumps({'data': [dict(id=name, type='model', display_name=name)
                                for name in ids], 'has_more': False}).encode()


def probe(raw, body):
    """Accept only Desktop's built-in one-token connectivity check, never chat traffic."""
    data = json.loads(raw)
    for item in json.loads(body)['data']:
        for text in ('a', '.'):
            allowed = dict(model=item['id'], max_tokens=1, messages=[dict(role='user', content=text)])
            if data == allowed and type(data['max_tokens']) is int:
                return json.dumps(allowed).encode()
    raise ValueError('Not a connectivity check')


@contextmanager
def profile(url, token, parent=Path('/home/claude/.local/state')):
    """One persistent test profile. Session-specific endpoints never contain the upstream key."""
    import fcntl
    root = parent / 'claude-wsl-gateway-tests'
    root.mkdir(mode=0o700, exist_ok=True, parents=True)

    def private(path):
        if path.resolve(strict=True) != path or path.stat().st_uid != os.geteuid() or path.stat().st_mode & 0o077:
            raise ValueError('Unsafe profile')

    private(root)
    with os.fdopen(os.open(root / 'session.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600), 'r+') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print('CW_PROFILE_BUSY', flush=True)
            raise SystemExit(2)
        library = root / 'Claude-3p/configLibrary'
        for path in (root / 'Claude', library.parent, library):
            path.mkdir(mode=0o700, exist_ok=True)
            private(path)

        def save(path, data):
            tmp = path.with_suffix('.' + uuid.uuid4().hex)
            with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w') as handle:
                json.dump(data, handle)
            tmp.replace(path)

        for directory in (root / 'Claude', library.parent):
            path = directory / 'claude_desktop_config.json'
            if path.is_symlink():
                raise ValueError('Unsafe settings')
            config = json.loads(path.read_bytes()) if path.exists() else {}
            save(path, {**config, 'deploymentMode': '3p'})
        ident = '9e16673e-721b-40b0-abbb-a3584fff9edd'
        save(library / '_meta.json', dict(entries=[dict(id=ident, name='Claude-WSL Test')], appliedId=ident))
        save(library / (ident + '.json'), dict(inferenceProvider='gateway', inferenceGatewayBaseUrl=url,
             inferenceGatewayAuthScheme='bearer', inferenceGatewayApiKey=token, disableDeploymentModeChooser=True))
        yield root


@contextmanager
def catalog(body, marker, auth=None):
    """Offer real models and, if requested, a single client-initiated connection test."""
    token = secrets.token_hex(24)
    seen = threading.Event()
    sent = threading.Event()
    once = threading.Lock()

    class Catalog(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def valid(self, path):
            return self.path.partition('?')[0] == path and self.headers.get('Authorization') == 'Bearer ' + token

        def respond(self, data):
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            # Desktop appends pagination parameters. Never relay them upstream.
            if not self.valid('/v1/models'):
                return self.send_error(403)
            self.respond(body)
            seen.set()
            if auth is None:
                marker.touch()

        def do_POST(self):
            if not self.valid('/v1/messages') or not auth:
                return self.send_error(403)
            try:
                size = int(self.headers.get('Content-Length', '0'))
                if not 0 < size <= 1024 or self.headers.get('Transfer-Encoding'):
                    return self.send_error(400)
                self.connection.settimeout(3)
                message = probe(self.rfile.read(size), body)
            except (ValueError, OSError, RecursionError):
                return self.send_error(400)
            if not once.acquire(blocking=False):
                return self.send_error(409)
            try:
                reply = request(*auth, message=message)
                if (reply.get('type') != 'message' or reply.get('role') != 'assistant'
                        or not isinstance(reply.get('content'), list)):
                    return self.send_error(502)
                data = json.dumps(reply).encode()
                if auth[2].encode() in data:
                    return self.send_error(502)
                self.respond(data)
                sent.set()
            except (SystemExit, OSError, ValueError, AttributeError, http.client.HTTPException):
                self.send_error(502)
            finally:
                marker.touch()

    class PrivateServer(ThreadingHTTPServer):
        def handle_error(self, *args):
            pass  # Never log request details.

    with PrivateServer(('127.0.0.1', 0), Catalog) as server:
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            yield 'http://127.0.0.1:%d' % server.server_port, token, seen, sent
        finally:
            server.shutdown()
            worker.join()
