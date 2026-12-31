# Windows PowerShell 5.1 STA. Never use the host clipboard or perform a real move.
param(
    [switch]$ExportBackgroundSample,
    [ValidateSet('ready','prepare','send','reply','measure')][string]$PrivateClaudeStep
)
$ErrorActionPreference = 'Stop'
if ($PrivateClaudeStep) {
    # Only the disposable worker's noninteractive station may run UI Automation.
    if (!$env:CW_DESKTOP -or !$env:CW_TARGET -or !$env:CW_PID) { exit 10 }
    Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class PrivateDesktop {
        [DllImport("user32.dll")] static extern IntPtr GetProcessWindowStation();
        [DllImport("user32.dll")] static extern IntPtr GetThreadDesktop(uint thread);
        [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
        [DllImport("user32.dll", CharSet=CharSet.Unicode)]
        static extern bool GetUserObjectInformation(IntPtr h, int index, StringBuilder value, int size, out int length);
        static string Name(IntPtr h) {
            int length;
            var result = new StringBuilder(256);
            if (!GetUserObjectInformation(h, 2, result, 512, out length)) throw new InvalidOperationException();
            return result.ToString();
        }
        public static bool Valid(string desktop) {
            return !String.Equals(Name(GetProcessWindowStation()), "WinSta0", StringComparison.OrdinalIgnoreCase)
                && Name(GetThreadDesktop(GetCurrentThreadId())) == desktop;
        }
    }
'@
    if (![PrivateDesktop]::Valid($env:CW_DESKTOP)) { exit 11 }
    $element = [System.Windows.Automation.AutomationElement]
    $root = $element::FromHandle([IntPtr]::new([long]$env:CW_TARGET))
    if ($root.Current.ProcessId -ne [int]$env:CW_PID) { exit 12 }
    $scope = [System.Windows.Automation.TreeScope]::Descendants
    function Find-TestControl($property, $value) {
        $condition = [System.Windows.Automation.PropertyCondition]::new($property, $value)
        $root.FindFirst($scope, $condition)
    }
    function Find-NamedControl([string]$label) {
        Find-TestControl $element::NameProperty $label
    }
    function Invoke-TestButton($node) {
        $node.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        Start-Sleep -Milliseconds 550
    }
    function Get-TestEditor {
        $edit = Find-TestControl $element::ControlTypeProperty ([System.Windows.Automation.ControlType]::Edit)
        if ($edit -and $edit.Current.IsEnabled) {
            return $edit.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
        }
    }
    function Get-TestAttachment {
        $items = $root.FindAll($scope, [System.Windows.Automation.Condition]::TrueCondition)
        foreach ($item in $items) {
            if ($item.Current.Name -match '^Remove .*cw-upload\.png$') { return $item }
        }
    }
    if ($PrivateClaudeStep -eq 'ready') {
        for ($i = 0; $i -lt 30; $i++) {
            if (Find-NamedControl 'New') { exit 0 }
            $first = Find-NamedControl 'Select your role'
            if ($first) {
                $first.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
                Start-Sleep -Milliseconds 450
                $role = Find-NamedControl 'Engineering'
                $role.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
                Start-Sleep -Milliseconds 450
                Invoke-TestButton (Find-NamedControl 'Continue')
            }
            Start-Sleep -Milliseconds 300
        }
        exit 13
    }
    if ($PrivateClaudeStep -eq 'measure') {
        Invoke-TestButton (Find-NamedControl 'New')
        $edit=Get-TestEditor
        if (!$edit -or $edit.Current.Value.Trim()) {exit 21}
        $sample=([string][char]0x4e2d+[char]0x6587+' ABC 0123456789 ')*256
        try {
            $edit.SetValue($sample)
            Start-Sleep -Milliseconds 500
            if ($edit.Current.Value.Trim() -ne $sample.Trim()) {exit 22}
        } finally { $edit.SetValue('') }
        exit 0
    }
    if ($env:CW_PROMPT -notmatch '^test [0-9a-f]{12} reply only ok$') { exit 14 }
    if ($PrivateClaudeStep -eq 'prepare') {
        Invoke-TestButton (Find-NamedControl 'New')
        $stale = Get-TestAttachment
        if ($stale) { Invoke-TestButton $stale }
        $edit = Get-TestEditor
        $edit.SetValue($env:CW_PROMPT)
        Start-Sleep -Milliseconds 450
        if ($edit.Current.Value.Trim() -ne $env:CW_PROMPT) { exit 15 }
        (Find-TestControl $element::ControlTypeProperty ([System.Windows.Automation.ControlType]::Edit)).SetFocus()
        exit 0
    }
    if ($PrivateClaudeStep -eq 'send') {
        for ($i = 0; $i -lt 20; $i++) {
            $button = Find-NamedControl 'Send message'
            if ($button -and $button.Current.IsEnabled -and (Get-TestAttachment)) {
                if ((Get-TestEditor).Current.Value.Trim() -ne $env:CW_PROMPT) { exit 16 }
                Invoke-TestButton $button
                exit 0
            }
            Start-Sleep -Milliseconds 200
        }
        exit 17
    }
    if ($PrivateClaudeStep -eq 'reply') {
        for ($i = 0; $i -lt 25; $i++) {
            $nodes = $root.FindAll($scope, [System.Windows.Automation.Condition]::TrueCondition)
            $names = foreach ($node in $nodes) { $node.Current.Name }
            if (($names -contains $env:CW_PROMPT) -and ($names -match '^ok[.!]?$')) { exit 0 }
            Start-Sleep -Milliseconds 250
        }
        exit 18
    }
    exit 19
}

$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
. (Join-Path $root 'outputs/Clipboard-Files.ps1')
$source = Get-FileHostSource -DesktopDrop -NativeDialogs
$source += @"
namespace ClaudeFilePaste {
    using System;
    using System.Runtime.InteropServices;
    using System.Runtime.InteropServices.ComTypes;
    public class TestShell : IDataObject {
        int step;
        string format;
        public TestShell() {}
        public TestShell(string name) { format = name; }
        static byte[] Dib(bool alpha) {
            int header = alpha ? 124 : 40;
            var data = new byte[header + 8];
            data[0] = (byte)header;
            data[4] = 1;
            data[8] = 2;
            data[12] = 1;
            data[14] = alpha ? (byte)32 : (byte)24;
            if (alpha) {
                data[16] = 3;
                data[42] = data[45] = data[48] = data[55] = 255;
            }
            data[header] = 255;
            data[header + 3] = 128;
            data[header + 6] = data[header + 7] = 255;
            return data;
        }
        static byte[] Html(string fragment) {
            string header = "Version:1.0\r\nStartFragment:{0:D10}\r\nEndFragment:{1:D10}\r\n";
            int start = String.Format(header, 0, 0).Length;
            return System.Text.Encoding.UTF8.GetBytes(String.Format(header, start,
                start + System.Text.Encoding.UTF8.GetByteCount(fragment)) + fragment + "ignored context");
        }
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
            string dibV5 = System.Windows.Forms.DataFormats.GetFormat(17).Name;
            foreach (string kind in new[] { "DeviceIndependentBitmap", dibV5, "Bitmap" }) {
                var fake = new TestShell(kind);
                using (var drop = new DropData()) {
                    if (DropData.Preview(fake) != "image" || fake.step != 0) throw new Exception("Image hover");
                    drop.Extract(fake);
                    using (var bitmap = new System.Drawing.Bitmap(drop.Files[0])) {
                        if (bitmap.GetPixel(0,0).R != 255 || bitmap.GetPixel(0,1).B != 255 ||
                            (kind == dibV5 && bitmap.GetPixel(0,1).A != 128)) throw new Exception("Bad pixels " + kind);
                    }
                }
            }
            var truncated = Dib(true);
            Array.Resize(ref truncated, 125);
            foreach (var input in new[] { new byte[0], new byte[40], new byte[124], truncated }) {
                try { DropData.WriteDib(input, System.IO.Stream.Null); }
                catch (System.IO.InvalidDataException) { continue; }
                throw new Exception("Bad DIB accepted");
            }
            using (var drop = new DropData()) {
                drop.Extract(new TestShell("HTML Format"));
                if (System.Text.Encoding.UTF8.GetString(drop.Html) != "<b>test &#20013;</b>") throw new Exception("HTML offsets");
            }
            using (var drop = new DropData()) {
                drop.Extract(new TestShell("UniformResourceLocatorW"), true);
                if (!drop.Download) throw new Exception("Explicit download");
            }
            using (var drop = new DropData()) {
                drop.Extract(new TestShell("UnicodeText"), true);
                if (drop.Download) throw new Exception("Plain text must never trigger download");
            }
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
                    } else if (drop.Download || drop.Text != "https://example.invalid/drop") throw new Exception("Wrong text");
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
            if (batch.Items != 4 || batch.Bytes != 7 || batch.TotalBytes != batch.Bytes) throw new Exception("Incomplete directory drop");
        }
        public static void CheckTargets(string[] paths) {
            foreach (string target in new[] { "attachment", "manager", "terminal", "desktop" }) {
                var job = new Batch(paths, true);
                job.SelectTarget(target);
                job.Prepare();
                var fake = new TestShell();
                using (var wire = new System.IO.MemoryStream()) {
                    job.Write(wire);
                    string action = System.Text.Encoding.ASCII.GetString(wire.ToArray()).Split(' ')[2];
                    if (action != (target == "attachment" ? "copy" : "cut")) throw new Exception("Wrong action " + target);
                }
                try { job.CompleteMove(fake); }
                catch (System.IO.InvalidDataException) { if (target != "attachment") throw; }
                if (fake.step != (target == "attachment" ? 0 : 2)) throw new Exception("Unsafe Shell transfer");
            }
            if (!DesktopDrop.AppWindow("msrdc","RAIL_WINDOW","Claude (Claude-WSL)") ||
                !DesktopDrop.AppWindow("wslg","RAIL_WINDOW","Conversation - Claude [Claude-WSL]") ||
                DesktopDrop.AppWindow("mstsc","RAIL_WINDOW","Claude - Mozilla Firefox (Claude-WSL)") ||
                DesktopDrop.AppWindow("msrdc","RAIL_WINDOW","Claude (Ubuntu)") ||
                DesktopDrop.AppWindow("msedgewebview2","Chrome_WidgetWin_1","Claude (Claude-WSL)") ||
                DesktopDrop.AppWindow("powershell","WindowsForms10.Window","Claude (Claude-WSL)") ||
                DesktopDrop.AppWindow("msrdc","Chrome_WidgetWin_1","Claude (Claude-WSL)") ||
                DesktopDrop.AppWindow("notepad","RAIL_WINDOW","Claude (Claude-WSL)"))
                throw new Exception("Wrong app window");
        }
        // Exercise the real Windows decoders and wire serializer without RegisterDragDrop,
        // a visible window, the clipboard, keyboard hooks or a running WSLg session.
        public static string BackgroundSample() {
            using (var image = new DropData())
            using (var file = new DropData())
            using (var text = new DropData())
            using (var rich = new DropData())
            using (var wire = new System.IO.MemoryStream()) {
                image.Extract(new TestShell("DeviceIndependentBitmap"));
                file.Extract(new TestShell("FileGroupDescriptorW"));
                text.Extract(new TestShell("UnicodeText"));
                rich.Extract(new TestShell("HTML Format"));
                var batch = new Batch(new[] { image.Files[0], file.Files[0] }, false);
                batch.Prepare();
                batch.Write(wire);
                return new System.Web.Script.Serialization.JavaScriptSerializer().Serialize(new {
                    wire = Convert.ToBase64String(wire.ToArray()),
                    html = Convert.ToBase64String(rich.Html), text = text.Text
                });
            }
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
            if (f.cfFormat == 2 && f.tymed == TYMED.TYMED_GDI) {
                using (var bitmap = new System.Drawing.Bitmap(1,2)) {
                    bitmap.SetPixel(0,0,System.Drawing.Color.Red);
                    bitmap.SetPixel(0,1,System.Drawing.Color.Blue);
                    m = new STGMEDIUM { tymed = TYMED.TYMED_GDI, unionmember = bitmap.GetHbitmap() };
                }
                return;
            }
            if (f.cfFormat == 8 || f.cfFormat == 17) data = Dib(f.cfFormat == 17);
            else if (f.cfFormat == Format("HTML Format")) data = Html("<b>test &#20013;</b>");
            else if (f.cfFormat == Format("FileGroupDescriptorW")) data = Descriptor("test.png");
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
    [ClaudeFilePaste.TestShell]::CheckTargets($files)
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
    $sample = [ClaudeFilePaste.TestShell]::BackgroundSample()
    if ($ExportBackgroundSample) { Write-Output ('OLE_SAMPLE ' + $sample) }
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
