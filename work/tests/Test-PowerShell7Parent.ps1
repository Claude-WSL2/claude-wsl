# Every command of Claude-WSL.cmd, started from PowerShell 7, must reach Windows PowerShell 5.1 with working modules.
# Needs Windows and pwsh.exe. Runs a copy with replaced scripts: no WSL, no proxy, no window.
$ErrorActionPreference = 'Stop'
$source = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$root = Join-Path ([IO.Path]::GetTempPath()) ('claude wsl parent ' + [Guid]::NewGuid().ToString('N'))
$pwsh = (Get-Command pwsh.exe -CommandType Application | Select-Object -First 1).Source
$utf8 = New-Object Text.UTF8Encoding($true)
function Save([string]$Name, [string]$Text) {
    $file = Join-Path $root $Name
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
    [IO.File]::WriteAllText($file, $Text, $utf8)
}
try {
    # Get-FileHash is what the launcher and the window need. A launcher that cannot hash closes the network.
    $probe = @'
$hash = try { (Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash } catch { 'missing' }
[IO.File]::AppendAllText($env:TEST_PROBE, "$($PSVersionTable.PSEdition) $($hash.Length) $args`n")
'@
    $commands = [IO.File]::ReadAllText((Join-Path $source 'Claude-WSL.cmd'))
    $entry = Join-Path $root 'Claude-WSL.cmd'
    $preview = [IO.File]::ReadAllText((Join-Path $source 'outputs/Preview.cmd'))
    $maintenance = 'outputs\Start-WSL-Maintenance.ps1'
    $scripts = @([regex]::Matches($commands, '-File "%~dp0([^"]+\.ps1)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    foreach ($name in $scripts + 'outputs\Start-Preview.ps1') { if ($name -ne $maintenance) { Save $name $probe } }
    # The real maintenance window, up to the launcher it calls. A failed check must stop it there.
    Save 'outputs\Start-Claude-WSL.ps1' ($probe + "`nif (`$args -contains 'Init') { exit 1 }`n")
    foreach ($name in $maintenance, 'modules\app-maintenance\windows\Start-WSL-Maintenance.ps1') {
        Save $name ([IO.File]::ReadAllText((Join-Path $source $name)))
    }
    [IO.File]::WriteAllText($entry, $commands)
    [IO.File]::WriteAllText((Join-Path $root 'outputs\Preview.cmd'), $preview)
    # Without the fix the same probe must fail, or this test would prove nothing.
    $bare = Join-Path $root 'bare.cmd'
    [IO.File]::WriteAllText($bare, "@echo off`r`n`"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -ExecutionPolicy Bypass -File `"%~dp0outputs\Setup.ps1`"`r`n")

    # One PowerShell 7 runs everything, as a user's terminal does. Empty input answers the pause after a failure.
    Save 'terminal.ps1' @'
param([string]$File, [string]$Command)
$words = @($Command -split ' ' | Where-Object { $_ })
@() | & $File @words
exit $LASTEXITCODE
'@
    $env:TEST_PROBE = Join-Path $root 'probe.txt'
    function Invoke-FromPwsh([string]$File, [string]$Command) {
        [IO.File]::WriteAllText($env:TEST_PROBE, '')
        $ErrorActionPreference = 'Continue'
        $script:text = & $pwsh -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'terminal.ps1') -File $File -Command $Command 2>&1 | Out-String -Width 4096
        $script:code = $LASTEXITCODE
        $script:seen = @([IO.File]::ReadAllLines($env:TEST_PROBE))
    }

    Invoke-FromPwsh $bare 'none'
    if ($seen.Count -ne 1 -or $seen[0] -notlike 'Desktop 7 *') { throw "PowerShell 7 did not disturb the unprotected script: $seen`n$text" }
    'ok   without protection Windows PowerShell lacks Get-FileHash'

    $names = @([regex]::Matches($commands, '(?m)^if /I "%command%"=="([^"]+)"') | ForEach-Object { $_.Groups[1].Value } |
        Where-Object { $_ -notin 'help', 'forward' })
    if ($names -notcontains 'maintenance' -or $names -notcontains 'panel') { throw 'Could not read the command list.' }
    foreach ($name in $names) {
        Invoke-FromPwsh $entry $name
        if ($seen.Count -ne 1 -or $seen[0] -notlike 'Desktop 64 *') { throw "'$name' ran without its modules: $seen`n$text" }
        $expected = [int]($name -in 'maintenance', 'update')
        if ($code -ne $expected) { throw "'$name' returned $code.`n$text" }
    }
    "ok   $($names.Count) commands keep the modules of Windows PowerShell"
    Invoke-FromPwsh (Join-Path $root 'outputs\Preview.cmd') '-Check'
    if ($seen.Count -ne 1 -or $seen[0] -notlike 'Desktop 64 *') { throw "Preview.cmd ran without its modules: $seen`n$text" }
    'ok   the old preview entry keeps them too'
} finally {
    Remove-Item Env:TEST_PROBE -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
