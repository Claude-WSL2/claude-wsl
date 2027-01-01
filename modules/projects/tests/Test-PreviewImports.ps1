# The attachment manager through its old entry, with WSL simulated. Shows no window and deletes nothing.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).ProviderPath
$source = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $root 'modules/projects/linux/preview-imports.py')))
# The manager runs in its own script scope, so count in an object both scopes can see.
$calls = @{Requests=0}
function wsl.exe {
    if ($args -contains '--list') { return 'Claude-WSL' }
    $request = @($input)[0] | ConvertFrom-Json
    if (!($args[-1]).Contains("'$source'")) { throw 'The manager sent another program to Linux' }
    if (@($request.ids).Count -or $request.confirmed) { throw 'A read-only check asked for deletion' }
    $calls.Requests++
    $batch = '20261228-141500-12345678'
    ConvertTo-Json -Compress -Depth 4 -InputObject @{busy=$true; rows=@(@{id='x'; path="$batch/a.png"; size=5; batch=$batch})}
}
$output = @(& (Join-Path $root 'outputs/Preview-Imports.ps1') -Check)
if ($output -notcontains 'Read-only inventory OK, count=1 locked=True' -or !($output -match '^PASS paths')) { throw "Unexpected output: $output" }
if ($calls.Requests -ne 2) { throw "Unexpected request count: $($calls.Requests)" }
Write-Output 'Attachment manager entry and filters passed.'
