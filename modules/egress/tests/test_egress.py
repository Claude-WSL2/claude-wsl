"""Run the real guard with private paths, a simulated firewall and prepared site answers. No root, WSL or network."""
import json
from pathlib import Path
import signal
import subprocess
import tempfile
import threading
import time
import unittest

SOURCE = Path(__file__).resolve().parents[1] / 'linux/claude-egress-guard'
GOOD, OTHER = '8.8.8.8', '9.9.9.9'
GATEWAY = '192.0.2.1'
LEASE = 3

# Keeps the lease like the kernel does: it expires without help from the guard.
NFT = '''#!/usr/bin/python3
import pathlib, re, sys, time
root = pathlib.Path(__file__).parent
lease, table = root / 'lease', root / 'table'
if sys.argv[1] == '-f':
    script = sys.stdin.read()
    if 'table inet claude_egress {' in script: table.touch()
    lease.unlink(missing_ok=True)
    if added := re.search(r'add element inet claude_egress application_lease { (\\S+) timeout (\\d+)s }', script):
        lease.write_text(f'{added[1]} {time.time() + int(added[2])}')
elif sys.argv[1] == 'delete': table.unlink(); lease.unlink(missing_ok=True)
elif not table.exists(): sys.exit(1)
elif sys.argv[2] == 'set' and lease.exists() and float(lease.read_text().split()[1]) > time.time(): print('elements = {')
'''


