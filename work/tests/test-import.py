from pathlib import Path
import runpy

runpy.run_path(str(Path(__file__).resolve().parents[2] / 'modules/projects/tests/test-import.py'), run_name='__main__')
