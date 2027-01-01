# Preparation of the local SSH connection with a simulated WSL, launcher and Cursor.
# Runs in Windows PowerShell 5.1 and in pwsh on Linux.
$ErrorActionPreference = 'Stop'
$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../../..'))
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('local-ssh-' + [guid]::NewGuid().ToString('N'))
$module = 'modules/access/local-ssh/windows'
$calls = [Collections.Generic.List[string]]::new()
$state = @{}
function Assert-Equal($Actual, $Expected, $Label) {
    if ("$Actual" -cne "$Expected") { throw "$Label`: expected '$Expected', got '$Actual'" }
}
function Edit($Name, $Old, $New) {
    $path = Join-Path $scratch "$module/$Name"
    $text = [IO.File]::ReadAllText($path)
    if (!$text.Contains($Old)) { throw "$Name no longer contains $Old" }
    [IO.File]::WriteAllText($path, $text.Replace($Old, $New))
}
function Use-FixtureWsl {
    $global:LASTEXITCODE = 0
    if (($args[0..4] -join ' ') -cne '-d Claude-WSL -u root --exec') { throw 'Unexpected WSL call' }
    if ($args -contains '/usr/local/sbin/claude-egress-guard') {
        if ($args[-1] -cne 'status') { throw 'Preparation may only read the guard' }
        $global:LASTEXITCODE = $state.guardExit
        return $state.guard | ConvertTo-Json -Compress
    }
    if ($args -contains 'ss') { if ($state.listening) { return 'LISTEN 0 128 127.0.0.1:2222 0.0.0.0:*' }; return }
    throw 'Unexpected WSL call'
}
function Use-FixtureSsh { $calls.Add("ssh $args"); $global:LASTEXITCODE = $state.sshExit }
function Start-Process { param($FilePath, $ArgumentList, $WindowStyle) $calls.Add("cursor $ArgumentList") }
function Invoke-Entry([string]$Name, $Guard, [bool]$Listening, [hashtable]$Options = @{}) {
    $calls.Clear()
    $state.guard = $Guard; $state.listening = $Listening
    $global:LASTEXITCODE = 99
    try { $null = & (Join-Path $scratch "outputs/$Name") @Options; return "exit $global:LASTEXITCODE" }
    catch { return $_.Exception.Message }
}
function Guard($Open, $Alive, $Reason, $Recover = $false) {
    @{open=$Open; monitor_alive=$Alive; reason=$Reason; auto_recovery_eligible=$Recover}
}
try {
    foreach ($name in 'Prepare-Isolated-SSH.ps1', 'Start-Cursor-Claude-WSL.ps1') {
        foreach ($folder in 'outputs', $module) {
            $null = [IO.Directory]::CreateDirectory((Join-Path $scratch $folder))
            Copy-Item -LiteralPath (Join-Path $source "$folder/$name") -Destination (Join-Path $scratch "$folder/$name")
        }
    }
    # The launcher must be the one of this installation, with the path it had before the move.
    [IO.File]::WriteAllText((Join-Path $scratch 'outputs/Start-Claude-WSL.ps1'), @'
param($Mode, $Command)
$calls.Add("launch $Mode $Command")
if ($PSScriptRoot -cne $state.outputs) { throw "Unexpected launcher path $PSScriptRoot" }
$state.guard = @{open=$true; monitor_alive=$true; reason='verified'; auto_recovery_eligible=$false}
$global:LASTEXITCODE = $state.launchExit
'@)
    $state.outputs = [IO.Path]::GetFullPath((Join-Path $scratch 'outputs'))
    Edit 'Prepare-Isolated-SSH.ps1' "Join-Path `$env:WINDIR 'System32\wsl.exe'" "'Use-FixtureWsl'"
    Edit 'Prepare-Isolated-SSH.ps1' 'TotalSeconds -lt 25' 'TotalSeconds -lt 2'
    Edit 'Start-Cursor-Claude-WSL.ps1' '"$env:WINDIR\System32\OpenSSH\ssh.exe"' 'Use-FixtureSsh'
    $prepare = 'Prepare-Isolated-SSH.ps1'
    $launch = 'launch Run /usr/local/bin/cursor-isolated-sshd'
    $state.guardExit = 0; $state.launchExit = 0; $state.sshExit = 0

    Assert-Equal (Invoke-Entry $prepare (Guard $true $true 'verified') $true) 'exit 0' 'ready'
    Assert-Equal ($calls -join ';') '' 'ready starts nothing'
    Assert-Equal (Invoke-Entry $prepare (Guard $false $false 'boot_or_policy_change') $false) 'exit 0' 'first start'
    Assert-Equal ($calls -join ';') $launch 'first start uses the verified launcher'
    Assert-Equal (Invoke-Entry $prepare (Guard $true $false 'verified') $true) 'exit 0' 'dead monitor'
    Assert-Equal ($calls -join ';') $launch 'dead monitor restarts through the launcher'
    foreach ($reason in 'manual_close', 'egress_check_failed') {
        $message = Invoke-Entry $prepare (Guard $false $true $reason) $true
        Assert-Equal $message "The Claude-WSL network guard requires manual attention ($reason)." $reason
        Assert-Equal ($calls -join ';') '' "$reason is never reopened"
    }
    # The guard recovers alone; preparation waits and then gives up without a connection.
    $message = Invoke-Entry $prepare (Guard $false $true 'egress_check_failed' $true) $true
    Assert-Equal $message 'Timed out waiting for Claude-WSL SSH and its verified network exit.' 'recovery timeout'
    Assert-Equal ($calls -join ';') '' 'recovery is left to the guard'
    $state.guardExit = 1
    Assert-Equal (Invoke-Entry $prepare (Guard $true $true 'verified') $true) 'Cannot read the Claude-WSL network guard.' 'unknown guard state'
    $state.guardExit = 0
    Write-Output 'PASS preparation'

    $cursor = 'Start-Cursor-Claude-WSL.ps1'
    $probe = 'ssh -o BatchMode=yes -o ConnectTimeout=15 Claude-WSL-Isolated true'
    $saved = $env:CLAUDE_WSL_CURSOR_PATH
    try {
        $env:CLAUDE_WSL_CURSOR_PATH = Join-Path $scratch "outputs/$cursor"  # Any existing file; never started.
        Assert-Equal (Invoke-Entry $cursor $null $true) 'exit 0' 'open Cursor'
        Assert-Equal ($calls -join ';') "$launch;$probe;cursor --new-window --remote ssh-remote+Claude-WSL-Isolated /home/claude/projects" 'open Cursor'
        Assert-Equal (Invoke-Entry $cursor $null $true @{NoOpen=$true}) 'exit 0' 'NoOpen'
        Assert-Equal ($calls -join ';') "$launch;$probe" 'NoOpen'
        $state.sshExit = 255
        Assert-Equal (Invoke-Entry $cursor $null $true) 'SSH preflight failed. Cursor was not opened.' 'refused SSH'
        $state.launchExit = 1
        Assert-Equal (Invoke-Entry $cursor $null $true) 'Isolated SSH startup failed. Existing isolation remains active.' 'failed exit check'
        Assert-Equal ($calls -join ';') $launch 'no SSH after a failed exit check'
    } finally { $env:CLAUDE_WSL_CURSOR_PATH = $saved }
    Write-Output 'PASS Cursor launcher'
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0