class Guard(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for name, text in (('nft', NFT), ('ss', '#!/bin/sh\n'),
                           ('ip', f'#!/bin/sh\ncat "{self.root}/routes"\n')):
            (self.root / name).write_text(text)
            (self.root / name).chmod(0o755)
        (self.root / 'etc').mkdir()
        self.pin = self.root / 'etc/expected-egress-ip'
        self.pin.write_text(GOOD + '\n')
        self.route(True)
        self.script = self.root / 'claude-egress-guard'
        text = SOURCE.read_text(encoding='utf-8')
        for old, new in {
            '/usr/local/sbin/claude-egress-guard': self.script, '/run/claude-egress-guard': self.root / 'run',
            '/etc/claude-workspace/': f'{self.root}/etc/', '/usr/sbin/nft': self.root / 'nft',
            '/usr/sbin/ip': self.root / 'ip', '/usr/bin/ss': self.root / 'ss',
            'if os.geteuid() != 0:': 'if False:', "pwd.getpwnam('claude-egress').pw_uid": '1',
            'LEASE = 12 ': f'LEASE = {LEASE} ', 'max(0.1, 5 - ': 'max(0.1, 0.3 - ',
            "\naction = sys.argv[1]": f"""
def probe(gateway):
    answers = json.loads(Path({str(self.root / 'answers')!r}).read_text())
    return [dict(endpoint=url, ip=ip, ok=ip == EXPECTED, error=None if ip == EXPECTED else 'x')
            for url, ip in zip(ENDPOINTS, answers)]

action = sys.argv[1]""",
        }.items():
            self.assertIn(old, text)
            text = text.replace(old, str(new))
        self.script.write_text(text, encoding='utf-8')
        self.script.chmod(0o755)
        self.addCleanup(self.run_guard, 'remove')

    def route(self, present):
        (self.root / 'routes').write_text(json.dumps([dict(dst='default', gateway=GATEWAY)] if present else []))

    def answer(self, *addresses):
        new = self.root / 'answers.new'
        new.write_text(json.dumps(addresses))
        new.replace(self.root / 'answers')

    def run_guard(self, *args):
        return subprocess.run([self.script, *args], capture_output=True, text=True, timeout=20)

    def status(self):
        status = json.loads(self.run_guard('status').stdout)
        status['lease'] = 'elements' in status['kernel_lease']
        return status

    def open(self):
        self.answer(GOOD, GOOD)
        result = self.run_guard('ensure', GATEWAY)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.status()['lease'])

    def until(self, condition, seconds=6):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if condition(status := self.status()):
                return status
            time.sleep(0.05)
        self.fail(f'Timed out: {status}')

    def refused(self, status):
        self.assertFalse(status['open'], status)
        self.assertFalse(status['lease'], status)

    def test_first_start_refuses_unverified_exits(self):
        for answers in ((OTHER, OTHER), (GOOD, OTHER), (GOOD, GOOD, OTHER), (GOOD, '2001:db8::1'),
                        (GOOD, None), (None, None), (GOOD, 'busy')):
            with self.subTest(answers=answers):
                self.answer(*answers)
                result = self.run_guard('ensure', GATEWAY)
                self.assertNotEqual(result.returncode, 0)
                self.refused(self.status())
        self.open()

    def test_reuse_closes_on_another_address(self):
        self.open()
        self.answer(GOOD, OTHER)
        self.until(lambda s: not s['open'])
        self.refused(self.status())
        # A second window asks again and is refused as well.
        self.assertNotEqual(self.run_guard('ensure', GATEWAY).returncode, 0)
        self.refused(self.status())

    def test_silence_is_not_renewed(self):
        self.open()
        self.answer(None, None)
        self.until(lambda s: not s['lease'], LEASE + 3)
        self.assertFalse(self.status()['lease'])
        self.answer(GOOD, GOOD)
        self.until(lambda s: s['open'] and s['lease'])

    def test_manual_close_needs_a_request(self):
        self.open()
        self.run_guard('close', 'manual_close')
        for _ in range(8):  # Several good checks, with and without a route.
            self.refused(status := self.status())
            self.assertEqual(status['reason'], 'manual_close')
            time.sleep(0.2)
        self.route(False)
        time.sleep(0.7)
        self.route(True)
        time.sleep(1.5)
        self.refused(self.status())
        self.open()

    def test_dead_monitor_lets_the_lease_expire(self):
        self.open()
        subprocess.run(['kill', '-KILL', (self.root / 'run/monitor.pid').read_text()], check=True)
        self.until(lambda s: not s['monitor_alive'])
        self.until(lambda s: not s['lease'], LEASE + 2)
        # A new start replaces the monitor and verifies first.
        self.answer(OTHER, OTHER)
        self.assertNotEqual(self.run_guard('ensure', GATEWAY).returncode, 0)
        self.refused(self.status())

    def test_exit_change(self):
        self.open()
        monitor = (self.root / 'run/monitor.pid').read_text()
        command = Path(f'/proc/{monitor}/cmdline')
        expected = command.read_bytes()
        # Others recognize the monitor by its command line, so it must not vanish even for a moment.
        seen, done = set(), threading.Event()
        def watch():
            while not done.is_set():
                seen.add(command.read_bytes())
        watcher = threading.Thread(target=watch)
        watcher.start()
        self.addCleanup(watcher.join)
        self.addCleanup(done.set)
        self.assertEqual(self.run_guard('set-exit', OTHER).returncode, 0)
        self.refused(status := self.status())
        self.assertEqual(status['reason'], 'exit_changed')
        # The sites still show the old address, which no longer counts.
        self.assertNotEqual(self.run_guard('ensure', GATEWAY).returncode, 0)
        self.refused(self.status())
        self.answer(OTHER, OTHER)
        self.assertEqual(self.run_guard('ensure', GATEWAY).returncode, 0)
        time.sleep(1)
        done.set()
        self.assertEqual(seen, {expected})
        self.assertEqual((self.root / 'run/monitor.pid').read_text(), monitor)
        status = self.status()
        self.assertTrue(status['open'] and status['lease'] and status['monitor_alive'], status)
        self.answer(GOOD, GOOD)
        self.until(lambda s: not s['open'])

    def test_broken_pin_never_matches(self):
        self.open()
        self.pin.write_text('broken\n')
        self.until(lambda s: not s['open'])
        self.answer('unconfigured', 'unconfigured')
        self.assertNotEqual(self.run_guard('ensure', GATEWAY).returncode, 0)
        self.refused(self.status())


if __name__ == '__main__':
    unittest.main()
