"""Compatibility entry for the reply observer test."""
from pathlib import Path
import runpy

if __name__ == '__main__':
    test = Path(__file__).resolve().parents[2] / 'modules/tray/tests/preview-attention.py'
    runpy.run_path(str(test), run_name='__main__')
