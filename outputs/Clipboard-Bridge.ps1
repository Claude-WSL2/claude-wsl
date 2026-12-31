param([Parameter(Mandatory=$true)][string]$Gateway, [string]$LaunchOptions)
$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'Clipboard bridge requires STA.' }
[void][Net.IPAddress]::Parse($Gateway)
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Web.Extensions
$source = -join @('Clipboard-Bridge.cs', '../modules/clipboard/windows/ClipboardContent.cs' | ForEach-Object {
    Get-Content -LiteralPath (Join-Path $PSScriptRoot $_) -Raw -Encoding UTF8 -ErrorAction Stop })
Add-Type -TypeDefinition $source -ReferencedAssemblies System.Windows.Forms,System.Drawing,System.Web.Extensions
. (Join-Path $PSScriptRoot 'Clipboard-Files.ps1')
. (Join-Path $PSScriptRoot 'Launch.ps1')
$plan = Get-LaunchPreferences $LaunchOptions
$prefix = (Get-WorkspaceArguments run $Gateway @('/usr/bin/env','CLAUDE_CLIPBOARD_STDIO=1')) -join ' '
$filePaste = if ($plan.filePaste) { Start-FilePasteHost $Gateway trial }
try {
    exit [ClaudeClipboardBridge]::Run($prefix, (Join-Path $PSScriptRoot "clipboard-bridge-trial-$PID.log"), $plan.filePaste)
} finally {
    if ($filePaste) { $filePaste.Dispose() }
}


