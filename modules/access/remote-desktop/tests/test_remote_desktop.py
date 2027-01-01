"""Refusals of the remote desktop with private paths. Starts no desktop, RDP server or network rule."""
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

LINUX = Path(__file__).resolve().parents[1] / 'linux'


class RemoteDesktop(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        (self.tmp / 'workspace/input-method').mkdir(parents=True)
        self.netns = self.tmp / 'workspace/netns-id'
        self.netns.write_text(os.readlink('/proc/self/ns/net') + '\n')
        (self.tmp / 'home').mkdir()

    def run_source(self, name, changes, *args):
        source = (LINUX / name).read_text(encoding='utf-8')
        for old, new in changes.items():
            self.assertIn(old, source)
            source = source.replace(old, str(new))
        # An empty PATH proves that a refusal happens before any program starts.
        return subprocess.run([sys.executable, '-c', source, *args], text=True, capture_output=True, timeout=20,
                              env={'HOME': str(self.tmp / 'home'), 'PATH': str(self.tmp / 'empty')})

    def session(self):
        return self.run_source('claude-remote-session', {
            '/run/claude-workspace': self.tmp / 'workspace', 'os.geteuid() == 0 or ': ''})

    def control(self, *args):
        source = {'os.geteuid() != 0': 'False', "pwd.getpwnam('claude')": 'pwd.getpwuid(os.getuid())',
                  '/run/claude-remote-desktop': self.tmp / 'run',
                  '/etc/claude-workspace/remote-desktop.enabled': self.tmp / 'enabled',
                  '/home/claude/.local/state/claude-remote-desktop': self.tmp / 'state',
                  "    data = json.loads(run(['ip','-j','route']).stdout)\n": "    return '192.0.2.1','192.0.2.2'\n"}
        return self.run_source('claude-remote-control', source, *args)

    def test_one_desktop_at_a_time(self):
        with (self.tmp / 'workspace/input-method/desktop-mode.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            result = self.session()
        self.assertEqual(result.returncode, 1)
        self.assertIn('A remote or Trial Desktop is already running', result.stderr)
        self.assertFalse((self.tmp / 'home/.config').exists())

    def test_other_network(self):
        self.netns.write_text('net:[1]\n')
        result = self.session()
        self.assertEqual(result.returncode, 1)
        self.assertIn('Use the remote desktop Windows launcher', result.stderr)
        self.assertFalse((self.tmp / 'home/.local').exists())

    def test_entry_stays_closed_without_a_desktop(self):
        result = self.control('ensure')
        self.assertEqual(result.returncode, 1)
        self.assertIn('Desktop not ready', result.stderr)
        self.assertFalse((self.tmp / 'enabled').exists())
        self.assertEqual([p.name for p in (self.tmp / 'run').iterdir()], ['control.lock'])
        status = json.loads(self.control().stdout)
        for key in ('desktop_ready', 'rdp', 'bridge', 'network_enabled'):
            self.assertIs(status[key], False, key)

    def test_credential_is_private(self):
        state = self.tmp / 'state'
        state.mkdir()
        (self.tmp / 'other').write_text('12345678')
        (state / 'credential').symlink_to(self.tmp / 'other')
        result = self.control('credential')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, '')


if __name__ == '__main__':
    unittest.main()
