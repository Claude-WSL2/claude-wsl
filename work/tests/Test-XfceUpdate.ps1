# Windows PowerShell 5.1. Only use temporary copies, never a running desktop.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$work = Join-Path ([IO.Path]::GetTempPath()) ('xfce-update-' + [Guid]::NewGuid().ToString('N'))
$package = Join-Path $work 'release'
$copy = Join-Path $work 'installed'
$script = Join-Path $work 'Update-Project.ps1'
$zip = Join-Path $work 'release.zip'
$sha = 'a' * 40
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-InstalledSnapshot {
    foreach ($item in Get-ChildItem -LiteralPath $copy -Force -Recurse -File | Sort-Object FullName) {
        $item.FullName + ':' + (Get-FileHash -LiteralPath $item.FullName).Hash
    }
}
function Invoke-Fixture([string[]]$Expected) {
    $cmd = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script,'-Action','Apply','-Sha',$sha,'-Root',$copy)
    $ErrorActionPreference = 'Continue'
    $result = (& powershell.exe @cmd 2>&1 | Out-String -Width 4096)
    $ErrorActionPreference = 'Stop'
    if (!$Expected) {
        if ($LASTEXITCODE) { throw "Update failed: $result" }
        return
    }
    if ($LASTEXITCODE -ne 1) { throw "Expected rejection for $Expected : $result" }
    foreach ($message in $Expected) {
        if (!$result.Contains($message)) { throw "Missing $message in $result" }
    }
    if (Compare-Object $before (Get-InstalledSnapshot)) { throw "Installation changed for $Expected" }
}

