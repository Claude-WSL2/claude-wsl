from pathlib import Path
import runpy

runpy.run_path(str(Path(__file__).resolve().parents[2] / 'modules/program-update/tests/test-update-history.py'), run_name='__main__')
