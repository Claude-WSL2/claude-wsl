# Early bootstrap dependencies only. Every address is tried through the proxies this computer already has, then directly.
# curl.exe, unlike the .NET classes, ignores the proxy in the Windows settings, so it has to be told.
# Dot-source. Runs in Windows PowerShell 5.1 and PowerShell 7.
$runtime = Join-Path (Split-Path -Parent $PSScriptRoot) 'runtime'
$downloadProxy = ''  # Set while Start-DownloadProxy has a mihomo running

# The proxy that Windows would use for this address, PAC scripts included. Empty when there is none.
function Get-SystemProxy([string]$Url) {
    try { $proxy = [Net.WebRequest]::GetSystemWebProxy().GetProxy([Uri]$Url) } catch { return '' }
    # Without a proxy the answer is the address itself. A login never goes on a command line.
    if (!$proxy -or $proxy -eq [Uri]$Url -or $proxy.Scheme -ne 'http' -or $proxy.UserInfo) { return '' }
    'http://{0}:{1}' -f $proxy.Host, $proxy.Port
}
function Get-DownloadRoutes([string]$Url) {
    $routes = @($script:downloadProxy)
    if ($env:HTTPS_PROXY -or $env:ALL_PROXY) { $routes += 'environment' }
    $routes += Get-SystemProxy $Url
    @($routes | Where-Object { $_ }) + 'direct'
}
function New-DownloadError([string]$Url, [string]$Reason) {
    '下载失败：{0}（{1}）。如果这台电脑有代理软件，请先打开它的“系统代理”，再试一次。' -f $Url, $Reason
}
function Get-WebText([string]$Url) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    foreach ($route in Get-DownloadRoutes $Url) {
        if ($route -eq 'environment') { continue }  # Only curl reads these variables.
        $client = New-Object Net.WebClient
        try {
            $client.Headers.Add('User-Agent', 'claude-wsl-setup')
            $client.Proxy = if ($route -eq 'direct') { $null } else { New-Object Net.WebProxy $route }
            return [Text.Encoding]::UTF8.GetString($client.DownloadData($Url))
        } catch { $reason = $_.Exception.GetBaseException().Message } finally { $client.Dispose() }
    }
    throw (New-DownloadError $Url $reason)
}
# An interrupted download continues where it stopped, also after setup is started again.
function Save-Download([string]$Url, [string]$Target, [string]$Sha256) {
    Write-Host "正在下载 $Url"
    $part = "$Target.part"
    $length = { if (Test-Path -LiteralPath $part) { (Get-Item -LiteralPath $part).Length } else { 0 } }
    foreach ($route in Get-DownloadRoutes $Url) {
        $via = @(switch ($route) { 'environment' { } 'direct' { '--noproxy', '*' } default { '--proxy', $route } })
        Write-Host $(switch ($route) { 'environment' { '使用环境变量里的代理' } 'direct' { '直接连接' } default { "使用代理 $route" } })
        # Give up on a route after three attempts in a row without progress.
        for ($failures = 0; $failures -lt 3; Start-Sleep -Seconds 1) {
            $before = & $length
            $status = & (Join-Path $env:SystemRoot 'System32/curl.exe') --fail --location --connect-timeout 20 --speed-limit 1000 --speed-time 60 `
                --progress-bar --continue-at - --write-out '%{http_code}' --output $part @via $Url
            $code = $LASTEXITCODE
            if ($code -eq 0) {
                if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -eq $Sha256) { Move-Item -LiteralPath $part -Destination $Target -Force; return }
                Remove-Item -LiteralPath $part
                $reason = '文件校验不一致'
                break
            }
            $reason = "curl 错误 $code"
            # The server cannot continue this file, so start again.
            if ($before -and ($code -eq 33 -or $status -eq '416')) { Remove-Item -LiteralPath $part }
            if ((& $length) -gt $before) { $failures = 0 } else { $failures++ }
        }
    }
    throw (New-DownloadError $Url $reason)
}

# Images use a dedicated loopback listener and verify the exit before each request.
# The legacy package path checks reachability with the guest curl command.
function Start-DownloadProxy([string]$Address = '127.0.0.1', [int]$Port = 17898, [string]$Source = '127.0.0.1',
    [string[]]$Curl = (Join-Path $env:SystemRoot 'System32/curl.exe'), [string]$Test = 'http://archive.ubuntu.com/ubuntu/dists/noble/InRelease',
    [switch]$ForImage) {
    $script:downloadProxy = ''
    $program = [IO.Path]::GetFullPath((Join-Path $runtime 'proxy/mihomo.exe'))
    if (!(Test-Path -LiteralPath $program)) { return }
    # Setup may have been closed while its proxy was running.
    foreach ($id in @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue).OwningProcess | Sort-Object -Unique) {
        $owner = Get-Process -Id $id -ErrorAction SilentlyContinue
        if ($owner.Path -ne $program) { return }
        Stop-Process -InputObject $owner
        $null = $owner.WaitForExit(5000)
    }
    if ($ForImage) {
        $summary = & node.exe (Join-Path $PSScriptRoot 'Download-Proxy.cjs') $Address $Port $Source --image
    } else {
        $summary = & node.exe (Join-Path $PSScriptRoot 'Download-Proxy.cjs') $Address $Port $Source $Test (Get-SystemProxy $Test)
    }
    if ($LASTEXITCODE -ne 0) { return }
    Write-Host "正在连接下载用的代理：$summary"
    $log = Join-Path ([IO.Path]::GetTempPath()) 'claude-wsl-download'
    $script:downloadProcess = Start-Process -FilePath $program -PassThru -WindowStyle Hidden -RedirectStandardOutput "$log.out" -RedirectStandardError "$log.err" `
        -ArgumentList @('-d', ('"' + (Join-Path $runtime 'proxy') + '"'), '-f', ('"' + (Join-Path $runtime 'proxy/download.yaml') + '"'))
    $url = "http://${Address}:$Port"
    $command, $first = $Curl
    $first = @($first | Where-Object { $_ })
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($wait.Elapsed.TotalSeconds -lt 20 -and !$script:downloadProcess.HasExited) {
        if ($ForImage) {
            # Readiness only. No mirror request before the two HTTPS probes.
            if (Get-NetTCPConnection -LocalAddress $Address -LocalPort $Port -State Listen -OwningProcess $script:downloadProcess.Id -ErrorAction SilentlyContinue) {
                $script:downloadProxy = $url
                return
            }
            Start-Sleep -Milliseconds 500
            continue
        }
        $null = & $command @first --silent --fail --head --max-time 8 --proxy $url $Test
        if ($LASTEXITCODE -eq 0) { $script:downloadProxy = $url; return }
        Start-Sleep -Milliseconds 500
    }
    if ($ForImage) { throw '镜像代理启动失败。请检查代理设置后重试。' }
    Write-Host '这个代理没有响应，改用其他方式下载。' -ForegroundColor Yellow
    Stop-DownloadProxy
}
function Stop-DownloadProxy {
    $script:downloadProxy = ''
    if ($script:downloadProcess) {
        if (!$script:downloadProcess.HasExited) { Stop-Process -InputObject $script:downloadProcess; $null = $script:downloadProcess.WaitForExit(5000) }
        $script:downloadProcess = $null
    }
    Remove-Item -LiteralPath (Join-Path $runtime 'proxy/download.yaml') -Force -ErrorAction SilentlyContinue
}

# Ubuntu has a configured exit by this stage. Never enumerate bootstrap routes.
function Invoke-ImageCurl {
    & (Join-Path $env:SystemRoot 'System32/curl.exe') @args
}
function Get-ImageCurlOptions {
    if ($script:downloadProxy -ne 'http://127.0.0.1:17898' -or !$script:downloadProcess -or $script:downloadProcess.HasExited) {
        throw '无法启动固定出口代理。请核对代理设置和 mihomo 后重试，未直连下载 Ubuntu。'
    }
    # Disable curlrc, override NO_PROXY (all targets are remote), never follow redirects.
    @('-q', '--proxy', $script:downloadProxy, '--noproxy', 'localhost', '--proto', '=https',
      '--connect-timeout', '15', '--fail', '--write-out', '\n%{http_code}')
}
function Read-ImageText([string]$Url, [int]$Timeout) {
    $options = Get-ImageCurlOptions
    $lines = @(Invoke-ImageCurl @options --silent --max-time $Timeout $Url)
    if ($LASTEXITCODE -ne 0 -or $lines.Count -lt 2 -or $lines[-1] -ne '200') {
        throw '固定出口检测或读取 Ubuntu 校验清单失败。请检查线路后重试，不会直连或跟随跳转。'
    }
    ($lines[0..($lines.Count - 2)] -join "`n").Trim()
}
function Assert-ImageExit([string]$Expected) {
    $ip = $null
    if (![Net.IPAddress]::TryParse($Expected, [ref]$ip) -or $ip.AddressFamily -ne 'InterNetwork' -or $ip.ToString() -ne $Expected) {
        throw '请先填写最终出口 IPv4。'
    }
    foreach ($probe in 'https://api.ipify.org', 'https://ipv4.icanhazip.com') {
        if ((Read-ImageText $probe 8) -ne $Expected) {
            throw '固定出口与预期不符，已停止下载 Ubuntu。请核对代理和最终出口 IP 后重试。'
        }
    }
}
function Get-ImageManifest([string]$Url, [string]$Expected) {
    Assert-ImageExit $Expected
    $text = Read-ImageText $Url 30
    Assert-ImageExit $Expected
    $text
}
function Save-ImageDownload([string]$Url, [string]$Target, [string]$Sha256, [string]$Expected) {
    $part = "$Target.part"
    Write-Host "正在通过固定出口下载 $Url"
    while ($true) {
        Assert-ImageExit $Expected
        $options = Get-ImageCurlOptions
        $before = if (Test-Path -LiteralPath $part) { (Get-Item -LiteralPath $part).Length } else { 0 }
        $status = @(Invoke-ImageCurl @options --progress-bar --speed-limit 1000 --speed-time 60 --continue-at - --output $part $Url)
        $code = $LASTEXITCODE
        $http = $status[-1]
        if ($before -and ($code -eq 33 -or $http -eq '416')) {
            Remove-Item -LiteralPath $part
            continue
        }
        if ($http -notin '200','206' -or $code -ne 0) {
            if ($http -like '3*') { Remove-Item -LiteralPath $part -ErrorAction SilentlyContinue }
            throw 'Ubuntu 下载中断或服务器返回异常。请检查代理后重试，可续传未完成的镜像。'
        }
        Assert-ImageExit $Expected
        if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -eq $Sha256) {
            Move-Item -LiteralPath $part -Destination $Target -Force
            return
        }
        Remove-Item -LiteralPath $part
        if (!$before) { throw 'Ubuntu 镜像校验不一致，已丢弃文件。请重试。' }
        # A stale partial may belong to a previous release. Retry once from zero.
    }
}
