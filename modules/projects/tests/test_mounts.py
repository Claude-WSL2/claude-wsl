"""Offline lifecycle checks. Run with python3 -B modules/projects/tests/test_mounts.py."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'linux'))
import mounts


class Mounts(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        base = Path(folder.name)
        for name in ('STATE', 'ROOT'):
            change = patch.object(mounts, name, base / name)
            change.start()
            self.addCleanup(change.stop)
        self.entry = dict(path=r'D:\src\项目 A', identity='original', auto=True, write=False)

    def entries(self):
        return json.loads((mounts.STATE / 'mounts.json').read_text())

    @patch('mounts.activate')
    @patch('mounts.mounted', return_value=set())
    def test_authorization(self, mounted, activate):
        mounts.main('add', self.entry)
        entry, = self.entries()
        for other in (r'd:\SRC', r'D:\src\项目 A\child'):
            with self.assertRaises(SystemExit):
                mounts.main('add', dict(self.entry, path=other, identity='different'))
        with self.assertRaises(SystemExit):
            mounts.main('restore', dict(entry, identity='replacement'))
        activate.assert_called_once()
        mounts.main('restore', dict(entry, write=True))
        self.assertFalse(activate.call_args.args[0]['write'])
        with patch('mounts.check_sessions', side_effect=SystemExit):
            with self.assertRaises(SystemExit):
                mounts.main('remove', entry)
        self.assertFalse(self.entries()[0]['auto'])
        with patch('mounts.check_sessions'), patch('mounts.link'):
            mounts.main('remove', entry)
        self.assertEqual(self.entries(), [])

    @patch('mounts.activate')
    @patch('mounts.link')
    def test_check_authorizes_nothing(self, link, activate):
        mounts.main('check', self.entry)
        link.assert_called_once_with(self.entry, check=True)
        activate.assert_not_called()
        self.assertFalse((mounts.STATE / 'mounts.json').exists())
        mounts.main('add', self.entry)
        with self.assertRaisesRegex(SystemExit, '项目 A'):
            mounts.main('check', dict(self.entry, path=r'D:\src', identity='different'))
        self.assertEqual(len(self.entries()), 1)

    @patch('mounts.os.setuid')
    @patch('mounts.os.setgid')
    @patch('mounts.os.setgroups')
    @patch('mounts.pwd.getpwnam')
    def test_check_reports_same_name(self, *_):
        with tempfile.TemporaryDirectory() as folder:
            projects = Path(folder).resolve()
            with patch.object(mounts, 'PROJECTS', projects):
                mounts.link(self.entry, check=True)
                self.assertEqual(list(projects.iterdir()), [])
                (projects / '项目 A').mkdir()
                with self.assertRaisesRegex(SystemExit, '同名'):
                    mounts.link(self.entry, check=True)
            with patch.object(mounts, 'PROJECTS', projects / 'missing'):
                with self.assertRaisesRegex(SystemExit, '无法访问'):
                    mounts.link(self.entry, check=True)

    @patch('mounts.pwd.getpwnam')
    @patch('mounts.subprocess.run')
    @patch('mounts.mounted', return_value={'rw'})
    @patch('mounts.check_sessions')
    @patch('mounts.link')
    def test_missing_protections(self, link, sessions, mounted, run, user):
        user.return_value.pw_uid = 1000
        with self.assertRaises(SystemExit):
            mounts.main('add', self.entry)
        options = run.call_args_list[0].args[0][4].split(',')
        self.assertTrue({'ro', 'nosuid', 'nodev', 'noexec', 'nosymfollow'} <= set(options))
        self.assertEqual(run.call_args.args[0][0], '/bin/umount')
        link.assert_not_called()
        self.assertEqual(self.entries(), [])


if __name__ == '__main__':
    unittest.main()
