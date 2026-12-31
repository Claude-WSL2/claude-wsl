// Compiled with modules/drag-drop/windows/DropData.cs by Windows PowerShell 5.1.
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
    using System.Runtime.InteropServices.ComTypes;
    using OleData = System.Runtime.InteropServices.ComTypes.IDataObject;
    using System.Threading;
    using System.Threading.Tasks;
    using System.Windows.Forms;

    // Keep the original COM IDataObject: WinForms' GetData("FileContents") loses lindex.
    [ComVisible(true), Guid("00000122-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IOleDropTarget
    {
        [PreserveSig] int DragEnter(OleData data, int keys, long point, ref int effect);
        [PreserveSig] int DragOver(int keys, long point, ref int effect);
        [PreserveSig] int DragLeave();
        [PreserveSig] int Drop(OleData data, int keys, long point, ref int effect);
    }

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
        [DllImport("ole32.dll")] static extern int RegisterDragDrop(IntPtr window, IOleDropTarget target);
        [DllImport("ole32.dll")] static extern int RevokeDragDrop(IntPtr window);
        [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point pt);
        [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
        [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr hwnd, uint cmd);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
        [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
        public static bool Matches(string process, string kind, string title)
        {
            return DesktopWindow.Matches(process, kind, title);
        }

        internal static bool AppWindow(string process, string kind, string title)
        {
            return DesktopWindow.AppWindow(process, kind, title);
        }

        public static bool BeginLaunch() { return DesktopWindow.BeginLaunch(); }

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

            public Transfer(string[] files, IntPtr window, string title, string point, DropData data)
            {
                Files = files;
                Window = window;
                Title = title;
                Point = point;
                Batch = files != null ? new Batch(files, false) : Batch.ForText(data.Text, point, data.Html, data.Download);
                Batch.AcceptTarget = (kind, name) => kind == "attachment" && !String.IsNullOrEmpty(name) &&
                    (title == name + " (Claude-WSL)" || title == name + " [Claude-WSL]");
                if (files != null) Batch.Hover = Hover;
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

        // Keep the cursor and OLE target on the surface even when passing over the hint.
        sealed class Hint : Form
        {
            readonly Label label = new Label { AutoSize = true, Padding = new Padding(9, 5, 9, 5) };
            protected override bool ShowWithoutActivation { get { return true; } }
            protected override CreateParams CreateParams
            {
                get { var p = base.CreateParams; p.ExStyle |= 0x08000000 | 0x80 | 0x20; return p; }
            }
            public Hint()
            {
                FormBorderStyle = FormBorderStyle.None;
                StartPosition = FormStartPosition.Manual;
                ShowInTaskbar = false;
                TopMost = true;
                Opacity = .95;
                BackColor = SystemColors.Info;
                label.ForeColor = SystemColors.InfoText;
                Controls.Add(label);
            }
            public void Follow(Point point, string text)
            {
                if (label.Text != text) label.Text = text;
                var area = Screen.FromPoint(point).WorkingArea;
                var size = label.PreferredSize;
                Bounds = new Rectangle(Math.Max(area.Left, Math.Min(point.X + 16, area.Right - size.Width)),
                    point.Y + 42 + size.Height < area.Bottom ? point.Y + 42 : point.Y - size.Height - 16,
                    size.Width, size.Height);
                if (!Visible) Show();
            }
        }

        [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
        public sealed class Surface : Form, IOleDropTarget
        {
            readonly DesktopDrop owner;
            readonly string gateway;
            readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
            readonly NotifyIcon notice = new NotifyIcon();
            readonly Hint hint = new Hint();
            string preview;
            DateTime showProgress;
            bool showingProgress;
            readonly Mutex gate = new Mutex(false, @"Local\ClaudeWSL-FilePaste");
            IntPtr target;
            string caption;
            Rectangle frame;
            Transfer transfer;
            bool external, pressed, ownsGate, pending, extracting;
            IntPtr origin;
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
                notice.Icon = SystemIcons.Application;
                notice.Text = "Claude Desktop";
                notice.MouseClick += delegate { if (transfer != null) transfer.Batch.Cancel = true; };
                timer.Interval = 40;
                timer.Tick += delegate { try { Tick(); } catch { Cancel(); } };
                timer.Start();
            }

            protected override void OnHandleCreated(EventArgs e)
            {
                base.OnHandleCreated(e);
                Marshal.ThrowExceptionForHR(RegisterDragDrop(Handle, this));
            }

            protected override void OnHandleDestroyed(EventArgs e)
            {
                RevokeDragDrop(Handle);
                base.OnHandleDestroyed(e);
            }

            static IntPtr At(Point point) { return GetAncestor(WindowFromPoint(point), 2); }

            static Rectangle BoundsOf(IntPtr window)
            {
                Rect r;
                return DesktopWindow.IsWindowVisible(window) && !DesktopWindow.IsIconic(window) && GetWindowRect(window, out r)
                    ? Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom) : Rectangle.Empty;
            }

            internal static string Selector(IntPtr window, string title)
            {
                // With duplicate titles, only an exact one-to-one frame mapping is safe.
                var frames = new System.Collections.Generic.List<Rectangle> { BoundsOf(window) };
                if (!DesktopWindow.EnumWindows(delegate(IntPtr w, IntPtr unused) {
                    if (w != window && DesktopWindow.TextOf(w, true) == "RAIL_WINDOW" && DesktopWindow.TextOf(w, false) == title &&
                        Matches(Shell.Owner(w), "RAIL_WINDOW", title))
                    {
                        var rect = BoundsOf(w);
                        if (!rect.IsEmpty) frames.Add(rect);
                    }
                    return true;
                }, IntPtr.Zero)) throw new InvalidOperationException();
                return Convert.ToBase64String(Encoding.UTF8.GetBytes(title)) + " " +
                    String.Join(" ", frames.Select(r => String.Format(System.Globalization.CultureInfo.InvariantCulture,
                        "{0},{1},{2},{3}", r.Left, r.Top, r.Width, r.Height)));
            }

            void Feedback(int keys, long point)
            {
                if (!pending) return;
                string text = preview == "link" ? ((keys & 8) != 0 ?
                    "松开通过隔离代理下载 HTTPS 附件" : "拖至输入框插入网址 · 按 Ctrl 下载附件") :
                    preview == "text" ? "拖至输入框插入文字" :
                    preview == "image" ? "松开添加图片" : "松开添加附件";
                hint.Follow(ScreenPoint(point), text);
            }

            void Cancel()
            {
                if (transfer != null && !transfer.Dropped) transfer.Batch.Cancel = true;
                pending = false;
                hint.Hide();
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
                    long transferred = Interlocked.Read(ref t.Batch.Bytes);
                    if (transferred != bytes) { bytes = transferred; lastProgress = DateTime.UtcNow; }
                    if (t.Dropped && !t.Batch.DeliveringAttachment && DateTime.UtcNow >= showProgress && !t.Batch.Cancel)
                    {
                        long total = Interlocked.Read(ref t.Batch.TotalBytes);
                        string progress = total > 0 ? String.Format("正在传输 {0:P0}", (double)bytes / total) : t.Batch.Phase;
                        if (!showingProgress) Notify(progress + "，点击托盘图标可取消。");
                        showingProgress = true;
                        notice.Text = "Claude Desktop · " + progress + " · 点击取消";
                        hideNotice = DateTime.UtcNow.AddSeconds(2);
                    }
                    if (DateTime.UtcNow - lastProgress > TimeSpan.FromSeconds(90) ||
                        !DesktopWindow.IsWindowVisible(t.Window) || DesktopWindow.IsIconic(t.Window) ||
                        (!t.Batch.DeliveringAttachment && DesktopWindow.TextOf(t.Window, false) != t.Title))
                        t.Batch.Cancel = true;
                    return;
                }
                transfer = null;
                if (showingProgress) { notice.Visible = false; notice.Text = "Claude Desktop"; showingProgress = false; }
                if (ownsGate) { gate.ReleaseMutex(); ownsGate = false; }
                try { t.Work.GetAwaiter().GetResult(); }
                catch (Exception)
                {
                    if (t.Batch.Cancel && t.Dropped) Notify("拖放已停止，请检查对话和导入目录。");
                    else if (t.Dropped) Notify(t.Batch.Download ? "未确认下载附件。请使用可直接访问的 HTTPS 文件链接，检查隔离代理和当前对话。" :
                        t.Files == null ? "文字或链接请拖到 Claude 输入框内，请检查 Linux 环境版本。" :
                        "未确认附件，请检查 Claude 和下载目录。Windows 原件已保留。");
                    else if (!t.Batch.Cancel)
                    {
                        external = false;
                        Notify("无法确认拖放目标或文件。请检查同名窗口、Linux 更新和本地文件。");
                    }
                }
                Cancel();
            }

            void Tick()
            {
                if (owner.closing) { Application.ExitThread(); return; }
                if (notice.Visible && DateTime.UtcNow >= hideNotice) notice.Visible = false;
                if (extracting) return; // OLE may pump messages while streaming virtual files.
                CheckTransfer();
                if (transfer != null && transfer.Dropped) return;
                bool down = (GetAsyncKeyState(1) & 0x8000) != 0;
                if (down && !pressed)
                {
                    origin = At(Cursor.Position);
                    external = true;
                }
                pressed = down;
                if (down && (GetAsyncKeyState(27) & 0x8000) != 0) { external = false; Cancel(); return; }
                timer.Interval = down && external ? 16 : 40;
                if (!down || !external)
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
                    if (transfer != null || hit == origin || hit == IntPtr.Zero || DesktopWindow.TextOf(hit, true) != "RAIL_WINDOW") return;
                    caption = DesktopWindow.TextOf(hit, false);
                    if (!Matches(Shell.Owner(hit), "RAIL_WINDOW", caption)) return;
                    target = hit;
                    frame = BoundsOf(target);
                    if (!frame.Contains(cursor)) { Cancel(); return; }
                    Bounds = frame;
                    Show();
                }
                else if ((hit != Handle && hit != target) || DesktopWindow.TextOf(target, false) != caption) { Cancel(); return; }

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

            static Point ScreenPoint(long point)
            {
                return new Point(unchecked((int)point), (int)(point >> 32));
            }

            void Start(string[] paths, string position, DropData payload)
            {
                try { ownsGate = gate.WaitOne(0); } catch (AbandonedMutexException) { ownsGate = true; }
                if (!ownsGate) throw new InvalidOperationException();
                try
                {
                    var t = new Transfer(paths, target, caption, position, payload);
                    t.Batch.DropTarget = Selector(target, caption);
                    t.Dropped = payload != null;
                    showProgress = DateTime.UtcNow.AddSeconds(1.5);
                    lastProgress = DateTime.UtcNow;
                    bytes = 0;
                    t.Work = Task.Run(delegate {
                        using (payload) t.Batch.Run(gateway, "drop", "none");
                    });
                    transfer = t;
                }
                catch
                {
                    gate.ReleaseMutex();
                    ownsGate = false;
                    throw;
                }
            }

            int IOleDropTarget.DragEnter(OleData data, int keys, long point, ref int effect)
            {
                bool copy = (effect & 1) != 0;
                effect = 0;
                try
                {
                    if (!copy || transfer != null || target == IntPtr.Zero || owner.closing) return 0;
                    var position = Position(frame, ScreenPoint(point));
                    preview = DropData.Preview(data);
                    if (position == null || preview == null) return 0;
                    var paths = DropData.Paths(data);
                    if (paths != null) Start(paths, position, null);
                    else pending = true; // No stream, text or link reads before release.
                    Feedback(keys, point);
                    effect = 1;
                }
                catch { Cancel(); }
                return 0;
            }

            int IOleDropTarget.DragOver(int keys, long point, ref int effect)
            {
                effect &= pending || (transfer != null && !transfer.Batch.Cancel) ? 1 : 0;
                if (effect == 0) hint.Hide();
                else Feedback(keys, point);
                return 0;
            }

            int IOleDropTarget.DragLeave()
            {
                hint.Hide();
                pending = false;
                if (transfer != null && !transfer.Dropped) transfer.Batch.Cancel = true;
                return 0;
            }

            int IOleDropTarget.Drop(OleData data, int keys, long point, ref int effect)
            {
                bool copy = (effect & 1) != 0;
                effect = 0;
                DropData payload = null;
                if (extracting) return 0;
                hint.Hide();
                extracting = true;
                try
                {
                    if (target == IntPtr.Zero) return 0;
                    var previous = SetThreadDpiAwarenessContext(new IntPtr(-4));
                    string pos;
                    try { pos = Position(BoundsOf(target), ScreenPoint(point)); }
                    finally { SetThreadDpiAwarenessContext(previous); }
                    if (!copy || pos == null || owner.closing || DesktopWindow.TextOf(target, false) != caption) return 0;
                    if (pending)
                    {
                        payload = new DropData();
                        payload.Extract(data, preview == "link" && (keys & 8) != 0);
                        if (!pending || owner.closing || DesktopWindow.TextOf(target, false) != caption ||
                            !DesktopWindow.IsWindowVisible(target) || DesktopWindow.IsIconic(target)) return 0;
                        Start(payload.Files, pos, payload);
                        payload = null; // Transfer worker owns the temporary files.
                    }
                    else
                    {
                        var t = transfer;
                        string[] paths = DropData.Paths(data);
                        if (t == null || t.Batch.Cancel || t.Dropped || paths == null ||
                            !t.Files.SequenceEqual(paths) || t.Window != target) return 0;
                        t.Point = pos;
                        showProgress = DateTime.UtcNow.AddSeconds(1.5);
                        t.Dropped = true;
                    }
                    effect = 1;
                }
                catch { Notify("无法读取拖入的内容，请确认来源应用可提供本地文件、图片或文字。"); }
                finally
                {
                    if (payload != null) payload.Dispose();
                    extracting = false;
                    Cancel();
                }
                return 0;
            }

            protected override void Dispose(bool disposing)
            {
                if (disposing)
                {
                    timer.Dispose();
                    hint.Dispose();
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
