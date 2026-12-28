"""Exercise the binary paste protocol in private homes. No live clipboard."""
import base64
from email.message import Message
from contextlib import redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import runpy
import tempfile
import time
import unittest
from unittest.mock import MagicMock, patch

LINUX = Path(__file__).resolve().parents[1] / 'linux'
files = runpy.run_path(str(LINUX / 'claude-clipboard-files'))
BATCH = '20261226-103000-' + 'e' * 32


def record(index, name, content=None):
    encoded = base64.b64encode(name.encode()).decode()
    if content is None:
        return f'D {index} 0 {encoded}\n'.encode()
    h = hashlib.sha256(content).hexdigest()
    return f'F {index} {len(content)} {encoded}\n'.encode() + content + f'H {h}\n'.encode()


class BackgroundTests(unittest.TestCase):
    runner = runpy.run_path(str(Path(__file__).with_name('background-desktop.py')))

    def test_offline_never_launches_workspace(self):
        guest = self.runner['guest']
        with patch.dict(guest.__globals__, wsl=MagicMock(return_value=b'CW_READY offline\n')) as env:
            guest(b'fixture')
            env['wsl'].assert_called_once()
            args = env['wsl'].call_args.args
            self.assertEqual(args[:2], ('/usr/bin/unshare', '--net'))
            self.assertIn('/usr/sbin/runuser', args)
            self.assertNotIn('/usr/local/sbin/claude-workspace', args)

    def test_private_display_required(self):
        suite = runpy.run_path(str(Path(__file__).with_name('test-xfce-desktop.py')))
        for display in (':0', ':1', ':99', 'localhost:4000', ':4000'):
            with patch.dict(os.environ, DISPLAY=display, WAYLAND_DISPLAY='wayland-0'), self.assertRaises(RuntimeError):
                suite['private_display']()

    def test_no_fallback_on_unavailable_desktop(self):
        check = self.runner['check']
        failure = self.runner['Unavailable']('缺少组件 Xtigervnc')
        offline = MagicMock(side_effect=failure)
        with patch('sys.platform', 'win32'), patch.dict(check.__globals__, ole=lambda: b'fixture',
                  run=lambda args: b'Claude-WSL\n', bundle=lambda sample: sample, guest=offline):
            code, passed, reason = check(live=True)
        self.assertEqual(code, 2)
        self.assertEqual(len(passed), 1)
        self.assertIn('Xtigervnc', reason)
        offline.assert_called_once_with(b'fixture')

    def test_configured_anode_failure_never_launches_alternate_client(self):
        check = self.runner['check']
        desktop = MagicMock(side_effect=RuntimeError('seat unavailable'))
        gateway = {'run': desktop, 'BG': self.runner}
        guest, windows = MagicMock(), MagicMock()
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, LOCALAPPDATA=tmp), \
                patch('sys.platform', 'win32'), patch.object(runpy, 'run_path', return_value=gateway), \
                patch.dict(check.__globals__, ole=lambda: b'fixture', run=lambda args: b'Claude-WSL\n',
                           bundle=lambda sample: sample, guest=guest, windows_client=windows):
            marker = Path(tmp) / 'Claude-WSL-Anode/account.sid'
            marker.parent.mkdir()
            marker.touch()
            code, _, reason = check(True, send=True)
            self.assertEqual(code, 1)
            self.assertIn('seat unavailable', reason)
            desktop.assert_called_once()
            self.assertTrue(desktop.call_args.kwargs['send'])
            guest.assert_called_once_with(b'fixture')
            windows.assert_not_called()

    @unittest.skipUnless((Path(__file__).parent / 'anode/runner.py').is_file(), 'source checkout only')
    def test_anode_rejects_host_session_or_visible_viewer(self):
        with patch.dict(os.environ, LOCALAPPDATA='.', SystemRoot='.'):
            module = runpy.run_path(str(Path(__file__).parent / 'anode/runner.py'))
        session = module['Session'].__new__(module['Session'])
        session.parent, session.seat = 1, None
        session.phase, session.stop = MagicMock(), MagicMock()
        session.phase.read_text.return_value = 'ready\n'
        session.stop.exists.return_value = False
        seat = dict(state='ready', agentReady=True, session=2, parentSession=1,
                    viewerVisible=False, viewOnly=True, pointerGuard=dict(installed=True))
        session.cli = MagicMock(return_value=json.dumps(seat))
        session.check()
        for changes in (dict(session=1), dict(session=3), dict(parentSession=3),
                        dict(viewerVisible=True), dict(pointerGuard=dict(installed=False))):
            session.cli.return_value = json.dumps({**seat, **changes})
            with self.assertRaises(RuntimeError):
                session.check()

    def test_live_blocks_before_launch_and_checks_after_failure(self):
        guest = self.runner['guest']
        probes = [dict(endpoint=site, ip='192.0.2.1', ok=True) for site in ('a', 'b')]
        state = dict(gateway='192.0.2.2', expected_ip='192.0.2.1', open=True, monitor_alive=True,
                     reason='verified', probes=probes, verified_at=time.time(), kernel_lease='expires 7s')
        for changes in (dict(open=False), dict(verified_at=0), dict(monitor_alive=False), dict(kernel_lease=''),
                        dict(probes=probes[:1] * 2), dict(probes=probes + [dict(ip='192.0.2.3')])):
            call = MagicMock(return_value=json.dumps({**state, **changes}))
            with patch.dict(guest.__globals__, wsl=call), self.assertRaises(self.runner['Unavailable']):
                guest(b'test', live=True)
            call.assert_called_once_with('/usr/local/sbin/claude-egress-guard', 'status')
        good = json.dumps(state)
        credentials = patch.dict(self.runner['GATEWAY'], credentials=lambda: ['test', 'bearer', 'synthetic'])
        credentials.start()
        self.addCleanup(credentials.stop)
        call = MagicMock(side_effect=[good, RuntimeError('test'), good])
        with patch.dict(guest.__globals__, wsl=call), self.assertRaisesRegex(RuntimeError, 'test'):
            guest(b'test', live=True)
        self.assertEqual(call.call_count, 3)
        self.assertEqual(call.call_args_list[1].args[:2], ('/usr/local/sbin/claude-workspace', 'run'))
        self.assertEqual(call.call_args_list[-1], call.call_args_list[0])
        self.assertNotIn('synthetic', str(call.call_args_list[1].args))
        self.assertTrue(call.call_args_list[1].kwargs['data'].endswith(b'\ntest'))
        changed = json.dumps({**state, 'gateway': '192.0.2.9'})
        call = MagicMock(side_effect=[good, b'CW_READY live\n', changed])
        with patch.dict(guest.__globals__, wsl=call), self.assertRaisesRegex(RuntimeError, '网关'):
            guest(b'test', live=True)

    def test_targets_use_separate_transports(self):
        check = self.runner['check']
        guest = MagicMock()
        windows = MagicMock()
        run = MagicMock(return_value=b'Claude-WSL\n')
        with patch('sys.platform', 'win32'), patch.dict(check.__globals__, ole=lambda: b'fixture',
                  run=run, bundle=lambda sample: sample, guest=guest, windows_client=windows):
            self.assertEqual(check(True, chat=True, target='windows')[0], 0)
            run.assert_not_called()
            guest.assert_not_called()
            windows.assert_called_once_with('chat')
            windows.reset_mock()
            self.assertEqual(check(True, chat=True, target='linux')[0], 0)
            guest.assert_called_with(b'fixture', True, False, True)
            windows.assert_not_called()
            guest.side_effect = self.runner['Unavailable']('offline')
            self.assertEqual(check(True, chat=True)[0], 2)
            windows.assert_not_called()

    def test_send_requires_a_confirmed_reply(self):
        run = self.runner['guest']
        with patch.dict(run.__globals__, verified=lambda: ('gateway', 'fixed'),
                        wsl=lambda *a, **kw: b'CW_READY live\n'), \
                patch.dict(self.runner['GATEWAY'], credentials=lambda: ['test', 'bearer', 'synthetic']), \
                self.assertRaisesRegex(RuntimeError, '未确认'):
            run(b'fixture', live=True, send=True)
        with patch.dict(run.__globals__, verified=lambda: ('gateway', 'fixed'),
                        wsl=lambda *a, **kw: b'CW_READY live\nCW_SENT\n'), \
                patch.dict(self.runner['GATEWAY'], credentials=lambda: ['test', 'bearer', 'synthetic']), \
                self.assertRaisesRegex(RuntimeError, '未确认'):
            run(b'fixture', live=True, chat=True)


