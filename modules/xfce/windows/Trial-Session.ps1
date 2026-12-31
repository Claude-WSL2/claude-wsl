# Window discovery, session control and messages of the Xfce launcher.
# Loaded by outputs/Start-Trial-Desktop.ps1, which owns the mutex, the logs and the start order.
function Initialize-TrialWindow {
    if (-not ('TrialWindow' -as [type])) {
        Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition (
            Get-Content -LiteralPath (Join-Path $PSScriptRoot 'TrialWindow.cs') -Raw -Encoding UTF8 -ErrorAction Stop)
    }
}

function Show-TrialWindow([switch]$Initial) {
    Initialize-TrialWindow
    return [TrialWindow]::Restore($Initial.IsPresent)
}

function Test-TrialWindowClose([string]$Stage, [int]$Code, [string]$Diagnostic) {
    # Xephyr has no WM_DELETE_WINDOW handler. Closing its mapped window
    # disconnects its X client with status 1. Keep the raw status in both logs.
    return $Stage -eq 'Run' -and $Code -eq 74 -and
        ($Diagnostic -split '\r?\n' -ccontains 'Xephyr exited unexpectedly after ready: exit code 1')
}

function Show-TrialMessage([string]$Text, [string]$Title = 'Claude-WSL', [string]$Buttons = 'OK', [string]$Icon = 'Information') {
    Add-Type -AssemblyName System.Windows.Forms
    # This launcher has no window. Without a topmost owner its messages can open behind others.
    $owner = New-Object Windows.Forms.Form -Property @{TopMost=$true}
    # "No" is the default wherever "Yes" closes something.
    $default = if ($Buttons -eq 'YesNo') { 'Button2' } else { 'Button1' }
    try { return [string][Windows.Forms.MessageBox]::Show([Windows.Forms.IWin32Window]$owner, $Text, $Title,
        [Windows.Forms.MessageBoxButtons]$Buttons, [Windows.Forms.MessageBoxIcon]$Icon, [Windows.Forms.MessageBoxDefaultButton]$default) }
    finally { $owner.Dispose() }
}

function Invoke-TrialWsl([string[]]$Arguments, [int]$Seconds = 15) {
    # After the computer slept, wsl.exe can stay silent for ever.
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = "$env:SystemRoot\System32\wsl.exe"
    $info.Arguments = $Arguments -join ' '
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $run = [Diagnostics.Process]::Start($info)
    try {
        $output = $run.StandardOutput.ReadToEndAsync()
        if (!$run.WaitForExit($Seconds * 1000)) { $run.Kill(); return [pscustomobject]@{Code=$null; Out=''} }
        return [pscustomobject]@{Code=$run.ExitCode; Out=$(if ($output.Wait(1000)) { $output.Result } else { '' })}
    } finally { $run.Dispose() }
}

function Get-TrialToken {
    $result = Invoke-TrialWsl @('-d','Claude-WSL','-u','claude','--exec','/usr/bin/timeout','2','/usr/bin/head','-c','34','/run/claude-workspace/input-method/trial-desktop/ready')
    $token = "$($result.Out)".Trim()
    if ($result.Code -eq 0 -and $token -cmatch '^[a-f0-9]{32}$') { return $token }
}

function Test-TrialStopped {
    # True only when WSL answers that the distribution does not run.
    $result = Invoke-TrialWsl @('--list','--running','--quiet')
    if (@($result.Out -split '\r?\n' | ForEach-Object { $_.Trim() }) -contains 'Claude-WSL') { return $false }
    if ($null -eq $result.Code -or $result.Code -eq 0) { return $result.Code -eq 0 }
    # This list can fail just because nothing runs. The full list tells that from a broken WSL.
    $result = Invoke-TrialWsl @('--list','--quiet')
    return $result.Code -eq 0 -and @($result.Out -split '\r?\n' | ForEach-Object { $_.Trim() }) -contains 'Claude-WSL'
}

function Close-TrialSession([string]$Token) {
    if ((Get-TrialToken) -ne $Token) { return $false }
    $result = Invoke-TrialWsl @('-d','Claude-WSL','-u','claude','--exec','/usr/bin/mkdir',"/run/claude-workspace/input-method/trial-desktop/close-$Token")
    if ($result.Code -ne 0) { throw '无法请求关闭 Xfce。' }
    for ($i=0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 500
        if ((Get-TrialToken) -ne $Token) { return $true }
    }
    throw 'Xfce 仍在退出，请稍后重试。'
}

