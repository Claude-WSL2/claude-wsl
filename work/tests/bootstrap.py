"""Build or verify the Windows x64 bootstrap ZIP against the checked-out commit."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'work/rebuild'))
from package import digest_stream, relative
from rebuild import hashfile

LOCK = 'outputs/bootstrap.json'
INDEX = 'runtime/bootstrap/sha256.json'
NOTE = r'panel/updates/\d{4}-\d\d-\d\d-(?:[01]\d|2[0-3])[0-5]\d[0-5]\d-[a-z0-9]+(?:-[a-z0-9]+)*\.json'


def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT)


def unique(names):
    seen = set()
    for name in names:
        for part in relative(name).split('/'):
            if (not re.fullmatch('[a-zA-Z0-9_.+-]+', part) or part.endswith('.')
                    or re.fullmatch(r'(?i)(con|prn|aux|nul|com\d|lpt\d)(\..*)?', part)):
                raise ValueError('Unsafe Windows name: ' + name)
        key = name.lower()
        if key in seen:
            raise ValueError('Duplicate path: ' + name)
        seen.add(key)
    for name in seen:
        parts = name.split('/')
        if any('/'.join(parts[:i]) in seen for i in range(1, len(parts))):
            raise ValueError('File used as directory: ' + name)


def regular(entry):
    if (entry.orig_filename != entry.filename or entry.external_attr & 0x410
            or stat.S_IFMT(entry.external_attr >> 16) not in (0, stat.S_IFREG)):
        raise ValueError('Invalid ZIP entry: ' + entry.filename)


def committed():
    sha, date = git('show', '-s', '--format=%H %cs', 'HEAD').decode().strip().split()
    tree = {}
    for row in git('ls-tree', '-rz', sha).split(b'\0')[:-1]:
        info, name = row.split(b'\t', 1)
        tree[name.decode()] = info.split()[0]
    with zipfile.ZipFile(io.BytesIO(git('archive', '--format=zip', sha))) as archive:
        names = archive.read('outputs/program-files.list').decode().splitlines()
        names += [n for n in tree if re.fullmatch(NOTE, n)]
        unique(names)
        exported = [n for n in archive.namelist() if not n.endswith('/')]
        unique(exported)
        if set(names) != set(exported):
            raise ValueError('Program list differs from git archive')
        files = {}
        for name in sorted(names):
            if tree[name] not in (b'100644', b'100755'):
                raise ValueError('Expected committed regular file: ' + name)
            data = archive.read(name)
            if name.endswith('.cmd'):
                data = data.replace(b'\r\n', b'\n').replace(b'\n', b'\r\n')
            files[name] = data
    if files['version.txt'] != f'{sha} {date}\n'.encode() or not files['LICENSE'].strip():
        raise ValueError('Bad release version or license')
    return files


def payload(files):
    lock = json.loads(files[LOCK])
    node, proxy = lock['node'], lock['mihomo']
    # Target -> (media filename, optional ZIP member, expected SHA-256).
    prefix = 'node-v' + node['version'] + '-win-x64/'
    items = {
        'runtime/node/node.exe': (node['file'], prefix + 'node.exe', node['exeSha256']),
        'runtime/node/LICENSE': (node['file'], prefix + 'LICENSE', node['licenseSha256']),
        'runtime/proxy/mihomo.exe': (proxy['file'], 'mihomo-windows-amd64-compatible.exe', proxy['exeSha256']),
        'runtime/bootstrap/mihomo-LICENSE': ('mihomo-LICENSE', None, proxy['licenseSha256']),
        'runtime/bootstrap/WSL-LICENSE': ('WSL-LICENSE', None, lock['wsl']['licenseSha256']),
        'runtime/bootstrap/sources.json': (None, None, hashlib.sha256(files[LOCK]).hexdigest()),
    }
    for key in ('wsl', 'webview2'):
        row = lock[key]
        items['runtime/bootstrap/' + row['file']] = (row['file'], None, row['sha256'])
    unique([*files, *items, INDEX])
    unique([row['file'] for row in lock.values()] + ['mihomo-LICENSE', 'WSL-LICENSE'])
    if any('/' in row['file'] for row in lock.values()):
        raise ValueError('Expected flat input directory')
    return items


def expected(files):
    sums = {name: hashlib.sha256(data).hexdigest() for name, data in files.items()}
    sums.update({name: item[2] for name, item in payload(files).items()})
    return sums


def index(sums):
    return (json.dumps(sums, sort_keys=True, indent=2) + '\n').encode()


def verify(path, sums):
    with zipfile.ZipFile(path) as z:
        unique(z.namelist())
        if set(z.namelist()) != set(sums) | {INDEX}:
            raise ValueError('Unexpected ZIP contents')
        for entry in z.infolist():
            regular(entry)
            if entry.compress_type != zipfile.ZIP_STORED or entry.extra:
                raise ValueError('Unexpected ZIP metadata')
            with z.open(entry) as src:
                sha = digest_stream(src)
            wanted = hashlib.sha256(index(sums)).hexdigest() if entry.filename == INDEX else sums[entry.filename]
            if sha != wanted:
                raise ValueError('Checksum mismatch: ' + entry.filename)


def plain(path):
    info = path.lstat()
    if stat.S_ISLNK(info.st_mode) or getattr(info, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
        raise ValueError('Linked input: ' + str(path))


def build(path, media, files):
    for directory in (media.absolute(), *media.absolute().parents):
        plain(directory)
    items = payload(files)
    sums = expected(files)
    with zipfile.ZipFile(path, 'x') as out:
        for name, data in files.items():
            out.writestr(zipfile.ZipInfo(name), data)
        for key in ('node', 'mihomo'):
            row = json.loads(files[LOCK])[key]
            source = media / row['file']
            plain(source)
            data = source.read_bytes()
            if hashlib.sha256(data).hexdigest() != row['sha256']:
                raise ValueError('Bad original: ' + row['file'])
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                for name, (filename, member, sha) in items.items():
                    if filename != row['file']:
                        continue
                    if z.namelist().count(member) != 1:
                        raise ValueError('Missing or duplicate: ' + member)
                    regular(z.getinfo(member))
                    with z.open(member) as src, out.open(zipfile.ZipInfo(name), 'w') as dst:
                        if digest_stream(src, dst) != sha:
                            raise ValueError('Bad member: ' + member)
        for name, (filename, member, sha) in items.items():
            if member:
                continue
            if not filename:
                out.writestr(zipfile.ZipInfo(name), files[LOCK])
                continue
            source = media / filename
            plain(source)
            with source.open('rb') as src, out.open(zipfile.ZipInfo(name), 'w') as dst:
                if digest_stream(src, dst) != sha:
                    raise ValueError('Bad original: ' + filename)
        out.writestr(zipfile.ZipInfo(INDEX), index(sums))
    verify(path, sums)


def run(target, media=None):
    files = committed()
    side = target.with_name(target.name + '.sha256')
    if media is None:
        plain(target)
        plain(side)
        sha = hashfile(target)
        if side.read_bytes() != f'{sha}  {target.name}\n'.encode():
            raise ValueError('External checksum mismatch')
        verify(target, expected(files))
    else:
        target.parent.mkdir(parents=True, exist_ok=True)
        if os.path.lexists(target) or os.path.lexists(side):
            raise FileExistsError('Choose a new ZIP name')
        with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
            archive, checksum = Path(tmp) / 'package', Path(tmp) / 'checksum'
            build(archive, media, files)
            sha = hashfile(archive)
            checksum.write_bytes(f'{sha}  {target.name}\n'.encode())
            # Same-volume hard links publish complete files only, never replacing old output.
            os.link(archive, target)
            try:
                os.link(checksum, side)
            except OSError:
                target.unlink()
                raise
    print(files['version.txt'].decode().strip(), target, sha)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('zip', type=Path)
    parser.add_argument('--inputs', type=Path, help='Build from local originals. Omit to verify.')
    args = parser.parse_args()
    run(args.zip, args.inputs)
