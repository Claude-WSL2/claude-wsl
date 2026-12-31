# Offline chooser framing and save checks. No dialog is shown.
$ErrorActionPreference = 'Stop'
if (!('ClaudeFilePaste.NativeDialogs' -as [type])) {
    . (Join-Path $PSScriptRoot '../../../outputs/Clipboard-Files.ps1')
    Initialize-FileHost -NativeDialogs
}
function Assert-Rejected([scriptblock]$Operation) {
    try { & $Operation } catch { return }
    throw "Unexpected acceptance: $Operation"
}
$dir = Join-Path ([IO.Path]::GetTempPath()) ('dialog-test-' + [Guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($dir)
try {
    $file = Join-Path $dir 'a b.txt'
    $inner = Join-Path $dir 'script.sh'
    [IO.File]::WriteAllBytes($file, [byte[]]@(0,255,10))
    [IO.File]::WriteAllBytes($inner, [byte[]]@(35,33,13,10))
    $native = [ClaudeFilePaste.NativeDialogs]
    foreach ($unsafe in '..\escape','C:\file','file.txt:stream','NUL.txt','trail.') {
        if ($native::SuggestedName($unsafe) -ne 'download') { throw 'Unsafe suggested name' }
    }
    $writer = [IO.StringWriter]::new()
    $native::Send([string[]]@($file,$inner),$writer)
    $lines = $writer.ToString().Trim().Split([char]10)
    if ($lines[-1].Trim() -ne '.' -or [Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($lines[0])) -notmatch ' copy 2') { throw 'Chooser upload framing' }
    $save = Join-Path $dir 'save.bin'
    $data = [byte[]]@(0,1,128,255)
    $sha = [Security.Cryptography.SHA256]::Create()
    $content = [Convert]::ToBase64String($data) + [char]10 + 'end 4 ' + [Convert]::ToBase64String($sha.ComputeHash($data))
    $sha.Dispose()
    $dest = [ClaudeFilePaste.NativeDialogs+Destination]::new($save)
    [IO.File]::WriteAllText($save,'concurrent change')
    Assert-Rejected { $dest.Receive([IO.StringReader]::new($content)) }
    $dest = [ClaudeFilePaste.NativeDialogs+Destination]::new($save)
    foreach ($bad in 'AA==','!',"AA==`nend 1 bad") {
        Assert-Rejected { $dest.Receive([IO.StringReader]::new($bad)) }
        if ([IO.File]::ReadAllText($save) -ne 'concurrent change') { throw 'Lost original file' }
    }
    $dest.Receive([IO.StringReader]::new($content))
    if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($save)) -ne [Convert]::ToBase64String($data)) { throw 'Save mismatch' }
    if ([IO.Directory]::GetFiles($dir,'.claude-*.tmp').Length) { throw 'Leftover temporary file' }
    Write-Output 'Native dialog checks passed.'
} finally {
    if ([IO.Path]::GetDirectoryName($dir) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($dir) -match '^dialog-test-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
