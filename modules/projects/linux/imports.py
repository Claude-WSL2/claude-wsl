import re, shutil, sys
from pathlib import Path
root = Path.home() / 'Downloads/Imports'
chosen = sys.argv[1:]
for batch in sorted(root.iterdir()) if root.is_dir() else []:
    # Only published batches, never a receiver's .<batch>.partial or unrelated folders.
    if not re.fullmatch(r'[0-9]{8}-[0-9]{6}-[0-9a-f]+', batch.name):
        continue
    if batch.is_symlink() or not batch.is_dir():
        continue
    if chosen:
        if batch.name in chosen:
            shutil.rmtree(batch)
        continue
    size = sum(f.lstat().st_size for f in batch.rglob('*') if f.is_file() and not f.is_symlink())
    print(batch.name, f'{size / 1048576:.1f} MB', '、'.join(sorted(p.name for p in batch.iterdir())[:5]), sep='\t')
