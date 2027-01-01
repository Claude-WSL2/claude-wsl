"""Run the real scripts with a private home and recording programs. No database, WSL or network."""
import configparser
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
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
PORTS = {'mysql': '3306', 'redis': '6379'}


def source(path):
    return ROOT / SOURCES[TARGETS[path]['source']]


class Case(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.local = self.home / '.local'

    def program(self, name, text):
        path = self.home / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('#!/bin/bash\n' + text)
        path.chmod(0o755)

    def run_script(self, script, *args):
        return subprocess.run(['bash', '-c', script, 'test', *args], text=True, capture_output=True, timeout=30,
                              env={'HOME': str(self.home), 'PATH': '/usr/bin:/bin'})


class Services(Case):
    """ubuntu/ stands for the packages, .local/opt for programs from earlier offline media."""
    def setUp(self):
        super().setUp()
        self.up = self.home / 'up'
        self.up.touch()
        self.calls = self.home / 'calls'
        self.calls.mkdir()
        (self.local / 'etc').mkdir(parents=True)
        shutil.copy(source(CONFIG), self.local / 'etc/my.cnf')
        self.data = self.local / 'var/mysql/data'
        self.copy = self.data.with_name('data.before-ubuntu')
        text = source(BIN + 'devservices').read_text()
        # Never probe the ports or start the programs of the machine that runs the test.
        for old, new in ((r'^up\(\) .*$', 'up() { grep -qx "$1" "$HOME/up"; }'),
                         (r'^MYSQLD=.*$', 'MYSQLD="$HOME/ubuntu/mysqld"'), (r'^REDIS=.*$', 'REDIS="$HOME/ubuntu/redis-server"')):
            text, count = re.subn('(?m)' + old, lambda _: new, text)
            self.assertEqual(count, 1)
        self.script = text

    def server(self, service, name, version=''):
        self.program(name, f"""if [[ "$*" == *--version ]]; then echo "mysqld  Ver {version}-test for Linux"; exit; fi
for option; do [[ $option == --datadir=* ]] && mkdir "${{option#*=}}/mysql"; done
printf "%s\\n" "$0" "$@" "libraries=${{LD_LIBRARY_PATH-}}" > "$HOME/calls/{service}.tmp"
mv "$HOME/calls/{service}.tmp" "$HOME/calls/{service}"
echo {PORTS[service]} >> "$HOME/up"
""")

    def ubuntu(self, version='8.0.46'):
        self.server('mysql', 'ubuntu/mysqld', version)
        self.server('redis', 'ubuntu/redis-server')

    def old(self, version='8.0.40'):
        self.server('mysql', '.local/opt/mysql/bin/mysqld', version)
        self.server('redis', '.local/opt/pkgroot/usr/bin/redis-server')

    def written_by(self, version):
        self.data.mkdir(parents=True)
        (self.data / 'mysql.ibd').write_bytes(bytes(8) + version.to_bytes(4, 'big') + b'user data')

    def called(self, service):
        path = self.calls / service
        for _ in range(100):
            if path.exists():
                return path.read_text().splitlines()
            time.sleep(.05)
        self.fail(service + ' was not started')

    def start_mysql(self, version):
        """Start with data from this version. Return the program that opened it."""
        self.written_by(version)
        before = (self.data / 'mysql.ibd').read_bytes()
        result = self.run_script(self.script, 'start')
        self.assertEqual((self.data / 'mysql.ibd').read_bytes(), before)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return str(Path(self.called('mysql')[0]).relative_to(self.home)), result.stdout

    def test_start(self):
        self.ubuntu()
        program, output = self.start_mysql(80046)
        self.assertEqual((program, output), ('ubuntu/mysqld', 'mysql starting\nredis starting\n'))
        mysql = self.called('mysql')
        self.assertEqual(mysql[1:], [f'--defaults-file={self.local}/etc/my.cnf', '--basedir=/usr', '--secure-file-priv=NULL', 'libraries='])
        redis = self.called('redis')
        self.assertEqual(redis[redis.index('--bind') + 1], '127.0.0.1')
        self.assertFalse(self.copy.exists())

    def test_own_file_directory_is_kept(self):
        self.ubuntu()
        with open(self.local / 'etc/my.cnf', 'a') as f:
            f.write('[mysqld]\nsecure-file-priv=/home/claude/exchange\n')
        self.start_mysql(80046)
        self.assertNotIn('--secure-file-priv=NULL', self.called('mysql'))

    def test_first_upgrade_keeps_one_copy(self):
        self.ubuntu()
        self.old()
        program, output = self.start_mysql(80040)
        self.assertEqual(program, 'ubuntu/mysqld')
        self.assertIn('data.before-ubuntu', output)
        saved = (self.copy / 'mysql.ibd').read_bytes()
        self.assertEqual(saved, (self.data / 'mysql.ibd').read_bytes())
        (self.data / 'mysql.ibd').write_bytes(saved + b'newer')
        self.up.write_text('')
        self.assertEqual(self.run_script(self.script, 'start').stdout, 'mysql starting\nredis starting\n')
        self.assertEqual((self.copy / 'mysql.ibd').read_bytes(), saved)
        self.assertEqual({p.name for p in self.data.parent.iterdir()}, {'data', 'data.before-ubuntu'})

    def test_incomplete_copy_stops_the_upgrade(self):
        self.ubuntu()
        self.old()
        self.written_by(80040)
        script = 'cp() { command cp "$@"; return 1; }\n' + self.script
        result = self.run_script(script, 'start')
        self.assertEqual(result.returncode, 1)
        self.assertIn('check the free disk space', result.stdout)
        self.called('redis')
        self.assertFalse((self.calls / 'mysql').exists())
        self.assertEqual([p.name for p in self.data.parent.iterdir()], ['data'])

    def test_data_that_ubuntu_cannot_open(self):
        for version in (80406, 80047, 80028):
            with self.subTest(version):
                self.setUp()
                self.ubuntu()
                self.old()
                program, output = self.start_mysql(version)
                self.assertEqual(program, '.local/opt/mysql/bin/mysqld')
                self.assertIn(f"Ubuntu's version 80046 cannot open data from {version}", output)
                self.assertIn(f'--basedir={self.local}/opt/mysql', self.called('mysql'))
                self.assertIn(f'libraries={self.local}/opt/pkgroot/usr/lib/x86_64-linux-gnu', self.called('mysql'))
                self.assertFalse(self.copy.exists())
                # Without that program the data waits untouched.
                shutil.rmtree(self.local / 'opt')
                (self.calls / 'mysql').unlink()
                self.up.write_text('')
                result = self.run_script(self.script, 'start')
                self.assertEqual(result.returncode, 1)
                self.assertIn('nothing was changed', result.stdout)
                self.assertFalse((self.calls / 'mysql').exists())

    def test_unreadable_version(self):
        self.ubuntu()
        self.data.mkdir(parents=True)
        result = self.run_script(self.script, 'start')
        self.assertEqual((result.returncode, result.stderr), (1, ''))
        self.assertIn('an unknown version, nothing was changed', result.stdout)

    def test_updated_scripts_without_the_packages(self):
        self.old()
        program, output = self.start_mysql(80040)
        self.assertEqual((program, output), ('.local/opt/mysql/bin/mysqld', 'mysql starting\nredis starting\n'))
        self.assertTrue(self.called('redis')[0].endswith('.local/opt/pkgroot/usr/bin/redis-server'))
        self.assertFalse(self.copy.exists())

    def test_no_programs(self):
        for action in ('start', 'init'):
            result = self.run_script(self.script, action)
            self.assertEqual(result.returncode, 1)
            self.assertIn('Setup.ps1 -Components devdata', result.stdout)
            self.assertFalse(self.data.exists())

    def test_init(self):
        self.ubuntu()
        result = self.run_script(self.script, 'start')
        self.assertEqual(result.returncode, 1)
        self.assertIn('devservices init', result.stdout)
        self.assertFalse(self.data.exists())
        result = self.run_script(self.script, 'init')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.data / 'mysql').is_dir())
        self.assertIn('--skip-networking', self.called('mysql'))
        (self.data / 'keep').touch()
        (self.calls / 'mysql').unlink()
        self.assertEqual(self.run_script(self.script, 'init').stdout, 'mysql data exists and was left alone\n')
        self.assertTrue((self.data / 'keep').exists())
        self.assertFalse((self.calls / 'mysql').exists())

    def test_failed_init_leaves_nothing(self):
        self.program('ubuntu/mysqld', 'exit 1\n')
        self.assertEqual(self.run_script(self.script, 'init').returncode, 1)
        self.assertEqual([p.name for p in self.data.parent.iterdir()], ['log'])

    def test_running_services_are_left_alone(self):
        self.ubuntu()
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

    def test_minio_is_not_started_or_removed(self):
        self.ubuntu()
        self.program('.local/opt/minio/minio', 'touch "$HOME/calls/minio"\n')
        stored = self.local / 'var/minio/data/object'
        stored.parent.mkdir(parents=True)
        stored.touch()
        self.start_mysql(80046)
        self.run_script(self.script, 'stop')
        self.assertFalse((self.calls / 'minio').exists())
        self.assertTrue(stored.exists() and (self.local / 'opt/minio/minio').exists())

    def test_clients(self):
        for name in ('mysql', 'redis-cli'):
            text = source(BIN + name).read_text().replace(f'/usr/bin/{name} ', f'"$HOME/ubuntu/{name}" ')
            show = 'printf "%s\\n" "$0" "${LD_LIBRARY_PATH-}" "$@"\n'
            self.program(f'.local/opt/pkgroot/usr/bin/{name}', show)
            result = self.run_script(text, 'a b', '*')
            self.assertEqual(result.stdout.splitlines()[1:],
                             [f'{self.local}/opt/pkgroot/usr/lib/x86_64-linux-gnu', 'a b', '*'], result.stderr)
            self.program(f'ubuntu/{name}', show)
            result = self.run_script(text, 'a b', '*')
            self.assertEqual(result.stdout.splitlines(), [f'{self.home}/ubuntu/{name}', '', 'a b', '*'], result.stderr)


