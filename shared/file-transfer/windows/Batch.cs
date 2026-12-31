// Compiled by Windows PowerShell 5.1. This channel never reads clipboard text or images.
namespace ClaudeFilePaste
{
    using System;
    using System.Collections.Generic;
    using System.Diagnostics;
    using System.IO;
    using System.Linq;
    using System.Runtime.InteropServices;
    using System.Security.Cryptography;
    using System.Text;
    using System.Text.RegularExpressions;
    using System.Threading;
    using System.Threading.Tasks;
    using System.Web.Script.Serialization;
    using Microsoft.Win32.SafeHandles;

    public sealed partial class Batch
    {
        const string Version = "file-paste-1";
        const string DistroHome = @"\\wsl.localhost\Claude-WSL\home\claude";
        const string GuestHome = "/home/claude/";
        static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
        readonly byte[] buffer = new byte[1024 * 1024];
        readonly string[] sources;
        readonly bool requestedMove;
        internal bool Move { get { return requestedMove && Target != "attachment"; } }
        readonly List<Entry> list = new List<Entry>();
        public readonly string Id = DateTime.Now.ToString("yyyyMMdd-HHmmss") + "-" + Guid.NewGuid().ToString("N");
        public string[] Paths { get; private set; }
        public string Target { get; private set; }
        public long Bytes;
        public int Items;
        public volatile bool Cancel;
        public volatile bool DeliveringAttachment;
        public volatile string Phase = "正在确认粘贴位置";
        public Func<bool> StillActive = delegate { return true; };
        public Func<string, string, bool> AcceptTarget;
        // The drop handler runs on the transfer worker after both ends identify Claude.
        internal Action<Stream> Hover { get; set; }
        internal string DropTarget;
        internal byte[] Html;
        internal bool Download;
        public long TotalBytes;
        string managerPrefix;

