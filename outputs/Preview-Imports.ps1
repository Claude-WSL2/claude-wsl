# Compatibility entry for the attachment manager.
param([switch]$Check)
$ErrorActionPreference='Stop'
& (Join-Path $PSScriptRoot '../modules/projects/windows/Preview-Imports.ps1') @PSBoundParameters
