# A full Windows drive stops Linux windows from opening. The virtual disk of WSL cannot grow any more,
# but Linux goes on reporting free space, loses what it writes and then turns the whole disk read-only.
# WSLg, the page file and the window of the panel also need room on the system drive.
$minimumSpace = 500MB  # Below this nothing is opened
$tightSpace = 2GB      # Below this it is named as a possible cause

function Get-DriveSpace([string]$Path) {
    # Network folders have no drive letter, and a drive can be gone.
    try {
        $drive = New-Object IO.DriveInfo([IO.Path]::GetPathRoot($Path))
        [pscustomobject]@{Name=$drive.Name.TrimEnd('\', ':'); Free=[double]$drive.AvailableFreeSpace}
    } catch { }
}
# The folder of the virtual disk, which can be on another drive than Windows.
function Get-LinuxDiskFolder {
    foreach ($key in Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue) {
        $entry = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
        if ($entry.DistributionName -eq 'Claude-WSL') { return $entry.BasePath -replace '^\\\\\?\\' }
    }
}
function Get-LowDrives([double]$Below) {
    @("$env:SystemDrive\", (Get-LinuxDiskFolder), $PSScriptRoot | Where-Object { $_ } | ForEach-Object { Get-DriveSpace $_ } |
        Where-Object { $_.Free -lt $Below } | Sort-Object Name -Unique)
}
# Empty when there is enough room.
function Get-SpaceProblem([double]$Below = $minimumSpace) {
    $low = @(Get-LowDrives $Below | ForEach-Object { "$($_.Name) 盘只剩 $([Math]::Floor($_.Free / 1MB)) MB" })
    if ($low) { $low -join '，' }
}
$spaceSteps = "1. 在 Windows 里清理这个盘，至少留出 5 GB。只在 Linux 里删文件，Windows 的空间不会变多。`n" +
    "2. 保存工作，在 Claude-WSL 界面点「全部停止」。只清理、不停止的话，窗口还是打不开。`n3. 重新打开。"
function Get-SpaceMessage([string]$Problem) { "$Problem，所以没有打开。空间用完后，Linux 里新保存的内容可能丢失。`n`n$spaceSteps" }
# Exit code 80 of workspace-manager.
function Get-ReadOnlyMessage {
    $problem = Get-SpaceProblem $tightSpace
    "Linux 的磁盘现在写不进去，所以打不开窗口。$(if ($problem) { "$problem，这很可能就是原因。" } else { '通常是因为它所在的 Windows 盘曾经写满。' })最近保存的内容可能没有写进去。`n`n$spaceSteps`n`n如果空间足够、重新打开后还是这样，请在「维护」里点「生成诊断报告」。"
}
