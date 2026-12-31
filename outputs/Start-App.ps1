# Stable entry point for installed links, setup and the panel.
param([Parameter(Mandatory)][ValidateSet('desktop','browser','files','trial')][string]$App, [switch]$Detach)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'modules\shortcuts\windows\Start-App.ps1') @PSBoundParameters
