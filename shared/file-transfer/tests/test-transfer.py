"""Offline protocol tests. No desktop, guest process or clipboard."""
import base64
from contextlib import redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / 'linux/claude_file_transfer.py'
api = runpy.run_path(str(LIB))
BATCH = '20261230-121212-' + 'a' * 32
DATA = b'\x00\xff\n'
BODY = b'F 0 3 YS50eHQ=\n' + DATA + b'H ' + hashlib.sha256(DATA).hexdigest().encode() + b'\nE\n'


class Transfer(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.deliver = Mock()
        self.out = io.StringIO()

    def exchange(self, confirm, target='attachment', **kwargs):
        stream = io.BytesIO(f'file-paste-1 {BATCH} copy 1\n'.encode() + BODY + confirm.encode())
        with redirect_stdout(self.out):
            api['exchange'](stream, self.home, target, lambda: True, self.deliver, **kwargs)

    def statuses(self):
        return [json.loads(row)['status'] for row in self.out.getvalue().splitlines()]

    def test_reject_changed_selection_before_staging(self):
        for expected in [(BATCH, 2), ('other', 1)]:
            with self.assertRaises(ValueError):
                self.exchange('', expected=expected)
        self.assertEqual(list(self.home.iterdir()), [])
        self.deliver.assert_not_called()

    def test_target_changed_before_publish(self):
        folder = self.home / 'folder'

        def staged(stream, home, destination, batch, count, allowed):
            self.assertEqual((home, destination, batch, count), (self.home, folder, BATCH, 1))
            self.assertEqual(stream.read(len(BODY)), BODY)
            if not allowed():
                raise ValueError('target changed')
            self.fail('changed folder accepted')

        with patch.dict(api['exchange'].__globals__, store=staged), self.assertRaisesRegex(ValueError, 'target changed'):
            self.exchange(f'publish {BATCH}\n', target='manager', folder=folder, current_folder=lambda: self.home)
        self.assertEqual(self.statuses(), ['staged'])
        self.deliver.assert_not_called()

    def test_limits(self):
        for count in (0, 100001):
            with self.assertRaises(ValueError):
                api['receive'](io.BytesIO(BODY), self.home, count)
        for name in (b'../file', b'a\\b', b'x' * 256, b'a//b'):
            with self.assertRaises(ValueError):
                api['relative'](base64.b64encode(name))
        self.assertEqual(list(self.home.iterdir()), [])

    @unittest.skipUnless(os.name == 'posix', 'Linux publication')
    def test_confirmation_and_cleanup(self):
        imports = self.home / 'Downloads/Imports'
        with self.assertRaises(ValueError):
            self.exchange('publish wrong\n')
        self.assertEqual(list(imports.iterdir()), [])
        self.assertEqual(self.statuses(), ['staged'])
        with self.assertRaises(ValueError):
            self.exchange(f'publish {BATCH}\ndeliver wrong\n')
        self.assertEqual((imports / BATCH / 'a.txt').read_bytes(), DATA)
        self.assertEqual(self.statuses(), ['staged', 'staged', 'stored'])
        self.deliver.assert_not_called()

    @unittest.skipUnless(os.name == 'posix', 'Linux publication')
    def test_delivery(self):
        self.exchange(f'publish {BATCH}\ndeliver {BATCH}\n', expected=(BATCH, 1))
        self.deliver.assert_called_once_with([self.home / 'Downloads/Imports' / BATCH / 'a.txt'])
        self.assertEqual(self.statuses(), ['staged', 'stored', 'delivered'])

    @unittest.skipUnless(os.name == 'nt', 'Windows PowerShell 5.1')
    def test_windows_wire(self):
        source = self.home / 'a.txt'
        source.write_bytes(DATA)
        script = """
$ErrorActionPreference = 'Stop'
Add-Type -Path $env:CW_BATCH_SOURCE -ReferencedAssemblies System.Web.Extensions,System.Core
$batch = [ClaudeFilePaste.Batch]::new([string[]]@($env:CW_SAMPLE), $false)
$batch.Prepare()
$stream = [IO.MemoryStream]::new()
$batch.Write($stream)
$batch.VerifySources()
[Convert]::ToBase64String($stream.ToArray())
"""
        encoded = subprocess.check_output(['powershell.exe', '-NoProfile', '-NonInteractive', '-Command', script],
                                          env=dict(os.environ, CW_BATCH_SOURCE=str(ROOT / 'windows/Batch.cs'),
                                                   CW_SAMPLE=str(source)))
        wire = io.BytesIO(base64.b64decode(encoded.strip(), validate=True))
        version, batch, action, count = api['line'](wire, first=True).split()
        self.assertEqual((version, action, count), ('file-paste-1', 'copy', '1'))
        self.assertTrue(api['BATCH'].fullmatch(batch))
        self.assertEqual(wire.getvalue()[wire.tell():], BODY)
        stage = self.home / 'stage'
        stage.mkdir()
        # Win32 lacks Linux directory fsync. Only exercise framing and hashing here.
        with patch.dict(api['receive'].__globals__, sync_dir=Mock()):
            roots, dirs, files, names = api['receive'](wire, stage, 1)
        self.assertEqual(dirs, set())
        self.assertEqual(roots, [stage / 'a.txt'])
        self.assertEqual(files, {roots[0]: hashlib.sha256(DATA).hexdigest()})
        self.assertEqual(roots[0].read_bytes(), DATA)
        self.assertEqual(names, ['a.txt'])
        self.assertEqual(source.read_bytes(), DATA)


if __name__ == '__main__':
    unittest.main()
