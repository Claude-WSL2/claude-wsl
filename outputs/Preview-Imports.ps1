param([switch]$Check)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
function Read-ImportRows([string[]]$Ids=@()) {
    $env:WSL_UTF8='1'
    if (@(& wsl.exe --list --running --quiet) -notcontains 'Claude-WSL') { throw '请先启动隔离工作区。' }
    $src=[Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $PSScriptRoot '../work/linux/preview-imports.py')))
    $req=ConvertTo-Json -Compress -InputObject @{ids=$Ids;confirmed=($Ids.Count -gt 0)}
    $ErrorActionPreference="Continue"
    $json=$req | & wsl.exe -d Claude-WSL -u root --cd / --exec /usr/bin/unshare --net /usr/sbin/runuser -u claude -- /usr/bin/python3 -IB -c "import base64;exec(base64.b64decode('$src'))" 2>$null
    $ErrorActionPreference="Stop"
    if ($LASTEXITCODE -or !$json) { throw '无法读取或清理。请确认已有导入批次、文件未改变且 Claude 已退出，再刷新核对。' }
    return ($json | ConvertFrom-Json)
}

$form=New-Object Windows.Forms.Form
$form.Text='Claude-WSL  ·  附件管理'
$form.Size=New-Object Drawing.Size(870,570)
$form.MinimumSize=New-Object Drawing.Size(740,450)
$form.StartPosition='CenterScreen'
$form.Font=New-Object Drawing.Font('Microsoft YaHei UI',10)
function Add-ImportControl($kind,$x,$y,$w,$h,$text) {
    $c=New-Object "Windows.Forms.$kind"
    $c.SetBounds($x,$y,$w,$h)
    $c.Text=$text
    $form.Controls.Add($c)
    return $c
}
$filter=Add-ImportControl TextBox 16 16 300 30 ''
$dup=Add-ImportControl CheckBox 330 14 170 32 '仅同名同大小'
$refresh=Add-ImportControl Button 506 12 90 34 '刷新'
$open=Add-ImportControl Button 604 12 130 34 '打开批次目录'
$status=Add-ImportControl Label 16 58 690 30 ''
$list=Add-ImportControl ListView 16 92 816 340 ''
$list.Anchor='Left,Right,Top,Bottom'
$list.View='Details'
$list.CheckBoxes=$true
$list.FullRowSelect=$true
foreach($pair in @(@('文件 / 相对路径',350),@('字节',115),@('导入时间（批次）',200),@('重复提示',120))) { [void]$list.Columns.Add($pair[0],$pair[1]) }
$note=Add-ImportControl Label 16 448 540 60 "仅列出 Linux 导入批次，按文件名或时间筛选。清理无法撤销。请先检查历史对话和草稿，退出 Claude 后再操作。"
$note.Anchor='Bottom,Left'
$remove=Add-ImportControl Button 650 450 180 38 '清理勾选的副本…'
$remove.Anchor='Bottom,Right'
function Show-ImportRows {
    $list.BeginUpdate()
    try {
        $list.Items.Clear()
        $total=0
        foreach($r in $script:rows) {
            if ($dup.Checked -and !$r.duplicate) {continue}
            $stamp=$r.batch.Substring(0,15) -replace '^(....)(..)(..)-(..)(..)(..)$','$1-$2-$3 $4:$5:$6'
            if (!$stamp.Contains($filter.Text) -and $r.path.IndexOf($filter.Text,[StringComparison]::OrdinalIgnoreCase) -lt 0) {continue}
            $item=$list.Items.Add($r.path.Substring($r.batch.Length+1))
            $item.Tag=$r
            [void]$item.SubItems.Add(('{0:N0}' -f $r.size))
            [void]$item.SubItems.Add($stamp)
            [void]$item.SubItems.Add($(if($r.duplicate){'疑似重复'}else{'—'}))
            $total+=$r.size
        }
        $status.Text=('{0} 个文件  ·  {1:N2} MiB   {2}' -f $list.Items.Count,($total/1MB),$(if($script:busy){'Claude 正在运行，已锁定清理'}else{''}))
    } finally { $list.EndUpdate() }
}
function Set-ImportDuplicateFlags {
        $counts=@{}
        foreach($r in $script:rows){$counts[($r.path.Split('/')[-1]+'|'+$r.size)]++}
        foreach($r in $script:rows){$r | Add-Member NoteProperty duplicate ($counts[($r.path.Split('/')[-1]+'|'+$r.size)] -gt 1)}
}
function Update-ImportRows([string[]]$Ids=@()) {
    $remove.Enabled=$false
    $script:rows=@()
    $list.Items.Clear()
    try {
        $result=Read-ImportRows $Ids
        $script:busy=$result.busy
        $script:rows=@($result.rows)
        Set-ImportDuplicateFlags
        Show-ImportRows
        $remove.Enabled=!$script:busy
    } catch { $status.Text=$_.Exception.Message }
}
$filter.Add_TextChanged({Show-ImportRows})
$dup.Add_CheckedChanged({Show-ImportRows})
$refresh.Add_Click({Update-ImportRows})
$open.Add_Click({
    if ($list.SelectedItems.Count -eq 1) {
        $batch=$list.SelectedItems[0].Tag.batch
        if ($batch -cmatch '^[0-9]{8}-[0-9]{6}-(?:[a-f0-9]{8}|[a-f0-9]{32})$') {
            Start-Process explorer.exe -ArgumentList ("\\wsl.localhost\Claude-WSL\home\claude\Downloads\Imports\"+$batch)
        }
    } else { $status.Text='请先选中一行。' }
})
$remove.Add_Click({
    $ids=@($list.CheckedItems | ForEach-Object {$_.Tag.id})
    if ($ids.Count -and [Windows.Forms.MessageBox]::Show($form,"确认永久删除 $($ids.Count) 个 Linux 副本？历史会话或草稿可能仍引用这些文件。请确认已备份，Windows 原件不会改变。",'清理附件','YesNo','Warning','Button2') -eq 'Yes'){Update-ImportRows $ids}
})
if ($Check) {
    Update-ImportRows
    if ($list.Items.Count -ne $script:rows.Count -or $status.Text -notmatch 'MiB') {throw 'Inventory rendering failed'}
    Write-Output "Read-only inventory OK, count=$($list.Items.Count) locked=$($script:busy)"
    if ($script:busy -and $remove.Enabled) {throw 'Busy guard failed'}
    $script:rows=@(
        [pscustomobject]@{batch='20261228-141500-12345678';path='20261228-141500-12345678/中文.png';size=123}
        [pscustomobject]@{batch='20261227-100000-12345678123456781234567812345678';path='20261227-100000-12345678123456781234567812345678/sub/中文.png';size=123}
        [pscustomobject]@{batch='20261226-110000-11223344';path='20261226-110000-11223344/test.pdf';size=32}
    )
    Set-ImportDuplicateFlags
    Show-ImportRows
    if ($list.Items[0].Text -ne '中文.png' -or $list.Items[1].Text -ne 'sub/中文.png') {throw 'Path format'}
    $list.Items[0].Checked=$true
    if ($list.CheckedItems.Count -ne 1) {throw 'Selection'}
    $filter.Text='2026-12-27'
    if ($list.Items.Count -ne 1 -or $list.CheckedItems.Count) {throw 'Date or stale selection'}
    $filter.Text='中文'
    if ($list.Items.Count -ne 2) {throw 'Name filter'}
    $filter.Text=''
    $dup.Checked=$true
    if ($list.Items.Count -ne 2) {throw 'Duplicate filter'}
    $dup.Checked=$false
    Update-ImportRows
    if ($status.Text -notmatch 'MiB') {throw 'Refresh'}
    Write-Output 'PASS paths, selection, date, Chinese, duplicate filter and refresh'
    $form.Dispose()
    exit 0
}
$form.Add_Shown({Update-ImportRows})
[void]$form.ShowDialog()
$form.Dispose()
