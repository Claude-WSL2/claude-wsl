// Built alongside Clipboard-Files.cs by Windows PowerShell 5.1.
// WSLg owns the RAIL window. Register OLE only on our temporary, non-activating form.
namespace ClaudeFilePaste
{
    using System;
    using System.Diagnostics;
    using System.Drawing;
    using System.IO;
    using System.Linq;
    using System.Runtime.InteropServices;
    using System.Text;
    using System.Threading;
    using System.Threading.Tasks;
    using System.Windows.Forms;

    public sealed class DesktopDrop : IDisposable
    {
        readonly Thread worker;
        volatile bool closing;

        public DesktopDrop(string gateway)
        {
            worker = new Thread(new ThreadStart(delegate {
                using (var single = new Mutex(false, @"Local\ClaudeWSL-DesktopDrop"))
                {
                    try { if (!single.WaitOne(0)) return; }
                    catch (AbandonedMutexException) { }
                    try
                    {
                        // All rectangles and pointer positions on this thread are physical pixels.
                        if (SetThreadDpiAwarenessContext(new IntPtr(-4)) == IntPtr.Zero) return;
                        Application.OleRequired();
                        using (var surface = new Surface(gateway, this)) Application.Run();
                    }
                    catch (Exception) { /* Drag support must not terminate the launcher. */ }
                    finally { single.ReleaseMutex(); }
                }
            })) { IsBackground = true, Name = "Claude-WSL Desktop drop" };
            worker.SetApartmentState(ApartmentState.STA);
            worker.Start();
        }

        public void Dispose()
        {
            closing = true;
            worker.Join(3500);
        }