        sealed class Entry
        {
            public int Index;
            public string Source, Name, Hash;
            public bool Folder;
            public long Length, Modified;
            public ulong FileId;
            public uint Volume;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct FileInfoNative
        {
            public uint Attributes;
            public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Updated;
            public uint Volume, SizeHigh, SizeLow, Links, IdHigh, IdLow;
        }
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool GetFileInformationByHandle(SafeFileHandle file, out FileInfoNative info);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr security,
                                                uint disposition, uint flags, IntPtr template);
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct StreamInfo
        {
            public long Size;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 296)] public string Name;
        }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr FindFirstStreamW(string file, int infoLevel, out StreamInfo data, int flags);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool FindNextStreamW(IntPtr handle, out StreamInfo data);
        [DllImport("kernel32.dll")] static extern bool FindClose(IntPtr handle);

        static void Check(bool ok, string reason)
        {
            if (!ok) throw new InvalidDataException(reason);
        }

        public Batch(string[] paths, bool move)
        {
            Check(paths != null && paths.Length > 0 && paths.Length <= 100000, "没有可粘贴的本地文件");
            sources = (string[])paths.Clone();
            requestedMove = move;
        }

        readonly byte[] textDrop;
        readonly string dropPoint;

        private Batch(byte[] text, string point)
        {
            textDrop = text;
            dropPoint = point;
            sources = new string[0];
        }

        internal static Batch ForText(string text, string point, byte[] html, bool download)
        {
            Check((!String.IsNullOrEmpty(text) || html != null) &&
                  Regex.IsMatch(point, @"\A[0-9]{1,5} [0-9]{1,5}\z"), "无效拖放");
            return new Batch(Utf8.GetBytes(text), point) { Html = html, Download = download };
        }

        void Active()
        {
            if (Cancel || !StillActive()) throw new OperationCanceledException();
        }

        static FileAttributes Attributes(string path)
        {
            FileAttributes a = File.GetAttributes(path);
            Check((a & (FileAttributes.ReparsePoint | FileAttributes.Offline | FileAttributes.Device |
                        (FileAttributes)0x440000)) == 0, "不支持链接或未下载的云端文件");
            return a;
        }

        // Do not lose alternate streams (including origin metadata) on a move.
        static void CheckStreams(string path, bool directory)
        {
            StreamInfo info;
            IntPtr handle = FindFirstStreamW(path, 0, out info, 0);
            if (handle == new IntPtr(-1))
            {
                Check(directory && Marshal.GetLastWin32Error() == 38, "无法确认文件的附加数据，原件保留");
                return;
            }
            try
            {
                do { Check(info.Name == "::$DATA", "含附加数据流，请改用复制"); }
                while (FindNextStreamW(handle, out info));
                Check(Marshal.GetLastWin32Error() == 38, "无法检查附加数据流");
            }
            finally { FindClose(handle); }
        }

        void Inspect(Entry e, bool again)
        {
            var a = Attributes(e.Source);
            Check(((a & FileAttributes.Directory) != 0) == e.Folder, "来源类型发生变化");
            if (Move)
            {
                Check((a & FileAttributes.Encrypted) == 0, "不能移动加密文件");
                CheckStreams(e.Source, e.Folder);
            }
            using (var h = CreateFile(e.Source, 0, 7, IntPtr.Zero, 3, 0x02200000, IntPtr.Zero))
            {
                FileInfoNative info = new FileInfoNative();
                Check(!h.IsInvalid && GetFileInformationByHandle(h, out info) &&
                      (info.Attributes & (uint)FileAttributes.ReparsePoint) == 0, "无法核对源文件身份");
                long length = ((long)info.SizeHigh << 32) | info.SizeLow;
                ulong id = ((ulong)info.IdHigh << 32) | info.IdLow;
                long time = ((long)info.Updated.dwHighDateTime << 32) | (uint)info.Updated.dwLowDateTime;
                if (again)
                    Check(e.FileId == id && e.Volume == info.Volume && e.Modified == time &&
                          e.Length == length, "复制期间原文件已更改");
                else
                {
                    e.FileId = id; e.Volume = info.Volume; e.Modified = time; e.Length = length;
                }
            }
        }

        static void CheckParents(string path, string stop)
        {
            for (string p = Path.GetDirectoryName(path); p != null; p = Path.GetDirectoryName(p))
            {
                Attributes(p);
                if (p.Equals(stop, StringComparison.OrdinalIgnoreCase)) return;
            }
            throw new InvalidDataException("路径不在预期目录内");
        }

        void Scan(string source, int index, string name)
        {
            Active();
            Check(!name.Any(c => c < 32 || c == 127) && Utf8.GetByteCount(name) <= 4096,
                  "文件名包含控制字符或路径过长");
            Entry e = new Entry { Source = source, Name = name, Index = index,
                                  Folder = (Attributes(source) & FileAttributes.Directory) != 0 };
            Inspect(e, false);
            if (!e.Folder) Interlocked.Add(ref TotalBytes, e.Length);
            list.Add(e);
            if (e.Folder)
                foreach (var child in Directory.EnumerateFileSystemEntries(source))
                    Scan(child, index, name + "/" + Path.GetFileName(child));
        }

        public void Prepare()
        {
            Phase = "正在检查文件";
            var selected = new HashSet<string>(sources, StringComparer.OrdinalIgnoreCase);
            Check(selected.Count == sources.Length, "不能重复选择同一文件");
            for (int i = 0; i < sources.Length; ++i)
            {
                string path = sources[i];
                Check(Regex.IsMatch(path, @"^[a-zA-Z]:\\[^\\]") && path.IndexOf(':', 2) < 0 &&
                      Path.GetFullPath(path) == path && Path.GetFileName(path).Length > 0 &&
                      new DriveInfo(path.Substring(0, 3)).DriveType == DriveType.Fixed,
                      "仅支持本地磁盘上的普通文件和文件夹");
                for (string parent = Path.GetDirectoryName(path); parent != null; parent = Path.GetDirectoryName(parent))
                    Check(!selected.Contains(parent), "不能同时选择文件及其父目录");
                CheckParents(path, Path.GetPathRoot(path));
                Scan(path, i, Path.GetFileName(path));
            }
        }

        static void Line(Stream stream, string value)
        {
            var bytes = Encoding.ASCII.GetBytes(value + "\n");
            stream.Write(bytes, 0, bytes.Length);
        }

        string Hash(string path, long length, Stream output)
        {
            using (var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read,
                                             65536, FileOptions.SequentialScan))
            using (var sha = new SHA256CryptoServiceProvider())
            {
                Check(file.Length == length, "文件大小发生变化");
                while (length > 0)
                {
                    Active();
                    int n = file.Read(buffer, 0, (int)Math.Min(buffer.Length, length));
                    Check(n > 0, "文件传输中断");
                    sha.TransformBlock(buffer, 0, n, null, 0);
                    if (output != null) { output.Write(buffer, 0, n); Interlocked.Add(ref Bytes, n); }
                    length -= n;
                }
                sha.TransformFinalBlock(buffer, 0, 0);
                return BitConverter.ToString(sha.Hash).Replace("-", "").ToLowerInvariant();
            }
        }

        public void Write(Stream stream)
        {
            Phase = "正在传输";
            Line(stream, Version + " " + Id + (Move ? " cut " : " copy ") + sources.Length);
            foreach (var e in list)
            {
                Active();
                Inspect(e, true);
                Line(stream, (e.Folder ? "D " : "F ") + e.Index + " " + (e.Folder ? 0 : e.Length) + " " +
                     Convert.ToBase64String(Utf8.GetBytes(e.Name)));
                if (!e.Folder)
                {
                    e.Hash = Hash(e.Source, e.Length, stream);
                    Line(stream, "H " + e.Hash);
                }
                Interlocked.Increment(ref Items);
            }
            Line(stream, "E");
            stream.Flush();
        }

        public void VerifySources()
        {
            Phase = "正在复核 Windows 原件";
            foreach (string path in sources) CheckParents(path, Path.GetPathRoot(path));
            foreach (var e in list)
            {
                Active();
                Inspect(e, true);
                if (!e.Folder) Check(Hash(e.Source, e.Length, null) == e.Hash, "原件已更改");
            }
            foreach (string path in sources) CheckParents(path, Path.GetPathRoot(path));
            var expected = new HashSet<string>(list.Select(e => e.Source), StringComparer.Ordinal);
            foreach (var e in list)
            {
                Active();
                Inspect(e, true);
                if (e.Folder) foreach (var child in Directory.EnumerateFileSystemEntries(e.Source))
                    Check(expected.Contains(child), "目录出现了新文件");
            }
        }

        public void VerifyDestination(string[] roots)
        {
            Phase = "正在核验 Linux 副本";
            Check(roots.Length == sources.Length && roots.Distinct().Count() == roots.Length, "目标清单不完整");
            var all = new HashSet<string>(StringComparer.Ordinal);
            var folders = new List<string>();
            foreach (var e in list)
            {
                Active();
                int slash = e.Name.IndexOf('/');
                string dest = roots[e.Index] + (slash < 0 ? "" : e.Name.Substring(slash).Replace('/', '\\'));
                Check(all.Add(dest), "重复的目标文件");
                Check(((Attributes(dest) & FileAttributes.Directory) != 0) == e.Folder, "文件类型不同");
                if (e.Folder) folders.Add(dest);
                else Check(Hash(dest, e.Length, null) == e.Hash, "文件内容校验失败");
            }
            foreach (var folder in folders)
                foreach (var entry in Directory.EnumerateFileSystemEntries(folder))
                    Check(all.Contains(entry), "目标目录不一致");
        }

        string[] MapPaths(string[] paths)
        {
            string prefix = managerPrefix ?? GuestHome + (Target == "desktop" ? "Desktop/" :
                            (Move ? "ClipboardFiles/" : "Downloads/Imports/") + Id + "/");
            Check(paths != null && paths.Length == sources.Length, "路径清单不完整");
            var roots = new string[paths.Length];
            for (int i = 0; i < paths.Length; ++i)
            {
                Check(paths[i].StartsWith(prefix, StringComparison.Ordinal), "目标目录不符");
                string leaf = paths[i].Substring(prefix.Length);
                Check(leaf.Length > 0 && leaf.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 &&
                      !leaf.EndsWith(".") && !leaf.EndsWith(" "), "非法目标名称");
                string original = Path.GetFileName(sources[i]);
                int dot = original.LastIndexOf('.');
                if (dot < 1) dot = original.Length;
                Check(leaf == original || Regex.IsMatch(leaf, "^" +
                      Regex.Escape(original.Substring(0, dot)) + @" \([0-9]+\)" +
                      Regex.Escape(original.Substring(dot)) + "$"), "目标文件名不符");
                roots[i] = DistroHome + paths[i].Substring(GuestHome.Length - 1).Replace('/', '\\');
                if (Move) CheckParents(roots[i], DistroHome);
            }
            return roots;
        }

        public sealed class Reply
        {
            public string status { get; set; }
            public string id { get; set; }
            public string version { get; set; }
            public string target { get; set; }
            public string title { get; set; }
            public string folder { get; set; }
            public string[] paths { get; set; }
            public int? errno { get; set; }
        }

        Reply Read(Process peer, string status)
        {
            string line = peer.StandardOutput.ReadLine();
            Active();
            Check(line != null && line.Length < 8388608, "接收中断，请检查工作区连接和安装版本");
            var r = new JavaScriptSerializer { MaxJsonLength = 8388608 }.Deserialize<Reply>(line);
            Check(r != null, "无效的接收结果");
            if (status == "ready" && r.status == "select" && DropTarget != null && r.version == Version)
            {
                // Exchange window metadata only over the pipe, never via process arguments.
                Line(peer.StandardInput.BaseStream, DropTarget);
                peer.StandardInput.BaseStream.Flush();
                DropTarget = null;
                return Read(peer, status);
            }
            if (r.status == "partial") throw new InvalidDataException("部分文件已保存，请核对目标目录。Windows 原件已保留");
            Check(r.status == status && (status == "ready" ? r.version == Version : r.id == Id),
                  r.errno == 28 ? "Linux 磁盘空间不足" :
                  status == "ready" ? "未识别可粘贴的位置，请检查当前窗口或输入状态" :
                  status == "delivered" ? "应用未接收文件，请检查保存位置" : "Linux 未确认完整保存");
            Active();
            return r;
        }

        // The guest identifies the actual paste target before we inspect or serialize files.
        // Never infer a destructive Shell action from the window caption.
        internal void SelectTarget(string target)
        {
            Check(new[] { "terminal", "manager", "attachment", "desktop" }.Contains(target), "未知粘贴目标");
            Target = target;
        }

        private void Exchange(Process peer)
        {
            var errors = peer.StandardError.ReadToEndAsync();
            using (var watchdog = new Timer(delegate {
                if (Cancel) { try { if (!peer.HasExited) peer.Kill(); } catch (InvalidOperationException) { } }
            }, null, 200, 200))
            try
            {
                var ready = Read(peer, "ready");
                SelectTarget(ready.target);
                Check(AcceptTarget(Target, ready.title), "目标窗口不匹配");
                if (Target == "manager")
                {
                    managerPrefix = ready.folder + "/";
                    Check(managerPrefix.StartsWith(GuestHome, StringComparison.Ordinal), "请选择主目录内的文件夹");
                    foreach (string part in ready.folder.Split('/').Skip(1))
                        Check(part.Length > 0 && part.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 &&
                              !part.EndsWith(".") && !part.EndsWith(" "), "目录名称无法核验");
                }
                Stream stream = peer.StandardInput.BaseStream;
                if (textDrop != null)
                {
                    Check(Target == "attachment", "请拖到 Claude 输入框");
                    string kind = Download ? "download" : Html == null ? "text" : "rich";
                    Line(stream, kind + " " + Id + " " + textDrop.Length + " " + dropPoint +
                         (Html == null ? "" : " " + Html.Length));
                    stream.Write(textDrop, 0, textDrop.Length);
                    if (Html != null) stream.Write(Html, 0, Html.Length);
                    stream.Flush();
                    if (Download)
                    {
                        Phase = "正在通过隔离代理下载";
                        Read(peer, "staged");
                        DeliveringAttachment = true;
                        Line(stream, "publish " + Id);
                        stream.Flush();
                    }
                    Read(peer, "delivered");
                    peer.StandardInput.Close();
                    Check(peer.WaitForExit(5000) && peer.ExitCode == 0, "文字拖放失败");
                    return;
                }
                if (Hover != null)
                {
                    Check(Target == "attachment", "请拖到 Claude Desktop");
                    Hover(stream);
                    Read(peer, "accepted");
                }
                // Wait for release and XDND acceptance before walking a directory tree.
                Prepare();
                Write(stream);
                Read(peer, "staged");
                Line(stream, "publish " + Id);
                stream.Flush();
                Reply saved = Read(peer, "stored");
                string[] roots = MapPaths(saved.paths);
                Paths = saved.paths;
                if (Move) VerifyDestination(roots);
                Active();
                Phase = "正在粘贴";
                // A web page may change its title in its paste handler. The
                // guest still checks focus and title before offering the URIs.
                DeliveringAttachment = Target == "attachment";
                Line(stream, "deliver " + Id);
                stream.Flush();
                Read(peer, "delivered");
                peer.StandardInput.Close();
                Check(peer.WaitForExit(5000) && peer.ExitCode == 0 && errors.Wait(2000), "接收程序退出异常");
                if (Move)
                {
                    VerifyDestination(MapPaths(saved.paths));
                    VerifySources();
                }
                Active();
            }
            finally
            {
                try { peer.StandardInput.Close(); } catch (IOException) { }
                if (!peer.WaitForExit(2500)) peer.Kill();
            }
        }
    }
}
