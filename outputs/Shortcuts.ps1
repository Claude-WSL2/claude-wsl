# Stable entry point for installed links, setup and the panel.
param(
    [Parameter(Mandatory)][ValidateSet('list','apply','remove','redirect','refresh')][string]$Action,
    [string]$Changes,
    [string]$Previous
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'modules\shortcuts\windows\Shortcuts.ps1') @PSBoundParameters
