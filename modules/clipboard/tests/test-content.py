"""Offline text and file-list checks. No GTK, display or clipboard."""
import base64
import os
from pathlib import Path
import runpy
import sys
import tempfile
import types
import unittest
from unittest.mock import patch
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[3]


class GLibError(Exception):
    pass


def filename_from_uri(uri):
    url = urlsplit(uri)
    if url.scheme != 'file':
        raise GLibError()
    return unquote(url.path), url.netloc or None


repository = types.ModuleType('gi.repository')
repository.GLib = types.SimpleNamespace(Error=GLibError, filename_from_uri=filename_from_uri)
repository.GdkPixbuf = None  # Images need GTK and run in test-xfce-desktop.py.
with patch.dict(sys.modules, {'gi': types.ModuleType('gi'), 'gi.repository': repository}):
    api = runpy.run_path(str(ROOT / 'modules/clipboard/linux/claude_clipboard_content.py'))


class Content(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve() / 'home'
        self.home.mkdir()
        self.folder = self.home / '文 件夹'
        self.folder.mkdir()
        self.file = self.folder / 'a #%.txt'
        self.file.touch()

    def files(self, *uris, action='copy'):
        return api['relative_files']('\n'.join([action, *uris]).encode(), self.home)

    def test_text(self):
        data = '你好\n'.encode()
        self.assertEqual(api['decode_text'](base64.b64encode(data).decode()), ('你好\n', api['text_key'](data)))
        for bad in (b'\xff', b'a\0b'):
            with self.assertRaises(ValueError):
                api['decode_text'](base64.b64encode(bad).decode())
        with self.assertRaises(ValueError):
            api['decode_text']('!')

    def test_files_are_relative_to_home(self):
        for action in ('copy', 'cut'):
            self.assertEqual(self.files(self.folder.as_uri(), self.file.as_uri(), action=action),
                             ['文 件夹', '文 件夹/a #%.txt'])

    def test_one_bad_entry_rejects_the_list(self):
        link = self.home / 'link'
        link.symlink_to(self.file)
        pipe = self.home / 'pipe'
        os.mkfifo(pipe)
        outside = self.home.parent / 'outside'
        outside.touch()
        for bad in (link, pipe, outside, self.home, self.home / 'missing'):
            self.assertIsNone(self.files(self.file.as_uri(), bad.as_uri()), bad)
        for bad in ('https://example.org/', 'file://server' + str(self.file), self.home.as_uri() + '/../outside',
                    self.file.as_uri() + '\0'):
            self.assertIsNone(self.files(self.file.as_uri(), bad), bad)

    def test_list_limits(self):
        uri = self.file.as_uri()
        self.assertIsNone(self.files())
        self.assertIsNone(self.files(uri, action='move'))
        self.assertEqual(len(self.files(*[uri] * 4096)), 4096)
        self.assertIsNone(self.files(*[uri] * 4097))
        for data in (b'', b'copy\n\xff', b'copy\n' + b'x' * api['MAX_FILE_LIST']):
            self.assertIsNone(api['relative_files'](data, self.home))


if __name__ == '__main__':
    unittest.main()
