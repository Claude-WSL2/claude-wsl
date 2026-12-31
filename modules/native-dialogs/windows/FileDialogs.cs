// Compiled with Native-Dialogs.cs and the shared batch by Windows PowerShell 5.1.
namespace ClaudeFilePaste
{
    using System;
    using System.IO;
    using System.Security.Cryptography;
    using System.Windows.Forms;

    // Windows open and save dialogs, and the framed copy of the chosen files.
    public static partial class NativeDialogs
    {
        // Keep protocol framing independent of file names, binary content and WSL's console encoding.
        sealed class Upload : Stream
        {
            readonly TextWriter output;
            public Upload(TextWriter writer) { output = writer; }
            public override void Write(byte[] data, int offset, int count)
            {
                while (count > 0)
                {
                    int n = Math.Min(49152, count);
                    output.WriteLine(Convert.ToBase64String(data, offset, n));
                    count -= n;
                    offset += n;
                }
            }
            public override void Flush() { output.Flush(); }
            public override bool CanRead { get { return false; } }
            public override bool CanSeek { get { return false; } }
            public override bool CanWrite { get { return true; } }
            public override long Length { get { throw new NotSupportedException(); } }
            public override long Position { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
            public override int Read(byte[] b, int i, int n) { throw new NotSupportedException(); }
            public override long Seek(long n, SeekOrigin o) { throw new NotSupportedException(); }
            public override void SetLength(long n) { throw new NotSupportedException(); }
        }

        public sealed class Request
        {
            public string action { get; set; }
            public string name { get; set; }
            public bool multiple { get; set; }
            public string[] projects { get; set; }
            public bool directory { get; set; }
        }

        public static string SuggestedName(string name)
        {
            if (String.IsNullOrWhiteSpace(name) || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
                name.EndsWith(".") || name.EndsWith(" ") || name.Length > 255 ||
                System.Text.RegularExpressions.Regex.IsMatch(name, @"^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)",
                    System.Text.RegularExpressions.RegexOptions.IgnoreCase)) return "download";
            return name;
        }

        static void Check(bool ok) { if (!ok) throw new InvalidDataException(); }

        // A guest may suggest a leaf name. Only the user's Windows dialog supplies the destination.
        public sealed class Destination
        {
            readonly string path;
            readonly string original;
            string State()
            {
                if (!File.Exists(path)) return null;
                var f = new FileInfo(path);
                Check((f.Attributes & (FileAttributes.ReparsePoint | FileAttributes.ReadOnly |
                    FileAttributes.Offline | FileAttributes.Directory)) == 0);
                return f.CreationTimeUtc.Ticks + "/" + f.LastWriteTimeUtc.Ticks + "/" + f.Length;
            }
            public Destination(string target)
            {
                path = target;
                Check(Path.GetFullPath(path) == path && path.Length > 3 && path[1] == ':' &&
                      path.IndexOf(':', 2) < 0 && new DriveInfo(Path.GetPathRoot(path)).DriveType == DriveType.Fixed);
                for (var dir = Directory.GetParent(path); dir != null; dir = dir.Parent)
                    Check((dir.Attributes & FileAttributes.ReparsePoint) == 0);
                original = State();
            }

            public void Receive(TextReader input)
            {
                string temp = Path.Combine(Path.GetDirectoryName(path), ".claude-" + Guid.NewGuid().ToString("N") + ".tmp");
                bool created = false;
                try
                {
                    using (var file = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                    using (var sha = SHA256.Create())
                    {
                        created = true;
                        while (true)
                        {
                            string line = input.ReadLine();
                            if (line == null || line == "!") throw new EndOfStreamException();
                            if (line.StartsWith("end ", StringComparison.Ordinal))
                            {
                                sha.TransformFinalBlock(new byte[0], 0, 0);
                                Check(line == "end " + file.Length + " " + Convert.ToBase64String(sha.Hash));
                                file.Flush(true);
                                break;
                            }
                            Check(line.Length > 0 && line.Length <= 65536);
                            byte[] data = Convert.FromBase64String(line);
                            sha.TransformBlock(data, 0, data.Length, null, 0);
                            file.Write(data, 0, data.Length);
                        }
                    }
                    Check(original == State());
                    if (original == null) File.Move(temp, path);
                    else File.Replace(temp, path, null);
                    created = false;
                }
                finally { if (created) File.Delete(temp); }
            }
        }

        public static void Send(string[] paths, TextWriter output)
        {
            var files = new Batch(paths, false);
            files.Prepare();
            files.Write(new Upload(output));
            output.WriteLine(".");
        }

        static void Warn(string message)
        {
            MessageBox.Show(message, "Claude Desktop", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

        static void Choose(Request request, TextWriter output)
        {
            string[] paths;
            if (request.directory)
            {
                using (var dialog = new FolderBrowserDialog { Description = "选择本地文件夹（已挂载项目直接打开，其他文件夹复制到 Linux）" })
                {
                    if (dialog.ShowDialog() != DialogResult.OK) { output.WriteLine("!"); return; }
                    if (request.projects != null)
                    {
                        int index = Array.FindIndex(request.projects, p =>
                            String.Equals(p, dialog.SelectedPath, StringComparison.OrdinalIgnoreCase));
                        if (index >= 0)
                        {
                            output.WriteLine("project " + index);
                            output.WriteLine(".");
                            return;
                        }
                    }
                    paths = new[] { dialog.SelectedPath };
                }
            }
            else
            {
                using (var dialog = new OpenFileDialog { Title = "Claude Desktop · 打开", AutoUpgradeEnabled = true,
                    RestoreDirectory = true, Multiselect = request.multiple, CheckFileExists = true,
                    DereferenceLinks = false, Filter = "所有文件 (*.*)|*.*" })
                {
                    if (dialog.ShowDialog() != DialogResult.OK) { output.WriteLine("!"); return; }
                    paths = dialog.FileNames;
                }
            }
            Send(paths, output);
        }

        static void Save(Request request, TextReader input, TextWriter output)
        {
            Destination target;
            using (var dialog = new SaveFileDialog { Title = "Claude Desktop · 另存为", AutoUpgradeEnabled = true,
                FileName = SuggestedName(request.name), OverwritePrompt = true, AddExtension = false,
                RestoreDirectory = true, DereferenceLinks = false, Filter = "所有文件 (*.*)|*.*" })
            {
                if (dialog.ShowDialog() != DialogResult.OK) { output.WriteLine("!"); return; }
                target = new Destination(dialog.FileName);
            }
            output.WriteLine("save");
            try
            {
                target.Receive(input);
                output.WriteLine("saved");
            }
            catch
            {
                // Do not treat the remainder of a failed download as dialog requests.
                output.WriteLine("failed");
                Warn("下载未保存。请检查磁盘空间、文件权限或目标是否已更改，然后重新下载。");
            }
        }
    }
}
