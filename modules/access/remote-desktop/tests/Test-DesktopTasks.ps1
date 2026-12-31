# Installation of the host tasks with simulated Windows commands. Changes nothing outside a temporary folder.
# Runs in Windows PowerShell 5.1 and in pwsh on Linux.
$ErrorActionPreference = 'Stop'
$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../../../work/rebuild/host'))
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('desktop-tasks-' + [guid]::NewGuid().ToString('N'))
$calls = [Collections.Generic.List[string]]::new()
$fixture = @{existing=$false; failAt=''}
$fixtureAccount = [pscustomobject]@{Name='HOST\owner'; User=[pscustomobject]@{Value='S-1-5-21-1'}}
function Check([bool]$Ok, [string]$Label) { if (!$Ok) { throw "FAIL $Label" } }
function Use-Icacls { $calls.Add("icacls $args"); $global:LASTEXITCODE = 0 }
function Get-ScheduledTask { if ($fixture.existing) { 'task' } }
function New-ScheduledTaskTrigger { 'trigger' }
function New-ScheduledTaskSettingsSet { 'settings' }
function New-ScheduledTaskPrincipal { param($UserId, $LogonType, $RunLevel) $RunLevel }
function New-ScheduledTaskAction { param($Execute, $Argument) $Argument }
function Register-ScheduledTask {
    param($TaskName, $Action, $Principal, $Trigger, $Settings)
    if ($TaskName -eq $fixture.failAt) { throw 'refused' }
    $calls.Add("register $TaskName $Principal $Action")
    [pscustomobject]@{TaskName=$TaskName}
}
function Unregister-ScheduledTask { param($TaskName, [switch]$Confirm) $calls.Add("unregister $TaskName") }
function Start-ScheduledTask { throw 'The installer must not start the remote desktop' }
function Invoke-Install {
    $calls.Clear()
    try { $null = & (Join-Path $scratch 'host/Install-DesktopTasks.ps1') -Workspace (Join-Path $scratch 'workspace'); 'done' }
    catch { $_.Exception.Message }
}
$saved = $env:ProgramData, $env:LOCALAPPDATA
try {
    $managed = 'Common-Desktop.ps1', 'Prepare-Desktop.ps1', 'Network-Desktop.ps1', 'Manage-Desktop.ps1'
    $scripts = Join-Path $scratch 'host/programdata/ClaudeWslDesktop'
    $null = [IO.Directory]::CreateDirectory($scripts)
    foreach ($name in $managed) { Copy-Item -LiteralPath (Join-Path $source "programdata/ClaudeWslDesktop/$name") -Destination $scripts }
    $text = [IO.File]::ReadAllText((Join-Path $source 'Install-DesktopTasks.ps1'))
    foreach ($change in @(@('#requires -RunAsAdministrator', ''), @('[Security.Principal.WindowsIdentity]::GetCurrent()', '$fixtureAccount'),
            @('icacls.exe', 'Use-Icacls'), @('outputs\Start-Claude-WSL.ps1', 'outputs/Start-Claude-WSL.ps1'))) {
        Check $text.Contains($change[0]) "the installer no longer contains $($change[0])"
        $text = $text.Replace($change[0], $change[1])
    }
    [IO.File]::WriteAllText((Join-Path $scratch 'host/Install-DesktopTasks.ps1'), $text)
    $env:ProgramData = Join-Path $scratch 'data'
    $env:LOCALAPPDATA = Join-Path $scratch 'local'
    foreach ($folder in 'data', 'local', 'workspace/outputs') { $null = [IO.Directory]::CreateDirectory((Join-Path $scratch $folder)) }
    $root = Join-Path $env:ProgramData 'ClaudeWslDesktop'
    $user = Join-Path $env:LOCALAPPDATA 'ClaudeWslDesktop'

    Check ((Invoke-Install) -eq 'Select the restored workspace root.') 'a folder without the launcher is refused'
    [IO.File]::WriteAllText((Join-Path $scratch 'workspace/outputs/Start-Claude-WSL.ps1'), '')
    $fixture.existing = $true
    Check ((Invoke-Install) -like 'Task already exists:*') 'existing tasks are kept'
    Check (!(Test-Path -LiteralPath $root)) 'nothing is written next to existing tasks'
    $fixture.existing = $false

    Check ((Invoke-Install) -eq 'done') 'installation'
    foreach ($folder in $root, $user) { Check (Test-Path -LiteralPath (Join-Path $folder 'disabled')) "disabled marker in $folder" }
    foreach ($name in $managed) {
        Check ((Get-FileHash (Join-Path $root $name)).Hash -eq (Get-FileHash (Join-Path $scripts $name)).Hash) "installed $name"
    }
    Check ($calls[0] -like 'icacls*/inheritance:r*' -and $calls[0] -like '*S-1-5-21-1:(OI)(CI)RX*') 'the owner cannot change elevated scripts'
    Check ($calls.Count -eq 3 -and $calls[1] -like 'register ClaudeWslDesktop-Prepare Limited *' -and
        $calls[2] -like 'register ClaudeWslDesktop-Network Highest *') 'two tasks with separate rights'
    # Both loops test the marker before doing anything.
    foreach ($name in 'Prepare-Desktop.ps1', 'Network-Desktop.ps1') {
        Check ([IO.File]::ReadAllText((Join-Path $scripts $name)) -match "(?m)^try \{\r?\n    while\(-not \(Test-Path -LiteralPath \(Join-Path \`$state 'disabled'\)\)\)") "$name honours the marker"
    }
    Check ((Invoke-Install) -like '*Refusing to replace it.') 'a second installation is refused'

    Remove-Item -LiteralPath $root, $user -Recurse -Force
    $fixture.failAt = 'ClaudeWslDesktop-Network'
    Check ((Invoke-Install) -like 'Desktop installation stopped with disabled markers.*') 'failed registration'
    Check ($calls[-1] -eq 'unregister ClaudeWslDesktop-Prepare') 'a failed installation leaves no task'
    Check (Test-Path -LiteralPath (Join-Path $root 'disabled')) 'a failed installation stays disabled'
    Write-Output 'PASS remote desktop tasks stay disabled'
} finally {
    $env:ProgramData, $env:LOCALAPPDATA = $saved
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0
