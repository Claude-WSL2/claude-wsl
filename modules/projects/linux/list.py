from pathlib import Path
found = [p for p in (Path.home() / 'projects').iterdir() if p.is_dir() and not p.is_symlink() and not p.name.startswith('.')]
for p in sorted(found, key=lambda p: -p.stat().st_mtime):
    print(p.name)
