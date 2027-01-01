# Exercise just Copy-GuestSources. Replace wsl.exe with a local binary sink.
param([string]$root, [string]$archive)
$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
. (Join-Path $project 'outputs/Native-Process.ps1')
$native = ${function:Start-NativeProcess}
$wsl = 'fixture'
$stage = '/fixture'
$name = 'fixture'
function Invoke-Guest { [IO.File]::WriteAllText("$archive.started", 'yes') }
function Start-NativeProcess([string]$File, [string[]]$Arguments, [switch]$RedirectInput, [string]$WorkingDirectory) {
    if ($File -eq $wsl) {
        return & $native (Get-Command node.exe).Source -RedirectInput @('-e', "process.stdin.pipe(require('fs').createWriteStream(process.argv[1]))", $archive)
    }
    & $native $File -WorkingDirectory $WorkingDirectory $Arguments
}
. (Join-Path $project 'modules/setup/windows/Install.ps1')
Copy-GuestSources
