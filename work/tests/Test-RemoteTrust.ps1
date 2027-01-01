# Windows PowerShell 5.1. Only synthetic files and the pre-service installer prefix.
$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot '..\rebuild\host\programdata\ClaudeWslRemote'
$base = Join-Path ([IO.Path]::GetTempPath()) ('remote-pins-' + [guid]::NewGuid().ToString('N'))
$workspace = Join-Path $base 'active'
$reference = Join-Path $base 'reference'
$state = Join-Path $base 'state'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
function Reject([scriptblock]$Action, [string]$Reason) {
    try { & $Action | Out-Null }
    catch { if ($_.Exception.Message -notmatch $Reason) { throw }; return }
    throw "Expected rejection: $Reason"
}
function Check([bool]$Ok) { if (!$Ok) { throw "Check failed at $($MyInvocation.ScriptLineNumber)" } }
try {
    $null = [IO.Directory]::CreateDirectory($base)
    $common = [IO.File]::ReadAllText((Join-Path $source 'Common.ps1'))
    $common = $common.Replace('$env:ProgramData', '$PSScriptRoot').Replace("'ClaudeWslRemote'", "'state'")
    $common += [Environment]::NewLine + 'function Assert-Admin { if (!$adminAllowed) { throw "admin denied" } }'
    [IO.File]::WriteAllText((Join-Path $base 'Common.ps1'), $common)
    . (Join-Path $base 'Common.ps1')
    Check ($script:RemoteRoot -eq $state)
    $adminAllowed = $true
    $installer = Join-Path $base 'Install-Host.ps1'
    $code = [IO.File]::ReadAllText((Join-Path $source 'Install-Host.ps1'))
    $prefix = $code.Substring(0,$code.IndexOf('$existingService = Get-Service'))
    Check ($prefix -notmatch 'Get-Service|wsl.exe|icacls|ScheduledTask|Firewall|Start-Process')
    Write-Utf8 $installer ($prefix + 'if ($resuming) { return "resume" }; return $pinnedFiles')
    foreach ($file in 'Prepare-Bridge.ps1','Initialize-Workspace.ps1','Manage-Remote.ps1') {
        Write-Utf8 (Join-Path $base $file) 'throw "never execute"'
    }
    $expected = @('outputs\Start-Claude-WSL.ps1','modules\proxy\windows\Proxy.ps1','runtime\prepare-proxy.cjs',
        'modules\proxy\windows\prepare-proxy.cjs','runtime\proxy\mihomo.exe',
        'runtime\subscription.cjs','modules\subscriptions\windows\subscription.cjs','modules\subscriptions\windows\clash-groups.cjs',
        'modules\subscriptions\windows\vendor\js-yaml.min.js','outputs\verified-egress.py',
        'modules\subscriptions\linux\receive-subscription.py','modules\subscriptions\linux\read-subscription.py','outputs\Launch.ps1')
    Check (($expected -join ',') -ceq ($script:RemoteDependencies -join ','))
    foreach ($dir in $workspace,$reference) {
        foreach ($name in $expected) {
            $file = Join-Path $dir $name
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
            Write-Utf8 $file "sample $name"
        }
    }
    # Everything that these scripts load must be bound too.
    $repository = Join-Path $PSScriptRoot '..\..'
    foreach ($name in $expected -like '*.cjs') {
        $folder = [IO.Path]::GetDirectoryName((Join-Path $repository $name))
        $code = [IO.File]::ReadAllText((Join-Path $repository $name))
        foreach ($match in [regex]::Matches($code, "['``""](\.\.?/[^'``""]+\.(?:cjs|js|py))['``""]")) {
            $loaded = [IO.Path]::GetFullPath((Join-Path $folder $match.Groups[1].Value)).Substring([IO.Path]::GetFullPath($repository).TrimEnd('\').Length + 1)
            if ($loaded -notin $expected) { throw "Unbound dependency of ${name}: $loaded" }
        }
    }
    # The launcher dot-sources the rest after the exit was verified, and only for other commands.
    $code = [IO.File]::ReadAllText((Join-Path $repository 'outputs\Start-Claude-WSL.ps1'))
    foreach ($match in [regex]::Matches($code, "(?m)^\s*\. \(Join-Path \`$taskRoot '([^']+)'\)")) {
        if ($match.Groups[1].Value.Replace('/','\') -notin $expected) { throw "Unbound launcher module: $match" }
    }
    Check ([IO.File]::ReadAllText((Join-Path $repository 'modules\proxy\windows\Proxy.ps1')) -notmatch '(?m)^\s*\. ')
    $version = Get-RemoteVersionHash $reference
    Check ($version -match '^[0-9A-F]{64}$')
    Reject { & $installer $workspace -RebindTrustedVersion $version } 'without an existing owner'
    $pins = @(& $installer $workspace)
    Check ($pins.Count -eq $expected.Count)
    $owner = [pscustomobject]@{Workspace=$workspace;Account=$identity.Name;Sid=$identity.User.Value;Stage='Installing'
        PinnedFiles=$pins;HostIP='sample';Extra=@{Nested=@{Text="test-$([char]0x4E2D)"}}}
    Assert-RemoteBinding $owner $workspace
    $handles = [Collections.Generic.List[IO.Stream]]::new()
    try {
        Assert-RemoteBinding $owner $workspace -Handles $handles
        Check ($handles.Count -eq $expected.Count)
        Reject { Write-Utf8 $pins[0].Path 'changed' } 'WriteAllText'
    } finally { foreach ($handle in $handles) { $handle.Dispose() } }
    foreach ($pin in $pins) {
        $original = [IO.File]::ReadAllText($pin.Path)
        Write-Utf8 $pin.Path 'changed'
        Reject { Assert-RemoteBinding $owner $workspace } 'dependency changed'
        [IO.File]::Move($pin.Path, ($pin.Path + '.away'))
        Reject { Assert-RemoteBinding $owner $workspace } 'GetAttributes'
        if ($pin.Path -eq (Join-Path $workspace 'outputs\Launch.ps1')) {
            $owner.PinnedFiles = @(& $installer $workspace)
            Check ($owner.PinnedFiles.Count -eq ($expected.Count - 1))
            Assert-RemoteBinding $owner $workspace -Provision
            Reject { Assert-RemoteBinding $owner $workspace } 'Incomplete'
            Write-Utf8 $pin.Path $original
            Reject { Assert-RemoteBinding $owner $workspace -Provision } 'list changed'
            $owner.PinnedFiles = $pins
        } else {
            Reject { & $installer $workspace } 'GetAttributes'
            Write-Utf8 $pin.Path $original
        }
    }
    $null = [IO.Directory]::CreateDirectory($state)
    $devices = Join-Path $state 'clients.json'
    Write-Utf8 $devices 'sample devices'
    Reject { & $installer $workspace } 'without owner'
    function Save-Sample { Write-Utf8 $script:OwnerFile ($owner | ConvertTo-Json -Depth 10) }
    Save-Sample
    Check ((& $installer $workspace) -eq 'resume')
    $owner.Stage = 'Installed'
    Save-Sample
    Check ((& $installer $workspace) -match 'No installation changes')
    # Records of earlier releases. Their files can still be in the folder, which must not make them valid.
    $former = @(foreach ($name in 'outputs\Start-Claude-WSL.ps1','runtime\prepare-proxy.cjs','runtime\proxy\mihomo.exe',
        'runtime\subscription.cjs','runtime\clash-groups.cjs','runtime\vendor\js-yaml.min.js',
        'outputs\verified-egress.py','outputs\receive-subscription.py','outputs\read-subscription.py','outputs\Launch.ps1') {
        $file = Join-Path $workspace $name
        if ($name -notin $expected) {
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
            Write-Utf8 $file "former $name"
        }
        [pscustomobject]@{Path=$file; Sha256=(Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash}
    })
    # The release that moved only the subscription module, without and with Launch.ps1.
    $moved = @($pins | Where-Object { $_.Path -notlike '*\modules\proxy\*' })
    Check ($moved.Count -eq 11)
    foreach ($record in $moved[0..9],$moved) {
        $owner.PinnedFiles = $record
        Reject { Assert-RemoteBinding $owner $workspace } 'Incomplete'
        Reject { Assert-RemoteBinding $owner $workspace -Provision } 'Incomplete'
    }
    foreach ($count in 3,6,7,9,10) {
        $owner.PinnedFiles = if ($count -eq 7) { $former[0..5] + $former[-1] } else { $former[0..($count - 1)] }
        Save-Sample
        Reject { & $installer $workspace } 'Incomplete'
        Reject { Assert-RemoteBinding $owner $workspace } 'Incomplete'
        Reject { Assert-RemoteBinding $owner $workspace -Provision } 'Incomplete'
        & $installer $workspace -RebindTrustedVersion $version
        Assert-RemoteBinding (Read-Owner) $workspace
    }
    $owner.PinnedFiles = $former[0..4]
    Save-Sample
    Reject { & $installer $workspace -RebindTrustedVersion $version } 'Invalid remote dependency'
    $owner.PinnedFiles = $former[0..2]
    Save-Sample
    $original = [IO.File]::ReadAllText($script:OwnerFile)
    Reject { & $installer $workspace } 'Incomplete'
    # Stop at the gate. No tasks, readiness probes, logs or launcher are run.
    foreach ($entry in 'Initialize-Workspace.ps1','Prepare-Bridge.ps1') {
        $body = [IO.File]::ReadAllText((Join-Path $source $entry))
        $gate = [regex]::Match($body,'(?m)^[ \t]*Assert-RemoteBinding \$owner \$owner.Workspace.*$')
        Check $gate.Success
        Check ($body.Substring(0,$gate.Index) -notmatch 'Test-WorkspaceReady|ScheduledTask|& \$launcher')
        Reject { & ([scriptblock]::Create($gate.Value)) } 'Incomplete'
    }
    Reject { Assert-RemoteBinding $owner '..\other' } 'absolute local'
    Reject { & $installer $workspace -RebindTrustedVersion 'yes' } 'RebindTrustedVersion'

    Reject { & $installer $reference -RebindTrustedVersion $version } 'Different bound'
    $adminAllowed = $false
    Reject { & $installer $workspace -RebindTrustedVersion $version } 'admin denied'
    $adminAllowed = $true
    Write-Utf8 $pins[4].Path 'changed'
    Reject { & $installer $workspace -RebindTrustedVersion $version } 'does not match'
    Check ([IO.File]::ReadAllText($script:OwnerFile) -ceq $original)
    $owner.PinnedFiles[1] = [pscustomobject]@{Path=(Join-Path $base 'outside');Sha256=$former[1].Sha256}
    Save-Sample
    Reject { & $installer $workspace -RebindTrustedVersion $version } 'Invalid remote dependency'
    $owner.PinnedFiles[1] = $pins[0]
    Save-Sample
    Reject { & $installer $workspace -RebindTrustedVersion $version } 'Invalid remote dependency'
    $owner.PinnedFiles = $former[0..2]
    $owner.Sid = 'wrong'
    Save-Sample
    Reject { & $installer $workspace -RebindTrustedVersion $version } 'Windows account'
    Write-Utf8 $script:OwnerFile $original
    Write-Utf8 $pins[4].Path ('sample ' + $expected[4])
    $previous = @(Get-ChildItem -LiteralPath $state -Filter '*.bak').Name
    & $installer $workspace -RebindTrustedVersion $version
    $restored = Read-Owner
    Assert-RemoteBinding $restored $workspace
    Check ($restored.Stage -eq 'Installed' -and $restored.HostIP -eq 'sample' -and $restored.Extra.Nested.Text -ceq $owner.Extra.Nested.Text)
    Check ([IO.File]::ReadAllText($devices) -ceq 'sample devices')
    $backup = Get-ChildItem -LiteralPath $state -Filter '*.bak' | Where-Object { $_.Name -notin $previous }
    Check ([IO.File]::ReadAllText($backup.FullName) -ceq $original)
    Write-Utf8 $pins[6].Path 'release 2'
    Reject { & $installer $workspace } 'dependency changed'
    Reject { & $installer $workspace -RebindTrustedVersion $version } 'does not match'
    Write-Utf8 (Join-Path $reference $expected[6]) 'release 2'
    & $installer $workspace -RebindTrustedVersion (Get-RemoteVersionHash $reference)
    Assert-RemoteBinding (Read-Owner) $workspace
    # Update each proxy dependency independently. Use the real release bytes
    # only as data, never launch a proxy or read an installed owner.
    foreach ($relative in 'modules\proxy\windows\Proxy.ps1','modules\proxy\windows\prepare-proxy.cjs','modules\subscriptions\windows\clash-groups.cjs') {
        $oldVersion = Get-RemoteVersionHash $reference
        $before = [IO.File]::ReadAllText($script:OwnerFile)
        $release = Join-Path $PSScriptRoot "..\..\$relative"
        [IO.File]::Copy($release, (Join-Path $workspace $relative), $true)
        Reject { Assert-RemoteBinding (Read-Owner) $workspace } ('dependency changed:.*' + [regex]::Escape($relative))
        Reject { & $installer $workspace } 'dependency changed'
        Reject { & $installer $workspace -RebindTrustedVersion $oldVersion } 'does not match'
        Check ([IO.File]::ReadAllText($script:OwnerFile) -ceq $before)
        [IO.File]::Copy($release, (Join-Path $reference $relative), $true)
        $trusted = Get-RemoteVersionHash $reference
        Check ($trusted -ne $oldVersion)
        & $installer $workspace -RebindTrustedVersion $trusted
        Assert-RemoteBinding (Read-Owner) $workspace
        Check ([IO.File]::ReadAllText($devices) -ceq 'sample devices')
    }
    'Remote trust fixtures passed.'
} finally {
    if ((Split-Path -Leaf $base) -match '^remote-pins-[a-f0-9]{32}$' -and
        (Split-Path -Parent $base) -eq [IO.Path]::GetTempPath().TrimEnd('\')) {
        Remove-Item -LiteralPath $base -Recurse -Force
    }
}
