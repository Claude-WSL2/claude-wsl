"""Run the mount prompts in Windows PowerShell 5.1 with a simulated picker and WSL."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]


def adapt(path, start, end, replacement):
    text = path.read_text('utf-8-sig')
    first = text.index(start)
    last = text.index(end, first)
    path.write_bytes((text[:first] + replacement + text[last:]).encode('utf-8-sig'))


with tempfile.TemporaryDirectory(prefix='项目 挂载 ') as tmp:
    base = Path(tmp).resolve(strict=True)
    install = base / 'Claude-WSL/app'
    (install / 'outputs').mkdir(parents=True)
    shutil.copy(root / 'outputs/Native-Process.ps1', install / 'outputs')
    for part in ('windows', 'linux'):
        shutil.copytree(root / 'modules/projects' / part, install / 'modules/projects' / part)
    script = install / 'modules/projects/windows/Mount-Project.ps1'
    # Windows temporary directories are below AppData, which the real rule rejects.
    adapt(script, 'AppData|', 'ProgramData', '')
    adapt(script, 'function Invoke-MountGuest', '# Return why', """function Invoke-MountGuest($Operation, $Data = @{}) {
    if ($Operation -eq 'check' -and $Data.path -like '*taken') { throw 'SAME-NAME' }
    [IO.File]::AppendAllText($env:TEST_LOG, "$Operation|$($Data.path)|$($Data.write)|$($Data.auto)|$([bool]$Data.identity)`n")
}

""")
    adapt(script, '    Add-Type -AssemblyName', "    $picker.Description", """    $picker = New-Object psobject -Property @{SelectedPath=''; Description=''; ShowNewFolderButton=$false}
    $script:choices = New-Object Collections.Queue (,$env:TEST_CHOICES.Split('|'))
    $picker | Add-Member ScriptMethod ShowDialog { if (!$script:choices.Count) { 'Cancel'; return }; $this.SelectedPath = $script:choices.Dequeue(); 'OK' }
    $picker | Add-Member ScriptMethod Dispose { }
""")
    # Without a BOM the output would follow the OEM code page of the runner.
    adapt(script, "$env:WSL_UTF8", "$env:WSL_UTF8", '[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)\n')
    project = base / 'src/windows/demo'
    project.mkdir(parents=True)
    taken = base / 'taken'
    taken.mkdir()
    log = base / 'calls'

    def run(choices, answer, code=0):
        log.write_bytes(b'')
        result = subprocess.run(['powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', script,
                                 '-Action', 'Mount'], input=answer, capture_output=True, timeout=60,
                                env=dict(os.environ, TEST_LOG=str(log), TEST_CHOICES='|'.join(map(str, choices))))
        text = result.stdout.decode('utf-8')
        assert result.returncode == code, (text, result.stderr)
        return text, log.read_text('utf-8').splitlines()

    # Each rejected choice explains itself and returns to the picker before any other question.
    drive = base.drive
    rejected = [(drive + '\\', '整个磁盘'), (r'\\server\share\demo', '整个磁盘或网络'), (base / 'a,b', '逗号或分号'),
                (install.parent, '包含 Claude-WSL 程序'), (install, '包含 Claude-WSL 程序'), (install / 'outputs', '程序目录外面'),
                (Path.home(), '整个用户目录'), (drive + r'\Users', '整个用户目录'),
                (drive + r'\Windows\System32', '路径中的 Windows'), (base / '.ssh/keys', '路径中的 .ssh'),
                (drive + r'\Program Files (x86)\demo', '路径中的 Program Files (x86)'),
                (base / 'missing', '无法打开'), (taken, 'SAME-NAME')]
    text, calls = run([path for path, _ in rejected] + [project], b'\r\n' * len(rejected) + b'RW\r\ny\r\ny\r\n')
    reasons = [line for line in text.splitlines() if '不能共享这个目录' in line]
    assert len(reasons) == len(rejected), text
    for (path, expected), line in zip(rejected, reasons):
        assert expected in line, (path, line)
    assert calls == [f'check|{project}|False|False|True', f'add|{project}|True|True|True'], calls
    assert '读写模式共享，启动时恢复：是' in text and '已挂载到 ~/projects/demo' in text

    # Quitting, closing the picker or declining authorizes nothing.
    text, calls = run([install], b'q\r\n')
    assert not calls and '已取消' in text
    text, calls = run([install], b'\r\n')
    assert not calls and '已取消' in text
    text, calls = run([project], b'\r\n\r\nn\r\n')
    assert [call.split('|')[0] for call in calls] == ['check'] and '只读模式' in text
    print('ok   Windows project mount checks, retry and cancellation')
