"""Binary batch receiver. Callers supply target checks and delivery callbacks."""
import base64
import ctypes
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import tempfile

BLOCK = 1024 * 1024
VERSION = 'file-paste-1'
BATCH = re.compile(r'[0-9]{8}-[0-9]{6}-[0-9a-f]{32}')


def require(ok, message='Invalid paste request'):
    if not ok:
        raise ValueError(message)


def message(**payload):
    print(json.dumps(payload, ensure_ascii=True, separators=(',', ':')), flush=True)


def line(stream, first=False):
    data = stream.readline(16385)
    if first:
        # .NET Framework can emit a preamble when it creates StandardInput.
        data = data.removeprefix(b'\xef\xbb\xbf')
    require(data.endswith(b'\n') and len(data) <= 16384, 'Missing or oversized paste record')
    return data[:-1].decode('ascii')


def relative(encoded):
    name = base64.b64decode(encoded, validate=True).decode('utf-8')
    parts = name.split('/')
    require(all(p not in ('', '.', '..') and len(p.encode()) <= 255 for p in parts))
    require(not re.search(r'[\x00-\x1f\x7f\\]', name))
    return name


def sync_dir(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def private_folder(home, *parts):
    path = home
    for part in parts:
        child = path / part
        try:
            child.mkdir(mode=0o700)
            sync_dir(path)
        except FileExistsError:
            pass
        info = child.lstat()
        require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid()
                and not info.st_mode & 0o022, 'Unsafe paste directory')
        path = child
    return path


def publish(source, target):
    # Never replace an existing file, including an empty directory or dangling link.
    rename = ctypes.CDLL(None, use_errno=True).renameat2
    if rename(-100, os.fsencode(source), -100, os.fsencode(target), 1):
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))


def unique(path):
    if not os.path.lexists(path):
        return path
    for n in range(2, 10002):
        candidate = path.with_name(f'{path.stem} ({n}){path.suffix}')
        if not os.path.lexists(candidate):
            return candidate
    raise FileExistsError('Too many name conflicts')


def digest(path):
    h = hashlib.sha256()
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as f:
        require(stat.S_ISREG(os.fstat(f.fileno()).st_mode))
        for chunk in iter(lambda: f.read(BLOCK), b''):
            h.update(chunk)
    return h.hexdigest()


def receive(stream, stage, count):
    # Top-level items have numeric IDs so equal names from different parents
    # stay distinct. Only parents created by earlier records may be used.
    require(0 < count <= 100000)
    roots, names, folders, files = [], [], set(), {}
    while True:
        record = line(stream)
        if record == 'E':
            break
        kind, index, size, encoded = record.split(' ')
        index, size = int(index), int(size)
        require(kind in ('D', 'F') and 0 <= size <= 2**63 - 1)
        name = relative(encoded)
        if '/' not in name:
            require(index == len(roots) < count)
            roots.append(unique(stage / name))
            names.append(name)
        require(0 <= index < len(roots))
        path = roots[index]
        if '/' in name:
            top, tail = name.split('/', 1)
            require(top == names[index])
            path = path / tail
            require(path.parent in folders)
        if kind == 'D':
            require(size == 0)
            path.mkdir(mode=0o700)
            folders.add(path)
            continue
        if size > shutil.disk_usage(stage).free:
            raise OSError(28, 'Not enough space')
        h = hashlib.sha256()
        with path.open('xb') as f:
            while size:
                chunk = stream.read(min(size, BLOCK))
                require(chunk, 'Interrupted transfer')
                size -= len(chunk)
                h.update(chunk)
                f.write(chunk)
            f.flush()
            os.fsync(f.fileno())
        require(line(stream) == 'H ' + h.hexdigest(), 'Content mismatch')
        files[path] = h.hexdigest()
    require(len(roots) == count)
    for path in sorted(folders, key=lambda p: -len(p.parts)):
        sync_dir(path)
    sync_dir(stage)
    return roots, folders, files, names


def verify(roots, folders, files):
    actual = set()
    for root in roots:
        pending = [root]
        while pending:
            path = pending.pop()
            actual.add(path)
            mode = path.lstat().st_mode
            if path in folders:
                require(stat.S_ISDIR(mode))
                pending.extend(path.iterdir())
            else:
                require(stat.S_ISREG(mode) and path in files and digest(path) == files[path],
                        'Published file changed')
    require(actual == folders.union(files), 'Published tree changed')


def store(stream, home, destination, batch, count, before_publish):
    require(BATCH.fullmatch(batch))
    direct = destination == 'desktop' or isinstance(destination, Path)
    if isinstance(destination, Path):
        parent = destination
        require(parent.is_relative_to(home) and parent.resolve(strict=True) == parent)
        info = parent.stat()
        require(info.st_uid == os.getuid() and not info.st_mode & 0o022)
    elif direct:
        parent = private_folder(home, 'Desktop')
    elif destination == 'saved':
        parent = private_folder(home, 'ClipboardFiles')
    else:
        require(destination == 'imports')
        parent = private_folder(home, 'Downloads', 'Imports')
    stage = Path(tempfile.mkdtemp(prefix='.' + batch + '-', dir=parent))
    stage_identity = stage.lstat()
    published = []
    try:
        roots, dirs, files, names = receive(stream, stage, count)
        require(before_publish(), 'Paste target changed')
        require(parent.resolve(strict=True) == parent and os.path.samestat(stage_identity, stage.lstat()))
        if direct:
            # Publish one top-level entry at a time; a failure leaves any
            # already published files untouched and never authorizes a move.
            for root, name in zip(roots, names):
                target = unique(parent / name)
                publish(root, target)
                published.append(target)
        else:
            final = parent / batch
            publish(stage, final)
            published = [final / root.name for root in roots]
        sync_dir(parent)
        mapping = dict(zip(roots, published))
        def result(path):
            top, *rest = path.relative_to(stage).parts
            return mapping[stage / top].joinpath(*rest)
        verify(published, {result(d) for d in dirs}, {result(p): h for p, h in files.items()})
        return published
    except BaseException:
        if published:
            message(status='partial', paths=[str(p) for p in published])
        raise
    finally:
        if stage.exists() and os.path.samestat(stage_identity, stage.lstat()):
            shutil.rmtree(stage, ignore_errors=True)


def exchange(stream, home, target, current, deliver, folder=None, current_folder=None, expected=None):
    version, batch, action, count = line(stream, first=True).split(' ')
    if expected is not None:
        require(action == 'copy' and (batch, int(count)) == expected)
    require(version == VERSION and action in ('copy', 'cut') and current())
    destination = 'desktop' if target == 'desktop' else ('saved' if action == 'cut' else 'imports')
    def publish_allowed():
        message(status='staged', id=batch)
        if line(stream) != 'publish ' + batch or not current():
            return False
        if folder:
            return current_folder() == folder
        return True
    paths = store(stream, home, folder or destination, batch, int(count), publish_allowed)
    message(status='stored', id=batch, paths=[str(p) for p in paths])
    require(line(stream) == 'deliver ' + batch and current(), 'Target changed after saving')
    if target not in ('desktop', 'manager'):
        deliver(paths)
    message(status='delivered', id=batch, target=target)
