"""python3 -B modules/claude-code/tests/test_settings.py: the released settings and their update. Changes nothing."""
import json, sys
from pathlib import Path

root = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(root / 'work/rebuild/guest'))
sys.dont_write_bytecode = True
import deploy

release = (root / 'modules/claude-code/linux/settings.json').read_bytes()
line = json.loads(release)['statusLine']
assert line['refreshInterval'] == 5
OURS = line['command']


def refreshed(text):
    result = deploy.with_refresh(text if isinstance(text, bytes) else text.encode(), release)
    return result and result.decode()


old = release.decode().replace(',\n    "refreshInterval": 5', '')
assert refreshed(old) == release.decode()
mine = old.replace('\n}\n', ',\n  "model": "opus",\n  "备注": "a\\u00e9",   "n": 1.50\n}\n')
assert refreshed(mine) == mine.replace(OURS + '"', OURS + '",\n    "refreshInterval": 5')
assert refreshed(mine.replace('\n', '\r\n')) == refreshed(mine).replace('\n', '\r\n')
compact = json.dumps({'statusLine': {'command': OURS, 'type': 'command', 'padding': 0}}, separators=(',', ':'))
assert refreshed(compact) == compact.replace(OURS + '"', OURS + '","refreshInterval": 5')
hook = f'{{"hooks": {{"command": "{OURS}"}}, "statusLine": {{"type": "command", "command": "{OURS}"}}}}'
assert refreshed(hook) == hook[:-2] + ', "refreshInterval": 5}}'
print('ok   only the missing setting is added, every other byte stays')
for text in (mine.replace(OURS, '~/mine.sh'), mine.replace(OURS, OURS + ' | tr a b'), refreshed(mine),
             refreshed(mine).replace(': 5', ': 30'), '{"model": "opus"}', '{"statusLine": null}', '{"statusLine": "x"}',
             '[]', '', mine[:-3], '// note\n' + mine, '\ufeff' + mine, b'\xff\xfe{'):
    assert refreshed(text) is None, text
print('ok   own status lines, own intervals and unreadable files are left alone')