class Data(Case):
    def initialize(self):
        """Run the deployer's own step. Only the command that needs another account is replaced."""
        commands = []
        with patch.object(deploy, 'HOME', self.home), patch.object(deploy, 'call', lambda *c: commands.append(c)), \
                patch.object(deploy, 'secure_parent', lambda p: p.parent.mkdir(parents=True, exist_ok=True)):
            deploy.initialize_dev_data()
        return commands

    def test_deployer_uses_the_command(self):
        (self.local / 'var/mysql/data/mysql').mkdir(parents=True)
        command, = self.initialize()
        self.assertEqual(command[-2:], (str(self.local / 'bin/devservices'), 'init'))
        self.assertIn(f'HOME={self.home}', command)

    def test_incomplete_data_is_not_replaced(self):
        data = self.local / 'var/mysql/data'
        data.mkdir(parents=True)
        (data / 'keep').touch()
        with self.assertRaises(SystemExit):
            self.initialize()
        self.assertTrue((data / 'keep').exists())

    def test_configuration(self):
        parser = configparser.RawConfigParser()
        parser.read_string(source(CONFIG).read_text())
        server = parser['mysqld']
        self.assertEqual((server['bind-address'], server['port'], server['mysqlx']), ('127.0.0.1', '3306', 'OFF'))
        self.assertEqual(server['datadir'], '/home/claude/.local/var/mysql/data')
        self.assertEqual(server['socket'], parser['client']['socket'])
        for path in [CONFIG] + [BIN + name for name in ('devservices', 'mysql', 'redis-cli')]:
            row = TARGETS[path]
            self.assertEqual((row['component'], row['owner']), ('devdata', 'claude'))


if __name__ == '__main__':
    unittest.main()
