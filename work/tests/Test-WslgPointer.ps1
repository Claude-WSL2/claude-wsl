$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../outputs/Wslg-Pointer.ps1')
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
Write-Output 'WSLg pointer checks passed.'
