function Initialize-FileHost([switch]$DesktopDrop, [switch]$NativeDialogs, [switch]$DesktopShell) {
    if ('ClaudeFilePaste.Host' -as [type]) { return }
    $source = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Clipboard-Files.cs') -Raw -Encoding UTF8
    if ($DesktopDrop) {
        $source += Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Desktop-Drop.cs') -Raw -Encoding UTF8
    }
    if ($NativeDialogs) {
        $source += Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Native-Dialogs.cs') -Raw -Encoding UTF8
    }
    if ($DesktopShell) {
        $source += Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Preview-Shell.cs') -Raw -Encoding UTF8
    }
    Add-Type -TypeDefinition $source -ReferencedAssemblies System.Windows.Forms,System.Drawing,System.Web.Extensions,System.Core
}

# Run the STA file listener only for the lifetime of a launcher.
function Start-FilePasteHost {
    param([string]$Gateway, [ValidateSet('trial','remote','terminal','gui')][string]$Kind,
          [string]$Token = 'none', [switch]$DesktopDrop)
    if ($env:CLAUDE_NO_FILE_PASTE -eq '1') { return }
    try {
        Initialize-FileHost -DesktopDrop:$DesktopDrop
        [ClaudeFilePaste.Host]::new($Gateway, $Kind.ToLowerInvariant(), $Token)
        if ($DesktopDrop) { [ClaudeFilePaste.DesktopDrop]::new($Gateway) }
    } catch {
        Write-Warning 'File paste unavailable. The original paste command is still available.'
    }
}
