"""Offline fixtures only. No WSL, system installation or actual release media."""
import base64
import gzip
import json
import os
from pathlib import Path
import runpy
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import zipfile

HERE = Path(__file__).resolve().parent
BUILD = HERE.parent / 'rebuild'
sys.path[:0] = [str(BUILD), str(BUILD / 'guest')]
import package
import rebuild
from guest import deploy

APP = 'modules/apps/demo-2/linux/tool'
ACCESS = 'modules/access/demo-2/linux/tool'
SHARED = 'shared/demo-2/linux/tool'
MODULE = 'modules/demo-2/linux/tool'
LEGACY = 'work/linux/tool'
DATA = {LEGACY: b'legacy\r\n', MODULE: b'\xff\x00module\n'}


class ReleaseSources(unittest.TestCase):
    """Compare the checked-out deployer with the program delivered by git archive."""

    def test_release(self):
        root = BUILD.parent.parent
        expected = rebuild.guest_sources()
        for name in ('modules/setup/linux/bootstrap.sh', 'modules/setup/linux/policy-rc.d'):
            expected[name] = root / name
        content = {name: path.read_bytes() for name, path in expected.items()}
        names = deploy.source_names(deploy.load_rows())
        for target, row, data in deploy.source_files():
            self.assertEqual(data, content[names[row['source']]], str(target))

        with tempfile.TemporaryDirectory(prefix='release test ') as tmp:
            release = Path(tmp) / 'program'
            archive = Path(tmp) / 'release.zip'
            subprocess.run(['git', 'archive', '--format=zip', '-o', archive, 'HEAD'], cwd=root, check=True)
            with zipfile.ZipFile(archive) as z:
                for name, data in content.items():
                    self.assertEqual(z.read(name), data, name)
                z.extractall(release)
            actual = subprocess.check_output(
                ['node', 'work/rebuild/guest/sources.cjs', '.'], cwd=release, text=True).splitlines()
            self.assertEqual(actual, sorted(content))
            if os.name == 'nt':
                # Replace only the WSL sink. Inspect the real Windows tar stream.
                out = Path(tmp) / 'guest.tar'
                subprocess.run(['powershell.exe', '-NoProfile', '-NonInteractive', '-ExecutionPolicy',
                                'Bypass', '-File', HERE / 'Test-GuestTransfer.ps1', release, out],
                               cwd=release, check=True, timeout=60)
                with tarfile.open(out) as tar:
                    self.assertCountEqual(tar.getnames(), content)
                    for member in tar:
                        self.assertTrue(member.isfile(), member.name)
                        self.assertEqual(tar.extractfile(member).read(), content[member.name], member.name)


