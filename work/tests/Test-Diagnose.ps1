param([string]$SingleFile)
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '../../modules/diagnostics/tests/Test-Diagnose.ps1') @PSBoundParameters
exit $LASTEXITCODE
