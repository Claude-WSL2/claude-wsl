"""Run the real scripts with a private home and recording programs. No database, WSL or network."""
import configparser
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'work/rebuild/guest'))
import deploy

ROWS = deploy.load_rows()
SOURCES = deploy.source_names(ROWS)
TARGETS = {r['path']: r for r in ROWS}
BIN = '/home/claude/.local/bin/'
CONFIG = '/home/claude/.local/etc/my.cnf'
PORTS = {'mysql': '3306', 'redis': '6379', 'minio': '9000'}
SECRET = 'fixture-secret'


def source(path):
    return ROOT / SOURCES[TARGETS[path]['source']]


class Case(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.local = self.home / '.local'

    def program(self, name, text):
        path = self.local / 'opt' / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('#!/bin/bash\n' + text)
        path.chmod(0o755)

    def run_script(self, script, *args):
        return subprocess.run(['bash', '-c', script, 'test', *args], text=True, capture_output=True, timeout=30,
                              env={'HOME': str(self.home), 'PATH': '/usr/bin:/bin'})


class Services(Case):
    def setUp(self):
        super().setUp()
        self.up = self.home / 'up'
        self.up.touch()
        self.calls = self.home / 'calls'
        self.calls.mkdir()
        for service, name in {'mysql': 'mysql/bin/mysqld', 'redis': 'pkgroot/usr/bin/redis-server',
                              'minio': 'minio/minio'}.items():
            self.program(name, f'printf "%s\\n" "$@" "user=${{MINIO_ROOT_USER-}}" > "$HOME/calls/{service}.tmp"\n'
                               f'mv "$HOME/calls/{service}.tmp" "$HOME/calls/{service}"\n'
                               f'echo {PORTS[service]} >> "$HOME/up"\n')
        (self.local / 'etc').mkdir()
        (self.local / 'etc/devservices.env').write_text(
            f'export MINIO_ACCESS_KEY=fixture-user\nexport MINIO_SECRET_KEY={SECRET}\n')
        text = source(BIN + 'devservices').read_text()
        # Never probe the ports of the machine that runs the test.
        self.script, count = re.subn(r'(?m)^up\(\) .*$', 'up() { grep -qx "$1" "$HOME/up"; }', text)
        self.assertEqual(count, 1)

    def called(self, service):
        path = self.calls / service
        for _ in range(100):
            if path.exists():
                return path.read_text().splitlines()
            time.sleep(.05)
        self.fail(service + ' was not started')

    def test_start(self):
        result = self.run_script(self.script, 'start')
        self.assertEqual(result.stdout, 'mysql starting\nredis starting\nminio starting\n', result.stderr)
        self.assertEqual(self.called('mysql')[0], f'--defaults-file={self.local}/etc/my.cnf')
        redis = self.called('redis')
        self.assertEqual(redis[redis.index('--bind') + 1], '127.0.0.1')
        minio = self.called('minio')
        self.assertEqual(minio[minio.index('--address') + 1], '127.0.0.1:9000')
        self.assertEqual(minio[minio.index('--console-address') + 1], '127.0.0.1:9001')
        self.assertIn('user=fixture-user', minio)
        self.assertNotIn(SECRET, result.stdout + result.stderr + '\n'.join(minio))

    def test_running_services_are_left_alone(self):
        self.up.write_text('\n'.join(PORTS.values()) + '\n')
        result = self.run_script(self.script, 'start')
        self.assertEqual(result.stdout, ''.join(f'{name} already running\n' for name in PORTS))
        self.assertEqual(self.run_script(self.script).stdout, ''.join(f'{n} up ({p})\n' for n, p in PORTS.items()))
        self.assertEqual(self.run_script(self.script, 'autostart').stdout, '')
        self.assertEqual(list(self.calls.iterdir()), [])

    def test_stop_and_usage(self):
        result = self.run_script(self.script, 'stop')
        self.assertEqual((result.returncode, result.stdout), (0, ''))
        self.assertEqual(self.run_script(self.script, 'status').stdout,
                         ''.join(f'{n} down ({p})\n' for n, p in PORTS.items()))
        self.assertEqual(self.run_script(self.script, 'reset').returncode, 1)

    def test_clients(self):
        for name, program in {'mysql': 'pkgroot/usr/bin/mysql', 'redis-cli': 'pkgroot/usr/bin/redis-cli',
                              'mc': 'minio/mc'}.items():
            self.program(program, 'printf "%s\\n" "$LD_LIBRARY_PATH" "$@"\n')
            result = self.run_script(source(BIN + name).read_text(), 'a b', '*')
            self.assertEqual(result.stdout.splitlines(),
                             [f'{self.local}/opt/pkgroot/usr/lib/x86_64-linux-gnu', 'a b', '*'], result.stderr)


class Data(Case):
    def initialize(self):
        """Run the deployer's own step. Only accounts and the external command are replaced."""
        commands = []

        def write(path, data, owner, group, mode):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            path.chmod(mode)

        def call(*command):
            commands.append(command)
            staging = next(c for c in command if c.startswith('--datadir=')).removeprefix('--datadir=')
            (Path(staging) / 'mysql').mkdir()

        user = types.SimpleNamespace(pw_uid=os.getuid(), gr_gid=os.getgid())
        with patch.object(deploy, 'HOME', self.home), patch.object(deploy, 'write', write), \
                patch.object(deploy, 'call', call), \
                patch.object(deploy, 'secure_parent', lambda p: p.parent.mkdir(parents=True, exist_ok=True)), \
                patch.object(deploy.pwd, 'getpwnam', return_value=user), \
                patch.object(deploy.grp, 'getgrnam', return_value=user):
            deploy.initialize_dev_data()
        return commands

    def test_new_then_existing(self):
        command, = self.initialize()
        self.assertIn('--skip-networking', command)
        env = self.local / 'etc/devservices.env'
        self.assertEqual(env.stat().st_mode & 0o777, 0o600)
        before = env.read_bytes()
        table = self.local / 'var/mysql/data/mysql/user-table'
        table.write_text('keep')
        self.assertEqual(self.initialize(), [])
        self.assertEqual((env.read_bytes(), table.read_text()), (before, 'keep'))

    def test_incomplete_data_is_not_replaced(self):
        data = self.local / 'var/mysql/data'
        data.mkdir(parents=True)
        (data / 'keep').touch()
        with self.assertRaises(SystemExit):
            self.initialize()
        self.assertTrue((data / 'keep').exists())
        self.assertFalse((self.local / 'etc/devservices.env').exists())

    def test_configuration(self):
        parser = configparser.RawConfigParser()
        parser.read_string(source(CONFIG).read_text())
        server = parser['mysqld']
        self.assertEqual((server['bind-address'], server['port'], server['mysqlx']), ('127.0.0.1', '3306', 'OFF'))
        self.assertEqual(server['datadir'], '/home/claude/.local/var/mysql/data')
        self.assertEqual(server['socket'], parser['client']['socket'])
        for path in [CONFIG] + [BIN + name for name in ('devservices', 'mysql', 'redis-cli', 'mc')]:
            row = TARGETS[path]
            self.assertEqual((row['component'], row['owner']), ('devdata', 'claude'))


if __name__ == '__main__':
    unittest.main()
