# Export one project to Windows, or delete earlier imports. Nothing in the workspace runs.
param([Parameter(Mandatory)][ValidateSet('Export','Clean')][string]$Action, [string]$Name, [string]$Destination, [switch]$Yes)
& (Join-Path $PSScriptRoot '../modules/projects/windows/Manage-Projects.ps1') @PSBoundParameters
if (!$?) { exit 1 }
