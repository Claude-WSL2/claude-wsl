# Downloads of setup through a proxy, with a poor line, and without a proxy. Needs Node.js, no WSL.
# Windows PowerShell 5.1, or PowerShell 7 on Linux with the stand-ins below.
param([string]$Mihomo,             # Also test the short-lived download proxy
    [switch]$ImageOnly,
    [switch]$PinnedOnly,
    [switch]$ChangeSystemProxy)    # On a DISPOSABLE Windows: check the real proxy setting
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$project = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('claude-download-test-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path (Join-Path $scratch 'outputs'), (Join-Path $scratch 'runtime/proxy')
foreach ($name in 'Download.ps1', 'Download-Proxy.cjs') { Copy-Item (Join-Path $project "outputs/$name") (Join-Path $scratch 'outputs') }
foreach ($name in 'prepare-proxy.cjs', 'clash-groups.cjs', 'subscription.cjs', 'vendor') { Copy-Item (Join-Path $project "runtime/$name") (Join-Path $scratch 'runtime') -Recurse }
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
$settings = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
try {
    for ($i = 0; $i -lt 50 -and !(Test-Path -LiteralPath "$log.ports"); $i++) { Start-Sleep -Milliseconds 200 }
    Start-Sleep -Milliseconds 200
    $sitePort, $proxyPort = (Get-Content -LiteralPath "$log.ports" -Raw).Trim() -split ' '
    $null = New-Item -ItemType File -Force -Path $log
    $direct = "http://127.0.0.1:$sitePort"

    if ($ChangeSystemProxy) {
        $powershell = (Get-Process -Id $PID).Path
        $ask = ". '$(Join-Path $scratch 'outputs/Download.ps1')'; Get-SystemProxy 'https://releases.ubuntu.com/'"
        Confirm-That (!(& $powershell -NoProfile -ExecutionPolicy Bypass -Command $ask)) 'Windows without a proxy'
        Set-ItemProperty -Path $settings -Name ProxyServer -Value "127.0.0.1:$proxyPort"
        Set-ItemProperty -Path $settings -Name ProxyEnable -Value 1
        Confirm-That ((& $powershell -NoProfile -ExecutionPolicy Bypass -Command $ask) -eq "http://127.0.0.1:$proxyPort") 'the proxy in the Windows settings is found'
        Set-ItemProperty -Path $settings -Name ProxyEnable -Value 0
    }

    $systemProxy = ''
    function Get-SystemProxy { $systemProxy }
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
            $a[2] = "http://127.0.0.1:$proxyPort"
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
            Confirm-That (!(Read-Log)) 'no requests without prerequisites'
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
        } finally {
            $script:downloadProcess = $null
            $script:downloadProxy = ''
            $env:NO_PROXY = $null
        }
    }
    if ($ImageOnly) { return }
    # Exercise a cold package listener failure without changing any host settings.
    & {
        [IO.File]::WriteAllText((Join-Path $scratch 'runtime/proxy/mihomo.exe'), '')
        function Get-SystemProxy { throw 'No system proxy lookup allowed' }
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
    if ($PinnedOnly) { return }
    Save-Download "$direct/file" $target $sha256
    Confirm-That ((Get-FileHash -LiteralPath $target).Hash -eq $sha256 -and (Read-Log) -notmatch 'proxy') 'without a proxy the download is direct'

    $systemProxy = "http://127.0.0.1:$proxyPort"
    Confirm-That ((Get-WebText 'http://files.test/text') -eq ('text ' + [char]0x4E2D + [char]0x6587)) 'a text comes through the system proxy'
    Remove-Item -LiteralPath $target
    Save-Download 'http://files.test/file' $target $sha256
    Confirm-That ((Get-FileHash -LiteralPath $target).Hash -eq $sha256 -and (Read-Log) -match 'proxy http://files.test/file') 'a file comes through the system proxy'

    Save-Download 'http://files.test/cut' $target $sha256
    $starts = @([regex]::Matches((Read-Log), 'site GET /cut (\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    Confirm-That ($starts.Count -eq 3 -and $starts[1] -gt 0 -and $starts[2] -gt $starts[1]) "a broken download continues: $($starts -join ', ')"

    # Stopped between the last byte and the check.
    [IO.File]::WriteAllBytes("$target.part", $bytes)
    Save-Download "$direct/file" $target $sha256
    Confirm-That (!(Test-Path -LiteralPath "$target.part")) 'a complete leftover does not block the download'
    [IO.File]::WriteAllBytes("$target.part", (New-Object byte[] 5000))
    Remove-Item -LiteralPath $target
    Save-Download "$direct/file" $target $sha256
    Confirm-That ((Get-FileHash -LiteralPath $target).Hash -eq $sha256) 'a damaged leftover is replaced'

    Remove-Item -LiteralPath $target
    $message = try { Save-Download "$direct/file" $target ('0' * 64); '' } catch { $_.Exception.Message }
    Confirm-That ($message -and !(Test-Path -LiteralPath $target) -and !(Test-Path -LiteralPath "$target.part")) 'a file with another checksum is refused'
    $message = try { Save-Download "$direct/missing" $target $sha256; '' } catch { $_.Exception.Message }
    Confirm-That ($message -match 'curl') 'a missing file is an error'

    $systemProxy = 'http://127.0.0.1:9'
    $null = Read-Log
    Save-Download "$direct/file" $target $sha256
    Confirm-That ((Get-WebText "$direct/text") -match '^text') 'a dead system proxy does not stop the installation'

    if ($Mihomo) {
        Copy-Item -LiteralPath $Mihomo -Destination (Join-Path $scratch 'runtime/proxy/mihomo.exe')
        $systemProxy = "http://127.0.0.1:$proxyPort"
        $failed = try { Start-DownloadProxy 127.0.0.1 17897 127.0.0.1; $false } catch { $true }
        Confirm-That ($failed -and !$downloadProxy) 'system proxy alone is refused'
        $dir = Join-Path $scratch 'runtime/proxy'
        [IO.File]::WriteAllText((Join-Path $dir 'upstreams.json'), '[]')
        [IO.File]::WriteAllText((Join-Path $dir 'approved-exit.pin'), '127.0.0.1')
        [IO.File]::WriteAllText((Join-Path $dir 'exit.json'), ('{"type":"http","server":"127.0.0.1","port":' + $proxyPort + '}'))
        $systemProxy = 'http://127.0.0.1:9'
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
        $systemProxy = "http://127.0.0.1:$proxyPort"
        try {
            Start-DownloadProxy 127.0.0.1 17897 127.0.0.1
            Confirm-That $downloadProxy 'a listener can exist with a dead exit'
            $null = Read-Log
            $null = & (Join-Path $env:SystemRoot 'System32/curl.exe') -q --silent --proxy $downloadProxy --max-time 8 --fail http://files.test/text
            Confirm-That ($LASTEXITCODE -ne 0 -and !(Read-Log)) 'a dead exit cannot switch to the system proxy'
        } finally { Stop-DownloadProxy }
    }
    Write-Host 'All download tests passed.'
} finally {
    if ($ChangeSystemProxy) { Set-ItemProperty -Path $settings -Name ProxyEnable -Value 0 }
    Stop-DownloadProxy
    $server.Kill()
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
