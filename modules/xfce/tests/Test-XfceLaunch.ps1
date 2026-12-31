# What the Xfce launcher does and tells the user, with Windows, WSL and the message boxes simulated.
# Runs in Windows PowerShell 5.1 and in PowerShell 7 on Linux. Opens no window and starts no distribution.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).ProviderPath
$copy = Join-Path ([IO.Path]::GetTempPath()) ('xfce-launch-' + [Guid]::NewGuid().ToString('N'))
$work = Join-Path $copy 'outputs'
$engine = (Get-Process -Id $PID).Path
$utf8 = New-Object Text.UTF8Encoding($true)
$null = New-Item -ItemType Directory -Path $work
$source = [IO.File]::ReadAllText((Join-Path $root 'outputs/Start-Trial-Desktop.ps1'))
function Edit([string]$Old, [string]$New) {
    if (!$script:source.Contains($Old)) { throw "The launcher no longer contains: $Old" }
    $script:source = $script:source.Replace($Old, $New)
}
Edit '"$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"' '$env:XFCE_TEST_ENGINE'
Edit '$check = 60' '$check = 1'
Edit 'Local\ClaudeWSL-TrialDesktop-Launcher' ('xfce-launch-' + [Guid]::NewGuid().ToString('N'))
Edit "`$failureTitle = '桌面启动失败'" @'
$failureTitle = '桌面启动失败'
$test = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'case.json') -Raw -Encoding UTF8 | ConvertFrom-Json
# Start the simulated click interval after PowerShell has loaded.
if ($test.ClickedBefore -ge 0) {
    $stamp = Join-Path $PSScriptRoot 'trial-desktop-restored.txt'
    [IO.File]::WriteAllText($stamp, '')
    [IO.File]::SetLastWriteTimeUtc($stamp, [DateTime]::UtcNow.AddSeconds(-$test.ClickedBefore))
}
function Note([string]$Line) { [IO.File]::AppendAllText((Join-Path $PSScriptRoot 'calls.txt'), $Line + "`n") }
function Start-Sleep { }
function Get-DriveSpace([string]$Path) { if ($null -ne $test.FreeMB) { [pscustomobject]@{Name='C'; Free=$test.FreeMB * 1MB} } }
function Initialize-TrialWindow { }
function Show-TrialWindow([switch]$Initial) { if ($Initial) { [bool]$test.WindowAfterStart } else { [bool]$test.Window } }
function Show-TrialMessage([string]$Text, [string]$Title, [string]$Buttons = 'OK') { Note ("$Buttons $Title " + $Text.Replace("`n", ' ')); if ($Buttons -eq 'YesNo') { $test.Answer } else { 'OK' } }
function Invoke-TrialWsl([string[]]$Arguments) {
    if ($Arguments -contains '--list' -and $Arguments -notcontains '--running') { return [pscustomobject]@{Code=$(if ($test.Installed) { 0 } else { 1 }); Out=$test.Installed} }
    if ($Arguments -contains '--list') { return [pscustomobject]@{Code=[int]$test.ListExit; Out=$test.Running} }
    if ($Arguments -contains '/usr/bin/mkdir') { Note 'close'; $test.Token = ''; return [pscustomobject]@{Code=0; Out=''} }
    if ($test.Token -and !$test.Window) {
        # An invisible session has a token only while the first Run is waiting for Stop.
        $ready = Join-Path $PSScriptRoot 'ready'
        for ($i=0; $i -lt 200 -and ![IO.File]::Exists($ready); $i++) { [Threading.Thread]::Sleep(50) }
        if (![IO.File]::Exists($ready) -or [IO.File]::Exists((Join-Path $PSScriptRoot 'stopped'))) {
            return [pscustomobject]@{Code=1; Out=''}
        }
    }
    [pscustomobject]@{Code=$(if ($test.Token) { 0 } else { 1 }); Out="$($test.Token)`n"}
}
'@
[IO.File]::WriteAllText((Join-Path $work 'Start-Trial-Desktop.ps1'), $source, $utf8)
Copy-Item -LiteralPath (Join-Path $root 'outputs/Disk-Space.ps1') -Destination $work
$null = New-Item -ItemType Directory -Path (Join-Path $copy 'modules/xfce')
Copy-Item -LiteralPath (Join-Path $root 'modules/xfce/windows') -Destination (Join-Path $copy 'modules/xfce') -Recurse
[IO.File]::WriteAllText((Join-Path $work 'Check-WSLg-Display.ps1'), "'{}'", $utf8)
# The stages: Run waits for Stop when the case has no exit code for it.
[IO.File]::WriteAllText((Join-Path $work 'Start-Claude-WSL.ps1'), @'
param([string]$Mode, [string]$Command)
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$test = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'case.json') -Raw -Encoding UTF8 | ConvertFrom-Json
[IO.File]::AppendAllText((Join-Path $PSScriptRoot 'calls.txt'), "$Mode`n")
$stop = Join-Path $PSScriptRoot 'stopped'
if ($Mode -eq 'Stop') { [IO.File]::WriteAllText($stop, ''); exit 0 }
if ($Mode -eq 'Init') { if ($test.InitError) { [Console]::Error.WriteLine($test.InitError); exit 1 }; exit 0 }
if ($null -ne $test.Run) {
    if ($test.WindowAfterStart) { Start-Sleep -Milliseconds 900 }
    if ($test.RunError) { [Console]::Error.WriteLine($test.RunError) }
    exit $test.Run
}
if (Test-Path -LiteralPath $stop) { exit 0 }
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'ready'), '')
for ($i = 0; $i -lt 50; $i++) { if (Test-Path -LiteralPath $stop) { exit 1 }; Start-Sleep -Milliseconds 100 }
exit 9
'@, $utf8)
$env:XFCE_TEST_ENGINE = $engine
$token = 'a' * 32
$hidden = if ($env:OS -eq 'Windows_NT') { @{WindowStyle='Hidden'} } else { @{} }
function Test-Case([string]$Name, [hashtable]$Case, [int]$Exit, [string[]]$Calls, [string[]]$Contains = @(), [string[]]$Lacks = @(), [int]$ClickedBefore = -1) {
    foreach ($file in 'calls.txt', 'ready', 'stopped', 'trial-desktop-restored.txt') { $path = Join-Path $work $file; if (Test-Path -LiteralPath $path) { [IO.File]::Delete($path) } }
    $Case.ClickedBefore = $ClickedBefore
    [IO.File]::WriteAllText((Join-Path $work 'case.json'), ($Case | ConvertTo-Json), $utf8)
    $run = Start-Process -FilePath $engine -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $work 'Start-Trial-Desktop.ps1') + '"') -PassThru -Wait @hidden
    $path = Join-Path $work 'calls.txt'
    $text = if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllText($path) } else { '' }
    $made = @($text -split "`n" | Where-Object { $_ } | ForEach-Object { ($_ -split ' ')[0] })
    if ($run.ExitCode -ne $Exit) { throw "FAIL ${Name}: exit code $($run.ExitCode)`n$text" }
    if (($made -join ' ') -ne ($Calls -join ' ')) { throw "FAIL ${Name}: $($made -join ' ')`n$text" }
    foreach ($part in $Contains) { if (!$text.Contains($part)) { throw "FAIL ${Name}: no '$part' in`n$text" } }
    foreach ($part in $Lacks) { if ($text.Contains($part)) { throw "FAIL ${Name}: '$part' in`n$text" } }
    Write-Host "ok   $Name"
}
try {
    Test-Case 'opens and closes without a message' @{Run=0} 0 'Init', 'Run'
    $guard = "wsl: 检测到 localhost 代理配置，但未镜像到 WSL。`n网络已断开：网站看到的 IP 是 9.9.9.9，预期是 8.8.8.8。`n所在位置 C:\x\Start-Claude-WSL.ps1:161 字符: 36`n+     throw 'x'`n    + CategoryInfo : OperationStopped"
    Test-Case 'a failed network check says why' @{InitError=$guard} 1 'Init', 'Init', 'Init', 'OK' '网站看到的 IP 是 9.9.9.9', '详细记录' 'CategoryInfo', '所在位置', 'localhost'
    foreach ($entry in @(75, 'guiApplications'), @(76, '没有响应'), @(77, '中途退出'), @(78, '没有装完整'), @(79, '另一个桌面'), @(74, '运行中意外退出'), @(1, 'Run exit code 1')) {
        Test-Case "code $($entry[0]) is explained" @{Run=$entry[0]; Running='Claude-WSL'} 1 'Init', 'Run', 'OK' $entry[1]
    }
    Test-Case 'a found window is enough' @{Window=$true; Token=$token} 0 @()
    Test-Case 'a double click asks nothing' @{Window=$true; Token=$token} 0 @() -ClickedBefore 1
    Test-Case 'a second click asks, and No keeps the desktop' @{Window=$true; Token=$token; Answer='No'} 0 'YesNo' '点不动' -ClickedBefore 12
    Test-Case 'Yes closes it and opens a new one' @{Window=$true; Token=$token; Answer='Yes'; Run=0} 0 'YesNo', 'close', 'Init', 'Run' -ClickedBefore 12
    Test-Case 'a click much later asks nothing' @{Window=$true; Token=$token} 0 @() -ClickedBefore 300
    Test-Case 'a window without a desktop does not block a new one' @{Window=$true; Run=0} 0 'Init', 'Run'
    Test-Case 'no window: No leaves WSL alone' @{Token=$token; Answer='No'; Run=$null; Running='Claude-WSL'} 1 'Init', 'Run', 'YesNo', 'OK' '没有显示它的窗口'
    Test-Case 'no window: Yes restarts Claude-WSL once' @{Token=$token; Answer='Yes'} 0 'Init', 'Run', 'YesNo', 'Stop', 'Init', 'Run' '没有显示它的窗口'
    Test-Case 'stopping WSL is no failure' @{WindowAfterStart=$true; Run=1; Running='Ubuntu'} 0 'Init', 'Run'
    Test-Case 'stopping the only distribution is no failure either' @{WindowAfterStart=$true; Run=1; ListExit=1; Installed='Claude-WSL'} 0 'Init', 'Run'
    Test-Case 'a crash with an open window is one' @{WindowAfterStart=$true; Run=74; Running='Claude-WSL'} 1 'Init', 'Run', 'OK' '运行中意外退出'
    $closed = 'Xephyr exited unexpectedly after ready: exit code 1'
    Test-Case 'closing the Xephyr window is quiet' @{WindowAfterStart=$true; Run=74; RunError=$closed; Running='Claude-WSL'} 0 'Init', 'Run'
    $log = Get-Content -LiteralPath (Join-Path $work 'trial-desktop-last-log.txt') -Encoding UTF8
    $lines = Get-Content -LiteralPath $log -Encoding UTF8
    if ($lines -notcontains $closed -or $lines -notcontains 'Run exit code 74') { throw 'Missing original window close diagnostics' }
    Test-Case 'the same Xephyr message after WSLg failed is reported' @{WindowAfterStart=$true; Run=77; RunError=$closed; Running='Claude-WSL'} 1 'Init', 'Run', 'OK' '中途退出'
    Test-Case 'a failed WSL query does not hide a crash' @{WindowAfterStart=$true; Run=74; ListExit=1} 1 'Init', 'Run', 'OK' '运行中意外退出'
    Test-Case 'a full drive opens nothing and says what to do' @{FreeMB=120} 1 @('OK') 'C 盘只剩 120 MB', '至少留出 5 GB', '全部停止'
    Test-Case 'an open window is found on a full drive too' @{FreeMB=120; Window=$true; Token=$token} 0 @()
    Test-Case 'enough space is not mentioned' @{FreeMB=1500; Run=0} 0 'Init', 'Run'
    Test-Case 'a tight drive is named when a window is missing' @{FreeMB=1500; Token=$token; Answer='No'; Run=$null; Running='Claude-WSL'} 1 'Init', 'Run', 'YesNo', 'OK' 'C 盘只剩 1500 MB，也可能是这个原因'
    Test-Case 'a tight drive is named on the second click' @{FreeMB=1500; Window=$true; Token=$token; Answer='No'} 0 'YesNo' 'C 盘只剩 1500 MB' -ClickedBefore 12
    Test-Case 'a read-only Linux disk is explained' @{FreeMB=1500; Run=80; Running='Claude-WSL'} 1 'Init', 'Run', 'OK' '磁盘现在写不进去', 'C 盘只剩 1500 MB，这很可能就是原因', '全部停止'
    Test-Case 'also after the drive has room again' @{FreeMB=90000; Run=80; Running='Claude-WSL'} 1 'Init', 'Run', 'OK' '曾经写满' '只剩'
    Write-Host 'Xfce launcher checks passed.'
} finally {
    Remove-Item Env:XFCE_TEST_ENGINE -ErrorAction SilentlyContinue
    if ([IO.Path]::GetFileName($copy) -match '^xfce-launch-[0-9a-f]{32}$') { Remove-Item -LiteralPath $copy -Recurse -Force }
}
