import base64, os, sys, zipfile
from pathlib import Path
root = Path.home() / 'projects'
name = base64.b64decode(sys.argv[1]).decode('utf-8')
if name in ('', '.', '..') or '/' in name or (root / name).is_symlink() or not (root / name).is_dir():
    raise SystemExit('没有找到项目：' + name)
generated = {'node_modules', '.venv', 'venv', '__pycache__', '.gradle', '.next', '.nuxt', '.turbo', '.pytest_cache'}
omitted, links = [], []
def scan_error(error):
    raise SystemExit(f'无法读取目录 {error.filename}：{error.strerror}')

with zipfile.ZipFile(sys.stdout.buffer, 'w', zipfile.ZIP_DEFLATED, compresslevel=1, strict_timestamps=False) as archive:
    for folder, folders, files in os.walk(root / name, onerror=scan_error):
        here = Path(folder)
        for entry in list(folders):
            path = here / entry
            if path.is_symlink() or entry in generated:
                folders.remove(entry)
                (links if path.is_symlink() else omitted).append(str(path.relative_to(root)))
        if not folders and not files:
            archive.write(here, here.relative_to(root))
        for entry in files:
            path = here / entry
            if path.is_symlink() or not path.is_file():
                links.append(str(path.relative_to(root)))
            else:
                archive.write(path, path.relative_to(root))
for title, paths in (('没有导出可重新生成的目录', omitted), ('没有导出链接', links)):
    if paths:
        print(f'{title}（{len(paths)} 个）：' + '、'.join(paths[:10]), file=sys.stderr)
