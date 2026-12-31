param([string]$Mihomo)
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '../../modules/download/tests/Test-Download.ps1') @PSBoundParameters
