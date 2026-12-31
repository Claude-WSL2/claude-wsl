"""Compatibility entry for the offline desktop lifecycle test."""
from pathlib import Path
import runpy

if __name__ == '__main__':
    test = Path(__file__).resolve().parents[2] / 'modules/desktop/tests/test-desktop-launch.py'
    runpy.run_path(str(test), run_name='__main__')
