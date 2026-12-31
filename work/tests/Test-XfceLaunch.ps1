# Compatibility entry for the simulated Xfce launcher test.
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '../../modules/xfce/tests/Test-XfceLaunch.ps1')