class GatewayTests(unittest.TestCase):
    gateway = BackgroundTests.runner['GATEWAY']
    auth = ['https://api.example.org/prefix/v1/', 'bearer', 'unit-test-key']

    def test_chat_only_sends_matching_text_and_png(self):
        chat = self.gateway['Chat']()
        catalog = b'{"data":[{"id":"claude-test"}]}'
        image = dict(type='image', source=dict(type='base64', media_type='image/png',
                     data=base64.b64encode(chat.image).decode()))
        prompt = dict(type='text', text=chat.prompt)
        private = dict(type='text', text='must-not-leave')
        raw = dict(stream=True, tools=[private], system='must-not-leave', model='other',
                   messages=[dict(role='user', content=[image, prompt, private])])
        wire = chat.message(json.dumps(raw), catalog)
        self.assertNotIn(b'must-not-leave', wire)
        sent = json.loads(wire)
        self.assertEqual(sent['messages'], [dict(role='user', content=[image, prompt])])
        self.assertEqual(sent['max_tokens'], 32)
        self.assertEqual(sent['model'], 'claude-test')
        wrong = dict(type='image', source={**image['source'], 'data': 'aW52YWxpZA=='})
        for messages in ([dict(role='user', content=[image, private])],
                         [dict(role='user', content=[wrong, prompt])],
                         [dict(role='assistant', content=[image, prompt])],
                         [dict(role='user', content=[image]), dict(role='user', content=[prompt])]):
            with self.assertRaises(ValueError):
                chat.message(json.dumps({**raw, 'messages': messages}), catalog)
        with self.assertRaises(ValueError):
            chat.events(dict(content=[private]))
        answer = chat.events(dict(content=[dict(type='text', text='OK')], id='id', model='claude-test',
                                  usage=dict(output_tokens=1)))
        self.assertIn(b'event: content_block_delta', answer)
        self.assertIn(b'event: message_stop', answer)

    def test_direct_branch_is_windows_only(self):
        with patch('http.client.HTTPSConnection') as connect:
            with self.assertRaises(ValueError):
                self.gateway['request'](*self.auth, windows=True)
            connect.assert_not_called()
            with patch.object(os, 'name', 'nt'), patch.dict(self.gateway['request'].__globals__,
                    target=lambda u: ('api.example.org', '/v1/models')):
                connect.return_value.getresponse.return_value.status = 200
                connect.return_value.getresponse.return_value.read.return_value = b'{}'
                self.gateway['request'](*self.auth, windows=True)
            self.assertEqual(connect.call_args.args, ('api.example.org', 443))
            connect.return_value.set_tunnel.assert_not_called()

    def test_profile_switch_never_reuses_the_key(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, LOCALAPPDATA=folder):
            root = Path(folder)
            (root / 'Claude').mkdir()
            (root / 'Claude/claude_desktop_config.json').write_text('{"deploymentMode":"3p"}')
            library = root / 'Claude-3p/configLibrary'
            library.mkdir(parents=True)
            ident = 'a49bbad3-e012-4ca8-a8f9-481c43cc574a'
            (library / '_meta.json').write_text(json.dumps(dict(entries=[dict(id=ident)], appliedId=ident)))
            profile = library / (ident + '.json')
            profile.write_text(json.dumps(dict(inferenceProvider='gateway', inferenceGatewayBaseUrl=self.auth[0],
                                               inferenceGatewayApiKey='opaque-desktop-value')))
            binding = self.gateway['selected'](root)[2]
            vault = root / 'Claude-WSL-TestGateway'
            vault.mkdir()
            (vault / (binding.hex() + '.bin')).write_bytes(b'unit-test-only')
            read = self.gateway['credentials']
            decrypt = MagicMock(return_value=b'unit-test-key')
            with patch.dict(read.__globals__, protect=decrypt):
                self.assertEqual(read(), self.auth)
                for update in (dict(inferenceGatewayBaseUrl='https://other.example.org'),
                               dict(inferenceGatewayAuthScheme='x-api-key')):
                    config = dict(inferenceProvider='gateway', inferenceGatewayBaseUrl=self.auth[0])
                    profile.write_text(json.dumps({**config, **update}))
                    with self.assertRaises(FileNotFoundError):
                        read()
            decrypt.assert_called_once_with(b'unit-test-only', binding, False)

    def test_only_https_public_gateway(self):
        check = self.gateway['target']
        self.assertEqual(check(self.auth[0]), ('api.example.org', '/prefix/v1/models'))
        for unsafe in ('http://example.org', 'https://127.0.0.1', 'https://example.org:444',
                       'https://example.org?query=key', 'https://user@example.org', 'https://example.org/#secret'):
            with self.assertRaises(ValueError):
                check(unsafe)

    def test_get_and_explicit_message(self):
        with patch('http.client.HTTPSConnection') as connect:
            client = connect.return_value
            response = client.getresponse.return_value
            response.status = 200
            response.read.return_value = b'{"data":[{"id":"claude-test","other":"ignored"},{"id":"other"}]}'
            catalog = self.gateway['models'](self.auth)
            self.assertNotIn(b'ignored', catalog)
            self.assertEqual(connect.call_args.args, ('127.0.0.1', 3128))
            client.set_tunnel.assert_called_once_with('api.example.org', 443)
            client.request.assert_called_once()
            self.assertEqual(client.request.call_args.args, ('GET', '/prefix/v1/models'))
            self.assertEqual(client.request.call_args.kwargs['headers']['Authorization'], 'Bearer unit-test-key')
            response.read.return_value = b'{"content":[{"type":"text","text":"OK"}]}'
            sample = dict(model='claude-test', max_tokens=1, messages=[dict(role='user', content='.')])
            probe = self.gateway['probe']
            for change in (dict(max_tokens=32), dict(model='claude-other'), dict(system='ignored'),
                           dict(messages=[dict(role='user', content='private data')])):
                with self.assertRaises(ValueError):
                    probe(json.dumps({**sample, **change}), catalog)
            message = probe(json.dumps(sample), catalog)
            self.gateway['request'](*self.auth, message=message)
            self.assertEqual(client.request.call_count, 2)
            self.assertEqual(client.request.call_args.args, ('POST', '/prefix/v1/messages'))
            body = json.loads(client.request.call_args.kwargs['body'])
            self.assertEqual(body, sample)

    def test_rejected_gateway_never_retries_or_prints_body(self):
        for status in (301, 401, 403, 429, 503):
            with patch('http.client.HTTPSConnection') as connect, redirect_stdout(io.StringIO()) as out:
                client = connect.return_value
                client.getresponse.return_value.status = status
                with self.assertRaises(SystemExit):
                    self.gateway['models'](self.auth)
                self.assertEqual(out.getvalue(), f'CW_GATEWAY_HTTP {status}\n')
                client.request.assert_called_once()
                client.getresponse.return_value.read.assert_not_called()
                client.close.assert_called_once()

    def test_profile_is_private_persistent_and_locked(self):
        profile = self.gateway['profile']
        with tempfile.TemporaryDirectory() as folder:
            parent = Path(folder).resolve()
            with profile('http://127.0.0.1:12345', 'session-one', parent) as path:
                self.assertEqual(path.stat().st_mode & 0o777, 0o700)
                (path / 'sentinel').touch()
                with redirect_stdout(io.StringIO()), self.assertRaises(SystemExit):
                    with profile('http://127.0.0.1:12346', 'other', parent):
                        self.fail('shared profile')
            with profile('http://127.0.0.1:12347', 'session-two', parent) as same:
                self.assertTrue((same / 'sentinel').exists())
                library = same / 'Claude-3p/configLibrary'
                ident = json.loads((library / '_meta.json').read_bytes())['appliedId']
                config = json.loads((library / (ident + '.json')).read_bytes())
                self.assertEqual(config['inferenceGatewayApiKey'], 'session-two')
                self.assertEqual(config['inferenceProvider'], 'gateway')
            same.chmod(0o755)
            with self.assertRaises(ValueError):
                with profile('http://127.0.0.1:12347', 'other', parent):
                    self.fail('insecure profile')


