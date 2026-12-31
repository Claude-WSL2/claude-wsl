# Enrolment and revocation of remote SSH devices with simulated Windows and WSL commands.
# Uses synthetic keys and a temporary folder. Runs in Windows PowerShell 5.1 and in pwsh on Linux.
$ErrorActionPreference = 'Stop'
$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../rebuild/host/programdata/ClaudeWslRemote'))
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('remote-clients-' + [guid]::NewGuid().ToString('N'))
$inner = Join-Path $scratch 'inner_keys'
$fixture = @{owner=$true; admin=$true; rules=@{}; failFirewall=$false; tail='Running'}
# Windows has a python3 alias that only opens the Microsoft Store.
$python = if ($env:OS -eq 'Windows_NT') { 'python' } else { 'python3' }
function Check([bool]$Ok, [string]$Label) { if (!$Ok) { throw "FAIL $Label" } }
function Edit([string]$Text, [string]$Old, [string]$New) {
    if (!$Text.Contains($Old)) { throw "The source no longer contains $Old" }
    $Text.Replace($Old, $New)
}
function Use-Keygen { $global:LASTEXITCODE = 0 }
function Get-NetFirewallRule { param($Name, $ErrorAction) @($fixture.rules.Keys) | Where-Object { $_ -like $Name } | ForEach-Object { [pscustomobject]@{Name=$_} } }
function Remove-NetFirewallRule { process { $fixture.rules.Remove($_.Name) } }
function New-NetFirewallRule {
    param($Name, $DisplayName, $Direction, $Action, $Protocol, $LocalPort, $LocalAddress, $RemoteAddress, $InterfaceAlias, $Profile)
    if ($fixture.failFirewall) { throw 'firewall refused' }
    $fixture.rules[$Name] = "$Direction $Action $Protocol $LocalAddress`:$LocalPort from $RemoteAddress on $InterfaceAlias"
}
function Manage([hashtable]$Options) {
    try { "$(& (Join-Path $scratch 'Manage-Remote.ps1') @Options)" } catch { 'REFUSED ' + $_.Exception.Message }
}
# Python writes CRLF on Windows; WSL does not.
function Read-Inner { [IO.File]::ReadAllText($inner).Replace("`r`n", "`n") }
function Get-State {
    $rules = @($fixture.rules.Keys | Sort-Object | ForEach-Object { "$_=$($fixture.rules[$_])" }) -join ';'
    $outer = [IO.File]::ReadAllText((Join-Path $scratch 'state/authorized_keys')).Trim()
    # Windows PowerShell and pwsh lay out JSON differently.
    $clients = [IO.File]::ReadAllText((Join-Path $scratch 'state/clients.json')) -replace '\s+'
    ($outer, $clients, (Read-Inner).Trim(), $rules) -join "`n--`n"
}
function Check-State([string]$Expected, [string]$Label) {
    $actual = Get-State
    Check ($actual -ceq $Expected) "$Label`nexpected:`n$Expected`nactual:`n$actual"
}
function Refuse([hashtable]$Options, [string]$Reason) {
    $before = Get-State
    $result = Manage $Options
    Check ($result -like "REFUSED *$Reason*") "expected refusal '$Reason', got '$result'"
    Check-State $before "'$Reason' changed the enrolled devices"
}
function New-Key([string]$Name, [string]$Text) {
    $path = Join-Path $scratch "$Name.pub"
    [IO.File]::WriteAllText($path, $Text)
    $path
}
try {
    $null = [IO.Directory]::CreateDirectory((Join-Path $scratch 'state'))
    $common = [IO.File]::ReadAllText((Join-Path $source 'Common.ps1'))
    $common = Edit $common '$env:ProgramData' '$PSScriptRoot'
    $common = Edit $common "'ClaudeWslRemote'" "'state'"
    $common = Edit $common '"$env:WINDIR\System32\OpenSSH\ssh-keygen.exe"' 'Use-Keygen'
    $common = Edit $common '$env:TEMP' '$PSScriptRoot'
    # The key list of the workspace is edited by the real Python code, on a temporary file.
    $common += @'

function Assert-Admin { if (!$fixture.admin) { throw 'admin denied' } }
function Assert-Owner($Owner) { if (!$fixture.owner) { throw 'other Windows account' } }
function Get-TailStatus {
    [pscustomobject]@{BackendState=$fixture.tail; Peer=[pscustomobject]@{
        a=[pscustomobject]@{TailscaleIPs=@('100.64.0.2')}; b=[pscustomobject]@{TailscaleIPs=@('100.64.0.3')}}}
}
function Invoke-LinuxPython([string]$Code, [string[]]$Arguments = @()) {
    $Code = Edit $Code "'/home/claude/.local/share/cursor-ssh/authorized_keys'" "r'$inner'"
    $file = Join-Path $scratch 'edit.py'
    Write-Utf8 $file ("import os`nos.chown = lambda *a: None`n" + $Code)
    & $python -B $file @Arguments
    if ($LASTEXITCODE -ne 0) { throw 'WSL management command failed' }
}
'@
    [IO.File]::WriteAllText((Join-Path $scratch 'Common.ps1'), $common)
    Copy-Item -LiteralPath (Join-Path $source 'Manage-Remote.ps1') -Destination $scratch
    if (!$env:WINDIR) { $env:WINDIR = $scratch }
    $owner = @{Account='HOST\owner'; Sid='S-1-5-21-1'; User='owner'; HostIP=''; InterfaceAlias='Tailscale'}
    function Save-Owner { [IO.File]::WriteAllText((Join-Path $scratch 'state/owner.json'), ($owner | ConvertTo-Json)) }
    Save-Owner
    [IO.File]::WriteAllText((Join-Path $scratch 'state/clients.json'), '[]')
    [IO.File]::WriteAllText((Join-Path $scratch 'state/authorized_keys'), "`n")
    $local = 'ssh-ed25519 AAAALocalCursor local-cursor'
    [IO.File]::WriteAllText($inner, "$local`n")

    $laptop = @{Action='AddClient'; Name='laptop'; TailIP='100.64.0.2'
        HostPublicKey=(New-Key 'h1' 'ssh-ed25519 AAAAHostOne me@laptop'); WslPublicKey=(New-Key 'w1' "ssh-ed25519 AAAAWslOne me`n")}
    $tablet = @{Action='AddClient'; Name='tablet'; TailIP='100.64.0.3'
        HostPublicKey=(New-Key 'h2' 'ssh-ed25519 AAAAHostTwo'); WslPublicKey=(New-Key 'w2' 'ssh-ed25519 AAAAWslTwo')}
    function With([hashtable]$Base, [hashtable]$Change) { $copy = $Base.Clone(); foreach ($k in $Change.Keys) { $copy[$k] = $Change[$k] }; $copy }

    Refuse $laptop 'ConfigureNetwork must succeed first'
    $owner.HostIP = '100.64.0.1'; Save-Owner
    $empty = Get-State
    $fixture.owner = $false; Refuse $laptop 'other Windows account'; $fixture.owner = $true
    $fixture.admin = $false; Refuse $laptop 'admin denied'; $fixture.admin = $true
    $fixture.tail = 'Stopped'; Refuse $laptop 'Tailscale is not running'; $fixture.tail = 'Running'
    Refuse (With $laptop @{TailIP='192.168.1.2'}) 'Expected a Tailscale IPv4 address'
    Refuse (With $laptop @{TailIP='100.64.0.9'}) 'not a known Tailscale peer'
    Refuse (With $laptop @{WslPublicKey=$laptop.HostPublicKey}) 'Use distinct host and WSL keys'
    foreach ($text in 'command="cmd" ssh-ed25519 AAAAHostOne', 'ssh-rsa AAAAHostOne', 'AAAAHostOne') {
        Refuse (With $laptop @{HostPublicKey=(New-Key 'bad' $text)}) 'Expected one plain Ed25519 public key'
    }
    Write-Output 'PASS invalid devices'

    $fixture.failFirewall = $true
    Check ((Manage $laptop) -eq 'REFUSED firewall refused') 'firewall failure is reported'
    Check-State $empty 'a failed enrolment is rolled back completely'
    $fixture.failFirewall = $false
    Check ((Manage $laptop) -like 'Enrolled laptop*') 'enrol laptop'
    $one = Get-State
    Check ((Manage $tablet) -like 'Enrolled tablet*') 'enrol tablet'
    $restrict = 'no-agent-forwarding,no-port-forwarding,no-X11-forwarding,no-pty'
    Check ([IO.File]::ReadAllText((Join-Path $scratch 'state/authorized_keys')) -ceq (
        "from=`"100.64.0.2`",$restrict ssh-ed25519 AAAAHostOne claude-remote:laptop`n" +
        "from=`"100.64.0.3`",$restrict ssh-ed25519 AAAAHostTwo claude-remote:tablet`n")) 'host keys are bound to their address'
    $keys = Read-Inner
    Check ($keys.StartsWith("$local`n") -and $keys.Contains('no-agent-forwarding,no-X11-forwarding ssh-ed25519 AAAAWslTwo claude-remote:tablet')) 'workspace keys'
    Check ($fixture.rules['ClaudeWslRemote-tablet'] -ceq 'Inbound Allow TCP 100.64.0.1:22222 from 100.64.0.3 on Tailscale') 'firewall is limited to the device'
    foreach ($same in @{Name='laptop'}, @{TailIP='100.64.0.2'}, @{HostPublicKey=$laptop.HostPublicKey}, @{WslPublicKey=$laptop.WslPublicKey}) {
        Refuse (With (With $tablet @{Name='third'; TailIP='100.64.0.4'; HostPublicKey=(New-Key 'h3' 'ssh-ed25519 AAAAHostThree'); WslPublicKey=(New-Key 'w3' 'ssh-ed25519 AAAAWslThree')}) $same) 'already enrolled'
    }
    Write-Output 'PASS enrolment'

    Refuse @{Action='RevokeClient'; Name='unknown'} 'Client not enrolled'
    Check ((Manage @{Action='RevokeClient'; Name='tablet'}) -like 'Client revoked*') 'revoke tablet'
    Check-State $one 'revocation removes only this device'
    Check ((Manage @{Action='RevokeClient'; Name='laptop'}) -like 'Client revoked*') 'revoke laptop'
    Check ((Read-Inner) -ceq "$local`n") 'the local Cursor key stays'
    Check ($fixture.rules.Count -eq 0 -and ![IO.File]::ReadAllText((Join-Path $scratch 'state/authorized_keys')).Trim()) 'no remote access remains'
    Write-Output 'PASS revocation'
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0
