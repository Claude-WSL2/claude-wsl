"""Run the real ingress code on loopback with a synthetic guard status, proxy and resolver."""
import asyncio
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[4]
LINUX = Path(__file__).resolve().parents[1] / 'linux'
GOOD = {'open': True, 'reason': 'verified'}
# Every state in which nothing may pass. None removes the file, as after a restart.
CLOSED = {
    'wrong exit address': {'open': False, 'reason': 'egress_check_failed'},
    'closed by the user': {'open': False, 'reason': 'manual_close'},
    'unverified': {'open': True, 'reason': 'check_unanswered'},
    'expired': dict(GOOD, age=13),
    'clock went back': dict(GOOD, age=-60),
    'no check time': dict(GOOD, age=None),
    'missing status': None,
}


def load():
    path = LINUX / 'android-bridge-server.py'
    names = {'__name__': 'android_bridge_server'}
    with mock.patch.object(sys, 'argv', [str(path), '127.0.0.1', '127.0.0.1']), \
            mock.patch('asyncio.run', lambda main: main.close()):
        exec(compile(path.read_text(encoding='utf-8'), str(path), 'exec'), names)
    return names


class Ingress(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.server = load()
        self.server.update(STATE=self.tmp / 'status.json', PROXY=str(self.tmp / 'proxy'), DNS=str(self.tmp / 'dns'))
        self.upstream = []
        self.servers = [await asyncio.start_unix_server(self.proxy, self.tmp / 'proxy'),
                        await asyncio.start_unix_server(self.resolver, self.tmp / 'dns')]
        self.ports = {}
        for name in ('proxy', 'tcp_dns'):
            listener = await asyncio.start_server(self.server[name], '127.0.0.1', 0)
            self.servers.append(listener)
            self.ports[name] = listener.sockets[0].getsockname()[1]
        self.udp, _ = await asyncio.get_running_loop().create_datagram_endpoint(
            lambda: self.server['UdpDns']({'127.0.0.1'}), local_addr=('127.0.0.1', 0))

    async def asyncTearDown(self):
        self.udp.close()
        for server in self.servers:
            server.close()

    async def proxy(self, reader, writer):
        self.upstream.append('tcp')
        writer.write(b'reply:' + await reader.read(100))
        await writer.drain()
        writer.close()

    async def resolver(self, reader, writer):
        self.upstream.append('dns')
        size = await reader.readexactly(2)
        writer.write(size + (await reader.readexactly(struct.unpack('!H', size)[0]))[::-1])
        await writer.drain()
        writer.close()

    def status(self, value):
        path = self.server['STATE']
        if value is None:
            path.unlink(missing_ok=True)
            return
        value = dict(value)
        age = value.pop('age', 0)
        if age is not None:
            value['checked_at'] = time.time() - age
        path.write_text(json.dumps(value))

    async def stream(self, name, data):
        reader, writer = await asyncio.open_connection('127.0.0.1', self.ports[name])
        try:
            writer.write(data)
            await writer.drain()
            size = 7 if name == 'tcp_dns' else 100
            return await asyncio.wait_for(reader.read(size), 3)
        except ConnectionError:
            return b''
        finally:
            writer.close()

    async def datagram(self, data, wait):
        answers = asyncio.Queue()

        class Client(asyncio.DatagramProtocol):
            def datagram_received(self, reply, peer):
                answers.put_nowait(reply)

        transport, _ = await asyncio.get_running_loop().create_datagram_endpoint(
            Client, remote_addr=self.udp.get_extra_info('sockname'))
        try:
            transport.sendto(data)
            return await asyncio.wait_for(answers.get(), wait)
        except asyncio.TimeoutError:
            return b''
        finally:
            transport.close()

    async def ask(self, wait=.3):
        return [await self.stream('proxy', b'hello'), await self.stream('tcp_dns', b'\0\5query'),
                await self.datagram(b'query', wait)]

    async def test_verified_exit(self):
        self.status(GOOD)
        self.assertEqual(await self.ask(3), [b'reply:hello', b'\0\5yreuq', b'yreuq'])

    async def test_nothing_passes_without_a_verified_exit(self):
        for label, value in CLOSED.items():
            with self.subTest(label):
                self.status(value)
                self.assertEqual(await self.ask(), [b'', b'', b''])
                self.assertEqual(self.upstream, [])
        self.server['STATE'].write_text('{broken')
        self.assertEqual(await self.ask(), [b'', b'', b''])
        self.assertEqual(self.upstream, [])

    async def test_open_dns_connection_stops_with_the_exit(self):
        self.status(GOOD)
        reader, writer = await asyncio.open_connection('127.0.0.1', self.ports['tcp_dns'])
        writer.write(b'\0\1a')
        self.assertEqual(await asyncio.wait_for(reader.readexactly(3), 3), b'\0\1a')
        self.status(CLOSED['wrong exit address'])
        writer.write(b'\0\1b')
        self.assertEqual(await asyncio.wait_for(reader.read(3), 3), b'')
        self.assertEqual(self.upstream, ['dns'])
        writer.close()

    async def test_other_clients_are_refused(self):
        self.status(GOOD)
        self.server['gateway'] = '192.0.2.1'
        self.udp._protocol.allowed = {'192.0.2.1'}
        self.assertEqual(await self.ask(), [b'', b'', b''])
        self.assertEqual(self.upstream, [])


class Scripts(unittest.TestCase):
    def refuse(self, name, message):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / 'bin').mkdir()
            for tool in ('ip', 'nft', 'wg', 'install', 'nohup'):
                path = tmp / 'bin' / tool
                path.write_text(f'''#!/bin/sh
echo "{tool} $*" >>'{tmp}/calls'
case "$*" in
  "-j route") echo '[{{"dst":"default","gateway":"192.0.2.1"}}]' ;;
  "-j -4 address show eth0") echo '[{{"addr_info":[{{"local":"192.0.2.2"}}]}}]' ;;
esac
''')
                path.chmod(0o755)
            script = (LINUX / name).read_text(encoding='utf-8')
            for old, new in {'[[ "$EUID" == 0 ]]': 'true', 'state=/run/claude-workspace': f"state='{tmp}/state'",
                             **({'/etc/claude-workspace/android-vpn': f'{tmp}/vpn'} if 'vpn' in name else {})}.items():
                self.assertIn(old, script)
                script = script.replace(old, new)
            result = subprocess.run(['bash', '-c', script], text=True, capture_output=True, timeout=20,
                                    env={'PATH': f'{tmp}/bin:/usr/bin:/bin'})
            self.assertEqual((result.returncode, result.stdout), (1, ''))
            self.assertIn(message, result.stderr)
            calls = (tmp / 'calls').read_text()
            # Only the addresses were read: no rule, interface or process.
            self.assertTrue(all(re.match(r'ip (-j|-4) ', line) for line in calls.splitlines()), calls)

    def test_prerequisites(self):
        self.refuse('claude-android-bridge', 'Initialize the isolated workspace first.')
        self.refuse('claude-android-vpn', 'VPN keys are not configured')

    def test_rules_agree_with_the_guard(self):
        def rules(text):
            found = re.findall(r'((?:iifname|oifname) [^\n]*comment "claude_android_\w+")', text)
            return sorted(line.replace('{gateway}', '$gateway').replace('{{', '{').replace('}}', '}') for line in found)
        own = [line for name in ('claude-android-bridge', 'claude-android-vpn')
               for line in rules((LINUX / name).read_text(encoding='utf-8'))]
        self.assertEqual(len(own), 10)
        self.assertEqual(sorted(own), rules((ROOT / 'modules/egress/linux/claude-egress-guard').read_text(encoding='utf-8')))


if __name__ == '__main__':
    unittest.main()
