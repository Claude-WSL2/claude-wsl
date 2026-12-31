# Run the real maintenance entry with a replaced launcher and wsl.exe. Needs no WSL and changes nothing.
$ErrorActionPreference = 'Stop'
$source = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).ProviderPath
$root = Join-Path ([IO.Path]::GetTempPath()) ('claude wsl maintenance ' + [Guid]::NewGuid().ToString('N'))
$engine = (Get-Process -Id $PID).Path
try {
    foreach ($name in 'outputs/Start-WSL-Maintenance.ps1','modules/app-maintenance/windows/Start-WSL-Maintenance.ps1') {
        $target = Join-Path $root $name
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        Copy-Item -LiteralPath (Join-Path $source $name) -Destination $target
    }
    [IO.File]::WriteAllText((Join-Path $root 'outputs/Start-Claude-WSL.ps1'),
        'param([string]$Mode) Write-Output "launcher $Mode"; exit [int]$env:TEST_LAUNCHER_EXIT')
    # A function takes precedence over wsl.exe and is visible to the called scripts.
    $run = Join-Path $root 'run.ps1'
    [IO.File]::WriteAllText($run, @'
param([string]$Mode)
function wsl.exe {
    if ($args -contains 'route') { $global:LASTEXITCODE = 0; return $env:TEST_ROUTE }
    Write-Output ('wsl ' + ($args -join '|'))
    $global:LASTEXITCODE = [int]$env:TEST_WSL_EXIT
}
& (Join-Path $PSScriptRoot 'outputs/Start-WSL-Maintenance.ps1') -Mode $Mode
exit $LASTEXITCODE
'@)
    function Invoke-Case([string]$Mode, [int]$Launcher, [int]$Wsl, [string]$Gateway) {
        $env:TEST_LAUNCHER_EXIT = $Launcher; $env:TEST_WSL_EXIT = $Wsl
        $env:TEST_ROUTE = '[{"dst":"default","gateway":"' + $Gateway + '"}]'
        $ErrorActionPreference = 'Continue'
        $script:text = (& $engine -NoProfile -ExecutionPolicy Bypass -File $run -Mode $Mode 2>&1 | Out-String -Width 4096)
        $script:code = $LASTEXITCODE
    }
    function Assert([bool]$Condition, [string]$Message) { if (!$Condition) { throw "$Message`nexit $code`n$text" } }

    Invoke-Case UpdateApps 1 0 '172.20.0.1'
    Assert ($code -eq 1 -and $text.Contains('launcher Init') -and !$text.Contains('wsl -d')) 'An unverified exit did not stop maintenance.'
    foreach ($gateway in '', '::1', 'x; id') {
        Invoke-Case UpdateApps 0 0 $gateway
        Assert ($code -eq 1 -and !$text.Contains('wsl -d')) "The gateway '$gateway' was accepted."
    }
    'ok   maintenance stops without a verified exit or a valid gateway'

    foreach ($exit in 0, 3) {
        Invoke-Case UpdateApps 0 $exit '172.20.0.1'
        Assert ($code -eq $exit) 'The exit code was lost.'
        Assert ($text.Contains('claude-workspace|admin|172.20.0.1|/usr/bin/setpriv|--no-new-privs|')) 'The workspace or its restrictions are missing.'
        Assert ($text.TrimEnd().EndsWith('|/usr/local/sbin/claude-update-apps')) 'Another command ran.'
    }
    Invoke-Case Shell 0 0 '172.20.0.1'
    Assert ($code -eq 0 -and $text.TrimEnd().EndsWith('|/bin/bash|--noprofile|--norc')) 'The shell did not open.'
    'ok   the old entry passes the mode and returns the exit code'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:TEST_LAUNCHER_EXIT, Env:TEST_WSL_EXIT, Env:TEST_ROUTE -ErrorAction SilentlyContinue
}
