function Get-FileHostSource([switch]$DesktopDrop, [switch]$NativeDialogs, [switch]$DesktopShell) {
    $files = @('Clipboard-Files.cs', '../modules/file-paste/windows/PasteHost.cs',
        '../shared/file-transfer/windows/Batch.cs')
    # The drop target and the desktop shell share one window lookup.
    if ($DesktopDrop -or $DesktopShell) { $files += '../modules/desktop/windows/DesktopWindow.cs' }
    if ($DesktopDrop) { $files += 'Desktop-Drop.cs', '../modules/drag-drop/windows/DropData.cs' }
    if ($NativeDialogs) { $files += 'Native-Dialogs.cs', '../modules/native-dialogs/windows/FileDialogs.cs' }
    if ($DesktopShell) { $files += '../modules/tray/windows/PreviewShell.cs' }
    -join @($files | ForEach-Object { Get-Content -LiteralPath (Join-Path $PSScriptRoot $_) -Raw -Encoding UTF8 -ErrorAction Stop })
}

function Initialize-FileHost([switch]$DesktopDrop, [switch]$NativeDialogs, [switch]$DesktopShell) {
    if ('ClaudeFilePaste.Host' -as [type]) { return }
    $source = Get-FileHostSource -DesktopDrop:$DesktopDrop -NativeDialogs:$NativeDialogs -DesktopShell:$DesktopShell
    Add-Type -TypeDefinition $source -ReferencedAssemblies System.Windows.Forms,System.Drawing,System.Web.Extensions,System.Core
}

# Run the STA file listener only for the lifetime of a launcher.
function Start-FilePasteHost {
    param([string]$Gateway, [ValidateSet('trial','terminal','gui')][string]$Kind,
          [string]$Token = 'none', [switch]$DesktopDrop)
    try {
        Initialize-FileHost -DesktopDrop:$DesktopDrop
        [ClaudeFilePaste.Host]::new($Gateway, $Kind.ToLowerInvariant(), $Token)
        if ($DesktopDrop) { [ClaudeFilePaste.DesktopDrop]::new($Gateway) }
    } catch {
        Write-Warning 'File paste unavailable. The original paste command is still available.'
    }
}
