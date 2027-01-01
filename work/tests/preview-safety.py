"""Attachment deletion guards and the notification protocol."""
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
for test in ('modules/projects/tests/test-preview-imports.py', 'modules/tray/tests/test-notify.py'):
    subprocess.run([sys.executable, '-B', str(ROOT / test)], check=True)
