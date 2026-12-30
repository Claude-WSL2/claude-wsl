"""python3 work/tests/test-status-line.py: Claude Code's status line and its setting, without a guard or WSL."""
import json, subprocess, sys, tempfile, time
from pathlib import Path

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'work/rebuild/guest'))
sys.dont_write_bytecode = True
import deploy

release = (root / 'work/linux/settings.json').read_bytes()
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

with tempfile.TemporaryDirectory() as temp:
    temp = Path(temp)
    script = temp / 'line'
    source = (root / 'work/linux/claude-egress-line').read_text('utf-8')
    assert source.count('/run/claude-egress-guard/') == 2
    script.write_text(source.replace('/run/claude-egress-guard/', f'{temp}/'), 'utf-8')
    (temp / 'monitor').write_text('import time\ntime.sleep(60)\n')
    monitor = subprocess.Popen(['/usr/local/sbin/claude-egress-guard', 'monitor'], executable=sys.executable, cwd=temp)

    def shown(alive=True, age=1, checked=1, probes=(), **status):
        now = time.time()
        (temp / 'monitor.pid').write_text(str(monitor.pid if alive else 0))
        (temp / 'status.json').write_text(json.dumps({
            'expected_ip': '8.8.8.8', 'checked_at': now - checked, 'verified_at': now - age,
            'probes': [{'ip': ip, 'ok': ok} for ip, ok in probes], **status}))
        return subprocess.run([sys.executable, '-I', script], capture_output=True, text=True, encoding='utf-8', check=True).stdout

    try:
        time.sleep(0.5)
        good, wrong, silent = ('8.8.8.8', True), ('9.9.9.9', False), (None, False)
        assert shown(open=True, reason='verified', probes=[good]) == '固定 IP 正常\n'
        assert shown(open=True, reason='check_unanswered', age=9, probes=[silent]) == '固定 IP 正常\n'
        assert '正在重新核验' in shown(open=True, reason='verified', age=13, checked=13, probes=[good])
        # The network is closed 12 seconds after the last verified check, whatever was checked since.
        assert '出口守卫没有运行' in shown(alive=False, open=True, reason='verified', age=13, checked=13, probes=[good])
        assert '出口守卫没有运行' in shown(alive=False, open=True, reason='check_unanswered', age=13, probes=[silent])
        assert '出口 IP 不符' in shown(open=False, reason='exit_changed', probes=[wrong, wrong])
        assert '出口 IP 不符' in shown(open=False, reason='egress_check_failed', probes=[good, ('2001:db8::1', False)])
        assert '等待核验' in shown(open=False, reason='exit_changed', probes=[('9.9.9.9', True)])  # Seen before the change.
        assert '检测站点无响应' in shown(open=False, reason='egress_check_failed', probes=[silent, ('busy', False)])
        assert '手动断网' in shown(open=False, reason='manual_close', probes=[wrong])
    finally:
        monitor.kill()
        monitor.wait()
print('ok   the status line names a missing guard and a wrong exit')
