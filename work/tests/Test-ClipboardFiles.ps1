# Windows PowerShell 5.1 STA. No native clipboard or real move operations.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$source = Get-Content -LiteralPath (Join-Path $root 'outputs/Clipboard-Files.cs') -Encoding UTF8 -Raw
$source += Get-Content -LiteralPath (Join-Path $root 'outputs/Desktop-Drop.cs') -Encoding UTF8 -Raw
$source += Get-Content -LiteralPath (Join-Path $root 'outputs/Native-Dialogs.cs') -Encoding UTF8 -Raw
$source += @"
namespace ClaudeFilePaste {
    using System;
    using System.Runtime.InteropServices;
    using System.Runtime.InteropServices.ComTypes;
    public class TestShell : IDataObject {
        int step;
        string format;
        static short Format(string name) {
            return unchecked((short)System.Windows.Forms.DataFormats.GetFormat(name).Id);
        }
        static byte[] Descriptor(string name) {
            var data = new byte[596];
            data[0] = 1;
            System.Text.Encoding.Unicode.GetBytes(name).CopyTo(data, 76);
            return data;
        }
        public static void TestDropFormats() {
            foreach (var name in new[] { "..\\file", "/root", "bad:stream", "NUL.txt", ".", "a." }) {
                try { DropData.Names(Descriptor(name)); }
                catch (System.IO.InvalidDataException) { continue; }
                throw new Exception("Unsafe virtual name");
            }
            foreach (var name in new[] { "UnicodeText", "UniformResourceLocatorW", "PNG", "FileGroupDescriptorW" }) {
                var fake = new TestShell { format = name };
                string temp = null;
                using (var drop = new DropData()) {
                    if (!DropData.Supports(fake) || fake.step != 0) throw new Exception("Read before drop");
                    drop.Extract(fake);
                    if (name == "PNG" || name == "FileGroupDescriptorW") {
                        temp = drop.Files[0];
                        if (System.IO.File.ReadAllBytes(temp)[1] != 42) throw new Exception("Image missing");
                    } else if (drop.Text != "https://example.invalid/drop") throw new Exception("Wrong text");
                }
                if (temp != null && System.IO.Directory.Exists(System.IO.Path.GetDirectoryName(temp)))
                    throw new Exception("Leaked staging file");
            }
        }
        public static void CheckDrop(string[] paths) {
            var batch = new Batch(paths, false);
            batch.Hover = delegate(System.IO.Stream stream) {};
            batch.Prepare();
            batch.Write(System.IO.Stream.Null);
            if (batch.Items != 4 || batch.Bytes != 7) throw new Exception("Incomplete directory drop");
        }
        public static void Test() {
            var fake = new TestShell();
            Shell.Complete(fake);
            if (fake.step != 2) throw new Exception("Missing acknowledgement");
        }
        public void SetData(ref FORMATETC format, ref STGMEDIUM medium, bool release) {
            string name = step++ == 0 ? "Performed DropEffect" : "Paste Succeeded";
            if (format.cfFormat != unchecked((short)System.Windows.Forms.DataFormats.GetFormat(name).Id) ||
                !release || medium.tymed != TYMED.TYMED_HGLOBAL || Marshal.ReadInt32(medium.unionmember)!=2)
                throw new Exception("Invalid Shell notification");
            Marshal.FreeHGlobal(medium.unionmember);
        }
        public int DAdvise(ref FORMATETC f, ADVF a, IAdviseSink s, out int n) { throw new NotSupportedException(); }
        public void DUnadvise(int n) { throw new NotSupportedException(); }
        public int EnumDAdvise(out IEnumSTATDATA e) { throw new NotSupportedException(); }
        public IEnumFORMATETC EnumFormatEtc(DATADIR d) { throw new NotSupportedException(); }
        public int GetCanonicalFormatEtc(ref FORMATETC f, out FORMATETC g) { throw new NotSupportedException(); }
        public void GetData(ref FORMATETC f, out STGMEDIUM m) {
            step++;
            byte[] data;
            if (f.cfFormat == Format("FileGroupDescriptorW")) data = Descriptor("test.png");
            else if (f.cfFormat == Format("PNG") || (f.cfFormat == Format("FileContents") && f.lindex == 0))
                data = new byte[] { 0, 42, 255 };
            else if (f.cfFormat == Format(format))
                data = System.Text.Encoding.Unicode.GetBytes("https://example.invalid/drop\0");
            else throw new Exception("Wrong format or index");
            m = new STGMEDIUM { tymed = TYMED.TYMED_HGLOBAL, unionmember = Marshal.AllocHGlobal(data.Length) };
            Marshal.Copy(data, 0, m.unionmember, data.Length);
        }
        public void GetDataHere(ref FORMATETC f, ref STGMEDIUM m) { throw new NotSupportedException(); }
        public int QueryGetData(ref FORMATETC f) { return f.cfFormat == Format(format) ? 0 : 1; }
    }
}
"@
Add-Type -TypeDefinition $source -ReferencedAssemblies System.Windows.Forms,System.Drawing,System.Web.Extensions,System.Core
function Assert-Rejected([scriptblock]$Operation) {
    try { & $Operation } catch { return }
    throw "Unexpected acceptance: $Operation"
}
$dir = Join-Path ([IO.Path]::GetTempPath()) ('paste-test-' + [Guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($dir)
try {
    $folder = Join-Path $dir 'folder'
    $file = Join-Path $dir 'a b.txt'
    $null = [IO.Directory]::CreateDirectory((Join-Path $folder 'empty'))
    [IO.File]::WriteAllBytes($file, [byte[]]@(0,255,10))
    $inner = Join-Path $folder 'script.sh'
    [IO.File]::WriteAllBytes($inner, [byte[]]@(35,33,13,10))
    $files = [string[]]@($file,$folder)
    $clipboard = [Windows.Forms.DataObject]::new()
    $clipboard.SetData([Windows.Forms.DataFormats]::FileDrop, $false, $files)
    $fromClipboard = $clipboard.GetData([Windows.Forms.DataFormats]::FileDrop, $false)
    if (($fromClipboard -join '|') -cne ($files -join '|')) { throw 'Changed file list' }
    $batch = [ClaudeFilePaste.Batch]::new($fromClipboard, $true)
    $batch.Prepare()
    $stream = [IO.MemoryStream]::new()
    $batch.Write($stream)
    $wire = [Text.Encoding]::ASCII.GetString($stream.ToArray())
    $stream.Dispose()
    if (!$wire.StartsWith("file-paste-1 $($batch.Id) cut 2" + [char]10) -or
        !$wire.EndsWith("E" + [char]10) -or $batch.Items -ne 4 -or $batch.Bytes -ne 7) { throw 'Invalid paste stream' }
    $batch.VerifySources()
    [ClaudeFilePaste.TestShell]::CheckDrop($files)
    $batch.VerifyDestination($files)
    [IO.File]::WriteAllBytes($inner, [byte[]]@(35,33,13,11))
    Assert-Rejected { $batch.VerifyDestination($files) }
    Assert-Rejected { $batch.VerifySources() }
    Assert-Rejected { [ClaudeFilePaste.Batch]::new([string[]]@($folder,$inner), $true).Prepare() }
    Assert-Rejected { [ClaudeFilePaste.Batch]::new([string[]]@('C:\'), $false).Prepare() }
    $changed = [ClaudeFilePaste.Batch]::new($files, $true)
    $changed.Prepare()
    $changed.Write([IO.Stream]::Null)
    [IO.File]::WriteAllText((Join-Path $folder 'unexpected.txt'), 'changed')
    Assert-Rejected { $changed.VerifySources() }
    if (([IO.DriveInfo]::new([IO.Path]::GetPathRoot($file))).DriveFormat -eq 'NTFS') {
        Set-Content -LiteralPath $file -Stream teststream -Value 'must not be lost'
        Assert-Rejected { [ClaudeFilePaste.Batch]::new($files, $true).Prepare() }
        [ClaudeFilePaste.Batch]::new($files, $false).Prepare()
    }
    $cancelled = [ClaudeFilePaste.Batch]::new($files, $false)
    $cancelled.Cancel = $true
    Assert-Rejected { $cancelled.Prepare() }
    if ([ClaudeFilePaste.Host]::Matches('trial','none','notepad','Claude-WSL Desktop (Trial)')) { throw 'Unrelated window' }
    if (![ClaudeFilePaste.Host]::Matches('trial','none','msrdc','Claude-WSL Desktop (Trial)')) { throw 'Trial not recognized' }
    if ([ClaudeFilePaste.Host]::Matches('terminal','abc','windowsterminal','Claude-WSL [xyz]')) { throw 'Wrong session' }
    if ([ClaudeFilePaste.Host]::Matches('gui','none','msrdc','Mozilla Firefox (Other)')) { throw 'Wrong distribution' }
    if (![ClaudeFilePaste.Host]::Matches('gui','none','msrdc','Claude (Claude-WSL)')) { throw 'Missing WSLg window' }
    $drop = [ClaudeFilePaste.DesktopDrop]
    if (!$drop::Matches('msrdc','RAIL_WINDOW','Claude (Claude-WSL)') -or
        $drop::Matches('msrdc','RAIL_WINDOW','Claude (Ubuntu)') -or
        $drop::Matches('notepad','RAIL_WINDOW','Claude (Claude-WSL)') -or
        $drop::Matches('msrdc','Other','Claude (Claude-WSL)') -or
        $drop::Matches('msrdc','RAIL_WINDOW','Firefox (Claude-WSL)')) { throw 'Wrong drop target' }
    foreach ($scale in 1,1.25,1.5,1.75,2) {
        $frame = [Drawing.Rectangle]::new(-1800,-240,800*$scale,640*$scale)
        $point = [Drawing.Point]::new((-1800 + 200*$scale),(-240 + 480*$scale))
        if ($drop::Position($frame,$point) -ne '25000 75000') { throw 'DPI conversion' }
        if ($drop::Position($frame,[Drawing.Point]::new($frame.Right,50))) { throw 'Outside frame' }
    }
    Assert-Rejected { [ClaudeFilePaste.Batch]::new($files,$true).Run('127.0.0.1','drop','none') }
    [ClaudeFilePaste.TestShell]::Test()
    [ClaudeFilePaste.TestShell]::TestDropFormats()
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
    Write-Output 'File paste checks passed.'
} finally {
    if ([IO.Path]::GetDirectoryName($dir) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($dir) -match '^paste-test-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
