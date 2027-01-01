# Small jobs for the control panel and the launcher, so that nobody has to type commands.
param([Parameter(Mandatory)][ValidateSet('node','webview2','wsl','nat','shortcut','refresh-icon')][string]$Task)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$root = Split-Path -Parent $PSScriptRoot
$wsl = Join-Path $env:SystemRoot 'System32/wsl.exe'

try {
    # Shortcuts need none of this.
    if ($Task -in 'node','webview2','wsl','nat') { . (Join-Path $root 'modules/setup/windows/Prerequisites.ps1') }
    switch ($Task) {
        'node' { Install-Node }
        'webview2' { Install-Media 'webview2' }
        'wsl' { Install-Media 'wsl' }
        'nat' { Set-NatMode }
        'shortcut' { & (Join-Path $PSScriptRoot 'Shortcuts.ps1') apply -Changes 'add.desktop.panel' }
        'refresh-icon' { & (Join-Path $PSScriptRoot 'Shortcuts.ps1') refresh }
    }
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