class DesktopDrop(unittest.TestCase):
    bridge = runpy.run_path(str(LINUX / 'claude-desktop-drop'))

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


class Files(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name)
        self.receiver = files['store']

    def send(self, data, count=1, dest='saved', active=True):
        return self.receiver(io.BytesIO(data + b'E\n'), self.home, dest, BATCH, count, lambda: active)

    def test_windows_preamble(self):
        for prefix in (b'', b'\xef\xbb\xbf'):
            self.assertEqual(files['line'](io.BytesIO(prefix + b'file-paste-1\n'), first=True), 'file-paste-1')
        with self.assertRaises(UnicodeDecodeError):
            files['line'](io.BytesIO(b'\xef\xbb\xbfE\n'))

    def test_mixed_selection(self):
        code = b'#!/bin/bash\r\nprintf hi\r\n'
        blob = bytes(range(256)) * 8193
        stream = (record(0, '资料') + record(0, '资料/empty') + record(0, '资料/.git') +
                  record(0, '资料/.git/config', b'unchanged') + record(0, '资料/a.sh', code) +
                  record(1, 'same.bin', blob) + record(2, 'same.bin', b'') +
                  record(3, '资料') + record(3, "资料/a b'$", b'$'))
        paths = self.send(stream, 4)
        self.assertEqual([p.name for p in paths], ['资料', 'same.bin', 'same (2).bin', '资料 (2)'])
        self.assertEqual(paths[0].parent, self.home / 'ClipboardFiles' / BATCH)
        self.assertTrue((paths[0] / 'empty').is_dir())
        self.assertEqual((paths[0] / '.git/config').read_bytes(), b'unchanged')
        self.assertEqual((paths[0] / 'a.sh').read_bytes(), code)
        self.assertEqual(paths[1].read_bytes(), blob)
        self.assertEqual(paths[2].read_bytes(), b'')
        self.assertEqual((paths[3] / "a b'$").read_bytes(), b'$')
        with self.assertRaises(FileExistsError):
            self.send(stream, 4)
        self.assertEqual(paths[1].read_bytes(), blob)
        self.assertEqual(self.send(record(0, 'x', b''), dest='imports')[0].parent,
                         self.home / 'Downloads/Imports' / BATCH)

    def test_existing_and_partial_desktop(self):
        desktop = self.home / 'Desktop'
        desktop.mkdir(mode=0o700)
        (desktop / 'a').write_bytes(b'mine')
        (desktop / 'b').symlink_to(self.home / 'missing')
        paths = self.send(record(0, 'a', b'first') + record(1, 'b'), 2, 'desktop')
        self.assertEqual([p.name for p in paths], ['a (2)', 'b (2)'])
        self.assertEqual((desktop / 'a').read_bytes(), b'mine')
        self.assertTrue((desktop / 'b').is_symlink())
        real = files['publish']
        def fail_second(src, dst):
            if dst.name == 'second':
                raise OSError('interrupted')
            real(src, dst)
        result = io.StringIO()
        with patch.dict(self.receiver.__globals__, publish=fail_second), redirect_stdout(result), self.assertRaises(OSError):
            self.send(record(0, 'first', b'x') + record(1, 'second', b'y'), 2, 'desktop')
        self.assertIn('"status":"partial"', result.getvalue())
        self.assertEqual((desktop / 'first').read_bytes(), b'x')
        self.assertFalse((desktop / 'second').exists())

    def test_rejection(self):
        dest = self.home / 'ClipboardFiles'
        for item in ['../outside', '/outside', 'x/../../y', 'a\\b', 'x\nb', '.', 'a//b', '']:
            with self.assertRaises(ValueError):
                self.send(record(0, item, b'hi'))
        good = record(0, 'name', b'abcdef')
        for broken in [good[:-3], good[:-72], good.replace(b'abcdef', b'ABCDEF'), record(1, 'x'),
                       record(0, 'x') + record(0, 'x/../y'), record(0, 'x') + record(0, 'z/file', b'bad')]:
            with self.assertRaises(ValueError):
                self.send(broken)
        with self.assertRaises(ValueError):
            self.send(good, active=False)
        self.assertFalse(list(dest.iterdir()))
        dest.rmdir()
        dest.symlink_to(self.home)
        with self.assertRaises(ValueError):
            self.send(good)
        self.assertFalse((self.home / BATCH).exists())

    def test_changed_after_publication(self):
        def corrupt(src, dst):
            files['publish'](src, dst)
            (dst / 'data').write_bytes(b'lost')
        with patch.dict(self.receiver.__globals__, publish=corrupt), redirect_stdout(io.StringIO()), self.assertRaises(ValueError):
            self.send(record(0, 'data', b'good'))

    def test_old_cleanup_excludes_moved_files(self):
        import re
        import subprocess
        import sys
        source = (LINUX.parents[1] / 'outputs/Manage-Projects.ps1').read_text(encoding='utf-8-sig')
        cleanup = re.search(r"^\$imports = @'\n(.*?)\n'@", source, re.S | re.M)[1]
        moved = self.send(record(0, 'x', b'keep'))[0]
        copied = self.send(record(0, 'x', b'copy'), dest='imports')[0]
        subprocess.run([sys.executable, '-I', '-c', cleanup, BATCH], check=True, env=dict(os.environ, HOME=str(self.home)))
        self.assertEqual(moved.read_bytes(), b'keep')
        self.assertFalse(copied.exists())


if __name__ == '__main__':
    unittest.main()
