# Compatibility entry for the tray and reply alert test.
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '../../modules/tray/tests/Test-PreviewNotify.ps1')
