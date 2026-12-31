param([switch]$NoOpen)
$ErrorActionPreference='Stop'
& (Join-Path $PSScriptRoot '../modules/access/local-ssh/windows/Start-Cursor-Claude-WSL.ps1') @PSBoundParameters
