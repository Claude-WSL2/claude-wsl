"""Run the real manager with private paths and simulated system commands. No root, WSL or network."""
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[1] / 'linux/workspace-manager'
GATEWAY, APP = '192.0.2.1', '/usr/local/bin/claude-test'

# Each command records its call. Files in the test directory decide the answers.
GUARD = '''echo "guard $*" >>"$root/events"
[[ $1 == explain ]] && { echo refused; exit; }
[[ ! -e $root/refuse ]]
'''
IP = '''netns=$root/netns/claude-work
case "$1 $2" in
    'netns add') echo add >>"$root/events"; touch "$netns"; exit ;;
    'netns delete') echo delete >>"$root/events"; rm "$netns"; exit ;;
    'netns exec') [[ $3 == claude-work && -e $netns ]] || exit 9; shift 3 ;;
    *) exit 9 ;;
esac
case "$*" in
    'ip -j link') cat "$root/links" ;;
    'ip -j route') cat "$root/routes" ;;
    'nft list table inet claude_workspace') [[ ! -e $root/no-firewall ]] ;;
    readlink*) echo 'net:[1]' ;;
    'ss -lnt') [[ ! -e $root/local ]] || echo '127.0.0.1:3128' ;;
    'ss -lnu') [[ ! -e $root/dns ]] || echo '127.0.0.1:53' ;;
    '/bin/bash -euc '*) echo setup >>"$root/events"; [[ ! -e $root/broken-setup ]] ;;
    setpriv*TCP4-LISTEN*) echo local-proxy >>"$root/events"; touch "$root/local"; sleep 60 ;;
    */dnscrypt-proxy*) echo dns >>"$root/events"; touch "$root/dns"; sleep 60 ;;
    unshare*) echo "start ${*: -1}" >>"$root/events" ;;
    *) echo "unexpected $*" >>"$root/events"; exit 9 ;;
esac
'''
SOCAT = '''echo host-relay >>"$root/events"
python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$root/state/proxy.sock"
sleep 60
'''
NFT = '[[ "$*" == "list table inet claude_egress" && -e $root/gate ]]\n'
RELAYS = ['host-relay', 'local-proxy', 'dns']


class Workspace(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for name in ('bin', 'netns', 'state', 'etc'):
            (self.root / name).mkdir()
        (self.root / 'links').write_text('[{"ifname": "lo"}]')
        (self.root / 'routes').write_text('[]')
        for name, text in {'guard': GUARD, 'ip': IP, 'socat': SOCAT, 'nft': NFT, 'install': '',
                           'stat': 'echo nsfs\n'}.items():
            file = self.root / 'bin' / name
            file.write_text(f'#!/bin/bash\nroot={self.root}\n{text}')
            file.chmod(0o755)
        (self.root / 'app').write_text('#!/bin/sh\n')
        (self.root / 'app').chmod(0o755)
        text = SOURCE.read_text(encoding='utf-8')
        for old, new in {
            '[[ "$EUID" == 0 ]]': 'true', '/usr/local/sbin/claude-egress-guard': self.root / 'bin/guard',
            '/run/claude-workspace': self.root / 'state', '/etc/claude-workspace': self.root / 'etc',
            '/run/netns/': f'{self.root}/netns/', '/usr/bin/socat \\\n        "UNIX': f'{self.root}/bin/socat \\\n        "UNIX',
            '/etc/resolv.conf': self.root / 'resolv.conf', '/var/tmp/': f'{self.root}/',
        }.items():
            self.assertIn(old, text)
            text = text.replace(old, str(new))
        (self.root / 'resolv.conf').touch()
        self.manager = self.root / 'manager'
        self.manager.write_text(text, encoding='utf-8')
        self.addCleanup(self.stop_relays)

    def stop_relays(self):
        for name in ('host-relay', 'local-proxy', 'dnscrypt'):
            file = self.root / f'state/{name}.pid'
            if file.exists():
                try:
                    os.killpg(int(file.read_text()), signal.SIGKILL)  # Each runs in its own session.
                except ProcessLookupError:
                    pass

    def run_manager(self, *args):
        """The exit status, and what was called in this run."""
        events = self.root / 'events'
        events.write_text('')
        env = {**os.environ, 'PATH': f'{self.root}/bin:{os.environ["PATH"]}'}
        self.result = subprocess.run(['/bin/bash', self.manager, *args], env=env, capture_output=True, text=True,
                                     stdin=subprocess.DEVNULL, timeout=30)
        return self.result.returncode, events.read_text().splitlines()

    def open(self):
        code, events = self.run_manager('run', GATEWAY, str(self.root / 'app'))
        self.assertEqual(code, 0, self.result.stderr)
        return events

    def refused(self, *args, calls):
        code, events = self.run_manager(*args)
        self.assertNotEqual(code, 0)
        self.assertEqual(events, calls)

    def test_guard_comes_first_and_every_time(self):
        ensure, start = f'guard ensure {GATEWAY}', f'start {self.root}/app'
        self.assertEqual(self.open(), [ensure, 'add', 'setup', *RELAYS, start])
        self.assertEqual(self.open(), [ensure, start])

    def test_refused_exit_starts_nothing(self):
        calls = [f'guard ensure {GATEWAY}', 'guard explain start']
        actions = [('init', GATEWAY), ('run', GATEWAY, str(self.root / 'app')), ('shell', GATEWAY),
                   ('browser', GATEWAY), ('admin', GATEWAY, 'true')]
        (self.root / 'refuse').touch()
        for args in actions:
            with self.subTest(args=args, reuse=False):
                self.refused(*args, calls=calls)
                self.assertIn('refused', self.result.stderr)
                self.assertFalse((self.root / 'netns/claude-work').exists())
        # The same with a workspace whose relays still run.
        (self.root / 'refuse').unlink()
        self.open()
        (self.root / 'refuse').touch()
        for args in actions:
            with self.subTest(args=args, reuse=True):
                self.refused(*args, calls=calls)

    def test_invalid_gateway_is_refused_before_the_guard(self):
        for gateway in ('', '192.0.2.999', 'DIRECT'):
            with self.subTest(gateway=gateway):
                self.refused('init', gateway, calls=[])

    def test_half_configured_namespace_is_removed(self):
        (self.root / 'broken-setup').touch()
        self.refused('init', GATEWAY, calls=[f'guard ensure {GATEWAY}', 'add', 'setup', 'delete'])
        self.assertFalse((self.root / 'netns/claude-work').exists())

    def test_leaking_namespace_is_refused(self):
        self.open()
        calls = [f'guard ensure {GATEWAY}']
        for name, text, good in (('links', '[{"ifname": "lo"}, {"ifname": "eth0"}]', '[{"ifname": "lo"}]'),
                                 ('routes', '[{"dst": "default"}]', '[]')):
            with self.subTest(name=name):
                (self.root / name).write_text(text)
                self.refused('run', GATEWAY, str(self.root / 'app'), calls=calls)
                (self.root / name).write_text(good)
        (self.root / 'no-firewall').touch()
        self.refused('run', GATEWAY, str(self.root / 'app'), calls=calls)

    def test_offline_opens_nothing(self):
        (self.root / 'gate').touch()
        self.refused('offline', calls=[])  # Never connected since the start.
        self.open()
        self.stop_relays()
        (self.root / 'refuse').touch()
        code, events = self.run_manager('offline')
        self.assertEqual(code, 0, self.result.stderr)
        self.assertEqual(events, ['start shell'])
        (self.root / 'gate').unlink()
        self.refused('offline', calls=[])


if __name__ == '__main__':
    unittest.main()
