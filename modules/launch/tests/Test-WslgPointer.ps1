$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../../outputs/Wslg-Pointer.ps1')
$primary = 'x:0, y:0, width:2560, height:1440'
$portrait = 'x:2560, y:-160, width:1600, height:2560'
function Test-Layout([string]$Scale, [int]$Expected, [int]$Percent = 175, [int]$Base = 32) {
    $layout = @(
        "rdpMonitor[0]: $primary, is_primary:1"
        'rdpMonitor[0]: scale:1, clientScale:1.00'
        "rdpMonitor[1]: $portrait, is_primary:0"
        "rdpMonitor[1]: scale:1, clientScale:$Scale"
    )
    $actual = Get-WslgPointerSize $Base $Percent $portrait $layout
    if ($actual -ne $Expected) { throw "Scale $Scale at $Percent% expected $Expected, got $actual" }
    if ((Get-WslgPointerSize 32 100 $primary $layout) -ne 24) { throw 'Wrong primary size' }
    $layout += "rdpMonitor[0]: $primary, is_primary:1"
    if ((Get-WslgPointerSize 32 175 $portrait $layout) -ne 24) { throw 'Reused stale layout' }
}
Test-Layout '1.00' 42
Test-Layout '1.75' 24
Test-Layout '2.00' 24 200
Test-Layout '2.00' 30 250
Test-Layout '1.50' 36 150 48
Test-Layout 'unknown' 24
Test-Layout '0.00' 24
if ((Get-WslgPointerSize 0 175 $portrait @()) -ne 24) { throw 'Missing settings' }
$saved = $env:XCURSOR_SIZE
try {
    $env:XCURSOR_SIZE = '37'
    if ((Get-LaunchPointerSize) -ne 37) { throw 'Ignored manual size' }
} finally { $env:XCURSOR_SIZE = $saved }
. (Join-Path $PSScriptRoot '../../../outputs/Launch.ps1')
$desktop = '/usr/local/bin/claude-desktop'
$base = '-d Claude-WSL -u root'
$run = '--exec /usr/local/sbin/claude-workspace run 192.0.2.1'
if (((Get-WorkspaceArguments run '192.0.2.1' @($desktop) -NativeDialogs) -join ' ') -cne
    "$base --cd / $run /usr/bin/env CLAUDE_NATIVE_DIALOGS=1 $desktop") { throw 'Legacy native dialog command changed' }
if ((Get-WorkspaceArguments shell '192.0.2.1' $null).Count -ne 8) { throw 'Empty shell argument' }
$plain = Get-WorkspaceArguments run '192.0.2.1' @($desktop, '/tmp/a b', 'claude://link')
if ($plain.Count -ne 11 -or $plain[-2] -ne '/tmp/a b' -or ($plain -join ' ') -cne
    "$base $run $desktop /tmp/a b claude://link") { throw 'Lost argument boundary' }
$refused = $false
try { Get-WorkspaceArguments run '192.0.2.1' @('/bin/bash') -NativeDialogs } catch { $refused = $true }
if (!$refused) { throw 'Native bridge accepted an unrelated command' }
$plan = Get-LaunchPlan Run @($desktop) 'pointerSize=39,filePaste=off,dragDrop=on,nativeDialogs=on'
if (!$plan.nativeDialogs -or $plan.filePaste -or $plan.dragDrop -or $plan.pointerSize -ne 39) { throw 'Launch options' }
$linked = Get-LaunchPlan Run @($desktop,'claude://test') 'filePaste=on,dragDrop=on,nativeDialogs=on'
if ($linked.Standalone -or $linked.NativeDialogs -or !$linked.DragDrop) { throw 'Link launch changed' }
$plain = Get-LaunchPlan Run @('/bin/bash') ''
if ($plain.FilePaste -or $plain.PointerSize -or $plain.NativeDialogs) { throw 'GUI options leaked' }
# The pinned SSH path must not load GUI preferences or pointer code.
function Get-LaunchPreferences { throw 'Unexpected preference dependency' }
foreach ($target in '/usr/local/bin/cursor-isolated-sshd','/usr/local/bin/claude-trial-desktop') {
    $plan = Get-LaunchPlan Run @($target) ''
    if ($plan.PointerSize -or $plan.FilePaste -or $plan.NativeDialogs -or $plan.DragDrop) { throw 'GUI options leaked' }
}
Write-Output 'WSLg pointer and launch checks passed.'
