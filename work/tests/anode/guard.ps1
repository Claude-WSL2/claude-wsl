#Requires -RunAsAdministrator
# Local test host only. No third-party programs run in this elevated process.
param([Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{32}$')][string]$RunId,
      [Parameter(Mandatory)][int]$Controller, [switch]$Provision)
$ErrorActionPreference = 'Stop'
$state = Join-Path $env:LOCALAPPDATA 'Claude-WSL-Anode'
$run = Join-Path $state $RunId
$account = 'CWDesktopTest'
$login = Join-Path $state 'test-logon.xml'
$idFile = Join-Path $state 'account.sid'
$base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
$prefix = "CW-Anode-$RunId-"
$signal = Join-Path $run 'stop.request'
$flag = Join-Path $run 'phase.txt'
foreach ($path in @($state,$run)) {
    if ((Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected path' }
}
function Set-Phase([string]$s) { [IO.File]::AppendAllText($flag,$s + [Environment]::NewLine) }

function Get-TestAccount {
    $user = Get-LocalUser -Name $account -ErrorAction SilentlyContinue
    if (!$user) {
        if (!$Provision -or (Test-Path $login) -or (Test-Path $idFile) -or (Test-Path "C:\Users\$account")) {
            throw 'Account missing or conflicting local state'
        }
        $random = [byte[]]::new(32)
        $generator = [Security.Cryptography.RandomNumberGenerator]::Create()
        $generator.GetBytes($random)
        $generator.Dispose()
        $secret = ConvertTo-SecureString ('mX9!'+[Convert]::ToBase64String($random)) -AsPlainText -Force
        [Array]::Clear($random,0,$random.Length)
        $user = New-LocalUser -Name $account -Password $secret -Disabled -PasswordNeverExpires -UserMayNotChangePassword -Description 'Claude-WSL isolated GUI tests'
        try {
            $group = Get-LocalGroup -SID 'S-1-5-32-545'
            if (!(Get-LocalGroupMember -Group $group | Where-Object SID -eq $user.SID)) {
                Add-LocalGroupMember -Group $group -Member $user
            }
            [pscredential]::new("$env:COMPUTERNAME\$account",$secret) | Export-Clixml -LiteralPath $login -NoClobber
            [IO.File]::WriteAllText($idFile,$user.SID.Value)
        } catch {
            Remove-LocalUser -SID $user.SID
            throw
        } finally { $secret.Dispose() }
    }
    if ($user.Enabled -or $user.SID.Value -ne [IO.File]::ReadAllText($idFile) -or
        $user.Description -ne 'Claude-WSL isolated GUI tests' -or !(Test-Path $login) -or
        (Get-LocalGroupMember -SID 'S-1-5-32-544' | Where-Object SID -eq $user.SID)) {
        throw 'Unsafe test account'
    }
    return $user
}
function Test-Listening {
    $ip = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
    return ((@($ip.GetActiveTcpListeners() | Where-Object Port -eq 3389).Count + @($ip.GetActiveUdpListeners() | Where-Object Port -eq 3389).Count) -gt 0)
}
function Test-Disabled {
    (Get-ItemProperty -LiteralPath $base -Name fDenyTSConnections).fDenyTSConnections -eq 1
}
function Assert-Rules {
    $active=Get-NetFirewallProfile -PolicyStore ActiveStore
    if (@($active | Where-Object { $_.Enabled -eq 'True' -and $_.AllowLocalFirewallRules -ne 'False' }).Count -ne 3) {throw 'firewall profiles'}
    if ((Get-Service MpsSvc).Status -ne 'Running') {throw 'firewall service'}
    foreach ($proto in 'TCP','UDP') {
        $r=Get-NetFirewallRule -PolicyStore ActiveStore -Name ($prefix+$proto)
        $port=Get-NetFirewallPortFilter -AssociatedNetFirewallRule $r
        if ($r.Enabled -ne 'True' -or $r.Direction -ne 'Inbound' -or $r.Action -ne 'Block' -or $r.Profile -ne 'Any' -or $port.Protocol -ne $proto -or $port.LocalPort -ne '3389' -or $r.PrimaryStatus -ne 'OK') { throw "rule $proto" }
    }
}
function Reset-Listener {
    Restart-Service -Name TermService -Force -WarningAction SilentlyContinue
    if((Get-Service UmRdpService).Status -ne 'Running'){ Start-Service UmRdpService }
}
function Set-HostState([uint32]$enable) {
    $opt=Get-CimInstance -Namespace 'root/cimv2/terminalservices' -ClassName Win32_TerminalServiceSetting
    $response=Invoke-CimMethod -InputObject $opt -MethodName SetAllowTSConnections -Arguments @{AllowTSConnections=$enable;ModifyFirewallException=[uint32]0}
    if ($response.ReturnValue -ne 0) {throw "RDP state $($response.ReturnValue)"}
}

$created = @()
$changed = @()
$touchHost = $false
$user = $null
$secondary = $false
try {
    Set-Phase 'initial'
    $owner = Get-Process -Id $Controller
    if ($owner.SessionId -ne (Get-Process -Id $PID).SessionId -or
        !(Test-Disabled) -or (Test-Listening) -or (Test-Path $signal) -or
        (Get-ItemProperty -LiteralPath "$base\WinStations\RDP-Tcp").PortNumber -ne 3389 -or
        (Get-ItemProperty -LiteralPath $base).fDenyChildConnections -ne 0) {
        throw 'Expected disabled RDP, port 3389, enabled child sessions'
    }
    if ((Get-Service TermService).Status -ne 'Running' -or (Get-Service UmRdpService).Status -ne 'Running') {
        throw 'Unexpected RDP service state'
    }
    $user = Get-TestAccount
    foreach ($proto in 'TCP','UDP') {
        $n = $prefix+$proto
        New-NetFirewallRule -Name $n -DisplayName $n -Direction Inbound -Profile Any -Action Block -Enabled True -Protocol $proto -LocalPort 3389 -RemoteAddress Any -PolicyStore PersistentStore | Out-Null
        $created += $n
    }
    foreach ($profile in Get-NetFirewallProfile -PolicyStore PersistentStore) {
        if ($profile.Enabled -eq 'False') {
            $changed += $profile.Name
            Set-NetFirewallProfile -Profile $profile.Name -Enabled True
        }
    }
    Start-Sleep -Milliseconds 800
    Assert-Rules
    Set-Phase 'protected'
    if ($owner.HasExited -or (Test-Path $signal)) { throw 'cancelled' }
    $touchHost = $true
    Set-HostState 1
    Start-Sleep -Seconds 3
    if (!(Test-Listening)) { throw 'RDP listener did not start' }
    Assert-Rules
    if ((Get-Service seclogon).Status -eq 'Stopped') {
        Start-Service seclogon
        $secondary = $true
    }
    Enable-LocalUser -SID $user.SID
    Set-Phase 'ready'
    $limit = [datetime]::UtcNow.AddMinutes(20)
    while ([datetime]::UtcNow -lt $limit -and !$owner.HasExited -and !(Test-Path $signal)) {
        Start-Sleep -Seconds 2
        Assert-Rules
    }
} catch {
    Set-Phase ('error '+$_.InvocationInfo.ScriptLineNumber+' '+$_.Exception.Message)
} finally {
    Set-Phase 'restoring'
    try {
        if ($user) { Disable-LocalUser -SID $user.SID }
    } finally {
        if ($touchHost) {
            try { Set-HostState 0 } catch { Set-Phase 'fallback disable' }
            if (!(Test-Disabled)) { Set-ItemProperty -LiteralPath $base -Name fDenyTSConnections -Value 1 -Type DWord }
            Start-Sleep -Seconds 2
            if (Test-Listening) { Reset-Listener; Start-Sleep -Seconds 3 }
        }
        if ($secondary) { Stop-Service seclogon -ErrorAction Continue }
        if ((Test-Disabled) -and !(Test-Listening)) {
            foreach ($name in $changed) { Set-NetFirewallProfile -Profile $name -Enabled False }
            foreach ($n in $created) { Remove-NetFirewallRule -Name $n -PolicyStore PersistentStore }
            Set-Phase 'restored'
        } else { Set-Phase 'listener still active, kept block' }
    }
}
