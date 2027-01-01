# Fixed-exit downloads of setup, with wrong exits, a poor line and stale parts. Needs Node.js, no WSL.
# Windows PowerShell 5.1, or PowerShell 7 on Linux with the stand-ins below.
param([string]$Mihomo)             # Also test the short-lived download proxy
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$project = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).ProviderPath
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('claude-download-test-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path (Join-Path $scratch 'outputs'), (Join-Path $scratch 'modules/download/windows'), (Join-Path $scratch 'runtime/proxy')
foreach ($folder in 'outputs', 'modules/download/windows') {
    foreach ($name in 'Download.ps1', 'Download-Proxy.cjs') { Copy-Item (Join-Path $project "$folder/$name") (Join-Path $scratch $folder) }
}
foreach ($name in 'prepare-proxy.cjs', 'subscription.cjs') { Copy-Item (Join-Path $project "runtime/$name") (Join-Path $scratch 'runtime') }
foreach ($name in 'subscriptions', 'proxy') {
    $null = New-Item -ItemType Directory -Path (Join-Path $scratch "modules/$name")
    Copy-Item (Join-Path $project "modules/$name/windows") (Join-Path $scratch "modules/$name") -Recurse
}
foreach ($name in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy') { [Environment]::SetEnvironmentVariable($name, $null) }
if ($env:OS -ne 'Windows_NT') {
    $bin = Join-Path $scratch 'System32'
    $null = New-Item -ItemType Directory -Path $bin
    $null = New-Item -ItemType SymbolicLink -Path (Join-Path $bin 'curl.exe') -Target (Get-Command curl).Source
    $null = New-Item -ItemType SymbolicLink -Path (Join-Path $bin 'node.exe') -Target (Get-Command node).Source
    $env:SystemRoot = $scratch
    $env:PATH += ":$bin"
    # PowerShell on Linux expands the * of --noproxy to file names. Windows does not.
    Set-Location (New-Item -ItemType Directory -Path (Join-Path $scratch 'empty'))
    function Get-NetTCPConnection {
        param($LocalAddress, $LocalPort, $State, $OwningProcess)
        if ($OwningProcess -and [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners().Port -contains $LocalPort) { $true }
    }
    function Start-Process { param($FilePath, $ArgumentList, [switch]$PassThru, $WindowStyle, $RedirectStandardOutput, $RedirectStandardError)
        $null = $PSBoundParameters.Remove('WindowStyle')
        Microsoft.PowerShell.Management\Start-Process @PSBoundParameters }
}
. (Join-Path $scratch 'outputs/Download.ps1')
function Confirm-That($Condition, $Text) {
    if (!$Condition) { throw "FAIL $Text`n$(Get-Content -LiteralPath $log -Raw)" }
    Write-Host "ok   $Text"
}
function Read-Log { $text = Get-Content -LiteralPath $log -Raw; Clear-Content -LiteralPath $log; $text }

$source = Join-Path $scratch 'source.bin'
$log = Join-Path $scratch 'requests.log'
$target = Join-Path $scratch 'target.bin'
$bytes = New-Object byte[] 2000000
(New-Object Random 1).NextBytes($bytes)
[IO.File]::WriteAllBytes($source, $bytes)
$sha256 = (Get-FileHash -LiteralPath $source).Hash.ToLowerInvariant()
$server = [Diagnostics.Process]::Start((New-Object Diagnostics.ProcessStartInfo -Property @{FileName='node'; UseShellExecute=$false
    Arguments=('"{0}" "{1}" "{2}"' -f (Join-Path $PSScriptRoot 'download-server.cjs'), $source, $log)}))
try {
    for ($i = 0; $i -lt 50 -and !(Test-Path -LiteralPath "$log.ports"); $i++) { Start-Sleep -Milliseconds 200 }
    Start-Sleep -Milliseconds 200
    $sitePort, $proxyPort = (Get-Content -LiteralPath "$log.ports" -Raw).Trim() -split ' '
    $null = New-Item -ItemType File -Force -Path $log
    $direct = "http://127.0.0.1:$sitePort"

    # The legacy bootstrap could look up the system proxy and go direct.
    foreach ($name in 'Get-SystemProxy', 'Get-DownloadRoutes', 'Get-WebText', 'Save-Download') {
        Confirm-That (!(Get-Command $name -ErrorAction SilentlyContinue)) "$name is gone"
    }
    $code = [IO.File]::ReadAllText((Join-Path $scratch 'outputs/Download.ps1')) +
        [IO.File]::ReadAllText((Join-Path $scratch 'modules/download/windows/Download.ps1'))
    Confirm-That ($code -notmatch 'GetSystemWebProxy|WebClient|WebRequest|env:\w*_PROXY') 'no system or environment proxy route'

    # Image requests exercise the real curl flags against two loopback listeners.
    # Only translate the production endpoints and TLS for this local HTTP fixture.
    & {
        $script:downloadProcess = $server
        $script:downloadProxy = 'http://127.0.0.1:17898'
        $expected = '192.0.2.5'
        $env:NO_PROXY = '*'
        $image = Join-Path $scratch 'ubuntu.wsl'
        $scenario = 'ok'
        function Invoke-ImageCurl {
            $a = @($args)
            if ($a[0] -ne '-q' -or $a[1] -ne '--proxy' -or $a[2] -ne $script:downloadProxy -or
                $a[5] -ne '--proto' -or $a[6] -ne '=https') { throw 'Unexpected curl route' }
            $a[2] = if ($scenario -eq 'dead') { 'http://127.0.0.1:9' } else { "http://127.0.0.1:$proxyPort" }
            $a[6] = '=http'
            $path = switch ($a[-1]) {
                'https://api.ipify.org' { 'probe-ok' }
                'https://ipv4.icanhazip.com' { "probe-$scenario" }
                default { ([uri]$a[-1]).AbsolutePath.TrimStart('/') }
            }
            if ($scenario -eq 'change') {
                if ($path -eq 'probe-change') { $path = if (Test-Path "$image.part") { 'probe-wrong' } else { 'probe-ok' } }
            }
            $a[-1] = "$direct/$path"
            if ($scenario -eq 'timeout') { $a[$a.IndexOf('--max-time') + 1] = '1' }
            & (Join-Path $env:SystemRoot 'System32/curl.exe') @a
        }
        function Expect-Stop($Action, $Label) {
            $stopped = $false
            try { & $Action } catch { Write-Host $_; $stopped = $true }
            Confirm-That ($stopped -and !(Test-Path $image)) $Label
        }
        function Check-Route($Pattern) {
            $requests = Read-Log
            Confirm-That ($requests -match $Pattern -and $requests -notmatch '(?m)^DIRECT |/escaped') "only proxy requests: $Pattern"
        }
        try {
            $null = Read-Log
            $script:downloadProxy = ''
            Expect-Stop { Get-ImageManifest "$direct/text" $expected } 'no image proxy'
            $script:downloadProxy = 'http://127.0.0.1:17898'
            Expect-Stop { Get-ImageManifest "$direct/text" '' } 'no expected IP'
            $script:downloadProcess = [pscustomobject]@{HasExited=$true}
            Expect-Stop { Get-ImageManifest "$direct/text" $expected } 'exited image proxy'
            $script:downloadProcess = $server
            Confirm-That (!(Read-Log)) 'no requests without prerequisites'
            $scenario = 'dead'
            Expect-Stop { Get-ImageManifest "$direct/text" $expected } 'unreachable proxy for the manifest'
            Expect-Stop { Save-ImageDownload "$direct/file" $image $sha256 $expected } 'unreachable proxy for the image'
            Confirm-That (!(Read-Log) -and !(Test-Path "$image.part")) 'an unreachable proxy never falls back to a direct request'
            foreach ($scenario in 'wrong','timeout','redirect') {
                Expect-Stop { Get-ImageManifest "$direct/text" $expected } "probe $scenario"
                $requests = Read-Log
                Confirm-That ($requests -match "proxy .*/probe-$scenario" -and $requests -notmatch '/text|(?m)^DIRECT |/escaped') 'no mirror request or direct access'
            }
            $scenario = 'ok'
            Confirm-That ((Get-ImageManifest "$direct/text" $expected) -match '^text') 'verified manifest'
            Check-Route 'site GET /text'
            Expect-Stop { Save-ImageDownload "$direct/redirect" $image $sha256 $expected } 'no redirect'
            Check-Route 'site GET /redirect'
            Expect-Stop { Save-ImageDownload "$direct/file" $image ('0' * 64) $expected } 'bad digest'
            Confirm-That (!(Test-Path "$image.part")) 'discard bad image'
            Check-Route 'site GET /file'
            $scenario = 'change'
            Expect-Stop { Save-ImageDownload "$direct/file" $image $sha256 $expected } 'changed exit after transfer'
            Check-Route 'site GET /probe-wrong'
            Confirm-That ((Get-FileHash "$image.part").Hash -eq $sha256) 'even correct bytes cannot override exit failure'
            Remove-Item "$image.part"
            $scenario = 'ok'
            foreach ($attempt in 1,2) {
                Expect-Stop { Save-ImageDownload "$direct/image-cut" $image $sha256 $expected } 'interrupted image'
                Confirm-That ((Get-Item "$image.part").Length -eq (300000 * $attempt)) 'keep image partial'
                Check-Route 'site GET /image-cut'
            }
            Save-ImageDownload "$direct/image-cut" $image $sha256 $expected
            Check-Route 'site GET /image-cut 600000'
            Confirm-That ((Get-FileHash $image).Hash -eq $sha256) 'resumed image matches'
            # Stopped between the last byte and the check, then a part of another release.
            foreach ($leftover in $bytes, (New-Object byte[] 5000)) {
                Remove-Item $image
                [IO.File]::WriteAllBytes("$image.part", $leftover)
                Save-ImageDownload "$direct/file" $image $sha256 $expected
                Check-Route 'site GET /file'
                Confirm-That ((Get-FileHash $image).Hash -eq $sha256 -and !(Test-Path "$image.part")) "leftover of $($leftover.Length) bytes does not block or damage the image"
            }
            Remove-Item $image
            Expect-Stop { Save-ImageDownload "$direct/missing" $image $sha256 $expected } 'missing image'
            Check-Route 'site GET /missing'
        } finally {
            $script:downloadProcess = $null
            $script:downloadProxy = ''
            $env:NO_PROXY = $null
        }
    }
    # Exercise a cold package listener failure without changing any host settings.
    & {
        [IO.File]::WriteAllText((Join-Path $scratch 'runtime/proxy/mihomo.exe'), '')
        function Get-NetTCPConnection { }
        function Start-Process { [pscustomobject]@{HasExited=$true} }
        $dir = Join-Path $scratch 'runtime/proxy'
        try {
            foreach ($file in 'upstreams.json', 'approved-exit.pin', 'exit.json') {
                $value = switch ($file) {
                    'upstreams.json' { '[]' }
                    'approved-exit.pin' { '192.0.2.1' }
                    'exit.json' { '{"type":"http","server":"192.0.2.1","port":8080}' }
                }
                [IO.File]::WriteAllText((Join-Path $dir $file), $value)
            }
            $failed = try { Start-DownloadProxy 192.0.2.2 17897 192.0.2.3; $false } catch { $true }
            Confirm-That ($failed -and $downloadProcess.HasExited -and !$downloadProxy -and (Test-Path (Join-Path $dir 'download.yaml'))) 'failed package listener never becomes a route'
        } finally {
            Stop-DownloadProxy
            foreach ($file in 'upstreams.json', 'approved-exit.pin', 'exit.json') {
                Remove-Item -LiteralPath (Join-Path $dir $file)
            }
        }
        Confirm-That (!$downloadProcess -and !(Test-Path (Join-Path $dir 'download.yaml'))) 'failed package listener leaves no proxy configuration'
    }
    if ($Mihomo) {
        Copy-Item -LiteralPath $Mihomo -Destination (Join-Path $scratch 'runtime/proxy/mihomo.exe')
        # A working proxy in the environment must never replace the fixed exit.
        $env:HTTP_PROXY = $env:HTTPS_PROXY = $env:ALL_PROXY = "http://127.0.0.1:$proxyPort"
        $failed = try { Start-DownloadProxy 127.0.0.1 17897 127.0.0.1; $false } catch { $true }
        Confirm-That ($failed -and !$downloadProxy) 'an environment proxy alone is refused'
        $dir = Join-Path $scratch 'runtime/proxy'
        [IO.File]::WriteAllText((Join-Path $dir 'upstreams.json'), '[]')
        [IO.File]::WriteAllText((Join-Path $dir 'approved-exit.pin'), '127.0.0.1')
        [IO.File]::WriteAllText((Join-Path $dir 'exit.json'), ('{"type":"http","server":"127.0.0.1","port":' + $proxyPort + '}'))
        try {
            Start-DownloadProxy 127.0.0.1 17897 127.0.0.1
            Confirm-That $downloadProxy 'the pinned package listener runs'
            $process = $downloadProcess
            $null = Read-Log
            $null = & (Join-Path $env:SystemRoot 'System32/curl.exe') -q --proxy $downloadProxy --max-time 8 --fail http://files.test/text
            Confirm-That ($LASTEXITCODE -eq 0 -and (Read-Log) -match 'proxy CONNECT files.test:80') 'only the pinned proxy carries downloads'
        } finally { Stop-DownloadProxy }
        Confirm-That ($process.HasExited -and !$downloadProxy -and !(Test-Path (Join-Path $dir 'download.yaml'))) 'it leaves nothing behind'
        [IO.File]::WriteAllText((Join-Path $dir 'exit.json'), '{"type":"http","server":"127.0.0.1","port":9}')
        try {
            Start-DownloadProxy 127.0.0.1 17897 127.0.0.1
            Confirm-That $downloadProxy 'a listener can exist with a dead exit'
            $null = Read-Log
            $null = & (Join-Path $env:SystemRoot 'System32/curl.exe') -q --silent --proxy $downloadProxy --max-time 8 --fail http://files.test/text
            Confirm-That ($LASTEXITCODE -ne 0 -and !(Read-Log)) 'a dead exit cannot switch to the environment proxy'
        } finally { Stop-DownloadProxy }
    }
    Write-Host 'All download tests passed.'
} finally {
    Stop-DownloadProxy
    $server.Kill()
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
