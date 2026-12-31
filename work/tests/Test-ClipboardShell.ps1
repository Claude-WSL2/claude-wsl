# Compatibility entry for the disposable Shell move test.
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '../../modules/file-paste/tests/Test-ClipboardShell.ps1')
