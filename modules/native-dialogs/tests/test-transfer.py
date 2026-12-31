"""Offline chooser exchange. No D-Bus, dialog or WSL."""
import base64
import hashlib
import io
import os
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
files = runpy.run_path(str(ROOT / 'shared/file-transfer/linux/claude_file_transfer.py'))
api = runpy.run_path(str(ROOT / 'modules/native-dialogs/linux/claude_dialog_transfer.py'),
                     init_globals={'files': files})
BATCH = '20261231-181500-' + 'c' * 32


def frames(action='copy', data=b'content'):
    name = base64.b64encode('示例.txt'.encode()).decode()
    wire = (f'file-paste-1 {BATCH} {action} 1\nF 0 {len(data)} {name}\n'.encode() + data +
            f'H {hashlib.sha256(data).hexdigest()}\nE\n'.encode())
    return b''.join(base64.b64encode(wire[i:i + 40]) + b'\n' for i in range(0, len(wire), 40))


class Transfer(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)

    def receive(self, stream, active=True, projects=()):
        return api['receive'](stream, self.home, lambda: active, projects)

    def published(self):
        return [p for p in self.home.rglob('*') if p.is_file()]

    def test_open_publishes_one_verified_copy(self):
        path, = self.receive(io.BytesIO(frames() + b'.\n'))
        self.assertEqual(path, self.home / 'Downloads/Imports' / BATCH / '示例.txt')
        self.assertEqual(path.read_bytes(), b'content')

    def test_cancel_publishes_nothing(self):
        for wire in (b'!\n', frames() + b'!\n'):
            with self.assertRaises(api['Cancelled']):
                self.receive(io.BytesIO(wire))
            self.assertEqual(self.published(), [])
        with self.assertRaises(ValueError):
            self.receive(io.BytesIO(frames() + b'.\n'), active=False)
        self.assertEqual(self.published(), [])

    def test_failed_batch_leaves_the_next_answer_readable(self):
        for bad in (frames('cut'), b'not base64\n', frames()[:40] + b'\n'):
            stream = io.BytesIO(bad + b'.\nsave\n')
            with self.assertRaises(ValueError):
                self.receive(stream)
            self.assertEqual(api['record'](stream), b'save')
        self.assertEqual(self.published(), [])

    def test_mounted_project_opens_in_place(self):
        mount = Path('/run/claude-projects/' + 'a' * 32)
        line = f'1 0 0:1 / {mount} ro - 9p D:\\040demo rw\n'
        with patch.object(Path, 'read_text', return_value=line + line.replace('9p', 'tmpfs')):
            projects = list(api['mounted_projects']())
        self.assertEqual(projects, [('D: demo', mount)])
        self.assertEqual(self.receive(io.BytesIO(b'project 0\n.\n'), projects=projects), [mount])
        for index in (b'1', b'-1'):
            with self.assertRaises(ValueError):
                self.receive(io.BytesIO(b'project ' + index + b'\n.\n'), projects=projects)

    def test_save_sends_hash_and_refuses_links(self):
        path = self.home / 'result.bin'
        for data in (b'', bytes(range(256)) * 200):
            path.write_bytes(data)
            output = io.BytesIO()
            api['transmit'](path, output)
            *body, end = output.getvalue().splitlines()
            self.assertEqual(b''.join(map(base64.b64decode, body)), data)
            self.assertEqual(end, b'end %d %s' % (len(data), base64.b64encode(hashlib.sha256(data).digest())))
        (self.home / 'link').symlink_to(path)
        with self.assertRaises(OSError):
            api['transmit'](self.home / 'link', io.BytesIO())
        os.link(path, self.home / 'hard')
        with self.assertRaises(ValueError):
            api['transmit'](path, io.BytesIO())


if __name__ == '__main__':
    unittest.main()
