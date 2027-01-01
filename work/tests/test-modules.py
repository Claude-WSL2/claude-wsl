"""Every tracked file has a maintained guide, and the guides point to files that exist."""
from fnmatch import fnmatchcase
from pathlib import Path
import posixpath
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]
FILES = subprocess.check_output(['git', '-C', str(ROOT), '-c', 'core.quotepath=off', 'ls-files'],
                                encoding='utf-8').splitlines()
TRACKED = set(FILES)
FOLDERS = {name.rsplit('/', i)[0] for name in FILES for i in range(1, name.count('/') + 1)}
GUIDE = r'(?:modules/(?:(?:apps|access)/)?[^/]+|shared/[^/]+|work/(?:rebuild(?:/[^/]+)?|tests))/README\.md|docs/modules/.+\.md'
MODULE = r'(modules/(?:(?:apps|access)/)?[a-z0-9-]+|shared/[a-z0-9-]+)/'
# Original paths that stay. Each belongs to one module, whose guide names it.
KEPT = ('outputs/', 'work/linux/', 'runtime/')


def read(name):
    return (ROOT / name).read_text(encoding='utf-8-sig')


TEXT = {name: read(name) for name in FILES
        if name in ('AGENTS.md', 'FEATURES.md', 'MODULES.md', 'README.md') or re.fullmatch(GUIDE, name)}
GUIDES = {name: text for name, text in TEXT.items() if re.fullmatch(GUIDE, name)}


def links(name):
    """Local targets as (path, anchor)."""
    for url in re.findall(r'\]\(([^)\s]+)\)', TEXT[name]):
        if not re.match(r'[a-z]+:', url):
            path, _, anchor = url.partition('#')
            yield posixpath.normpath(posixpath.join(posixpath.dirname(name), path)) if path else name, anchor


def anchors(text):
    for heading in re.findall(r'(?m)^#+ (.+)$', text):
        plain = re.sub(r'\[([^]]*)\]\([^)]*\)', r'\1', heading).strip().lower()
        yield re.sub(r'[^\w\- ]', '', plain).replace(' ', '-')


def unowned(files, guides, shared):
    """Files that neither a module, a guide nor a pattern in the shared table covers."""
    named = {word.rsplit('/', 1)[-1] for text in guides.values() for word in re.findall(r'`([^`\s]+)`', text)}
    named |= {target.rsplit('/', 1)[-1] for name in guides for target, _ in links(name)}
    for name in files:
        module = re.match(MODULE, name)
        if module:
            if module[1] + '/README.md' not in guides:
                yield name
        elif name.startswith(KEPT):
            if not any(fnmatchcase(name.rsplit('/', 1)[1], word) for word in named) and \
                    not any(fnmatchcase(name, pattern) for pattern in shared):
                yield name
        elif '/' in name and not re.fullmatch(GUIDE, name) and not any(fnmatchcase(name, p) for p in shared):
            yield name


class Modules(unittest.TestCase):
    shared = [p for p in re.findall(r'`([^`\s]+/[^`\s]*\*[^`\s]*)`', TEXT['MODULES.md'].split('## 公共文件')[1])]

    def test_every_file_has_a_guide(self):
        self.assertEqual(list(unowned(FILES, GUIDES, self.shared)), [])
        # The check itself notices new files.
        extra = ['outputs/Unknown-Tool.ps1', 'work/linux/unknown-tool', 'modules/unknown/linux/tool', 'other/file']
        self.assertEqual(list(unowned(extra, GUIDES, self.shared)), extra)

    def test_modules_are_listed(self):
        listed = {target for target, _ in links('MODULES.md')}
        self.assertEqual([name for name in GUIDES if name not in listed], [])

    def test_links_and_paths_exist(self):
        problems = []
        for name, text in TEXT.items():
            for target, anchor in links(name):
                if target != '.' and target not in TRACKED | FOLDERS:
                    problems.append(f'{name}: {target}')
                elif anchor and target in TEXT and anchor not in anchors(TEXT[target]):
                    problems.append(f'{name}: {target}#{anchor}')
            # Paths in text and commands, with either slash.
            for path in re.findall(r'(?<![\w/\\.-])((?:modules|shared|outputs|docs|work[/\\](?:linux|rebuild|tests))[/\\][\w./\\-]+\.\w+)', text):
                if path.replace('\\', '/') not in TRACKED:
                    problems.append(f'{name}: {path}')
        self.assertEqual(problems, [])


if __name__ == '__main__':
    unittest.main()
