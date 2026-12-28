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
$result=[ClaudeFilePaste.NativeDialogs]::Run('127.0.0.1','','',$callback,$progress)
if ($result -or $probe.events -ne 'observer-ready generating notify ') {throw "Protocol failed $result $($probe.events)"}
$probe.events
