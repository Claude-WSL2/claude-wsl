# Compatibility entry for the clipboard pipe test.
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '../../modules/clipboard/tests/Test-ClipboardBridge.ps1')
