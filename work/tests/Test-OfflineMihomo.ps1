# Windows PowerShell 5.1. Only run -ProxyOnly in a disposable copy with no download implementation.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ("offline mihomo " + [Guid]::NewGuid())
$folder = Join-Path $root 'outputs'
$exe = Join-Path $root 'runtime/proxy/mihomo.exe'
$media = Join-Path $root 'trusted media.exe'
$setup = Join-Path $folder 'Setup.ps1'
function Check-Media($Expected, [string[]]$Options) {
    $log = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setup -ProxyOnly @Options
    if ($LASTEXITCODE -ne $Expected -or ($Expected -and "$log" -notmatch '-ProxyOnly -Mihomo')) {
        throw "Unexpected result ($LASTEXITCODE): $log"
    }
}
try {
    $null = New-Item -ItemType Directory -Path $folder
    foreach ($name in 'Setup.ps1','Native-Process.ps1','Disk-Space.ps1') {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot "../../outputs/$name") -Destination $folder
    }
    $null = New-Item -ItemType Directory -Path (Join-Path $root 'modules/setup')
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../../modules/setup/windows') -Destination (Join-Path $root 'modules/setup') -Recurse
    Set-Content -LiteralPath (Join-Path $folder 'Download.ps1') -Value @'
function Start-DownloadProxy { throw 'Unexpected download proxy' }
function Get-ImageManifest { throw 'Unexpected network request' }
function Save-ImageDownload { throw 'Unexpected download' }
'@
    Add-Type -OutputAssembly $media -OutputType ConsoleApplication -TypeDefinition @'
public class Media {
    public static int Main(string[] args) {
        System.Console.WriteLine("Mihomo Meta v0");
        return args.Length == 1 && args[0] == "-v" ? 0 : 1;
    }
}
'@
    Check-Media 1
    Check-Media 1 @('-Mihomo', (Join-Path $root 'missing.exe'))
    Check-Media 1 @('-Mihomo', (Join-Path $env:SystemRoot 'System32/where.exe'))
    if (Test-Path -LiteralPath $exe) { throw 'Invalid media was installed' }
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $exe)
    Set-Content -LiteralPath $exe -Value 'corrupt'
    Check-Media 1
    Check-Media 0 @('-Mihomo', $media)
    if ((Get-FileHash $media).Hash -ne (Get-FileHash $exe).Hash) { throw 'Repair failed' }
    Check-Media 0
    Check-Media 0 @('-Mihomo', (Join-Path $root 'missing.exe'))
    Write-Output 'Local media validation, repair and reuse passed.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
