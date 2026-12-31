"""Read from Windows over stdin, never from the shared project."""
import base64
import fcntl
import json
import os
from pathlib import Path, PureWindowsPath
import pwd
import subprocess
import sys
import uuid

STATE = Path('/var/lib/claude-projects')
ROOT = Path('/run/claude-projects')
PROJECTS = Path('/home/claude/projects')


def link(entry, remove=False, check=False):
    # Only the unprivileged account may touch paths below its home.
    child = os.fork()
    if child == 0:
        try:
            user = pwd.getpwnam('claude')
            os.setgroups([])
            os.setgid(user.pw_gid)
            os.setuid(user.pw_uid)
            if PROJECTS.resolve(strict=True) != PROJECTS:
                raise ValueError()
            os.chdir(PROJECTS)
            name = PureWindowsPath(entry['path']).name
            if check:
                os._exit(2 if os.path.lexists(name) else 0)
            target = ROOT / entry['id']
            if not os.path.lexists(name):
                if not remove:
                    os.symlink(target, name)
            elif Path(name).is_symlink() and Path(name).readlink() == target:
                if remove:
                    os.unlink(name)
            elif not remove:
                os._exit(2)
        except Exception:
            os._exit(1)
        os._exit(0)
    status = os.waitstatus_to_exitcode(os.waitpid(child, 0)[1])
    if status == 2:
        raise SystemExit('~/projects 里已有同名项目。请先给其中一个改名。')
    if status:
        raise SystemExit('无法访问 ~/projects。请检查它是否存在、是否为普通目录。')


def mounted(target):
    for line in Path('/proc/self/mountinfo').read_text().splitlines():
        fields = line.split()
        if fields[4] == str(target):
            return set(fields[5].split(','))
    return set()


def check_sessions(target):
    seen = {os.readlink('/proc/self/ns/mnt')}
    for proc in Path('/proc').glob('[0-9]*'):
        try:
            ns = os.readlink(proc / 'ns/mnt')
            if ns not in seen:
                if any(line.split()[4] == str(target) for line in
                       (proc / 'mountinfo').read_text().splitlines()):
                    raise SystemExit('仍有独立应用会话保留挂载。请关闭 Linux 应用后再取消，必要时先停止 Claude-WSL。')
                seen.add(ns)
        except (FileNotFoundError, ProcessLookupError):
            continue


def detach(target):
    if mounted(target):
        subprocess.run(['/bin/umount', '--', target], check=True)
    check_sessions(target)
    if target.exists():
        target.rmdir()


def save(entries):
    temp = STATE / 'pending'
    temp.write_text(json.dumps(entries))
    temp.replace(STATE / 'mounts.json')


def activate(entry):
    target = ROOT / entry['id']
    target.mkdir(exist_ok=True)
    mode = 'rw' if entry['write'] else 'ro'
    required = {mode, 'nosuid', 'nodev', 'noexec', 'nosymfollow'}
    uid = pwd.getpwnam('claude').pw_uid
    options = ','.join(sorted(required)) + f',uid={uid},umask=077'
    subprocess.run(['/bin/mount', '-t', 'drvfs', '-o', options, entry['path'], target], check=True)
    if not required <= mounted(target):
        raise SystemExit('系统未落实挂载权限，已拒绝共享。')
    link(entry)


def main(action, request):
    if action == 'list' and not STATE.exists():
        print('[]')
        return
    STATE.mkdir(mode=0o700, exist_ok=True)
    ROOT.mkdir(mode=0o711, exist_ok=True)
    ROOT.chmod(0o711)
    with (STATE / 'lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        change(action, request)


def change(action, request):
    file = STATE / 'mounts.json'
    entries = json.loads(file.read_text()) if file.exists() else []
    if action == 'list':
        print(json.dumps([dict(e, active=bool(mounted(ROOT / e['id']))) for e in entries]))
        return
    if action in ('check', 'add'):
        path = PureWindowsPath(request['path'])
        if not path.name or path.name.startswith('.') or not path.is_absolute():
            raise SystemExit('请选择名称不以点开头的本地项目子目录。')
        for old in entries:
            other = PureWindowsPath(old['path'])
            if (path.is_relative_to(other) or other.is_relative_to(path) or
                    path.name.casefold() == other.name.casefold() or old['identity'] == request['identity']):
                raise SystemExit(f'与已授权的 {other} 重叠或同名。请先在“取消挂载”中移除它。')
        if action == 'check':
            link(request, check=True)
            return
        entry = dict(request, id=uuid.uuid4().hex)
        save(entries + [entry])
    else:
        entry = next((e for e in entries if e['id'] == request['id']), None)
        if not entry:
            raise SystemExit('授权已变更，请刷新。')
        target = ROOT / entry['id']
        if action == 'remove':
            entry["auto"] = False
            save(entries)
            detach(target)
            link(entry, remove=True)
            save([e for e in entries if e != entry])
            return
        if action != 'restore' or not entry['auto'] or entry['identity'] != request['identity']:
            raise SystemExit('授权不匹配。')
        if mounted(target):
            return
    try:
        activate(entry)
    except BaseException:
        detach(ROOT / entry['id'])
        if action == 'add':
            save(entries)
        raise


if __name__ == '__main__':
    main(sys.argv[1], json.loads(base64.b64decode(sys.argv[2])))
