# Resolve only supported preferences. No user-supplied shell fragments or proxy settings.
function Get-LaunchPreferences([string]$Options) {
    $root = Split-Path -Parent $PSScriptRoot
    $node = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $exe = if ($node) { $node.Source } else { Join-Path $root 'runtime/node/node.exe' }
    $json = & $exe (Join-Path $root 'panel/launch.cjs') $Options
    if ($LASTEXITCODE -ne 0) { throw 'Invalid launch options.' }
    $result = $json | ConvertFrom-Json
    if ($result.invalid) { Write-Warning 'Invalid runtime/launch.json. Using defaults and environment overrides.' }
    return $result.effective
}

function Get-LaunchPlan([string]$Mode, [string[]]$Command, [string]$Options) {
    # Leave scripted invocations, CLI flags and tmux command separators alone.
    $interactive = ($Mode -in 'Claude','Shell') -and ![Console]::IsInputRedirected -and ![Console]::IsOutputRedirected -and
        ($Command.Count -eq 0 -or ($Mode -eq 'Claude' -and $Command.Count -eq 1 -and $Command[0] -notmatch '^-|;'))
    $target = if ($Mode -eq 'Run' -and $Command.Count) { $Command[0] }
    $desktop = $target -ceq '/usr/local/bin/claude-desktop'
    $standalone = $desktop -and $Command.Count -eq 1
    $gui = $desktop -or $Mode -eq 'Browser' -or $target -cin '/usr/local/bin/claude-files','/usr/local/bin/claude-browser'
    $pointer = $gui -or $target -cin '/usr/local/bin/codex-desktop-isolated','/usr/local/bin/claude-open-file'
    $prefs = if ($pointer -or $interactive) { Get-LaunchPreferences $Options }
    [pscustomobject]@{
        Standalone = $standalone
        Interactive = $interactive
        RestoreWindow = $standalone -and $prefs.restoreWindow
        NativeDialogs = $standalone -and $prefs.nativeDialogs
        FilePaste = ($interactive -or $gui) -and $prefs.filePaste
        DragDrop = $desktop -and $prefs.dragDrop
        PointerSize = if ($pointer) { $prefs.pointerSize }
    }
}

function Get-WorkspaceArguments([string]$Action, [string]$Gateway, [string[]]$Command, [switch]$NativeDialogs,
                                [switch]$DesktopAlerts, [switch]$Xim) {
    if ($null -eq $Command) { $Command = @() }
    $address = [Net.IPAddress]::Parse($Gateway)
    if ($address.AddressFamily -ne 'InterNetwork') { throw 'Expected an IPv4 gateway.' }
    $prefix = @('-d','Claude-WSL','-u','root')
    if ($NativeDialogs) {
        if ($Action -cne 'run' -or $Command.Count -ne 1 -or $Command[0] -cne '/usr/local/bin/claude-desktop') {
            throw 'Expected the standalone Claude Desktop entry.'
        }
        $prefix += @('--cd','/')
        $native = @('/usr/bin/env','CLAUDE_NATIVE_DIALOGS=1')
        if ($DesktopAlerts) {
            $native += if ($env:CLAUDE_NO_DESKTOP_ATTENTION -eq '1') { 'CLAUDE_DESKTOP_ALERTS=standard' } else { 'CLAUDE_DESKTOP_ALERTS=auto' }
        }
        if ($Xim) { $native += 'CLAUDE_DESKTOP_XIM=1' }
        $Command = $native + $Command
    }
    $prefix + @('--exec','/usr/local/sbin/claude-workspace',$Action,$address.ToString()) + $Command
}
