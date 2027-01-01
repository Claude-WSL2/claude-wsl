"""python3 modules/egress/tests/test-status-line.py: Claude Code's status line and its setting, without a guard or WSL."""
import json, runpy, subprocess, sys, tempfile, time
from pathlib import Path

root = Path(__file__).resolve().parents[3]
runpy.run_path(str(root / 'modules/claude-code/tests/test_settings.py'), run_name='__main__')

with tempfile.TemporaryDirectory() as temp:
    temp = Path(temp)
    script = temp / 'line'
    source = (root / 'modules/egress/linux/claude-egress-line').read_text('utf-8')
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
