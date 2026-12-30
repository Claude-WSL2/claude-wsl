# Graphical shortcuts have no interactive console. Keep the normal guarded launchers
# (including file paste support), and make failures visible without cmd.exe's pause.
param([Parameter(Mandatory)][ValidateSet('desktop','browser','files','trial')][string]$App, [switch]$Detach)
$ErrorActionPreference = 'Stop'
try {
    if ($Detach) {
        # As for Xfce, keep the long-lived bridge outside the panel's process tree.
        $info = New-Object Diagnostics.ProcessStartInfo (Join-Path $PSHOME 'powershell.exe'),
            ('-NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" ' + $App)
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        [Diagnostics.Process]::Start($info).Dispose()
        exit 0
    }
    $launcher = Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1'
    switch ($App) {
        'desktop' { & $launcher -Mode Run -Command '/usr/local/bin/claude-desktop' }
        'browser' { & $launcher -Mode Browser }
        'files'   { & $launcher -Mode Run -Command '/usr/local/bin/claude-files' }
        'trial'   { & (Join-Path $PSScriptRoot 'Start-Trial-Desktop.ps1') -Detach }
    }
    if ($LASTEXITCODE -eq 80) { . (Join-Path $PSScriptRoot 'Disk-Space.ps1'); throw (Get-ReadOnlyMessage) }
    if ($LASTEXITCODE) { throw "启动器退出，代码 $LASTEXITCODE。请在控制面板检查安装内容和网络状态。" }
} catch {
    if ($Detach) { exit 1 } # The panel reports a dispatcher failure.
    Add-Type -AssemblyName System.Windows.Forms
    $null = [Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Claude-WSL', 'OK', 'Error')
    exit 1
}