class GuestSources(unittest.TestCase):
    def test_contract(self):
        cases = json.loads((HERE / 'guest-source-cases.json').read_text('utf-8'))

        def names(*values):
            return deploy.source_names([{'source': value} for value in values])

        for value, arc in cases['valid']:
            self.assertEqual(names(value), {value: arc})
        for value in cases['invalid']:
            with self.subTest(value=value), self.assertRaises(ValueError):
                names(value)
        for values in cases['acceptedTogether']:
            self.assertEqual(len(names(*values)), len(set(values)))
        for values in cases['conflicts']:
            with self.assertRaises(ValueError):
                names(*values)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = self.root = Path(tmp.name)
        build = root / 'work/rebuild'
        for name in package.SCRIPTS:
            dest = build / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(BUILD / name, dest)
        self.data = {**DATA, APP: b'app', ACCESS: b'access', SHARED: b'shared'}
        for name, data in self.data.items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        for name in (MODULE, APP, ACCESS, SHARED):
            folder = (root / name).parent
            (folder / 'unlisted').touch()
            (folder.parent / 'README.md').touch()
            (folder.parent / 'tests').mkdir()
            (folder.parent / 'tests/test.py').touch()
        self.rows = [dict(component='core', source=name, path=f'/opt/tool{i}',
                          owner='root', group='root', mode='755')
                     for i, name in enumerate(['tool', MODULE, MODULE, APP, ACCESS, SHARED, SHARED])]
        (root / package.MANIFEST).write_text(json.dumps(self.rows))
        seed = root / 'work/ubuntu-24.04.wsl'
        seed.write_bytes(b'synthetic')
        tools = build / 'base/media/tools.tar.gz'
        tools.parent.mkdir()
        tools.write_bytes(b'fixture')
        (build / 'base/base-lock.json').write_text(json.dumps(dict(
            seedSha256=rebuild.hashfile(seed), toolsSha256=rebuild.hashfile(tools), packages=[])))
        bundle = root / 'windows/bundle.json'
        bundle.parent.mkdir()
        bundle.write_text('{"files":[]}')
        (root / package.INDEX).write_text(json.dumps({'windows/bundle.json': rebuild.hashfile(bundle)}))
        for obj, attrs in [(deploy, dict(ROOT=root)), (package, dict(ROOT=root, HERE=build)),
                           (rebuild, dict(HERE=build, WORK=root / 'work', SEED=seed,
                                          SEED_SHA=rebuild.hashfile(seed)))]:
            change = patch.multiple(obj, **attrs)
            change.start()
            self.addCleanup(change.stop)
        self.archive = root / 'offline.zip'

    def test_same_bytes(self):
        expected = [self.data[name] for name in (LEGACY, MODULE, MODULE, APP, ACCESS, SHARED, SHARED)]
        self.assertEqual([(r, b) for _, r, b in deploy.source_files(['core'])],
                         list(zip(self.rows, expected)))
        script = self.root / 'work/rebuild/guest/Verify-Live.py'
        subprocess.run([sys.executable, '-B', script.with_name('deploy.py'), 'check-sources'], check=True)
        with patch.dict(sys.modules, deploy=deploy), patch.object(sys, 'argv', [str(script)]), \
                patch.object(subprocess, 'run') as run:
            runpy.run_path(str(script), run_name='__main__')
        run.assert_called_once()
        payload = json.loads(gzip.decompress(run.call_args.kwargs['input']))
        self.assertEqual([(r, base64.b64decode(b)) for r, b in payload['rows']],
                         list(zip(self.rows, expected)))
        # Load the exact stdin implementation with no guest checkout or site state.
        ns = {'__file__': '/dev/stdin', '__name__': 'verify_release'}
        exec(payload['implementation'], ns)
        self.assertTrue(callable(ns['verify']))

        captured = {}

        def guest(name, cmd, *args, **kwargs):
            if cmd == 'tar':
                with tarfile.open(fileobj=kwargs['stdin']) as tar:
                    self.assertCountEqual(tar.getnames(), [*self.data, package.MANIFEST,
                                          'work/rebuild/guest/deploy.py', 'work/rebuild/guest/components.json'])
                    for arc in self.data:
                        captured[arc] = tar.extractfile(arc).read()
            elif cmd == 'sha256sum':
                for arc in self.data:
                    line = f'{rebuild.hashfile(self.root / arc)}  {rebuild.STAGE}/{arc}\n'
                    self.assertIn(line.encode(), kwargs['input'])

        with patch.object(rebuild, 'guest', guest):
            rebuild.stage_guest('fixture')
            rebuild.verify_guest_sources('fixture')
        self.assertEqual(captured, self.data)
        package.pack(self.archive)
        dest = self.root / 'unpacked'
        with zipfile.ZipFile(self.archive) as z:
            sources = [n for n in z.namelist() if n.startswith(('work/linux/', 'modules/', 'shared/'))]
            self.assertCountEqual(sources, self.data)
            self.assertEqual({arc: z.read(arc) for arc in sources}, self.data)
            z.extractall(dest)
        package.check_dir(dest)
        with patch.object(deploy, 'ROOT', dest):
            self.assertEqual([b for _, _, b in deploy.source_files()], expected)
        alias = dest / 'alias'
        alias.hardlink_to(dest / MODULE)
        with self.assertRaises(ValueError):
            package.check_dir(dest)
        alias.unlink()
        (dest / MODULE).write_bytes(b'changed')
        with self.assertRaises(ValueError):
            package.check_dir(dest)

    def test_archive_rejections(self):
        package.pack(self.archive)
        with zipfile.ZipFile(self.archive) as z:
            contents = {name: z.read(name) for name in z.namelist()}
        sums = json.loads(contents[package.INDEX])
        manifest = contents[package.MANIFEST]
        for source in (APP, ACCESS, SHARED):
            with self.subTest(missing=source), self.assertRaises(ValueError):
                package.check_sources(set(sums) - {source}, manifest)
        for extra in ('shared/demo-2/README.md', 'SHARED/other/linux/tool', 'modules/apps/demo-2/tests/test.py'):
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                package.check_sources(set(sums) | {extra}, manifest)
        for name in ('modules/Demo-2/linux/other', MODULE.upper(), 'work/AUX.txt', '../outside',
                     'work/linux', 'windows/other.', 'release-sha256.JSON'):
            with self.subTest(name=name), self.assertRaises(ValueError):
                package.read_index(json.dumps({**sums, name: 'ignored'}))
        with zipfile.ZipFile(self.archive) as z:
            dest = self.root / 'incomplete'
            z.extractall(dest)
        (dest / MODULE).unlink()
        (dest / package.INDEX).write_text(json.dumps({n: sha for n, sha in sums.items() if n != MODULE}))
        with self.assertRaises(ValueError):
            package.check_dir(dest)
        for kind in ('missing', 'symlink', 'reparse'):
            bad = self.root / (kind + '.zip')
            with zipfile.ZipFile(bad, 'w') as z:
                for name, data in contents.items():
                    if kind == 'missing':
                        if name == MODULE:
                            continue
                        if name == package.INDEX:
                            data = json.dumps({n: sha for n, sha in sums.items() if n != MODULE})
                    elif name == MODULE:
                        name = zipfile.ZipInfo(name)
                        name.external_attr = stat.S_IFLNK << 16 if kind == 'symlink' else 0x400
                    z.writestr(name, data)
            with self.subTest(kind=kind), self.assertRaises(ValueError):
                package.check_zip(bad)

    def rejected(self):
        for check in (lambda: list(deploy.source_files()), rebuild.guest_sources,
                      lambda: package.pack(self.archive)):
            with self.assertRaises((ValueError, OSError)):
                check()
        self.assertFalse(self.archive.exists())

    def test_group_links(self):
        for name in (APP, ACCESS, SHARED):
            path = self.root / name
            path.unlink()
            path.hardlink_to(self.root / 'windows/bundle.json')
            with self.subTest(source=name):
                self.rejected()
            path.unlink()
            path.write_bytes(self.data[name])

    def test_filesystem(self):
        path = self.root / MODULE
        path.unlink()
        self.rejected()
        path.hardlink_to(self.root / LEGACY)
        self.rejected()
        path.unlink()
        path.mkdir()
        self.rejected()
        path.rmdir()
        path.with_name('Tool').write_bytes(b'case')
        self.rejected()
        path.with_name('Tool').rename(path)
        real = path.parent.with_name('real')
        path.parent.rename(real)
        if os.name == 'nt':
            subprocess.run(['pwsh', '-NoProfile', '-Command',
                            'New-Item -ItemType Junction -Path linux -Target (Resolve-Path real).Path | Out-Null'],
                           cwd=real.parent, check=True)
            self.addCleanup(path.parent.rmdir)
        else:
            path.parent.symlink_to(real, target_is_directory=True)
        self.rejected()


if __name__ == '__main__':
    unittest.main()
