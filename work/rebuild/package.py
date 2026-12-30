"""Create or check the portable offline release using only its declared inputs."""
import argparse
import hashlib
import json
from pathlib import Path
import stat
import tempfile
import zipfile

import rebuild
from guest import deploy

ROOT = rebuild.WORK.parent
HERE = rebuild.HERE
INDEX = 'release-sha256.json'
MANIFEST = 'work/rebuild/guest/files.json'
SCRIPTS = (
    'README.md', 'rebuild.py', 'package.py',
    'guest/README.md', 'guest/deploy.py', 'guest/files.json', 'guest/components.json', 'guest/Verify-Live.py',
    'base/README.md', 'base/base-lock.json', 'base/Install-Base.ps1', 'base/install-base.py',
    'base/transfer-base.py', 'base/Prepare-Base.py', 'base/pack-tools.py',
)


def relative(name):
    if not isinstance(name, str) or not all(map(deploy.valid_part, name.split('/'))):
        raise ValueError(f'Invalid release path: {name}')
    return name


def inputs(host):
    yield 'README.md', HERE / 'README.md', None
    yield 'work/ubuntu-24.04.wsl', rebuild.SEED, rebuild.SEED_SHA
    for name in SCRIPTS:
        yield 'work/rebuild/' + name, HERE / name, None
    for name, path in rebuild.guest_inputs().items():
        yield name, path, None
    base = HERE / 'base'
    lock = json.loads(deploy.plain_file(base, 'base-lock.json').read_text('utf-8'))
    if lock['seedSha256'] != rebuild.SEED_SHA:
        raise ValueError('Release and base refer to different Ubuntu seeds')
    yield 'work/rebuild/base/media/tools.tar.gz', base / 'media/tools.tar.gz', lock['toolsSha256']
    for row in lock['packages']:
        if row['media']:
            name = 'media/debs/' + row['sha256'] + '.deb'
            yield 'work/rebuild/base/' + name, base / name, row['sha256']
    yield 'windows/bundle.json', host / 'bundle.json', None
    for row in json.loads((host / 'bundle.json').read_text('utf-8-sig'))['files']:
        name = relative(row['path'])
        yield 'windows/' + name, host / name, row['sha256']


def digest_stream(src, dst=None):
    h = hashlib.sha256()
    for block in iter(lambda: src.read(4 << 20), b''):
        h.update(block)
        if dst is not None:
            dst.write(block)
    return h.hexdigest()


def pack(target):
    if target.exists() or target.with_suffix(target.suffix + '.sha256').exists():
        raise FileExistsError('Choose a new release filename')
    with tempfile.TemporaryDirectory(dir=target.parent) as temp:
        temp = Path(temp)
        stage_script = HERE / 'host/Stage-Host.ps1'
        if stage_script.is_file():
            host = temp / 'windows'
            rebuild.ps(stage_script, '-Destination', host)
        else:
            host = ROOT / 'windows'
            published = json.loads(deploy.plain_file(ROOT, INDEX).read_text('utf-8'),
                                   object_pairs_hook=deploy.unique_entries)
            if rebuild.hashfile(deploy.plain_file(host, 'bundle.json')) != published['windows/bundle.json']:
                raise ValueError('Windows release manifest differs from the published package')
        partial = temp / 'release.zip'
        sums = {}
        listings = {}
        with zipfile.ZipFile(partial, 'x', compression=zipfile.ZIP_STORED) as z:
            for name, path, expected in inputs(host):
                relative(name)
                root = host if name.startswith('windows/') else ROOT
                path = deploy.plain_file(root, path.relative_to(root).as_posix(), listings)
                if name in sums:
                    raise ValueError('Invalid release file: ' + name)
                with path.open('rb') as f, z.open(name, 'w', force_zip64=True) as out:
                    sha = digest_stream(f, out)
                if expected and sha != expected:
                    raise ValueError('File changed: ' + name)
                sums[name] = sha
            z.writestr(INDEX, json.dumps(sums, indent=2, ensure_ascii=False) + '\n')
        check_zip(partial)
        sha = rebuild.hashfile(partial)
        side = temp / 'checksum'
        side.write_text(sha + '  ' + target.name + '\n', 'ascii')
        partial.rename(target)
        side.rename(target.with_suffix(target.suffix + '.sha256'))
        print(f'{target} ({target.stat().st_size:,} bytes)\nSHA-256 {sha}')


def read_index(data):
    sums = json.loads(data, object_pairs_hook=deploy.unique_entries)
    required = {'README.md', 'windows/bundle.json', 'work/ubuntu-24.04.wsl',
                *('work/rebuild/' + name for name in SCRIPTS)}
    if not isinstance(sums, dict) or not required.issubset(sums) or INDEX in sums:
        raise ValueError('Incomplete release index')
    seen = {INDEX.lower()}
    directories = {}
    for name in sums:
        parts = relative(name).split('/')
        if name.lower() in seen or name.lower() in directories:
            raise ValueError('Duplicate Windows release path')
        seen.add(name.lower())
        for i in range(1, len(parts)):
            folder = '/'.join(parts[:i])
            if folder.lower() in seen or directories.setdefault(folder.lower(), folder) != folder:
                raise ValueError('Conflicting release directory')
    return sums


def check_sources(sums, data):
    rows = json.loads(data, object_pairs_hook=deploy.unique_entries)
    expected = set(deploy.source_names(rows).values())
    actual = {n for n in sums if n.lower().startswith(('work/linux/', 'modules/', 'shared/'))}
    if actual != expected:
        raise ValueError('Guest release sources differ from files.json')


def check_zip(archive):
    deploy.check_plain(archive, directory=False)
    with zipfile.ZipFile(archive) as z:
        for entry in z.infolist():
            if (entry.orig_filename != entry.filename
                    or stat.S_IFMT(entry.external_attr >> 16) not in (0, stat.S_IFREG)
                    or entry.external_attr & (stat.FILE_ATTRIBUTE_DIRECTORY | stat.FILE_ATTRIBUTE_REPARSE_POINT)):
                raise ValueError('Unexpected archive file type or name')
        sums = read_index(z.read(INDEX))
        names = z.namelist()
        if set(names) != set(sums) | {INDEX} or len(names) != len({n.casefold() for n in names}):
            raise ValueError('Unexpected archive contents')
        check_sources(sums, z.read(MANIFEST))
        for name, sha in sums.items():
            with z.open(name) as f:
                if digest_stream(f) != sha:
                    raise ValueError('Archive checksum failed: ' + name)
    print(f'Verified {len(sums)} archive files', flush=True)


def check_dir(directory):
    sums = read_index(deploy.plain_file(directory, INDEX).read_text('utf-8'))
    check_sources(sums, deploy.plain_file(directory, MANIFEST).read_bytes())
    listings = {}
    for name, sha in sums.items():
        path = deploy.plain_file(directory, name, listings)
        if rebuild.hashfile(path) != sha:
            raise ValueError('Extracted file differs: ' + name)
    print(f'Verified {len(sums)} extracted files', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('operation', choices=['pack', 'check'])
    parser.add_argument('path', type=Path)
    args = parser.parse_args()
    dest = args.path.absolute()
    if args.operation == 'pack':
        pack(dest)
    elif dest.is_dir():
        check_dir(dest)
    else:
        check_zip(dest)
