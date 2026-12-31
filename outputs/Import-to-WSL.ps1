# Copy files or one folder into ~/Downloads/Imports of the workspace through WSL stdin.
# -Project puts the folder into ~/projects instead. -Clipboard takes a copied image or copied files.
# Uses no drive mount, network share or root privileges, and runs nothing that it copies.
param([string[]]$Path, [switch]$Folder, [switch]$Project, [switch]$Clipboard)
& (Join-Path $PSScriptRoot '../modules/projects/windows/Import-to-WSL.ps1') @PSBoundParameters
if (!$?) { exit 1 }
