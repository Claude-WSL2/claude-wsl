param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][string]$Sha)
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '../../modules/program-update/tests/Test-Update.ps1') @PSBoundParameters
