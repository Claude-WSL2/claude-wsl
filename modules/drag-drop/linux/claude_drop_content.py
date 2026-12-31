"""Check dropped names, rich text and links. Downloads only use the isolated proxy."""
import html
from html.parser import HTMLParser
import http.client
import os
from pathlib import Path
import re
import ssl
import time
from urllib.parse import unquote, urlsplit


def require(ok):
    if not ok:
        raise ValueError('Unconfirmed Claude Desktop drop')


def link_href(attrs):
    """Allow only an unambiguous absolute web link. Never fetch it or resolve a base URL."""
    values = [value for key, value in attrs if key == 'href']
    if len(values) != 1 or not values[0]:
        return None
    value = values[0]
    if re.search(r'[\s\x00-\x1f\x7f\\]', value):
        return None
    try:
        url = urlsplit(value)
        if (url.scheme not in ('http', 'https') or not url.hostname or url.username is not None
                or url.port == 0 or re.search(r'[<>"%]', url.netloc)):
            return None
    except ValueError:
        return None
    return html.escape(value, quote=True)


class Fragment(HTMLParser):
    """Keep basic formatting and anchor destinations, never active content or embedded resources."""
    tags = {'b', 'strong', 'i', 'em', 'u', 's', 'code', 'pre', 'p', 'div', 'blockquote',
            'ul', 'ol', 'li', 'br', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6'}

    def __init__(self):
        super().__init__()
        self.parts, self.text, self.skip = [], [], []
        self.anchor = False

    def close_anchor(self):
        if self.anchor:
            self.parts.append('</a>')
            self.anchor = False

    def close(self):
        super().close()
        self.close_anchor()

    def handle_starttag(self, tag, attrs):
        if tag in ('script', 'style', 'template', 'iframe', 'object', 'noscript'):
            self.skip.append(tag)
        if self.skip:
            return
        if tag == 'a':
            self.close_anchor()
            href = link_href(attrs)
            if href:
                self.parts.append(f'<a href="{href}">')
                self.anchor = True
        elif tag in self.tags:
            self.parts.append('<' + tag + '>')
            if tag == 'br' or (tag in ('li', 'p', 'div', 'blockquote', 'pre')
                               and self.text and not self.text[-1].endswith('\n')):
                self.text.append('\n')

    def handle_endtag(self, tag):
        if self.skip:
            if tag == self.skip[-1]:
                self.skip.pop()
        elif tag == 'a':
            self.close_anchor()
        elif tag in self.tags and tag != 'br':
            self.parts.append('</' + tag + '>')
            if tag in ('p', 'div', 'pre', 'li', 'blockquote'):
                self.text.append('\n')

    def handle_data(self, data):
        if not self.skip:
            self.parts.append(html.escape(data, quote=False))
            self.text.append(data)


def sanitized(fragment, plain):
    parser = Fragment()
    try:
        parser.feed(fragment.decode('utf-8'))
        parser.close()
    except (UnicodeError, ValueError, AssertionError):
        return plain, None
    visible = ''.join(parser.text).strip()
    # A source may include hidden text beyond the selection. Prefer the Unicode selection.
    if not visible or '\0' in visible:
        return plain, None
    if plain and visible.split() != plain.split():
        # Claude and Windows applications can add list markers to their text fallback.
        unmarked = re.sub(r'(?m)^[ \t]*(?:[•*-]|\d+[.)])[ \t]+', '', plain)
        if '<li>' not in parser.parts or visible.split() != unmarked.split():
            return plain, None
    return plain or visible, ''.join(parser.parts).encode('utf-8')


def read_exact(stream, size):
    require(0 <= size <= 16 * 1024 * 1024)
    data = bytearray()
    while len(data) < size:
        part = stream.read(size - len(data))
        require(part)
        data.extend(part)
    return bytes(data)


def https_target(url):
    # The only socket opened here is the namespace's existing loopback HTTP proxy.
    require(len(url) <= 8192 and url.isascii() and not re.search(r'[\x00-\x20\x7f\\]', url))
    parsed = urlsplit(url)
    host = parsed.hostname or ''
    require(parsed.scheme == 'https' and parsed.username is None and parsed.port in (None, 443)
            and parsed.netloc.lower() in (host, host + ':443') and len(host) <= 253
            and re.fullmatch(r'(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}', host)
            and not host.endswith(('.local', '.internal', '.localhost', '.lan', '.home', '.arpa')))
    return host, (parsed.path or '/') + ('?' + parsed.query if parsed.query else '')


def fetch(url, folder, active):
    host, path = https_target(url)
    conn = http.client.HTTPSConnection('127.0.0.1', 3128, timeout=12, context=ssl.create_default_context())
    try:
        conn.set_tunnel(host, 443)
        # Retry a reset during tunnel/TLS setup only, before sending the GET.
        try:
            conn.connect()
        except (ssl.SSLEOFError, ConnectionResetError):
            conn.close()
            require(active())
            conn.connect()
        conn.request('GET', path, headers={'Host': host, 'Accept-Encoding': 'identity'})
        with conn.getresponse() as response:
            # Never follow a redirect, carry browser credentials or attach a login page.
            mime = response.headers.get_content_type()
            require(response.status == 200 and mime not in ('text/html', 'application/xhtml+xml')
                    and response.getheader('Content-Encoding', 'identity').lower() == 'identity')
            limit = 64 * 1024 * 1024
            expected = response.length
            require(expected is None or 0 < expected <= limit)
            leaf = response.headers.get_filename() or unquote(urlsplit(url).path.split('/')[-1])
            if not leaf or '.' not in leaf:
                leaf = 'download' + {'image/png': '.png', 'image/jpeg': '.jpg', 'image/webp': '.webp',
                                     'application/pdf': '.pdf', 'text/plain': '.txt'}.get(mime, '.bin')
            require(len(leaf.encode()) <= 255 and not re.search(r'[\x00-\x1f\x7f/\\:*?"<>|]', leaf)
                    and not leaf.startswith('.') and not leaf.endswith(('.', ' ')))
            start = time.monotonic()
            with (folder / leaf).open('xb') as output:
                while True:
                    require(time.monotonic() - start < 60 and active())
                    chunk = response.read(1024 * 1024)
                    if not chunk:
                        break
                    require(output.tell() + len(chunk) <= limit)
                    output.write(chunk)
                require(output.tell() and (expected is None or output.tell() == expected))
                output.flush()
                os.fsync(output.fileno())
            return leaf
    finally:
        conn.close()


def file_names(names):
    """Predict unique() in the empty batch directory without creating any files."""
    used = set()
    for name in names:
        require('/' not in name)
        path = Path(name)
        n, leaf = 1, name
        while leaf in used:
            n += 1
            leaf = f'{path.stem} ({n}){path.suffix}'
        require(len(leaf.encode()) <= 255)
        used.add(leaf)
        yield leaf
