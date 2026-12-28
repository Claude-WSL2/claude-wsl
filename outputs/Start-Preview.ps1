param([switch]$Check,[switch]$Interactive,[switch]$NoTray,[switch]$NoNotify,[switch]$NoAttention,[switch]$NoPaste,[switch]$NoDrop,[switch]$NoWake,[switch]$Xim)
$ErrorActionPreference='Stop'
trap {
    if ($Interactive) {
        Add-Type -AssemblyName System.Windows.Forms
        [void][Windows.Forms.MessageBox]::Show('体验版未能继续运行。请检查原面板固定出口、Linux 环境版本和 Claude 窗口状态。可在终端运行 Preview.cmd -Check 检查。','Claude-WSL')
        exit 1
    }
    break
}
$clock=[Diagnostics.Stopwatch]::StartNew()
$root=Split-Path -Parent $PSScriptRoot
$env:WSL_UTF8='1'
function Get-PreviewGateway($query,$output) {
    if (!$query.WaitForExit(12000)) { $query.Kill(); throw '固定出口检查超时。' }
    if ($query.ExitCode -ne 0) {throw '无法核验固定出口。'}
    $raw=$output.GetAwaiter().GetResult()
    $state=$raw | ConvertFrom-Json
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()/1000-$state.verified_at
    $good=@($state.probes | Where-Object {$_.ok -and $_.ip -eq $state.expected_ip} | Select-Object -ExpandProperty endpoint -Unique)
    $bad=@($state.probes | Where-Object {$_.ip -and $_.ip -ne $state.expected_ip})
    if (!$state.open -or !$state.monitor_alive -or $state.reason -ne 'verified' -or !$state.expected_ip -or
        $good.Count -lt 2 -or $bad.Count -or $age -lt 0 -or $age -ge 12 -or $state.kernel_lease -notmatch 'expires') {
        throw '固定出口尚未通过核验。请在原面板恢复网络后再试。'
    }
    return ([ipaddress]$state.gateway).ToString()
}
function Compress-PreviewSource([string]$Text) {
    $bytes=[Text.Encoding]::UTF8.GetBytes($Text)
    $stream=New-Object IO.MemoryStream
    $gzip=[IO.Compression.GzipStream]::new($stream,[IO.Compression.CompressionMode]::Compress)
    $gzip.Write($bytes,0,$bytes.Length)
    $gzip.Dispose()
    return [Convert]::ToBase64String($stream.ToArray())
}
function Read-PreviewFile($name) {return [IO.File]::ReadAllText((Join-Path $root $name))}
if (@(& wsl.exe --list --running --quiet) -notcontains 'Claude-WSL') {throw '请先在原控制面板启动隔离工作区。'}
$listed=$clock.ElapsedMilliseconds
$info=[Diagnostics.ProcessStartInfo]::new((Join-Path ([Environment]::SystemDirectory) 'wsl.exe'),'-d Claude-WSL -u root --cd / --exec /usr/local/sbin/claude-egress-guard status')
$info.UseShellExecute=$false
$info.CreateNoWindow=$true
$info.RedirectStandardOutput=$true
$info.StandardOutputEncoding=[Text.Encoding]::UTF8
$query=[Diagnostics.Process]::Start($info)
try {
    $output=$query.StandardOutput.ReadToEndAsync()
    $compileStart=$clock.ElapsedMilliseconds
    $code=foreach($name in 'Clipboard-Files.cs','Desktop-Drop.cs','Native-Dialogs.cs','Preview-Shell.cs'){Read-PreviewFile "outputs/$name"}
    Add-Type -TypeDefinition ($code -join [Environment]::NewLine) -ReferencedAssemblies System.Windows.Forms,System.Drawing,System.Web.Extensions,System.Core
    $built=$clock.ElapsedMilliseconds
    $gateway=Get-PreviewGateway $query $output
} finally { $query.Dispose() }
$guard=$clock.ElapsedMilliseconds
$starter=Read-PreviewFile 'work/linux/preview-start.py'
if ($Xim) { $starter=$starter.Replace('use_xim = False','use_xim = True') }
$script64=Compress-PreviewSource $starter
$portal=Read-PreviewFile 'work/linux/claude-native-dialogs'
if (!$NoNotify -and !$NoTray) {
    if (!$NoAttention) { $portal=(Read-PreviewFile 'work/linux/preview-attention.py')+[Environment]::NewLine+$portal }
    $portal=(Read-PreviewFile 'work/linux/preview-notify.py')+[Environment]::NewLine+$portal
}
if (!$Xim) {
    $portal=(Read-PreviewFile 'work/linux/preview-ime.py')+[Environment]::NewLine+$portal
}
if ($NoNotify) { $env:CLAUDE_NO_PREVIEW_NOTIFY='1' }
$portal64=Compress-PreviewSource $portal
if ($Check) {
    Write-Output "running=$listed ms guard+compile=$($guard-$listed) ms compile=$($built-$compileStart) ms prepared=$($clock.ElapsedMilliseconds) ms"
    & wsl.exe -d Claude-WSL -u root --cd / --exec /usr/bin/unshare --net /usr/sbin/runuser -u claude -- /usr/bin/python3 -IB -c "import base64,gzip,sys;compile(gzip.decompress(base64.b64decode(sys.argv[1])),'portal','exec');compile(gzip.decompress(base64.b64decode('$script64')),'starter','exec')" $portal64
    if ($LASTEXITCODE) { throw 'Linux launch syntax failed' }
    exit 0
}
if (!$NoWake -and [ClaudeFilePaste.PreviewShell]::Wake()) {exit 0}
$env:CW_PREVIEW_GATEWAY=$gateway
$env:CLAUDE_PREVIEW_COPY_ONLY='1'
$helpers=@()
$tray=$null
try {
    if (!$NoTray) {
        $tray=[ClaudeFilePaste.PreviewShell]::new($root)
        $progress=[Delegate]::CreateDelegate([Action[string]],$tray,'Progress')
        $callback=[Delegate]::CreateDelegate([Action],$tray,'Notify')
    }
    if (!$NoPaste -and $env:CLAUDE_NO_FILE_PASTE -ne '1') {
        . (Join-Path $PSScriptRoot 'Clipboard-Files.ps1')
        $helpers=@(Start-FilePasteHost $gateway gui -DesktopDrop:(!$NoDrop -and $env:CLAUDE_NO_DESKTOP_DROP -ne '1'))
    }
    $result=[ClaudeFilePaste.NativeDialogs]::Run($gateway,$script64,$portal64,$callback,$progress)
    if ($result) {throw '体验窗口启动失败或已退出，请核对原面板的隔离状态。'}
} finally {
    foreach($helper in $helpers){$helper.Dispose()}
    if ($tray){$tray.Dispose()}
}
