"""Offline terminal delivery checks. tmux, clipboard and guest calls are replaced."""
from pathlib import Path
import runpy
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[3]
TOKEN = 'a' * 32
STATE = ('bash', TOKEN, '%0', 42, 'state', b'row')


class Terminal(unittest.TestCase):
    def setUp(self):
        self.api = runpy.run_path(str(ROOT / 'modules/file-paste/linux/claude_terminal_paste.py'))
        self.run = Mock()
        self.scope = self.api['paste_terminal'].__globals__
        patcher = patch.object(self.scope['subprocess'], 'run', self.run)
        patcher.start()
        self.addCleanup(patcher.stop)

    def paste(self, before, paths, now=None):
        with patch.dict(self.scope, terminal_state=lambda token: now or before):
            self.api['paste_terminal'](before, paths)
        return [call.args[0][3] for call in self.run.call_args_list]

    def test_paths_are_quoted_and_never_submitted(self):
        for kind, text in (('bash', "'/tmp/a b' '/tmp/$x'"), ('claude', '"/tmp/a b" /tmp/$x')):
            self.run.reset_mock()
            steps = self.paste((kind,) + STATE[1:], ['/tmp/a b', '/tmp/$x'])
            self.assertEqual(steps, ['load-buffer', 'paste-buffer', 'delete-buffer'])
            self.assertEqual(self.run.call_args_list[0].kwargs['input'].decode(), text)

    def test_changed_target_only_cleans_up(self):
        with self.assertRaisesRegex(ValueError, 'Terminal changed'):
            self.paste(STATE, ['/tmp/a'], now=('claude',) + STATE[1:])
        self.assertEqual([call.args[0][3] for call in self.run.call_args_list], ['load-buffer', 'delete-buffer'])

    def test_control_characters_are_rejected(self):
        for path in ('/tmp/a\nb', '/tmp/\x1b[201~', '/tmp/\x7f'):
            with self.assertRaises(ValueError):
                self.paste(STATE, [path])
        self.run.assert_not_called()

    def test_invalid_session_is_never_queried(self):
        with patch.object(self.scope['subprocess'], 'check_output') as query:
            for token in ('auto', 'A' * 32, 'a' * 31, '-S/tmp/x'):
                with self.assertRaises(ValueError):
                    self.api['terminal_state'](token)
            query.assert_not_called()

    def test_dispatcher_rechecks_the_same_terminal(self):
        files = runpy.run_path(str(ROOT / 'work/linux/claude-clipboard-files'))
        seen = iter([STATE, STATE, ('claude',) + STATE[1:]])
        delivered = Mock()
        load = Mock(return_value={'terminal_state': lambda token: next(seen), 'paste_terminal': delivered})
        with patch.dict(files['terminal_target'].__globals__, load=load):
            current, deliver = files['terminal_target'](TOKEN)
        self.assertTrue(current())
        self.assertFalse(current())
        deliver(['/tmp/a'])
        delivered.assert_called_once_with(STATE, ['/tmp/a'])


if __name__ == '__main__':
    unittest.main()
