"""Framed file exchange between the Windows dialogs and the private portal."""
import base64
import hashlib
import io
import os
from pathlib import Path
import re
import stat

# The portal injects `files`, the receiver's primitives, so both use one batch format.
require = files['require']


def record(source):
    raw = source.readline(65540)
    require(raw.endswith(b'\n'))
    return raw.removeprefix(b'\xef\xbb\xbf').rstrip(b'\r\n')


class Cancelled(Exception):
    pass


class Upload(io.RawIOBase):
    """Decode bounded frames so a failed batch can be discarded up to its terminator."""
    def __init__(self, source):
        self.source = source
        self.pending = b''
        self.ended = False

    def readable(self):
        return True

    def readinto(self, buf):
        if not self.pending and not self.ended:
            data = record(self.source)
            if data in (b'.', b'!'):
                self.ended = True
                if data == b'!':
                    raise Cancelled()
            else:
                require(data)
                self.pending = base64.b64decode(data, validate=True)
        n = min(len(buf), len(self.pending))
        buf[:n] = self.pending[:n]
        self.pending = self.pending[n:]
        return n

    def discard(self):
        while not self.ended:
            self.ended = record(self.source) in (b'.', b'!')


def mounted_projects():
    # Only advertise mounts visible in this application's private namespace.
    for line in Path('/proc/self/mountinfo').read_text().splitlines():
        fields = line.split()
        if re.fullmatch('/run/claude-projects/[a-f0-9]{32}', fields[4]):
            index = fields.index('-')
            if fields[index + 1] == '9p':
                source = re.sub(r'\\([0-7]{3})', lambda m: chr(int(m[1], 8)), fields[index + 2])
                yield source, Path(fields[4])


def receive(source, home, active, projects=()):
    upload = Upload(source)
    try:
        if projects:
            first = record(source)
            if first.startswith(b'project '):
                index = int(first[8:])
                require(0 <= index < len(projects) and active())
                return [projects[index][1]]
            if first in (b'.', b'!'):
                upload.ended = True
                raise Cancelled()
            upload.pending = base64.b64decode(first, validate=True)
        with io.BufferedReader(upload) as stream:
            version, batch, action, count = files['line'](stream, first=True).split()
            require(version == files['VERSION'] and action == 'copy')
            return files['store'](stream, home, 'imports', batch, int(count),
                                  lambda: stream.read(1) == b'' and active())
    finally:
        upload.discard()


def transmit(path, output):
    # Never read through a link or publish an incomplete/changing download.
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as stream:
        before = os.fstat(stream.fileno())
        require(stat.S_ISREG(before.st_mode) and before.st_uid == os.getuid() and before.st_nlink == 1)
        digest = hashlib.sha256()
        while data := stream.read(49152):
            digest.update(data)
            output.write(base64.b64encode(data) + b'\n')
        after = os.fstat(stream.fileno())
        require(before.st_ctime_ns == after.st_ctime_ns and stream.tell() == before.st_size and
                os.path.samestat(after, path.lstat()))
        output.write(b'end %d %s\n' % (before.st_size, base64.b64encode(digest.digest())))
        output.flush()
