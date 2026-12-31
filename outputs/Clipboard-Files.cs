namespace ClaudeFilePaste
{
    using System;
    using System.Diagnostics;
    using System.IO;
    using System.Text.RegularExpressions;

    // Bind the shared batch to the workspace process and Explorer's move notification.
    public sealed partial class Batch
    {
        internal void CompleteMove(System.Runtime.InteropServices.ComTypes.IDataObject source)
        {
            Check(Move && Target != null, "此粘贴位置不允许移动原件");
            Shell.Complete(source);
        }

        public void Run(string gateway, string mode, string token)
        {
            Check(System.Net.IPAddress.Parse(gateway).AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork &&
                  Regex.IsMatch(mode, @"\A(trial|terminal|gui|drop)\z") &&
                  Regex.IsMatch(token, @"\A([a-f0-9]{32}|none)\z"), "无效的会话");
            Check((mode == "drop") == (Hover != null || textDrop != null) && (Hover == null || !requestedMove), "无效的拖放操作");
            using (var peer = new Process())
            {
                peer.StartInfo = new ProcessStartInfo {
                    FileName = Path.Combine(Environment.SystemDirectory, "wsl.exe"),
                    Arguments = "-d Claude-WSL -u root --cd / --exec /usr/local/sbin/claude-workspace run " +
                                System.Net.IPAddress.Parse(gateway) +
                                " /usr/local/libexec/claude-clipboard-files " + mode + " " +
                                (mode == "drop" && DropTarget != null ? "select" : token),
                    UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true,
                    RedirectStandardOutput = true, RedirectStandardError = true,
                    StandardOutputEncoding = Utf8, StandardErrorEncoding = Utf8
                };
                peer.StartInfo.EnvironmentVariables["WSL_UTF8"] = "1";
                peer.Start();
                Exchange(peer);
            }
        }
    }
}

namespace ClaudeFilePaste
{
    using System;
    using System.Diagnostics;
    using System.Drawing;
    using System.IO;
    using System.Linq;
    using System.Runtime.InteropServices;
    using System.Runtime.InteropServices.ComTypes;
    using System.Text;
    using System.Threading;
    using System.Threading.Tasks;
    using System.Windows.Forms;
    using ComData = System.Runtime.InteropServices.ComTypes.IDataObject;
    using Timer = System.Windows.Forms.Timer;

    static class Shell
    {
        [DllImport("ole32.dll")] static extern int OleGetClipboard(out ComData data);
        [DllImport("ole32.dll")] static extern void ReleaseStgMedium(ref STGMEDIUM medium);
        [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
        [DllImport("user32.dll")] public static extern bool IsClipboardFormatAvailable(uint format);
        [DllImport("user32.dll")] static extern IntPtr GetClipboardOwner();
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr handle, out int pid);

        public static string Owner(IntPtr h)
        {
            int pid;
            if (h == IntPtr.Zero || GetWindowThreadProcessId(h, out pid) == 0) return "";
            using (Process p = Process.GetProcessById(pid)) return p.ProcessName.ToLowerInvariant();
        }

        public static ComData CutSource(System.Windows.Forms.IDataObject data)
        {
            using (var effect = data.GetData("Preferred DropEffect", false) as MemoryStream)
            {
                if (effect == null || effect.Length != 4 || BitConverter.ToUInt32(effect.ToArray(), 0) != 2)
                    return null;
            }
            ComData source;
            if (Owner(GetClipboardOwner()) != "explorer" || OleGetClipboard(out source) != 0 || source == null)
                throw new InvalidDataException("不能确认剪切来源，请在资源管理器中重新复制");
            return source;
        }

        // Only Explorer may remove the originals. Never follow a failure with
        // a local File.Delete, a second notification or a replay on restart.
        public static void Complete(ComData source)
        {
            foreach (string name in new[] { "Performed DropEffect", "Paste Succeeded" })
            {
                var format = new FORMATETC { cfFormat = unchecked((short)DataFormats.GetFormat(name).Id),
                    dwAspect = DVASPECT.DVASPECT_CONTENT, lindex = -1, tymed = TYMED.TYMED_HGLOBAL };
                var medium = new STGMEDIUM { tymed = TYMED.TYMED_HGLOBAL, unionmember = Marshal.AllocHGlobal(4) };
                try
                {
                    Marshal.WriteInt32(medium.unionmember, 2);
                    // Shell data objects can reject fRelease=false with E_NOTIMPL.
                    // After success only the receiver may release this HGLOBAL.
                    source.SetData(ref format, ref medium, true);
                }
                catch { ReleaseStgMedium(ref medium); throw; }
            }
        }
    }