function Get-SpaceHint {
    $problem = Get-SpaceProblem $tightSpace
    if ($problem) { "`n`n$problem，也可能是这个原因。请先在 Windows 里清理，至少留出 5 GB。" }
}

# Windows can report a visible window that the user cannot see or use, for example after
# sleep. A second click soon after the first one is how that shows.
function Confirm-TrialReopen {
    if (!$trialStamp) { return $false }
    $age = $null
    if (Test-Path -LiteralPath $trialStamp) { $age = ([DateTime]::UtcNow - (Get-Item -LiteralPath $trialStamp).LastWriteTimeUtc).TotalSeconds }
    [IO.File]::WriteAllText($trialStamp, '')
    # Less than three seconds is a double click.
    if ($null -eq $age -or $age -lt 3 -or $age -gt 60) { return $false }
    $token = Get-TrialToken
    if (!$token) { return $false }
    $answer = Show-TrialMessage ("Xfce 窗口已经打开，刚才也切换到了最前面。能正常使用就选「否」。`n`n" +
        "如果只看到任务栏图标，或者窗口空白、点不动，选「是」关闭这个桌面并重新打开。桌面内未保存的工作可能丢失。`n`n" +
        "重新打开后还是这样，请在 Claude-WSL 界面点「全部停止」，再打开 Xfce。" + (Get-SpaceHint)) 'Claude-WSL' 'YesNo' 'Question'
    return $answer -eq 'Yes' -and (Close-TrialSession $token)
}

function Resolve-TrialSession {
    # Give a simultaneous first click time to map its window.
    for ($i=0; $i -lt 12; $i++) {
        if (Show-TrialWindow) { return (Confirm-TrialReopen) }
        Start-Sleep -Milliseconds 500
    }
    $token = Get-TrialToken
    if (!$token) {
        $null = Show-TrialMessage '桌面正在启动或退出，第一次打开可能需要一两分钟。如果一直没有窗口，请在 Claude-WSL 界面点「全部停止」，再打开 Xfce。'
        return $false
    }
    if (Show-TrialWindow) { return $false }
    $answer = Show-TrialMessage "Xfce 正在运行，但没有找到可用的窗口。是否关闭这个桌面并重新打开？`n`n桌面内未保存的工作可能丢失。选择「否」会保留当前会话。" 'Claude-WSL' 'YesNo' 'Warning'
    return $answer -eq 'Yes' -and (Close-TrialSession $token)
}

# What the user has to know from the error stream of a stage. PowerShell appends the
# position in the script, in the language of Windows.
function Get-StageReason([string]$Text) {
    $lines = foreach ($line in $Text -split '\r?\n') {
        if ($line -match '^\s*\+ |^\s*(At |所在位置|位於|位置 ).*:\d+|:\d+ (char|字符|字元):') { break }
        # WSL warns about a local proxy at every start. That is never the reason.
        if ($line.Trim() -and $line -notmatch '^\s*wsl: ') { $line.Trim() }
    }
    $reason = @($lines | Select-Object -Last 8) -join "`n"
    if ($reason.Length -gt 700) { $reason = $reason.Substring(0, 700) + '……' }
    return $reason
}

# The numbers come from claude-trial-desktop.
function Get-TrialFailure([int]$Code) {
    switch ($Code) {
        75 { return "Windows 里负责显示 Linux 窗口的组件（WSLg）没有运行，所以桌面打不开。`n`n1. 在 Claude-WSL 界面点「全部停止」，再打开 Xfce。`n2. 还是不行，就在 PowerShell 里运行 wsl --update，然后重启电脑。`n3. 如果你的 .wslconfig 里有 guiApplications=false，请删掉这一行。" }
        76 { return "Windows 里负责显示 Linux 窗口的组件（WSLg）没有响应，所以桌面打不开。`n`n1. 在 Claude-WSL 界面点「全部停止」，再打开 Xfce。`n2. 还是不行，就重启电脑。" }
        77 { return "Windows 里负责显示 Linux 窗口的组件（WSLg）中途退出了，Xfce 随之关闭。请重新打开 Xfce。`n`n如果反复出现，请在 PowerShell 里运行 wsl --update，然后重启电脑。" }
        78 { return 'Xfce 桌面没有装完整。请在 Claude-WSL 界面勾选「Xfce 桌面」，重新安装这个组件。' }
        79 { return '另一个桌面正在运行，例如远程桌面。请先保存工作并关闭它，再打开 Xfce。' }
        80 { return Get-ReadOnlyMessage }
    }
}
