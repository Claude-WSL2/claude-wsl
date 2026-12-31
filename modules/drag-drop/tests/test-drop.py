"""Offline drop checks. No X server, network or WSL."""
import base64
from email.message import Message
import hashlib
import io
import os
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import MagicMock, patch

ROOT = Path(__file__).resolve().parents[3]
files = runpy.run_path(str(ROOT / 'shared/file-transfer/linux/claude_file_transfer.py'))
BATCH = '20261226-103000-' + 'e' * 32


def record(index, name, content):
    encoded = base64.b64encode(name.encode()).decode()
    digest = hashlib.sha256(content).hexdigest()
    return f'F {index} {len(content)} {encoded}\n'.encode() + content + f'H {digest}\n'.encode()


class DesktopDrop(unittest.TestCase):
    bridge = runpy.run_path(str(ROOT / 'work/linux/claude-desktop-drop'))

    def test_target_is_unambiguous(self):
        choose = self.bridge['choose']
        parse = self.bridge['selector']
        caption = base64.b64encode('Claude (Claude-WSL)'.encode()).decode()
        frame = (-800, 30, 700, 450)
        other = (10, 10, 1200, 800)
        one = ((1, 15, 'Claude'), frame, ())
        two = ((2, 15, 'Project - Claude'), other, ())
        same = ((3, 15, 'Claude'), other, ())
        single = parse(caption + ' 800,0,1050,675')
        pair = parse(caption + ' 10,10,1200,800 -800,30,700,450')
        self.assertEqual(choose([two, one], single), one)  # title survives DPI changes
        self.assertEqual(choose([one, same], pair), same)
        scaled = parse(caption + ' 20,-300,2400,1600 -1600,-260,1400,900')
        self.assertEqual(choose([same, one], scaled), same)
        for candidates, selection in [([one, two], None), ([two], single), ([one, same], single),
                                     ([one], pair), ([one, same], (pair[0], [frame, frame])),
                                     ([one, one], (pair[0], [frame, frame])),
                                     ([one, same], (pair[0], [(9, 9, 1200, 800), frame]))]:
            with self.assertRaises(ValueError):
                choose(candidates, selection)

    def test_safe_rich_selection(self):
        sanitize = self.bridge['sanitized']
        fragment = (b'<b onclick="bad()">test</b> &amp; <i>more</i><img src="file:///abc">'
                    b'<script>bad()</script><style>hidden</style>')
        self.assertEqual(sanitize(fragment, 'test & more'), ('test & more', b'<b>test</b> &amp; <i>more</i>'))
        self.assertEqual(sanitize(fragment, 'test'), ('test', None))
        self.assertEqual(sanitize(b'\xff', 'test'), ('test', None))
        self.assertEqual(sanitize(b'<strong>foo</strong><br>bar', '')[0], 'foo\nbar')
        read = self.bridge['read_exact']
        with self.assertRaises(ValueError):
            read(io.BytesIO(b'x'), 2)
        with self.assertRaises(ValueError):
            read(io.BytesIO(), 16 * 1024 * 1024 + 1)

    def test_native_web_selection(self):
        sanitize = self.bridge['sanitized']
        markup = ('<b>Bold</b> <i>Italic</i> <code>Code</code> '
                  '<a href="https://example.invalid/">Link</a> 中文')
        plain = 'Bold Italic Code Link 中文'
        for fallback in ('', plain):
            self.assertEqual(sanitize(markup.encode(), fallback), (plain, markup.encode()))
        listing = '<s>旧</s><ul><li>一</li><li><a href="http://example.org/page">二</a></li></ul>'
        for fallback in ('旧\n• 一\n• 二', '旧\r\n\r\n* 一\r\n* 二', '旧\n一\n二'):
            self.assertEqual(sanitize(listing.encode(), fallback), (fallback, listing.encode()))
        self.assertEqual(sanitize(listing.encode(), '旧\n• 一'), ('旧\n• 一', None))
        md = '**Bold** *Italic*'
        self.assertEqual(sanitize(b'<b>Bold</b> <i>Italic</i>', md), (md, None))

    def test_link_keeps_only_safe_href(self):
        sanitize = self.bridge['sanitized']
        source = ('<a target="_blank" href="https://example.org/中文?a=1&amp;b=&quot;x&quot;#test" '
                  'onclick="bad()" ping="https://example.invalid/"><code>链接</code></a>')
        expected = '<a href="https://example.org/中文?a=1&amp;b=&quot;x&quot;#test"><code>链接</code></a>'
        self.assertEqual(sanitize(source.encode(), '链接')[1], expected.encode())
        for attr in ['href', 'href=""', 'href="javascript:alert(1)"', 'href="java&#115;cript:bad()"',
                     'href="file:///tmp/file"', 'href="data:text/plain,x"', 'href="claude://test"',
                     'href="//example.org/"', 'href="/relative"', 'href="https://user:pass@example.org"',
                     'href="https://bad:65536/"', 'href="https://[bad"', 'href="https://a\\b"',
                     'href="https://example.org/" href="javascript:bad()"', 'href="https://a&#10;b"']:
            with self.subTest(attr=attr):
                self.assertEqual(sanitize(f'<a {attr}>label</a>'.encode(), 'label'), ('label', b'label'))
        self.assertEqual(sanitize(b'<a href="https://example.org/">ok', 'ok')[1],
                         b'<a href="https://example.org/">ok</a>')

    def test_download_requires_explicit_proxy_tunnel(self):
        fetch = self.bridge['fetch']
        with tempfile.TemporaryDirectory() as root, patch('http.client.HTTPSConnection') as connect:
            folder = Path(root)
            for url in ['http://example.org/x', 'file:///tmp/local', 'https://localhost/',
                        'https://127.0.0.1/', 'https://[::1]/', 'https://intranet.local/',
                        'https://example.org:8443/', 'https://user:pw@example.org/test',
                        'https://example.org\\@elsewhere.org/', 'https://example.org/\nHeader: bad']:
                with self.assertRaises(ValueError):
                    fetch(url, folder, lambda: True)
            connect.assert_not_called()
            conn = connect.return_value
            url = 'https://example.org/file%20test.txt?x=1#ignore'
            def response(status=200, mime='text/plain', length=2):
                result = MagicMock(status=status, length=length, headers=Message())
                result.headers['Content-Type'] = mime
                result.getheader.return_value = 'identity'
                result.read.side_effect = [b'ok', b'']
                conn.getresponse.return_value.__enter__.return_value = result
                return result
            response()
            conn.connect.side_effect = [ConnectionResetError(), None]
            self.assertEqual(fetch(url, folder, lambda: True), 'file test.txt')
            self.assertEqual(conn.connect.call_count, 2)
            conn.connect.side_effect = None
            connect.assert_called_once()
            self.assertEqual(connect.call_args.args, ('127.0.0.1', 3128))
            self.assertTrue(connect.call_args.kwargs['context'].check_hostname)
            conn.set_tunnel.assert_called_once_with('example.org', 443)
            conn.request.assert_called_once_with('GET', '/file%20test.txt?x=1',
                                                 headers={'Host': 'example.org', 'Accept-Encoding': 'identity'})
            self.assertEqual((folder / 'file test.txt').read_bytes(), b'ok')
            (folder / 'file test.txt').unlink()
            for args in [(302,), (200, 'text/html'), (200, 'image/png', 67108865)]:
                response(*args)
                with self.assertRaises(ValueError):
                    fetch(url, folder, lambda: True)
            result = response()
            result.headers['Content-Disposition'] = 'attachment; filename="../outside.txt"'
            with self.assertRaises(ValueError):
                fetch(url, folder, lambda: True)
            self.assertFalse(list(folder.iterdir()))
            response(length=4)
            with self.assertRaises(ValueError):
                fetch(url, folder, lambda: True)
            self.assertTrue(conn.close.called)

    def test_download_cancel_removes_stage(self):
        drop = self.bridge['Drop'].__new__(self.bridge['Drop'])
        drop.batch = BATCH
        drop.window, drop.pid, drop.title = 1, 23, 'Claude'
        def partial(url, folder, active):
            self.assertTrue(active())
            (folder / 'partial.txt').write_text('partial')
            raise TimeoutError()
        read, write = os.pipe()
        with os.fdopen(read, 'rb') as stream, os.fdopen(write, 'wb'), tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            with patch.object(drop, 'identify', return_value=((1, 23, 'Claude'), (), ())), \
                    patch.dict(drop.download.__globals__, fetch=partial), self.assertRaises(TimeoutError):
                drop.download('https://example.org/file', stream, home, files['line'])
            self.assertFalse(list((home / 'Downloads/Imports').iterdir()))

    def test_projection(self):
        position = self.bridge['position']
        self.assertEqual(position((-760, 80, 720, 540), (25000, 75000)), (-580, 485))
        self.assertEqual(position((1280, -140, 1440, 1000), (25000, 75000)), (1640, 610))
        for point in [(-1, 0), (0, 100000)]:
            with self.assertRaises(ValueError):
                position((0, 0, 100, 100), point)

    def test_hover_matches_published_paths(self):
        names = ['截图 #1.txt', '截图 #1.txt', '截图 #1 (2).txt', '截图 #1.txt']
        with tempfile.TemporaryDirectory() as root:
            home = Path(root)
            wire = b''.join(record(i, n, bytes([i])) for i, n in enumerate(names))
            paths = files['store'](io.BytesIO(wire + b'E\n'), home, 'imports', BATCH, 4, lambda: True)
            self.assertEqual(list(self.bridge['file_names'](names)), [p.name for p in paths])
            self.assertEqual([p.read_bytes() for p in paths], [bytes([i]) for i in range(4)])
        with self.assertRaises(ValueError):
            list(self.bridge['file_names'](['a/b']))

    def test_delayed_acceptance_and_refusal(self):
        drop = self.bridge['Drop'].__new__(self.bridge['Drop'])
        with patch.object(drop, 'move', side_effect=[False, True]) as move:
            drop.accept()
            self.assertEqual(move.call_count, 2)
        with patch.object(drop, 'move', return_value=False), self.assertRaises(ValueError):
            drop.accept()


if __name__ == '__main__':
    unittest.main()