    // This is a message-only window. No keyboard hook or clipboard content
    // inspection is needed to decide when the file shortcuts are relevant.
    public sealed class Host : NativeWindow, IDisposable
    {
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        delegate void ForegroundChange(IntPtr hook, uint ev, IntPtr hwnd, int obj, int child, uint threadId, uint time);
        [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint first, uint last, IntPtr module,
            ForegroundChange callback, uint processId, uint threadId, uint flags);
        [DllImport("user32.dll")] static extern bool UnhookWinEvent(IntPtr hook);
        [DllImport("user32.dll")] static extern bool AddClipboardFormatListener(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool RemoveClipboardFormatListener(IntPtr hwnd);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern int GetWindowText(IntPtr window, StringBuilder text, int len);
        [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
        [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr window, int id);
        const int Paste = 311, TerminalPaste = 312, Fallback = 313;
        static readonly uint XfceFiles = (uint)DataFormats.GetFormat("Claude-WSL.XfceFiles").Id;
        readonly string gateway, mode, token;
        readonly Thread thread;
        readonly Timer timer = new Timer();
        readonly NotifyIcon tray = new NotifyIcon();
        readonly Mutex gate = new Mutex(false, @"Local\ClaudeWSL-FilePaste");
        volatile bool stopped;
        bool owned, handling;
        IntPtr window;
        string title;
        uint sequence;
        DateTime started, hide;
        long lastBytes;
        DateTime lastProgress;
        Batch job;
        Task work;
        ComData source;
        string[] originals;
        string journal;

        public Host(string gateway, string mode, string token)
        {
            this.gateway = gateway;
            this.mode = mode;
            this.token = token;
            thread = new Thread(Loop) { IsBackground = true, Name = "Claude-WSL file paste" };
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
        }

        void Loop()
        {
            IntPtr hook = IntPtr.Zero;
            ForegroundChange change = delegate { InvalidateTarget(); };
            try
            {
                Application.OleRequired();
                CreateHandle(new CreateParams { Caption = "Claude-WSL file paste", Parent = new IntPtr(-3) });
                // EVENT_SYSTEM_FOREGROUND, out of context. Release shortcuts as soon
                // as focus leaves the session, including a switch away and back.
                hook = SetWinEventHook(3, 3, IntPtr.Zero, change, 0, 0, 0);
                if (hook == IntPtr.Zero || !AddClipboardFormatListener(Handle)) return;
                tray.Icon = SystemIcons.Application;
                tray.Text = "Claude-WSL";
                tray.MouseClick += delegate { if (job != null) job.Cancel = true; };
                timer.Interval = 100;
                timer.Tick += delegate {
                    try { Tick(); }
                    catch (Exception) { Disarm(); if (job != null) job.Cancel = true; }
                };
                timer.Start();
                Application.Run();
            }
            finally
            {
                if (hook != IntPtr.Zero) UnhookWinEvent(hook);
                GC.KeepAlive(change);
                if (Handle != IntPtr.Zero) RemoveClipboardFormatListener(Handle);
                Disarm();
                if (owned) gate.ReleaseMutex();
                gate.Dispose();
                timer.Dispose();
                tray.Dispose();
                if (Handle != IntPtr.Zero) DestroyHandle();
            }
        }

        public void Dispose()
        {
            stopped = true;
            thread.Join(3500);
        }

        public static bool Matches(string mode, string token, string process, string caption)
        {
            if (mode == "terminal")
                return (process == "windowsterminal" || process == "conhost" || process == "openconsole") &&
                       caption.Contains("Claude-WSL [" + token + "]");
            if (process != "msrdc" && process != "mstsc" && process != "wslg") return false;
            if (caption.StartsWith("Claude-WSL Desktop (Trial)", StringComparison.Ordinal)) return mode == "trial";
            return mode == "gui" && caption.Length > 0 &&
                   (caption.EndsWith(" (Claude-WSL)", StringComparison.Ordinal) ||
                    caption.EndsWith(" [Claude-WSL]", StringComparison.Ordinal));
        }

        static string Title(IntPtr handle)
        {
            var text = new StringBuilder(2048);
            GetWindowText(handle, text, text.Capacity);
            return text.ToString();
        }

        bool Active()
        {
            return !stopped && window != IntPtr.Zero && window == GetForegroundWindow() &&
                sequence == Shell.GetClipboardSequenceNumber() &&
                ((job != null && job.DeliveringAttachment) || title == Title(window));
        }

        void Disarm()
        {
            if (window == IntPtr.Zero) return;
            foreach (int id in new[] { Paste, TerminalPaste, Fallback }) UnregisterHotKey(Handle, id);
            window = IntPtr.Zero;
        }

        void InvalidateTarget()
        {
            if (job != null) job.Cancel = true;
            Disarm();
        }

        void Tick()
        {
            // Explorer can pump window messages during OLE calls.
            if (handling) return;
            if (job != null)
            {
                if (work.IsCompleted)
                {
                    handling = true;
                    try { Finish(); } finally { handling = false; }
                    return;
                }
                DateTime now = DateTime.UtcNow;
                long size = Interlocked.Read(ref job.Bytes);
                if (size != lastBytes) { lastProgress = now; lastBytes = size; }
                if (!Active() || (now - lastProgress).TotalMinutes > 5) job.Cancel = true;
                if ((now - started).TotalSeconds > 1.2)
                {
                    if (!tray.Visible) Notice("正在粘贴文件，单击托盘图标取消。");
                    tray.Text = String.Format("{0} · {1} 项 · {2:N1} MB · 单击取消", job.Phase, job.Items, size / 1048576.0);
                }
                return;
            }
            if (stopped) { Application.ExitThread(); return; }
            if (tray.Visible && DateTime.UtcNow >= hide) tray.Visible = false;
            if (window != IntPtr.Zero && Active()) return;
            Disarm();
            // Keep Ctrl+V local in Xfce when the bridge published its own CF_HDROP.
            if (!Shell.IsClipboardFormatAvailable(15) || Shell.IsClipboardFormatAvailable(XfceFiles)) return;
            IntPtr h = GetForegroundWindow();
            string caption = Title(h);
            if (!Matches(mode, token, Shell.Owner(h), caption)) return;
            window = h;
            title = caption;
            sequence = Shell.GetClipboardSequenceNumber();
            // MOD_NOREPEAT. Releasing on a focus change keeps normal text paste untouched.
            bool registered = RegisterHotKey(Handle, Fallback, 0x4003, 0x56);
            if (mode != "gui") registered |= RegisterHotKey(Handle, TerminalPaste, 0x4006, 0x56);
            registered |= RegisterHotKey(Handle, Paste, 0x4002, 0x56);
            if (!registered) Disarm();
        }

        void Notice(string message)
        {
            tray.Text = "Claude-WSL";
            tray.Visible = true;
            tray.ShowBalloonTip(6000, "Claude-WSL", message.Length < 245 ? message : message.Substring(0, 240) + "…",
                                ToolTipIcon.Info);
            hide = DateTime.UtcNow.AddSeconds(10);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x031D && window != IntPtr.Zero && sequence != Shell.GetClipboardSequenceNumber())
                InvalidateTarget();
            if (m.Msg == 0x031D && job == null && !handling && !stopped && Handle != IntPtr.Zero)
            {
                try { Tick(); } catch (Exception) { Disarm(); }
            }
            if (m.Msg != 0x0312) { base.WndProc(ref m); return; }
            if (handling || job != null || !Active()) return;
            handling = true;
            try
            {
                try { owned = gate.WaitOne(0); }
                catch (AbandonedMutexException) { owned = true; }
                if (!owned) { Notice("文件操作或安装正在进行，请稍后再试。"); return; }
                var data = Clipboard.GetDataObject();
                originals = data == null ? null : data.GetData(DataFormats.FileDrop, false) as string[];
                if (originals == null || originals.Length == 0) throw new InvalidDataException("请先复制文件");
                source = Shell.CutSource(data);
                if (!Active()) throw new InvalidDataException("剪贴板发生变化，请重新粘贴");
                if (source != null)
                {
                    var state = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                             "Claude-WSL-Backup", "clipboard");
                    Directory.CreateDirectory(state);
                    string fingerprint;
                    using (var sha = System.Security.Cryptography.SHA256.Create())
                        fingerprint = BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(
                            String.Join("\0", originals)))).Replace("-", "");
                    journal = Path.Combine(state, "move-" + sequence + "-" + fingerprint + ".txt");
                    if (File.Exists(journal)) throw new InvalidDataException("此次剪切已处理，请核对原件与保存位置");
                }
                int key = m.WParam.ToInt32();
                job = new Batch(originals, source != null);
                job.StillActive = Active;
                job.AcceptTarget = delegate(string target, string guestTitle) {
                    if (mode == "gui" && (String.IsNullOrEmpty(guestTitle) ||
                        (title != guestTitle + " (Claude-WSL)" && title != guestTitle + " [Claude-WSL]"))) return false;
                    return key == Fallback || (target == "terminal" ?
                        key == TerminalPaste || (mode == "terminal" && key == Paste) : key == Paste);
                };
                started = lastProgress = DateTime.UtcNow;
                lastBytes = 0;
                work = Task.Run(delegate { job.Run(gateway, mode, token); });
            }
            catch (Exception ex)
            {
                Release();
                Notice(ex is InvalidDataException ? ex.Message : "无法读取文件列表，请重新复制。");
            }
            finally { handling = false; }
        }

        void Release()
        {
            job = null;
            work = null;
            originals = null;
            if (source != null && Marshal.IsComObject(source)) Marshal.ReleaseComObject(source);
            source = null;
            journal = null;
            if (owned) { gate.ReleaseMutex(); owned = false; }
            Disarm();
        }

        static bool ConfirmedMissing(string path)
        {
            // File.Exists also returns false for access errors and unavailable volumes.
            try { File.GetAttributes(path); }
            catch (FileNotFoundException) { return Directory.Exists(Path.GetDirectoryName(path)); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            return false;
        }

        void Finish()
        {
            string location = job.Paths == null ? "" : "\n保存位置：" + Path.GetDirectoryName(job.Paths[0]).Replace('\\','/');
            bool notified = false;
            try
            {
                work.GetAwaiter().GetResult();
                if (!Active() || job.Cancel) throw new OperationCanceledException();
                if (job.Paths != null && job.Paths.Length == 1)
                    location = "\n保存位置：" + job.Paths[0];
                if (job.Target == "attachment")
                {
                    Notice("附件已复制，Windows 原件已保留。请在应用内确认附件。" + location);
                    return;
                }
                if (!job.Move || source == null)
                {
                    Notice("已复制文件。" + location);
                    return;
                }
                // Allow a conservative copy-only deployment without disabling file paste.
                if (Environment.GetEnvironmentVariable("CLAUDE_FILE_PASTE_MOVE") == "0")
                {
                    Notice("已保存到 Linux。已关闭移动，Windows 原件已保留。" + location);
                    return;
                }
                using (var f = new FileStream(journal, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    byte[] id = Encoding.ASCII.GetBytes(job.Id + " " + job.Target + " pending");
                    f.Write(id, 0, id.Length);
                    f.Flush(true);
                }
                if (!Active()) throw new OperationCanceledException();
                notified = true;
                job.CompleteMove(source);
                bool remaining = originals.Any(p => !ConfirmedMissing(p));
                File.AppendAllText(journal, remaining ? " check" : " completed");
                Notice((remaining ? "Linux 已保存，请核对 Windows 原件。" : "已移动文件。") + location);
            }
            catch (Exception ex)
            {
                string msg = ex is InvalidDataException ? ex.Message :
                    ex is OperationCanceledException || job.Cancel ? "粘贴已取消或目标已改变" : "文件传输未完成";
                Notice(msg + (notified ? "，请核对两处文件。" : "，Windows 原件已保留。") + location);
            }
            finally { Release(); }
        }
    }
}
