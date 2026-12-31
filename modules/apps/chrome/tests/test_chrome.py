"""Run the real entry point with private paths. No browser, desktop or network."""
import configparser
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[4]
ROWS = json.loads((ROOT / 'work/rebuild/guest/files.json').read_bytes())
SOURCES = runpy.run_path(str(ROOT / 'work/rebuild/guest/deploy.py'))['source_names'](ROWS)
INSTALLED = {r['path']: ROOT / SOURCES[r['source']] for r in ROWS}
ENTRY = '/usr/local/bin/claude-chrome'
LAUNCH = '/usr/local/libexec/claude_launch.py'
sys.path.insert(0, str(INSTALLED[LAUNCH].parent))
import claude_launch

ARGS = ['中文 文件', 'https://example.invalid/a?x=1&y=2', '', '*']


class Chrome(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.app = Path(tmp.name) / 'google-chrome-stable'
        self.app.write_text('#!/bin/sh\n')
        self.app.chmod(0o755)
        self.netns = Path(tmp.name) / 'netns-id'
        self.netns.write_text(os.readlink('/proc/self/ns/net') + '\n')

    def launch(self, *args, uid=1000):
        script = INSTALLED[ENTRY].read_text(encoding='utf-8')
        for old, new in {
            '"$EUID"': str(uid),
            '/run/claude-workspace/netns-id': str(self.netns),
            '/usr/bin/google-chrome-stable': str(self.app),
            'exec /usr/bin/python3': "exec printf '%s\\0' \"$GDK_BACKEND\" \"${WAYLAND_DISPLAY-unset}\" /usr/bin/python3",
        }.items():
            self.assertIn(old, script)
            script = script.replace(old, new)
        return subprocess.run(['bash', '-c', script, ENTRY, *args], text=True, capture_output=True,
                              env={'PATH': '/usr/bin:/bin', 'WAYLAND_DISPLAY': 'wayland-0'})

    def test_launch(self):
        result = self.launch(*ARGS)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.split('\0')[:-1],
                         ['x11', 'unset', '/usr/bin/python3', '-I', LAUNCH, 'chrome', *ARGS])

    def test_refusals(self):
        def refused(message, **options):
            result = self.launch(**options)
            self.assertEqual((result.returncode, result.stdout), (1, ''))
            self.assertIn(message, result.stderr)
        refused('isolated Claude-WSL desktop', uid=0)
        self.app.unlink()
        refused('Chrome 还没有安装')
        self.netns.write_text('net:[1]\n')
        refused('isolated Claude-WSL desktop')
        self.netns.unlink()
        refused('isolated Claude-WSL desktop')

    def test_own_profile_and_exit(self):
        with patch.object(os, 'geteuid', return_value=1000), patch.object(os, 'execv') as run, \
                patch.object(Path, 'read_text', return_value=os.readlink('/proc/self/ns/net')), \
                patch.object(Path, 'home', return_value=Path('/home/claude')):
            claude_launch.launch('chrome', ARGS)
        binary, command = run.call_args.args
        self.assertEqual((binary, command[0]), ('/usr/bin/google-chrome-stable',) * 2)
        self.assertIn('--user-data-dir=/home/claude/.config/google-chrome-claude-workspace', command)
        self.assertIn('--proxy-server=http://127.0.0.1:3128', command)
        self.assertEqual(command[-len(ARGS):], ARGS)

    def test_both_shortcuts(self):
        source = INSTALLED['/home/claude/Desktop/google-chrome.desktop']
        self.assertEqual(source, INSTALLED['/home/claude/.local/share/applications/claude-chrome.desktop'])
        parser = configparser.RawConfigParser()
        parser.optionxform = str
        parser.read_string(source.read_text(encoding='utf-8'))
        self.assertEqual(parser['Desktop Entry']['Exec'], ENTRY + ' %U')
        # Chrome is optional, so Firefox must follow wherever it is listed.
        for line in INSTALLED['/home/claude/.config/mimeapps.list'].read_text().splitlines():
            if 'claude-chrome.desktop' in line:
                self.assertIn('claude-firefox.desktop', line)

    def test_package_source(self):
        source = INSTALLED['/etc/apt/sources.list.d/google-chrome.sources'].read_text()
        fields = dict(re.findall(r'^([\w-]+): (.+)$', source, re.M))
        self.assertTrue(fields['URIs'].startswith('https://'))
        self.assertNotIn('Trusted', fields)
        key = INSTALLED[fields['Signed-By']].read_bytes()
        self.assertTrue(key[0] & 0x80, 'apt needs a binary keyring')


if __name__ == '__main__':
    unittest.main()
