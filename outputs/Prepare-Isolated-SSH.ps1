# Compatibility entry. Connect-Isolated-SSH.cmd and existing SSH settings use this path.
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '../modules/access/local-ssh/windows/Prepare-Isolated-SSH.ps1')
exit $LASTEXITCODE
