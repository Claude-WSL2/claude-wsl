"""Offline, unprivileged inventory of Claude-WSL import batches."""
import os, re, stat, json, sys, hashlib
from contextlib import contextmanager
from pathlib import Path

BATCH = re.compile('[0-9]{8}-[0-9]{6}-(?:[0-9a-f]{8}|[0-9a-f]{32})')
@contextmanager
def directory(parent, name):
    fd = os.open(name, os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY, dir_fd=parent)
    try:
        if os.fstat(fd).st_uid != os.getuid():
            raise PermissionError()
        yield fd
    finally:
        os.close(fd)

def inventory(root, selected, purge=False):
    entries = []
    def scan(fd, parts):
        if len(parts)>24:
            raise ValueError()
        for name in sorted(os.listdir(fd)):
            info = os.stat(name, dir_fd=fd, follow_symlinks=False)
            if info.st_uid != os.getuid() or info.st_dev != os.fstat(root).st_dev:
                continue
            path = parts+[name]
            if stat.S_ISDIR(info.st_mode):
                with directory(fd,name) as sub:
                    scan(sub,path)
            elif stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
                record = [path,info.st_dev,info.st_ino,info.st_size,info.st_ctime_ns]
                key = hashlib.sha256(json.dumps(record).encode()).hexdigest()
                entries.append(dict(id=key,path='/'.join(path),size=info.st_size,batch=parts[0]))
                if key in selected and purge:
                    check = os.stat(name,dir_fd=fd,follow_symlinks=False)
                    if check.st_ctime_ns!=info.st_ctime_ns or not os.path.samestat(check,info):
                        raise ValueError()
                    os.unlink(name,dir_fd=fd)
                if len(entries)>20000:
                    raise ValueError()
    for batch in sorted(os.listdir(root),reverse=True):
        if BATCH.fullmatch(batch) and stat.S_ISDIR(os.stat(batch,dir_fd=root,follow_symlinks=False).st_mode):
            with directory(root,batch) as sub:
                scan(sub,[batch])
    return entries

def busy():
    for p in Path('/proc').glob('[0-9]*'):
        try:
            if p.stat().st_uid == os.getuid() and (p/'comm').read_text().strip().startswith('claude-desktop'):
                return True
        except FileNotFoundError:
            pass
    return False

def main():
    assert os.getuid()!=0
    request=json.load(sys.stdin)
    selected=set(request.get('ids',[]))
    from contextlib import ExitStack
    with ExitStack() as stack:
        home=stack.enter_context(directory(None,'/home/claude'))
        try:
            down=stack.enter_context(directory(home,'Downloads'))
            root=stack.enter_context(directory(down,'Imports'))
        except FileNotFoundError:
            if selected:
                raise
            print(json.dumps(dict(rows=[],busy=busy())))
            return
        rows=inventory(root,selected)
        if selected:
            if request.get('confirmed') is not True or not selected <= {r['id'] for r in rows} or busy():
                raise PermissionError()
            inventory(root,selected,True)
            rows=inventory(root,set())
        print(json.dumps(dict(rows=rows,busy=busy())))

if __name__=='__main__':
    main()