        [StructLayout(LayoutKind.Sequential)]
        struct Rect { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point pt);
        [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
        [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr hwnd, uint cmd);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
        [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern int GetClassName(IntPtr hwnd, StringBuilder text, int size);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int size);

        static string TextOf(IntPtr w, bool kind)
        {
            var b = new StringBuilder(1024);
            if (kind) GetClassName(w, b, b.Capacity);
            else GetWindowText(w, b, b.Capacity);
            return b.ToString();
        }

        public static bool Matches(string process, string kind, string title)
        {
            return kind == "RAIL_WINDOW" && Host.Matches("gui", "none", process, title) &&
                (title.StartsWith("Claude ", StringComparison.Ordinal) ||
                 title.Contains(" - Claude ") || title.Contains(" — Claude "));
        }

        public static string Position(Rectangle frame, Point cursor)
        {
            if (!frame.Contains(cursor)) return null;
            // Relative to the complete projected frame, including the X11 decoration.
            return (100000L * (cursor.X - frame.Left) / frame.Width) + " " +
                   (100000L * (cursor.Y - frame.Top) / frame.Height);
        }

        sealed class Transfer
        {
            public readonly string[] Files;
            public readonly Batch Batch;
            public readonly string Title;
            public readonly IntPtr Window;
            public volatile string Point;
            public volatile bool Dropped;
            public Task Work;

            public Transfer(string[] files, IntPtr window, string title, string point)
            {
                Files = files;
                Window = window;
                Title = title;
                Point = point;
                Batch = new Batch(files, false);
                Batch.AcceptTarget = (kind, name) => kind == "attachment" && !String.IsNullOrEmpty(name) &&
                    (title == name + " (Claude-WSL)" || title == name + " [Claude-WSL]");
                Batch.Hover = Hover;
            }

            void Hover(Stream pipe)
            {
                // Only base names travel before release. Never put host paths into a command.
                var prefix = "hover " + Batch.Id + " " + Files.Length + "\n";
                var names = String.Concat(Files.Select(p => Convert.ToBase64String(
                    Encoding.UTF8.GetBytes(Path.GetFileName(p))) + "\n"));
                var meta = Encoding.ASCII.GetBytes(prefix + names);
                pipe.Write(meta, 0, meta.Length);
                var elapsed = Stopwatch.StartNew();
                while (!Batch.Cancel)
                {
                    bool drop = Dropped;
                    var bytes = Encoding.ASCII.GetBytes((drop ? "drop " : "move ") + Point + "\n");
                    pipe.Write(bytes, 0, bytes.Length);
                    pipe.Flush();
                    if (drop) return;
                    if (elapsed.ElapsedMilliseconds > 60000) break;
                    Thread.Sleep(45);
                }
                throw new OperationCanceledException();
            }
        }

        sealed class Surface : Form
        {
            readonly DesktopDrop owner;
            readonly string gateway;
            readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
            readonly NotifyIcon notice = new NotifyIcon();
            readonly Mutex gate = new Mutex(false, @"Local\ClaudeWSL-FilePaste");
            IntPtr target;
            string caption;
            Rectangle frame;
            Transfer transfer;
            bool explorer, pressed, ownsGate;
            DateTime hideNotice, released, lastProgress;
            long bytes;

            protected override bool ShowWithoutActivation { get { return true; } }
            protected override CreateParams CreateParams
            {
                get
                {
                    var p = base.CreateParams;
                    p.ExStyle |= 0x08000000 | 0x80; // WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW
                    return p;
                }
            }

            internal Surface(string gateway, DesktopDrop owner)
            {
                this.gateway = gateway;
                this.owner = owner;
                FormBorderStyle = FormBorderStyle.None;
                StartPosition = FormStartPosition.Manual;
                ShowInTaskbar = false;
                AutoScaleMode = AutoScaleMode.None;
                // Zero opacity is not hit-testable. Claude paints the actual hover feedback.
                Opacity = 1.0 / 255;
                AllowDrop = true;
                notice.Icon = SystemIcons.Application;
                notice.Text = "Claude Desktop";
                notice.MouseClick += delegate { if (transfer != null) transfer.Batch.Cancel = true; };
                timer.Interval = 40;
                timer.Tick += delegate { try { Tick(); } catch { Cancel(); } };
                timer.Start();
            }

            static IntPtr At(Point point) { return GetAncestor(WindowFromPoint(point), 2); }

            static Rectangle BoundsOf(IntPtr window)
            {
                Rect r;
                return IsWindowVisible(window) && !IsIconic(window) && GetWindowRect(window, out r)
                    ? Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom) : Rectangle.Empty;
            }

            void Cancel()
            {
                if (transfer != null && !transfer.Dropped) transfer.Batch.Cancel = true;
                if (Visible) Hide();
                target = IntPtr.Zero;
            }

            void Notify(string text)
            {
                notice.Visible = true;
                hideNotice = DateTime.UtcNow.AddSeconds(6);
                notice.ShowBalloonTip(4500, "Claude Desktop", text, ToolTipIcon.Info);
            }

            void CheckTransfer()
            {
                var t = transfer;
                if (t == null) return;
                if (!t.Work.IsCompleted)
                {
                    if (t.Batch.Bytes != bytes) { bytes = t.Batch.Bytes; lastProgress = DateTime.UtcNow; }
                    if (DateTime.UtcNow - lastProgress > TimeSpan.FromSeconds(90) ||
                        !IsWindowVisible(t.Window) || IsIconic(t.Window) ||
                        (!t.Batch.DeliveringAttachment && TextOf(t.Window, false) != t.Title))
                        t.Batch.Cancel = true;
                    return;
                }
                transfer = null;
                if (ownsGate) { gate.ReleaseMutex(); ownsGate = false; }
                try { t.Work.GetAwaiter().GetResult(); }
                catch (Exception)
                {
                    if (t.Dropped) Notify("未确认附件，请检查 Claude 和下载目录。Windows 原件已保留。");
                    else if (!t.Batch.Cancel)
                    {
                        explorer = false;
                        Notify("无法确认拖放目标或文件，请检查 Linux 更新并使用本地普通文件。");
                    }
                }
                Cancel();
            }

            void Tick()
            {
                if (owner.closing) { Application.ExitThread(); return; }
                if (notice.Visible && DateTime.UtcNow >= hideNotice) notice.Visible = false;
                CheckTransfer();
                if (transfer != null && transfer.Dropped) return;
                bool down = (GetAsyncKeyState(1) & 0x8000) != 0;
                if (down && !pressed)
                {
                    var source = GetForegroundWindow();
                    string kind = TextOf(source, true);
                    explorer = (kind == "CabinetWClass" || kind == "ExploreWClass" ||
                                kind == "Progman" || kind == "WorkerW") && Shell.Owner(source) == "explorer";
                }
                pressed = down;
                timer.Interval = down && explorer ? 16 : 40;
                if (!down || !explorer)
                {
                    // OLE can dispatch Drop just after the button changes state.
                    if (DateTime.UtcNow > released) Cancel();
                    return;
                }
                released = DateTime.UtcNow.AddMilliseconds(160);
                Point cursor = Cursor.Position;
                var hit = At(cursor);
                if (!Visible)
                {
                    if (transfer != null || hit == IntPtr.Zero || TextOf(hit, true) != "RAIL_WINDOW") return;
                    caption = TextOf(hit, false);
                    if (!Matches(Shell.Owner(hit), "RAIL_WINDOW", caption)) return;
                    target = hit;
                    frame = BoundsOf(target);
                    if (!frame.Contains(cursor)) { Cancel(); return; }
                    Bounds = frame;
                    Show();
                }
                else if ((hit != Handle && hit != target) || TextOf(target, false) != caption) { Cancel(); return; }

                var current = BoundsOf(target);
                if (!current.Contains(cursor)) { Cancel(); return; }
                // Stay immediately above this one RAIL window and below any occluding window.
                var prev = GetWindow(target, 3);
                if (prev != Handle || current != frame || Bounds != current)
                {
                    if (prev == Handle) prev = GetWindow(Handle, 3);
                    if (!SetWindowPos(Handle, prev, current.X, current.Y, current.Width, current.Height, 0x10))
                    { Cancel(); return; }
                    frame = current;
                }
                if (transfer != null) transfer.Point = Position(frame, cursor);
            }

            static string[] Files(DragEventArgs e)
            {
                if ((e.AllowedEffect & DragDropEffects.Copy) == 0 || !e.Data.GetDataPresent(DataFormats.FileDrop, false)) return null;
                return e.Data.GetData(DataFormats.FileDrop, false) as string[];
            }

            protected override void OnDragEnter(DragEventArgs e)
            {
                e.Effect = DragDropEffects.None;
                try
                {
                    if (transfer != null || target == IntPtr.Zero || owner.closing) return;
                    string[] files = Files(e);
                    // OLE supplies screen pixels even when the callback virtualizes Cursor.Position.
                    string position = Position(frame, new Point(e.X, e.Y));
                    if (files == null || files.Length == 0 || position == null) return;
                    if (files.Length > 64) { Notify("一次最多拖入 64 个文件。"); return; }
                    try { ownsGate = gate.WaitOne(0); } catch (AbandonedMutexException) { ownsGate = true; }
                    if (!ownsGate) return;
                    var t = new Transfer(files, target, caption, position);
                    lastProgress = DateTime.UtcNow;
                    bytes = 0;
                    t.Work = Task.Run(delegate { t.Batch.Run(gateway, "drop", "none"); });
                    transfer = t;
                    e.Effect = DragDropEffects.Copy;
                }
                catch
                {
                    if (ownsGate) { gate.ReleaseMutex(); ownsGate = false; }
                    Cancel();
                }
            }

            protected override void OnDragOver(DragEventArgs e)
            {
                e.Effect = transfer != null && !transfer.Batch.Cancel &&
                    (e.AllowedEffect & DragDropEffects.Copy) != 0 ? DragDropEffects.Copy : DragDropEffects.None;
            }

            protected override void OnDragLeave(EventArgs e)
            {
                if (transfer != null && !transfer.Dropped) transfer.Batch.Cancel = true;
            }

            protected override void OnDragDrop(DragEventArgs e)
            {
                e.Effect = DragDropEffects.None;
                var t = transfer;
                try
                {
                    string[] files = Files(e);
                    var previous = SetThreadDpiAwarenessContext(new IntPtr(-4));
                    string pos;
                    try { pos = Position(BoundsOf(target), new Point(e.X, e.Y)); }
                    finally { SetThreadDpiAwarenessContext(previous); }
                    if (t == null || t.Batch.Cancel || t.Dropped || files == null || !t.Files.SequenceEqual(files) ||
                        pos == null || t.Window != target || TextOf(target, false) != t.Title || owner.closing) return;
                    t.Point = pos;
                    t.Dropped = true;
                    e.Effect = DragDropEffects.Copy;
                }
                catch { /* An Explorer data object can disappear. Never retry the drop. */ }
                finally { Cancel(); }
            }

            protected override void Dispose(bool disposing)
            {
                if (disposing)
                {
                    timer.Dispose();
                    if (transfer != null) transfer.Batch.Cancel = true;
                    if (ownsGate) { gate.ReleaseMutex(); ownsGate = false; }
                    gate.Dispose();
                    notice.Dispose();
                }
                base.Dispose(disposing);
            }
        }
    }
}
