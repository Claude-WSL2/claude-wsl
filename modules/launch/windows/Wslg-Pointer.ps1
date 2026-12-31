# The Windows base size excludes monitor DPI. Adwaita's normal size is 24.
function Get-WslgPointerSize([int]$BaseSize, [int]$Percent, [string]$Bounds, [string[]]$Lines) {
    if ($BaseSize -lt 16 -or $BaseSize -gt 512) { $BaseSize = 32 }
    $size = $BaseSize * 24 / 32
    # Only trust the last monitor layout, matched by physical coordinates.
    # Without reliable compositor data leave scaling to WSLg.
    $monitor = $null
    $scale = $null
    foreach ($line in $Lines) {
        if ($line -match 'rdpMonitor\[(\d+)\]: (x:-?\d+, y:-?\d+, width:\d+, height:\d+), is_primary:') {
            $monitor = $Matches[1]
            if ($monitor -eq '0') { $scale = $null }
            if ($Matches[2] -ne $Bounds) { $monitor = $null }
        } elseif ($null -ne $monitor -and $line -match 'rdpMonitor\[(\d+)\]: scale:\d+, clientScale:(\d(?:\.\d+)?)$' -and $Matches[1] -eq $monitor) {
            $scale = [double]$Matches[2]
        }
    }
    if ($scale -ge 1 -and $scale -le 5 -and $Percent -ge 100 -and $Percent -le 500) {
        $size *= $Percent / (100 * $scale)
    }
    return [Math]::Max(1, [int]$size)
}

function Get-WslgMonitorLayout {
    # Windows PowerShell treats redirected WSL startup warnings as errors.
    $ErrorActionPreference = 'Continue'
    $lines = & wsl.exe -d Claude-WSL -u claude --exec /usr/bin/tail -c 65536 /mnt/wslg/weston.log 2>$null
    if ($LASTEXITCODE -eq 0) { $lines -match 'rdpMonitor\[' }
}

function Get-LaunchPointerSize([switch]$Automatic) {
    if (!$Automatic -and $env:XCURSOR_SIZE -cmatch '^[1-9][0-9]{0,3}$') { return [int]$env:XCURSOR_SIZE }
    $baseSize = Get-ItemPropertyValue -LiteralPath 'HKCU:\Control Panel\Cursors' -Name CursorBaseSize -ErrorAction SilentlyContinue
    try {
        if (!('WslgPointer' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WslgPointer {
    [StructLayout(LayoutKind.Sequential)] struct Point { public int x, y; }
    [StructLayout(LayoutKind.Sequential)] struct MonitorInfo {
        public int size, left, top, right, bottom, workLeft, workTop, workRight, workBottom, flags;
    }
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(Point point, uint flags);
    [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);
    [DllImport("shcore.dll")] static extern int GetDpiForMonitor(IntPtr monitor, int type, out int x, out int y);
    public static int[] Read() {
        IntPtr old = SetThreadDpiAwarenessContext(new IntPtr(-4));
        if (old == IntPtr.Zero) return null;
        try {
            Point point;
            if (!GetCursorPos(out point)) return null;
            IntPtr monitor = MonitorFromPoint(point, 2);
            MonitorInfo info = new MonitorInfo();
            info.size = Marshal.SizeOf(info);
            int x, y;
            if (!GetMonitorInfo(monitor, ref info) || GetDpiForMonitor(monitor, 0, out x, out y) != 0) return null;
            return new int[] { (x * 100 + 48) / 96, info.left, info.top, info.right - info.left, info.bottom - info.top };
        } finally { SetThreadDpiAwarenessContext(old); }
    }
}
'@
        }
        $screen = [WslgPointer]::Read()
        if ($screen -and $screen[0] -ne 100) {
            $bounds = 'x:{0}, y:{1}, width:{2}, height:{3}' -f $screen[1..4]
            return Get-WslgPointerSize $baseSize $screen[0] $bounds (Get-WslgMonitorLayout)
        }
    } catch { Write-Verbose 'WSLg monitor scale unavailable.' }
    return Get-WslgPointerSize $baseSize 100 '' @()
}
