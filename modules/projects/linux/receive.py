import base64, os, shutil, subprocess, sys
from pathlib import Path
batch, mode = sys.argv[1:3]
if not batch or any(c not in '0123456789abcdef-' for c in batch):
    raise SystemExit('Invalid batch')
root = Path.home() / ('projects' if mode == 'project' else 'Downloads/Imports')
if mode == 'project':
    project = base64.b64decode(sys.argv[3], validate=True).decode('utf-8')
    if project in ('', '.', '..') or '/' in project or os.path.lexists(root / project):
        raise SystemExit('projects 里已经有同名项目：' + project + '。请先改名或移走。')
root.mkdir(mode=0o700, parents=True, exist_ok=True)
if root.resolve() != root:
    raise SystemExit('The import directory must not be a symbolic link')
staging = root / ('.' + batch + '.partial')
staging.mkdir(mode=0o700)
stream = sys.stdin.buffer
windows_text, repositories, converted = [], [], []
def after(path):
    # Windows stores no permission to run, and a script with Windows line endings cannot run here.
    inner = path.relative_to(staging).parts
    if '.git' in inner:
        if inner[-2:] == ('.git', 'config'):
            repositories.append(path.parent.parent)
        return
    with path.open('rb') as file:
        head = file.read(8192)
    if head.startswith(b'#!'):
        path.chmod(0o700)
        if mode != 'files' and head.split(b'\n', 1)[0].endswith(b'\r') and path.stat().st_size < 10 << 20:
            path.write_bytes(path.read_bytes().replace(b'\r\n', b'\n'))
            converted.append(path)
            return
    if b'\r\n' in head and b'\0' not in head:
        windows_text.append(path)
def target(encoded):
    parts = base64.b64decode(encoded, validate=True).decode('utf-8').split('/')
    if any(p in ('', '.', '..') or chr(0) in p or chr(92) in p for p in parts):
        raise ValueError('Unsafe path')
    path = staging.joinpath(*parts)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    return path
try:
    while True:
        kind, *fields = stream.readline().decode('ascii').split()
        if kind == 'E':
            break
        if kind == 'D':
            target(fields[0]).mkdir(mode=0o700, exist_ok=True)
            continue
        remaining = int(fields[0])
        path = target(fields[1])
        with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as output:
            while remaining:
                data = stream.read(min(remaining, 1 << 20))
                if not data:
                    raise ValueError('Transfer interrupted')
                output.write(data)
                remaining -= len(data)
        after(path)
    def git(repository, *arguments):
        # A copied repository can name programs in its settings. None of them may start.
        return subprocess.run(['/usr/bin/git', '-c', 'core.fsmonitor=false', '-c', 'core.hooksPath=/dev/null',
                               '-C', str(repository), *arguments], check=True, capture_output=True, text=True).stdout
    crlf = 0
    for repository in repositories:
        # The index holds Unix line endings and permissions, so compare the files that way.
        settings = {'core.fileMode': 'false'}
        if any(repository in path.parents for path in windows_text):
            settings['core.autocrlf'] = 'input'
            crlf += 1
        for name, value in settings.items():
            git(repository, 'config', name, value)
        for path in converted:
            if repository not in path.parents:
                continue
            # git trusts the recorded size, so an unchanged script needs a fresh entry.
            name = str(path.relative_to(repository))
            entry = git(repository, 'ls-files', '-s', '--', ':(literal)' + name).split()
            if entry and entry[1] == git(repository, 'hash-object', '--no-filters', '--', name).strip():
                git(repository, 'update-index', '--cacheinfo', f'{entry[0]},{entry[1]},{name}')
    tops = sorted(path.name for path in staging.iterdir())
    if mode == 'project':
        pointer = staging / project / '.git'
        linked = False
        if pointer.is_file():
            with pointer.open('rb') as file:
                linked = file.read(8) == b'gitdir: '
            if linked:
                pointer.unlink()
        os.rename(staging / project, root / project)
        staging.rmdir()
        print('P', root / project)
        if linked:
            print('N', '项目的 .git 指向外部仓库，只导入了工作区文件，Git 历史和分支不可用。请先导入主仓库，再在 WSL 内用 git worktree add 创建工作树。')
    else:
        os.rename(staging, root / batch)
        for name in tops:
            print('P', root / batch / name)
    if converted:
        print('N', f'{len(converted)} 个脚本已改成 Linux 换行符，可以直接运行。')
    if crlf:
        print('N', '仓库里的文件是 Windows 换行符，已设置 git（core.autocrlf=input），不会显示成修改。')
except BaseException:
    shutil.rmtree(staging, ignore_errors=True)
    raise
