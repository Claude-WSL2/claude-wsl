"""Compatibility entry for the private graphical file paste test."""
from pathlib import Path
import runpy

if __name__ == '__main__':
    test = Path(__file__).resolve().parents[2] / 'modules/file-paste/tests/test-xfce-file-paste.py'
    runpy.run_path(str(test), run_name='__main__')
