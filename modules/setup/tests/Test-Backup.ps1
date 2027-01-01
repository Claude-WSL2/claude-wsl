# PowerShell 7 on Linux, offline. Runs the real backup, restore and uninstall functions against a folder that
# plays the Linux home directory. setup-resume.sh and Test-Windows.ps1 use a real Ubuntu.
$ErrorActionPreference = 'Stop'
$work = Join-Path ([IO.Path]::GetTempPath()) ('cw-backup-' + [guid]::NewGuid().ToString('N'))
$root = Join-Path $work 'program'
$name = 'Claude-WSL'
$firewallRule = 'Claude-WSL-Proxy'
$proxyDirectory = Join-Path $root 'runtime/proxy'
$proxyExe = Join-Path $proxyDirectory 'mihomo.exe'
$record = Join-Path $root 'runtime/components.json'
$downloads = Join-Path $work 'downloads'
$InstallDirectory = Join-Path $work 'distro'
$backups = Join-Path $work 'backups'
$pending = Join-Path $backups 'pending.json'
$personal = 'projects', '.claude', '.gitconfig'
$wsl = Join-Path $work 'wsl'
$home2 = Join-Path $work 'home'
$calls = Join-Path $work 'calls'
. (Join-Path $PSScriptRoot '../../../outputs/Native-Process.ps1')
. (Join-Path $PSScriptRoot '../windows/Backup.ps1')
. (Join-Path $PSScriptRoot '../windows/Uninstall.ps1')
function Write-Phase { }
function Get-Distributions { if (!(Test-Path -LiteralPath (Join-Path $work 'gone'))) { $name } }
function Test-Installed { $true }
function Get-NetFirewallRule { }
function Get-Process { }
function Read-Host { $answer }
function Read-ExpectedIp { if ($ExpectedIp -ne '8.8.8.8') { throw 'No address' } }
function Get-UbuntuImage { 'image' }
function Confirm-That($Condition, $Text) { if (!$Condition) { throw "FAIL $Text" }; Write-Output "ok   $Text" }
function Get-Failure([scriptblock]$Action) { try { $null = & $Action 6>$null; '' } catch { $_.Exception.Message } }
function Get-Calls { if (Test-Path -LiteralPath $calls) { [IO.File]::ReadAllText($calls) } }
function Reset-Fixture {
    Remove-Item -LiteralPath $backups, $calls, (Join-Path $work 'gone'), (Join-Path $work 'break-tar'), (Join-Path $work 'break-unregister') -Recurse -Force -ErrorAction SilentlyContinue
    $null = New-Item -ItemType Directory -Force -Path $proxyDirectory
    [IO.File]::WriteAllText((Join-Path $proxyDirectory 'exit.json'), 'settings')
    [IO.File]::WriteAllText($record, '["core"]')
}
function Test-Untouched { !("$(Get-Calls)" -match 'unregister') -and (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json')) -and (Test-Path -LiteralPath $record) }
try {
    $null = New-Item -ItemType Directory -Path (Join-Path $home2 'projects/app'), (Join-Path $home2 '.claude'), (Join-Path $root 'outputs')
    [IO.File]::WriteAllText((Join-Path $home2 'projects/app/keep.txt'), 'mine')
    [IO.File]::WriteAllText((Join-Path $home2 'other.txt'), 'not personal')
    $null = New-Item -ItemType SymbolicLink -Path (Join-Path $home2 'projects/mounted') -Target '/run/claude-projects/x'
    [IO.File]::WriteAllText((Join-Path $root 'outputs/Start-Claude-WSL.ps1'), "param(`$Mode) [IO.File]::AppendAllText('$calls', `"launcher `$Mode``n`")")
    [IO.File]::WriteAllText($wsl, @"
#!/bin/bash
echo "`$*" | head -1 >>'$calls'
case "`$1" in
    --unregister) [[ ! -e '$work/break-unregister' ]] || exit 1; touch '$work/gone' ;;
    -d) shift 5; args=(); for a in "`$@"; do args+=("`${a//\/home\/claude/$home2}"); done
        "`${args[@]}" || exit 1; [[ ! -e '$work/break-tar' ]] || { echo broken >&2; exit 2; } ;;
esac
"@)
    & chmod 0755 $wsl

    Reset-Fixture
    $archive = Backup-Personal 6>$null
    $list = @(& tar -tzf $archive)
    Confirm-That ($list -contains 'projects/app/keep.txt') 'personal files are in the backup'
    Confirm-That (!($list -match 'mounted|other')) 'mounted projects and other files are not'
    Rename-Item -LiteralPath $home2 -NewName 'home.old'; $null = New-Item -ItemType Directory -Path $home2
    Restore-Personal $archive 6>$null
    Confirm-That ([IO.File]::ReadAllText((Join-Path $home2 'projects/app/keep.txt')) -eq 'mine') 'they come back'
    Confirm-That ((Get-Failure { Restore-Personal $wsl }) -match '恢复失败，备份仍在') 'a failed return names the backup'

    Reset-Fixture; $null = New-Item -ItemType File -Path (Join-Path $work 'break-tar')
    $Yes = $true
    Confirm-That ((Get-Failure { Uninstall-Everything }) -match '备份失败') 'a failed backup stops the removal'
    Confirm-That (Test-Untouched) 'and nothing was removed'
    Confirm-That (!(Get-ChildItem -LiteralPath $backups)) 'and no incomplete backup is left'

    Reset-Fixture; $Yes = $false; $answer = 'delete'
    Confirm-That ((Get-Failure { Uninstall-Everything }) -match '已取消') 'only DELETE confirms'
    Confirm-That (Test-Untouched) 'a refusal removes nothing'

    Reset-Fixture; $Yes = $true; $null = New-Item -ItemType File -Path (Join-Path $work 'break-unregister')
    Confirm-That ((Get-Failure { Uninstall-Everything }) -match '无法删除') 'Linux that cannot be removed is reported'
    Confirm-That (!(Test-Path -LiteralPath $pending) -and (Test-Path -LiteralPath $record) -and (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json'))) 'and its settings stay without a pending backup'

    Reset-Fixture; $null = New-Item -ItemType Directory -Force -Path $backups
    $first = Join-Path $backups 'first.tar.gz'; [IO.File]::WriteAllText($first, 'x')
    @{archive=$first; ip=''} | ConvertTo-Json | Set-Content -LiteralPath $pending
    Confirm-That ((Get-Failure { Uninstall-Everything }) -eq '') 'the removal ends'
    Confirm-That ((Get-Calls) -match '(?s)launcher Stop.*--unregister') 'the workspace stops before Linux is deleted'
    Confirm-That (!(Test-Path -LiteralPath $proxyDirectory) -and !(Test-Path -LiteralPath $record)) 'the proxy and its settings are gone'
    Confirm-That ((Get-PendingBackup).archive -eq $first) 'an earlier backup that was never restored stays the pending one'
    Remove-Item -LiteralPath $first
    Confirm-That (!(Get-PendingBackup 6>$null) -and (Test-Path -LiteralPath "$pending.old")) 'a missing backup is set aside'

    Reset-Fixture; $RemoveOld = 'x'
    Confirm-That ((Get-Failure { Uninstall-Everything -KeepSettings }) -eq '' -and (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json')) -and !(Test-Path -LiteralPath $record)) 'removing an old version keeps the settings of this one'

    $ExpectedIp = '8.8.8.8'; $Image = ''; $RemoveOld = ''
    Reset-Fixture; $null = New-Item -ItemType File -Path (Join-Path $work 'break-tar')
    Confirm-That ((Get-Failure { Remove-Distribution $true $null }) -match '备份失败' -and (Test-Untouched)) 'a failed backup stops a reinstallation'
    Reset-Fixture; $Yes = $false
    Confirm-That ((Get-Failure { Remove-Distribution $true $null }) -match '已取消' -and (Test-Untouched)) 'a refusal stops a reinstallation'
    Reset-Fixture; $Yes = $true
    Confirm-That ((Get-Failure { Remove-Distribution $true $null }) -eq '') 'a reinstallation deletes the old Linux'
    $saved = Get-PendingBackup
    Confirm-That ($saved.ip -eq '8.8.8.8' -and (Test-Path -LiteralPath $saved.archive) -and (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json'))) 'with a pending backup, the address and the settings'
    Start-Sleep -Milliseconds 1100  # Backups are named after the second and never replace each other.
    Remove-Item -LiteralPath (Join-Path $work 'gone'); $before = [IO.File]::ReadAllText($pending)
    Confirm-That ((Get-Failure { Remove-Distribution $true $saved }) -eq '' -and [IO.File]::ReadAllText($pending) -eq $before) 'a second attempt keeps the first backup pending'
} finally { Remove-Item -LiteralPath $work -Recurse -Force }