try {
    # Exercise the actual discovery and sizing functions without moving any window.
    . (Join-Path $root 'modules/xfce/windows/Trial-Session.ps1')
    Initialize-TrialWindow
    $launcher = -join @('outputs/Start-Trial-Desktop.ps1', 'modules/xfce/windows/Trial-Session.ps1', 'modules/xfce/windows/TrialWindow.cs' |
        ForEach-Object { [IO.File]::ReadAllText((Join-Path $root $_)) })
    if ($launcher.Contains('SetWindowPos(') -or $launcher.Contains('MoveWindow(')) {
        throw 'Do not move the WSLg surface independently of the Linux window.'
    }
    $title = 'Claude-WSL Desktop (Trial)'
    if (![TrialWindow]::Matches('msrdc', $title) -or [TrialWindow]::Matches('notepad', $title)) { throw 'Host identity' }
    if ([TrialWindow]::SizeFor(914,1463) -ne '874x900' -or [TrialWindow]::SizeFor(2560,1440) -ne '1440x900') { throw 'Sizing' }
    $area = [Drawing.Rectangle]::new(2560,-160,914,1463)
    if (![TrialWindow]::Reachable([Drawing.Rectangle]::new(2570,-120,880,900), $area) -or
        [TrialWindow]::Reachable([Drawing.Rectangle]::new(3472,100,880,900), $area) -or
        [TrialWindow]::Reachable([Drawing.Rectangle]::new(2570,-550,880,900), $area)) { throw 'Visibility' }

    $closed = 'Xephyr exited unexpectedly after ready: exit code 1'
    if (!(Test-TrialWindowClose Run 74 "WSLg warning`r`n$closed`r`n")) { throw 'Window close was treated as a crash' }
    if ((Test-TrialWindowClose Init 74 $closed) -or (Test-TrialWindowClose Run 1 $closed) -or
        (Test-TrialWindowClose Run 74 'Xephyr exited unexpectedly before ready: exit code 1') -or
        (Test-TrialWindowClose Run 74 'Xfce session exited unexpectedly after ready: exit code 1') -or
        (Test-TrialWindowClose Run 74 'Xephyr exited unexpectedly after ready: signal 15 (SIGTERM)') -or
        (Test-TrialWindowClose Run 74 "${closed}7") -or (Test-TrialWindowClose Run 74 '')) {
        throw 'Unexpected failure was suppressed'
    }

    [void][IO.Directory]::CreateDirectory($copy)
    $list = Get-Content -Encoding UTF8 -LiteralPath (Join-Path $root 'outputs/program-files.list')
    foreach ($file in $list) {
        $dest = Join-Path $package $file
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
        [IO.File]::Copy((Join-Path $root $file), $dest)
    }
    $module = 'modules/example/entry.ps1'
    $shared = 'shared/runtime/example.cjs'
    $note = 'panel/updates/2026-01-01-000000-fixture.json'
    $guest = 'work/rebuild/guest/files.json'
    $rows = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $package $guest) | ConvertFrom-Json
    $linux = 'work/linux/c++','modules/example/linux/test+file','modules/apps/tests/linux/app',
        'modules/access/my-tool/linux/entry','shared/runtime/linux/helper'
    foreach ($file in $linux) {
        $rows += @{source=($file -creplace '^work/linux/', '')}
    }
    [IO.File]::WriteAllText((Join-Path $package $guest), (ConvertTo-Json $rows -Depth 8))
    # The archive excludes only the module-root README and tests subtree.
    $runtime = 'modules/example/src/README.md','modules/apps/tests/src/tests/run.py','shared/runtime/tests.ps1'
    $fixtures = @($module,$shared,$note) + $linux + $runtime
    foreach ($file in $fixtures) {
        $dest = Join-Path $package $file
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
        $body = if ($file -eq $note) { '{}' } else { 'throw "never execute package code"' }
        [IO.File]::WriteAllText($dest, $body)
    }
    $manifest = Join-Path $package 'outputs/program-files.list'
    $list += @($module,$shared) + $linux + $runtime
    [IO.File]::WriteAllLines($manifest, [string[]]$list, [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText((Join-Path $package 'version.txt'), "$sha 2026-01-01")
    # Replace the download only. Keep the real archive extraction and update logic.
    $source = [IO.File]::ReadAllText((Join-Path $root 'outputs/Update-Project.ps1'))
    $stub = $source -replace 'Receive-UpdateFile [^\r\n]+? \$archive 300', 'Copy-Item -LiteralPath $env:XFCE_UPDATE_FIXTURE -Destination $archive'
    if ($source -eq $stub -or $stub.Contains('Receive-UpdateFile "https://codeload.')) { throw 'Download not mocked' }
    [IO.File]::WriteAllText($script, $stub, [Text.Encoding]::UTF8)
    $env:XFCE_UPDATE_FIXTURE = $zip
    [IO.Compression.ZipFile]::CreateFromDirectory($package, $zip, 'Optimal', $true)
    # Include explicit GitHub-style directory records alongside implicit directories.
    $z = [IO.Compression.ZipFile]::Open($zip, 'Update')
    try {
        foreach ($dir in 'release/','release/modules/','release/modules/example/') {
            $z.CreateEntry($dir).ExternalAttributes = 0x41ed0010
        }
    } finally { $z.Dispose() }
    foreach ($pass in 1,2) {
        Invoke-Fixture
        foreach ($file in $fixtures) {
            if (!(Test-Path -LiteralPath (Join-Path $copy $file) -PathType Leaf)) { throw "Missing $file" }
        }
        foreach ($file in 'Claude-WSL.cmd','outputs/Clipboard-Bridge.cs','outputs/Desktop-Drop.cs','outputs/Native-Dialogs.cs','work/linux/claude-native-dialogs','work/linux/claude-desktop-drop','work/linux/claude-trial-desktop','work/linux/claude-restore-icons') {
            $actual = [IO.File]::ReadAllBytes((Join-Path $copy $file))
            $expected = [IO.File]::ReadAllBytes((Join-Path $root $file))
            if (![Linq.Enumerable]::SequenceEqual($actual, $expected)) { throw "Unexpected change: $file" }
        }
    }
    # Make every write observable, even if the old installation masks missing files.
    foreach ($item in Get-ChildItem -LiteralPath $copy -Recurse -Force -File) {
        [IO.File]::WriteAllText($item.FullName, 'old')
    }
    [IO.File]::WriteAllText((Join-Path $copy 'runtime/launch.json'), 'private')
    $before = Get-InstalledSnapshot
    $baseline = Join-Path $work 'baseline.zip'
    [IO.File]::Move($zip, $baseline)
    foreach ($case in @(
        @{missing='outputs/Clipboard-Files.cs'; legacy=$true},
        @{missing='work/linux/claude-clipboard-target'},
        @{missing=$module}, @{missing=$shared},
        @{omit=$module}, @{append=$shared},
        @{missing=$linux[0]; omit=$linux[0]},
        @{missing=$linux[1]; omit=$linux[1]},
        @{missing=$linux[4]; omit=$linux[4]},
        @{invalid='modules/example/nested/linux/file'},
        @{invalid='modules/example/linux/sub/file'},
        @{invalid='modules/example/linux/../entry.ps1'},
        @{invalid='modules/Bad_slug/linux/file'},
        @{dev='modules/example/README.md'},
        @{dev='modules/apps/tests/tests/probe.py'},
        @{dev='modules/access/my-tool/readme.md'},
        @{dev='shared/runtime/tests/probe.py'},
        @{extra='release/modules/extra.ps1'},
        @{extra='release/runtime/launch.json'; append='runtime/launch.json'},
        @{extra='release/panel/updates/private.json'},
        @{extra='release/../outside.txt'},
        @{extra='release/outputs/Setup.ps1'},
        @{extra='release/panel/ads:stream'},
        @{extra='other/root.txt'},
        @{extra='release/Modules/example/entry.ps1'},
        @{extra='release/shared/runtime/link'; mode=0xa1ff0000},
        @{extra='release/shared/runtime/pipe'; mode=0x11ff0000},
        @{extra='release/shared/runtime/reparse'; mode=0x400}
    )) {
        [IO.File]::Copy($baseline, $zip, $true)
        $z = [IO.Compression.ZipFile]::Open($zip, 'Update')
        try {
            $entries = @{}
            foreach ($entry in $z.Entries) { $entries[$entry.FullName.Replace('\','/')] = $entry }
            if ($case.missing) {
                $entries['release/' + $case.missing].Delete()
                $expected = @($case.missing,'aaaaaaa')
                if ($case.legacy) {
                    $entries['release/outputs/Clipboard-Bridge.cs'].Delete()
                    [void]$z.CreateEntry('release/outputs/Clipboard-Bridge.cs')
                    $expected += 'Clipboard-Bridge.cs'
                }
            }
            if ($case.invalid) {
                $entries['release/' + $guest].Delete()
                $writer = [IO.StreamWriter]::new($z.CreateEntry('release/' + $guest).Open())
                try { $writer.Write((ConvertTo-Json ($rows + @{source=$case.invalid}) -Depth 8)) }
                finally { $writer.Dispose() }
                $expected = @($case.invalid,'aaaaaaa')
                # A misplaced source must fail even if it is an otherwise valid program file.
                if (!$case.invalid.Contains('..')) {
                    [void]$z.CreateEntry('release/' + $case.invalid)
                    $case.append = $case.invalid
                }
            }
            if ($case.dev) {
                [void]$z.CreateEntry('release/' + $case.dev)
                $case.append = $case.dev
            }
            if ($case.append -or $case.omit) {
                $entries['release/outputs/program-files.list'].Delete()
                $lines = @($list | Where-Object { $_ -ne $case.omit })
                if ($case.append) { $lines += $case.append }
                $writer = [IO.StreamWriter]::new($z.CreateEntry('release/outputs/program-files.list').Open())
                try { $writer.WriteLine($lines -join "`n") } finally { $writer.Dispose() }
                $expected = @("$($case.append)$($case.omit)",'aaaaaaa')
            }
            if ($case.extra) {
                $entry = $z.CreateEntry($case.extra)
                if ($case.mode) { $entry.ExternalAttributes = $case.mode }
                $expected = @($case.extra.Split('/')[-1])
            }
        } finally { $z.Dispose() }
        Invoke-Fixture $expected
    }
    # Even a valid package must not write through an existing hard link.
    [IO.File]::Copy($baseline, $zip, $true)
    $linked = Join-Path $copy $shared
    [IO.File]::Delete($linked)
    $null = New-Item -ItemType HardLink -Path $linked -Target (Join-Path $copy 'runtime/launch.json')
    $before = Get-InstalledSnapshot
    Invoke-Fixture @('example.cjs')
    Write-Output 'Xfce window checks, two package updates and downgrade protection passed.'
} finally {
    Remove-Item Env:XFCE_UPDATE_FIXTURE -ErrorAction SilentlyContinue
    if ((Test-Path -LiteralPath $work) -and [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($work)) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($work) -match '^xfce-update-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}
