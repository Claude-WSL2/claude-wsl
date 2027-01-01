# Old Preview.cmd options become temporary launch options. Starts no app and never calls WSL.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).ProviderPath
$folder = Join-Path ([IO.Path]::GetTempPath()) ('preview-entry-' + [Guid]::NewGuid().ToString('N'))
$engine = (Get-Process -Id $PID).Path
$names = 'CLAUDE_NO_DESKTOP_TRAY', 'CLAUDE_NO_DESKTOP_NOTIFY', 'CLAUDE_NO_DESKTOP_ATTENTION', 'CLAUDE_NO_FILE_PASTE',
    'CLAUDE_NO_DESKTOP_DROP', 'CLAUDE_NO_DESKTOP_WAKE', 'CLAUDE_DESKTOP_XIM'
$saved = @{}
foreach ($name in $names) {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $null)
}
try {
    $null = New-Item -ItemType Directory -Path $folder
    Copy-Item -LiteralPath (Join-Path $root 'outputs/Start-Preview.ps1') -Destination $folder
    $capture = "param([string]`$Name)`n" + '$set = @($env:NAMES -split "," | Where-Object { [Environment]::GetEnvironmentVariable($_) -eq "1" })' +
        "`nWrite-Output `"`$Name `$(`$set -join ' ')`"`nexit 7`n"
    [IO.File]::WriteAllText((Join-Path $folder 'Start-App.ps1'), $capture)
    $env:NAMES = $names -join ','
    $cases = @(@('', ''), @('-NoTray', 'CLAUDE_NO_DESKTOP_TRAY'), @('-NoNotify', 'CLAUDE_NO_DESKTOP_NOTIFY'),
        @('-NoAttention', 'CLAUDE_NO_DESKTOP_ATTENTION'), @('-NoPaste', 'CLAUDE_NO_FILE_PASTE'),
        @('-NoDrop', 'CLAUDE_NO_DESKTOP_DROP'), @('-NoWake', 'CLAUDE_NO_DESKTOP_WAKE'), @('-Xim', 'CLAUDE_DESKTOP_XIM'),
        @('-NoTray -Xim', 'CLAUDE_NO_DESKTOP_TRAY CLAUDE_DESKTOP_XIM'))
    foreach ($case in $cases) {
        $options = @($case[0] -split ' ' | Where-Object { $_ })
        $output = "$(& $engine -NoProfile -ExecutionPolicy Bypass -File (Join-Path $folder 'Start-Preview.ps1') @options)".Trim()
        if ($LASTEXITCODE -ne 7) { throw "The exit code was lost for '$($case[0])': $LASTEXITCODE" }
        if ($output -cne "desktop $($case[1])".Trim()) { throw "Unexpected options for '$($case[0])': $output" }
    }
    Write-Output 'Preview entry options passed.'
    exit 0
} finally {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    $env:NAMES = $null
    if ([IO.Path]::GetFileName($folder) -match '^preview-entry-[0-9a-f]{32}$') { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
}
