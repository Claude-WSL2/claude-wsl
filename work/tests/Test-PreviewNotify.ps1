$ErrorActionPreference='Stop'
$root=Resolve-Path "$PSScriptRoot/../../outputs"
$code=foreach($name in 'Clipboard-Files.cs','Desktop-Drop.cs','Native-Dialogs.cs','Preview-Shell.cs'){
    [IO.File]::ReadAllText((Join-Path $root $name))
}
$source=$code -join [Environment]::NewLine
$marker='using (var peer = Process.Start(start))'
if ($source.Split([string[]]@($marker),[StringSplitOptions]::None).Length -ne 2) {throw 'Missing isolated test seam'}
$fixture=@'
public sealed class NoticeProbe {
    public string events="";
    public void Progress(string stage){events+=stage+" ";}
    public void Notify(){events+="notify ";}
}
'@
$source=$source.Replace($marker, 'start.FileName=Environment.GetEnvironmentVariable("CW_TEST_PS"); start.Arguments="-NoProfile -NonInteractive -EncodedCommand "+Environment.GetEnvironmentVariable("CW_FIXTURE"); '+$marker)
Add-Type -TypeDefinition ($source+$fixture) -ReferencedAssemblies System.Windows.Forms,System.Drawing,System.Web.Extensions,System.Core
$env:CW_TEST_PS=Join-Path $PSHOME 'powershell.exe'
$env:CW_FIXTURE=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes(@'
'chooser {"action":"observer-ready"}'
'chooser {"action":"generating"}'
'chooser {"action":"notify"}'
'@
))
$probe=[NoticeProbe]::new()
$progress=[Delegate]::CreateDelegate([Action[string]],$probe,'Progress')
$callback=[Delegate]::CreateDelegate([Action],$probe,'Notify')
$result=[ClaudeFilePaste.NativeDialogs]::Run('127.0.0.1',$callback,$progress)
if ($result -or $probe.events -ne 'observer-ready generating notify ') {throw "Protocol failed $result $($probe.events)"}
$probe.events

$tray = [ClaudeFilePaste.PreviewShell]
$area = [Drawing.Rectangle]::new(-1600, -100, 1600, 1000)
$lost = [Drawing.Rectangle]::new(3000, 2500, 1000, 640)
if ($tray::Fit($lost, $area) -ne [Drawing.Rectangle]::new(-1000, 260, 1000, 640)) { throw 'Lost screen' }
if ($tray::Fit([Drawing.Rectangle]::new(-3000,-500,3000,2000), $area) -ne $area) { throw 'DPI fit' }
$state = @{ open=$true; monitor_alive=$true; verified_at=96; expected_ip='192.0.2.1'; reason='verified'
    kernel_lease='elements = { 192.0.2.2 expires 8s }'; probes=@(
        @{ok=$true;ip='192.0.2.1';endpoint='first'},@{ok=$true;ip='192.0.2.1';endpoint='second'}) }
function Assert-GuardLabel([string]$Label, [double]$Now=100) {
    $text=$tray::NetworkStatus(($state | ConvertTo-Json -Compress -Depth 5),$Now)
    if ($text -cne $Label) { throw "Expected $Label, got $text" }
}
Assert-GuardLabel '固定出口正常'
Assert-GuardLabel '出口核验已失效' 108
$state.probes[1].endpoint='first'
Assert-GuardLabel '状态未知'
$state.probes[1].endpoint='second'
$state.probes[1].ip='192.0.2.3'
Assert-GuardLabel '状态未知'
$state.probes[1].ip='192.0.2.1'
$state.reason='check_unanswered'
Assert-GuardLabel '正在重新核验'
$state.open=$false
$state.reason='egress_check_failed'
Assert-GuardLabel '已断网'
$state.reason='recovery_checks_pending'
Assert-GuardLabel '断网复核中'
$state.reason='manual_close'
Assert-GuardLabel '已手动断网'
$state.reason='verified'
$state.open=$true
Assert-GuardLabel '固定出口正常'
$state.monitor_alive=$false
Assert-GuardLabel '出口守卫未运行'
if ($tray::NetworkStatus('malformed',100) -ne '状态未知') { throw 'Unreadable status' }
'Guard states and screen recovery passed.'
