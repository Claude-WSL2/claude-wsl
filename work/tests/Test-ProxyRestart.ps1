$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '../../modules/proxy/tests/Test-ProxyRestart.ps1') @args
