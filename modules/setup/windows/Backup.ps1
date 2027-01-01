# Backup of the personal files before Linux is deleted, and their return.
# Dot-sourced by outputs/Setup.ps1. Uses its paths and Linux functions.
# Only for an unfinished installation, and only when Linux positively says so. The account
# and its home directory are among the last things an installation creates.
function Test-NoPersonalFiles {
    $probe = 'if test -e /home/claude; then cd /home/claude && ls -A && echo end-of-list; else echo no-home; fi'
    $names = @(& $wsl -d $name -u root --exec /bin/bash -c $probe | ForEach-Object { $_.Trim() })
    if (!$names.Count) { return $false }
    $names[-1] -eq 'no-home' -or ($names[-1] -eq 'end-of-list' -and !($names | Where-Object { $_ -in $personal }))
}
# Personal files of the old installation. The archive holds the Claude sign-in, so it stays
# in the user's own profile.
function Backup-Personal {
    Write-Phase '备份个人文件'
    $null = New-Item -ItemType Directory -Force -Path $backups
    $archive = Join-Path $backups ('personal-' + [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '.tar.gz')
    $partial = "$archive.partial"  # Never looks like a usable backup when this stops half-way.
    & $wsl --terminate $name | Out-Null
    # The distribution has stopped. Exclude dangling project links as well as their external data.
    $list = 'cd /home/claude || exit 1; skip=(); for f in projects/*; do ' +
        'if [[ -L $f && $(readlink -- "$f") == /run/claude-projects/* ]]; then skip+=("--exclude=$f"); fi; done; ' +
        'exec tar -czf - --no-wildcards "${skip[@]}" $(ls -d ' + ($personal -join ' ') + ' 2>/dev/null)'
    $process = Start-NativeProcess $wsl @('-d', $name, '-u', 'claude', '--exec', '/bin/bash', '-c', $list)
    $errors = $process.StandardError.ReadToEndAsync()
    try {
        $file = [IO.File]::Create($partial)
        try { $process.StandardOutput.BaseStream.CopyTo($file) } finally { $file.Dispose() }
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "备份失败，旧版没有改动：$($errors.Result)" }
        # Read it back completely before anything is deleted.
        $file = [IO.File]::OpenRead($partial)
        try {
            $gzip = New-Object IO.Compression.GZipStream($file, [IO.Compression.CompressionMode]::Decompress)
            $buffer = New-Object byte[] 1048576
            $size = 0
            while (($count = $gzip.Read($buffer, 0, $buffer.Length)) -gt 0) { $size += $count }
        } finally { $file.Dispose() }
        if ($size -lt 1024) { throw '备份是空的，旧版没有改动。' }
        [IO.File]::Move($partial, $archive)
    } finally { if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force } }
    Write-Host ('已备份项目、ClipboardFiles、Claude 登录状态和 Git 设置（{0:N1} MB）：{1}' -f ($size / 1MB), $archive)
    $archive
}
function Restore-Personal([string]$Archive) {
    Write-Phase '恢复个人文件'
    $process = Start-NativeProcess $wsl -RedirectInput @('-d', $name, '-u', 'claude', '--exec', '/usr/bin/tar', '-xzf', '-', '-C', '/home/claude')
    $errors = $process.StandardError.ReadToEndAsync()
    $file = [IO.File]::OpenRead($Archive)
    try { $file.CopyTo($process.StandardInput.BaseStream) }
    finally { $process.StandardInput.BaseStream.Dispose(); $file.Dispose() }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw "恢复失败，备份仍在 ${Archive}：$($errors.Result)" }
    Write-Host '已恢复项目、ClipboardFiles、Claude 登录状态和 Git 设置。'
}
# A backup that a stopped reinstallation still has to restore.
function Get-PendingBackup {
    if (!(Test-Path -LiteralPath $pending)) { return }
    $saved = try { Get-Content -LiteralPath $pending -Raw | ConvertFrom-Json } catch { $null }
    if ($saved.archive -and (Test-Path -LiteralPath $saved.archive)) { return $saved }
    Write-Host "上次重新安装留下的备份找不到了，这次不恢复。其他备份在 $backups。" -ForegroundColor Yellow
    Move-Item -LiteralPath $pending -Destination "$pending.old" -Force
}
