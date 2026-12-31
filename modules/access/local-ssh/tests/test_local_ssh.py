"""Run the bridge and a temporary sshd with private paths. No WSL, guard or real key is used."""
import getpass
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import tempfile
import unittest

LINUX = Path(__file__).resolve().parents[1] / 'linux'


def adapt(name, changes):
    text = (LINUX / name).read_text(encoding='utf-8')
    for old, new in changes.items():
        if old not in text:
            raise AssertionError(f'{name} no longer contains {old}')
        text = text.replace(old, str(new))
    return text


class Bridge(unittest.TestCase):
    def bridge(self, status, code=0):
        with tempfile.TemporaryDirectory() as tmp:
            guard = Path(tmp) / 'guard'
            guard.write_text(f"#!/bin/sh\necho \"$*\" >>'{tmp}/calls'\nprintf '%s' '{status}'\nexit {code}\n")
            guard.chmod(0o755)
            script = adapt('cursor-isolated-bridge', {
                '[[ $EUID == 0 ]]': 'true',
                '/usr/local/sbin/claude-egress-guard': guard,
                'exec /usr/sbin/ip': 'exec echo /usr/sbin/ip',
            })
            result = subprocess.run(['bash', '-c', script], text=True, capture_output=True)
            self.assertEqual((Path(tmp) / 'calls').read_text(), 'status\n')  # Never resumes the network.
            return result

    def test_open(self):
        result = self.bridge('{"open": true, "monitor_alive": true}')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('netns exec claude-work', result.stdout)
        self.assertIn('--no-new-privs --bounding-set=-all', result.stdout)
        self.assertIn('TCP4:127.0.0.1:2222', result.stdout)

    def test_refused(self):
        for status, code in (('{"open": false, "monitor_alive": true}', 0), ('{"open": true, "monitor_alive": false}', 0),
                             ('{"open": true}', 0), ('{}', 0), ('', 0), ('broken', 0),
                             ('{"open": true, "monitor_alive": true}', 1)):
            with self.subTest(status=status, code=code):
                result = self.bridge(status, code)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, '')  # Standard output belongs to SSH.
                self.assertIn('network guard is closed', result.stderr)


class Server(unittest.TestCase):
    def setUp(self):
        if os.geteuid() == 0:
            self.fail('Run as an ordinary user; the service never runs as root.')
        if not shutil.which('sshd', path='/usr/sbin'):
            self.fail('Install openssh-server.')
        # StrictModes refuses keys below /tmp, which everyone can write.
        tmp = tempfile.TemporaryDirectory(dir=Path.home(), prefix='.local-ssh-test-')
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        for key in ('host_ed25519', 'known', 'stranger'):
            subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', self.base / key], check=True)
        with socket.socket() as probe:
            probe.bind(('127.0.0.1', 0))
            self.port = str(probe.getsockname()[1])
        self.netns = self.base / 'netns-id'
        self.netns.write_text(os.readlink('/proc/self/ns/net') + '\n')
        self.keys = self.base / 'authorized_keys'
        self.keys.write_text('')
        self.keys.chmod(0o600)
        (self.base / 'sshd_config').write_text(adapt('cursor-sshd_config', {
            'Port 2222': 'Port ' + self.port,
            '/home/claude/.local/share/cursor-ssh': self.base,
            'AllowUsers claude': 'AllowUsers ' + getpass.getuser()}))
        self.addCleanup(self.stop)

    def stop(self):
        pid = self.base / 'sshd.pid'
        if pid.exists():
            os.kill(int(pid.read_text()), signal.SIGTERM)

    def start(self):
        script = adapt('cursor-isolated-sshd', {
            '/home/claude/.local/share/cursor-ssh': self.base,
            '$(id -u) == 1000': 'true == true',
            '/run/claude-workspace/netns-id': self.netns,
            '127.0.0.1:2222': '127.0.0.1:' + self.port})
        return subprocess.run(['bash', '-c', script], text=True, capture_output=True, timeout=20)

    def login(self, key, *options):
        known = self.base / 'known_hosts'
        host = (self.base / 'host_ed25519.pub').read_text()
        known.write_text(f'[127.0.0.1]:{self.port} {host}')
        return subprocess.run(
            ['ssh', '-F', '/dev/null', '-p', self.port, '-i', self.base / key, '-o', 'IdentitiesOnly=yes',
             '-o', 'IdentityAgent=none', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10',
             '-o', f'UserKnownHostsFile={known}', '-o', 'StrictHostKeyChecking=yes', *options,
             getpass.getuser() + '@127.0.0.1', 'echo connected'],
            stdin=subprocess.DEVNULL, text=True, capture_output=True, timeout=30)

    def test_authorization(self):
        first = self.start()
        self.assertEqual((first.returncode, first.stdout), (0, 'Cursor SSH ready.\n'), first.stderr)
        self.assertEqual(self.start().stdout, 'Cursor SSH already running.\n')
        # A new installation has no authorized client.
        empty = self.login('known')
        self.assertEqual(empty.returncode, 255)
        self.assertIn('Permission denied (publickey)', empty.stderr)
        self.keys.write_text((self.base / 'known.pub').read_text())
        accepted = self.login('known')
        self.assertEqual((accepted.returncode, accepted.stdout), (0, 'connected\n'), accepted.stderr)
        denied = self.login('stranger')
        self.assertEqual((denied.returncode, denied.stdout), (255, ''))
        self.assertIn('Permission denied (publickey)', denied.stderr)
        password = self.login('stranger', '-o', 'PreferredAuthentications=password,keyboard-interactive')
        self.assertEqual(password.returncode, 255)
        # Removing the key revokes the client without a restart.
        self.keys.write_text('')
        self.assertEqual(self.login('known').returncode, 255)

    def test_changed_host_identity(self):
        self.assertEqual(self.start().returncode, 0)
        self.keys.write_text((self.base / 'known.pub').read_text())
        (self.base / 'host_ed25519.pub').write_text((self.base / 'stranger.pub').read_text())
        changed = self.login('known')
        self.assertEqual(changed.returncode, 255)
        self.assertIn('Host key verification failed', changed.stderr)

    def test_other_network(self):
        self.netns.write_text('net:[1]\n')
        self.assertNotEqual(self.start().returncode, 0)
        self.assertFalse((self.base / 'sshd.pid').exists())


if __name__ == '__main__':
    unittest.main()
