# Load just the installer functions. All system changes and signature checks are mocked.
$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot '../../outputs'
$libraries = 'Microsoft.Web.WebView2.Core.dll','Microsoft.Web.WebView2.WinForms.dll' | ForEach-Object {
    (Resolve-Path (Join-Path $source "../panel/webview2/$_")).Path
}
foreach ($library in $libraries) { $null = [Reflection.Assembly]::LoadFrom($library) }
Add-Type -Path (Join-Path $source 'Window.cs') -ReferencedAssemblies (@('System.Core','System.Drawing','System.Windows.Forms') + $libraries)
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $source 'Assist.ps1'), [ref]$null, [ref]$null)
foreach ($fn in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -like 'Install-*' }, $false)) {
    . ([scriptblock]::Create($fn.Extent.Text.Replace('$PSScriptRoot', '$fixture')))
}
function Get-AuthenticodeSignature($LiteralPath) {
    @{ Status=$status; SignerCertificate=@{Subject=$subject} }
}
function Start-Process($FilePath, $ArgumentList, $Verb, [switch]$Wait, [switch]$PassThru) {
    $calls.Add("$FilePath $ArgumentList $Verb")
    @{ ExitCode=$code }
}
function Assert-Blocked($task) {
    $calls.Clear()
    try { Install-Media $task } catch { if (!$calls.Count) { return }; throw }
    throw 'Expected rejection before launch'
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('cw-bootstrap-' + [guid]::NewGuid())
$fixture = New-Item -ItemType Directory -Path (Join-Path $root 'outputs')
$media = New-Item -ItemType Directory -Path (Join-Path $root 'runtime/bootstrap')
$calls = New-Object 'Collections.Generic.List[string]'
try {
    $blocked = $false
    try { Install-Node } catch { $blocked = $_.Exception.Message -like '*Node.js*' }
    if (!$blocked -or $calls.Count) { throw 'Missing Node must stop without downloading' }

    $lock = [IO.File]::ReadAllText((Join-Path $source 'bootstrap.json')) | ConvertFrom-Json
    foreach ($name in 'wsl','webview2') {
        $path = Join-Path $media $lock.$name.file
        $lock | ConvertTo-Json | Set-Content (Join-Path $fixture 'bootstrap.json')
        Assert-Blocked $name
        Set-Content -LiteralPath $path -Value 'fixture'
        Assert-Blocked $name
        $lock.$name.sha256 = (Get-FileHash -LiteralPath $path).Hash
        $lock | ConvertTo-Json | Set-Content (Join-Path $fixture 'bootstrap.json')
        $subject = 'O=Microsoft Corporation, C=US'
        $status = 'NotTrusted'
        Assert-Blocked $name
        $status = 'Valid'
        $subject = 'O=Microsoft Corporation Fake'
        Assert-Blocked $name
        $subject = 'O=Microsoft Corporation, C=US'
        $code = if ($name -eq 'wsl') { 3010 } else { 0 }
        Install-Media $name
        if ($name -eq 'wsl') {
            if ($calls.Count -ne 2 -or $calls[0] -notlike '*dism.exe */LimitAccess /NoRestart RunAs' -or
                $calls[1] -notlike '*msiexec.exe /i "*.msi" /passive /norestart RunAs') { throw 'Incorrect WSL command' }
        } elseif ($calls.Count -ne 1 -or $calls[0] -notlike '*.exe /silent /install *') { throw 'Incorrect WebView command' }
    }
    Write-Host 'Mock installers passed.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
