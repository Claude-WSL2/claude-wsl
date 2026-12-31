# Replace a copy of the program with a published commit: Test-Update.ps1 OWNER/REPOSITORY SHA
param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][string]$Sha)
$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).ProviderPath
$work = Join-Path ([IO.Path]::GetTempPath()) ('cw update ' + [guid]::NewGuid().ToString('N'))
$copy = Join-Path $work 'installed'
$zip = Join-Path $work 'release.zip'
try {
    $null = New-Item -ItemType Directory -Path (Join-Path $copy 'runtime/proxy'), (Join-Path $copy 'panel')
    [IO.File]::WriteAllText((Join-Path $copy 'runtime/proxy/exit.json'), 'private')
    [IO.File]::WriteAllText((Join-Path $copy 'panel/server.cjs'), 'old')
    # Keep the published archive integration test on hosted CI. Local runs are offline.
    if ($Sha -cnotmatch '\A[0-9a-f]{40}\z' -or $Repository -cnotmatch '\A[\w-]+/[\w.-]+\z') { throw 'Invalid revision' }
    if ($env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_ENVIRONMENT -eq 'github-hosted') {
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 300 -MaximumRedirection 0 -Uri "https://codeload.github.com/$Repository/zip/$Sha" -OutFile $zip
    } else {
        git -C $project archive --format=zip --prefix=release/ -o $zip $Sha
        if ($LASTEXITCODE) { throw 'FAIL archive' }
    }
    & python -B (Join-Path $PSScriptRoot 'test-update-guard.py') $Repository $Sha $zip $copy
    if ($LASTEXITCODE) { throw 'FAIL guarded update' }
    foreach ($dir in 'work/tests', '.github') {
        if (Test-Path -LiteralPath (Join-Path $copy $dir)) { throw "FAIL development files in update: $dir" }
    }
    if ([IO.File]::ReadAllText((Join-Path $copy 'runtime/proxy/exit.json')) -ne 'private') { throw 'FAIL private settings changed' }
    if (![IO.File]::ReadAllText((Join-Path $copy 'version.txt')).StartsWith("$Sha 20")) { throw 'FAIL version.txt' }
    if ((Get-FileHash (Join-Path $copy 'panel/server.cjs')).Hash -ne (Get-FileHash (Join-Path $project 'panel/server.cjs')).Hash) { throw 'FAIL files differ' }
    if (([IO.File]::ReadAllText((Join-Path $copy 'Claude-WSL.cmd'))) -notmatch "`r`n") { throw 'FAIL line endings of Claude-WSL.cmd' }
    Write-Output 'ok   the program is replaced and private settings stay'
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
