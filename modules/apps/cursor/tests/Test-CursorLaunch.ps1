# Order of the launcher's steps with recording scripts. No WSL, desktop or application.
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../../..'))
$temp = Join-Path ([IO.Path]::GetTempPath()) ('cursor launch ' + [guid]::NewGuid().ToString('N'))
$outputs = Join-Path $temp 'outputs'
$module = Join-Path $temp 'modules/apps/cursor/windows'
try {
    $null = New-Item -ItemType Directory $outputs, $module
    Copy-Item (Join-Path $root 'outputs/Start-Cursor-Linux-WSL.ps1') $outputs
    Copy-Item (Join-Path $root 'modules/apps/cursor/windows/Start-Cursor-Linux-WSL.ps1') $module
    Set-Content (Join-Path $outputs 'Start-Claude-WSL.ps1') @'
param([string]$Mode, [string[]]$Command)
Add-Content (Join-Path $PSScriptRoot 'calls.txt') ($Mode + ' ' + ($Command -join ' '))
exit [int](Get-Content (Join-Path $PSScriptRoot 'status.txt'))
'@
    $entry = '/usr/local/bin/cursor-desktop-isolated'
    $cases = @(,@(0, @("Run $entry --check-desktop", "Run $entry --new-window")))
    # A failure opens a message box on Windows.
    if ($PSVersionTable.PSEdition -eq 'Core' -and !$IsWindows) { $cases += ,@(1, @("Run $entry --check-desktop")) }
    foreach ($case in $cases) {
        Set-Content (Join-Path $outputs 'status.txt') $case[0]
        & (Get-Process -Id $PID).Path -NoProfile -File (Join-Path $outputs 'Start-Cursor-Linux-WSL.ps1') *> $null
        if (($LASTEXITCODE -eq 0) -ne ($case[0] -eq 0)) { throw "Launcher returned $LASTEXITCODE for status $($case[0])" }
        $calls = @(Get-Content (Join-Path $outputs 'calls.txt'))
        if (($calls -join "`n") -cne ($case[1] -join "`n")) { throw "Unexpected steps: $($calls -join '; ')" }
        Remove-Item (Join-Path $outputs 'calls.txt')
    }
    if (!(Get-ChildItem $outputs -Filter 'cursor-linux-launch-*.log')) { throw 'The log is not in outputs' }
    'ok   Cursor launcher checks the desktop first and logs to outputs'
} finally {
    if (Test-Path $temp) { Remove-Item $temp -Recurse -Force }
}
