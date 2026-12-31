param([ValidateSet('Shell','UpdateApps','Check')][string]$Mode='Shell')
$ErrorActionPreference='Stop'
& (Join-Path $PSScriptRoot '../modules/app-maintenance/windows/Start-WSL-Maintenance.ps1') @PSBoundParameters
exit $LASTEXITCODE
