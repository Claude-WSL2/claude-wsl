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

    internal sealed class DropData : IDisposable
    {
        const string Descriptor = "FileGroupDescriptorW", Contents = "FileContents", Url = "UniformResourceLocatorW";
        const int MaxText = 16 * 1024 * 1024;
        // 17 is CF_DIBV5, a predefined format without a WinForms constant.
        static readonly string DibV5 = DataFormats.GetFormat(17).Name;
        readonly System.Collections.Generic.List<string> temporary = new System.Collections.Generic.List<string>();
        public string[] Files;
        public string Text;
        public byte[] Html;
        public bool Download;

        [DllImport("ole32.dll")] static extern void ReleaseStgMedium(ref STGMEDIUM medium);
        [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr h);
        [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr h);
        [DllImport("kernel32.dll")] static extern UIntPtr GlobalSize(IntPtr h);
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern uint DragQueryFile(IntPtr h, uint index, StringBuilder name, uint size);

        static FORMATETC Format(string name, int index)
        {
            return new FORMATETC { cfFormat = unchecked((short)DataFormats.GetFormat(name).Id),
                dwAspect = DVASPECT.DVASPECT_CONTENT, lindex = index,
                tymed = name == DataFormats.Bitmap ? TYMED.TYMED_GDI :
                    index < 0 ? TYMED.TYMED_HGLOBAL : TYMED.TYMED_HGLOBAL | TYMED.TYMED_ISTREAM };
        }

        static bool Has(OleData data, string name)
        {
            var fmt = Format(name, -1);
            return data.QueryGetData(ref fmt) == 0;
        }

        static System.Collections.Generic.IEnumerable<string> Images(OleData data)
        {
            return new[] { "PNG", "image/png", "image/jpeg", DibV5, DataFormats.Dib, DataFormats.Bitmap }
                .Where(name => Has(data, name));
        }

        internal static string Preview(OleData data)
        {
            if (Has(data, DataFormats.FileDrop)) return "files";
            if (Images(data).Any()) return "image";
            if (Has(data, Url)) return "link";
            if (Has(data, Descriptor) && !Has(data, "chromium/x-ignore-file-contents")) return "file";
            return Has(data, DataFormats.UnicodeText) || Has(data, DataFormats.Html) ? "text" : null;
        }

        public static bool Supports(OleData data) { return Preview(data) != null; }

        static void Read(OleData data, string name, int index, Action<STGMEDIUM> use)
        {
            var fmt = Format(name, index);
            STGMEDIUM medium;
            data.GetData(ref fmt, out medium);
            try
            {
                if (medium.unionmember == IntPtr.Zero || (fmt.tymed & medium.tymed) == 0)
                    throw new InvalidDataException();
                use(medium);
            }
            finally { ReleaseStgMedium(ref medium); }
        }

        public static string[] Paths(OleData data)
        {
            if (!Has(data, DataFormats.FileDrop)) return null;
            string[] result = null;
            Read(data, DataFormats.FileDrop, -1, m => {
                uint count = DragQueryFile(m.unionmember, UInt32.MaxValue, null, 0);
                if (count == 0 || count > 100000) throw new InvalidDataException();
                result = new string[count];
                for (uint i = 0; i < count; i++)
                {
                    uint n = DragQueryFile(m.unionmember, i, null, 0);
                    if (n == 0 || n > 32767) throw new InvalidDataException();
                    var leaf = new StringBuilder((int)n + 1);
                    if (DragQueryFile(m.unionmember, i, leaf, n + 1) != n) throw new InvalidDataException();
                    result[i] = leaf.ToString();
                }
            });
            return result;
        }

        static void Copy(STGMEDIUM m, Stream target, long limit)
        {
            var buffer = new byte[65536];
            if (m.tymed == TYMED.TYMED_HGLOBAL)
            {
                long length = checked((long)GlobalSize(m.unionmember).ToUInt64());
                if (length > limit || length > Int32.MaxValue) throw new InvalidDataException();
                if (length == 0) return;
                var ptr = GlobalLock(m.unionmember);
                if (ptr == IntPtr.Zero) throw new InvalidDataException();
                try
                {
                    for (int offset = 0; offset < length;)
                    {
                        int n = (int)Math.Min(length - offset, buffer.Length);
                        Marshal.Copy(IntPtr.Add(ptr, offset), buffer, 0, n);
                        target.Write(buffer, 0, n);
                        offset += n;
                    }
                }
                finally { GlobalUnlock(m.unionmember); }
                return;
            }
            if (m.tymed != TYMED.TYMED_ISTREAM) throw new InvalidDataException();
            var stream = (IStream)Marshal.GetObjectForIUnknown(m.unionmember);
            var read = Marshal.AllocHGlobal(4);
            try
            {
                for (;;)
                {
                    stream.Read(buffer, buffer.Length, read);
                    int n = Marshal.ReadInt32(read);
                    if (n == 0) break;
                    if (n < 0 || n > buffer.Length || n > limit) throw new InvalidDataException();
                    target.Write(buffer, 0, n);
                    limit -= n;
                }
            }
            finally
            {
                Marshal.FreeHGlobal(read);
                if (Marshal.IsComObject(stream)) Marshal.ReleaseComObject(stream);
            }
        }

        static byte[] Bytes(OleData data, string name, int max)
        {
            using (var bytes = new MemoryStream())
            {
                Read(data, name, -1, m => Copy(m, bytes, max));
                return bytes.ToArray();
            }
        }

        internal static string[] Names(byte[] descriptor)
        {
            // FILEGROUPDESCRIPTORW: count followed by FILEDESCRIPTORW[ count ].
            int count = BitConverter.ToInt32(descriptor, 0);
            if (count < 1 || count > (descriptor.Length - 4) / 592) throw new InvalidDataException();
            var names = new string[count];
            for (int i = 0; i < count; i++)
            {
                string name = Encoding.Unicode.GetString(descriptor, 76 + i * 592, 520).Split('\0')[0];
                if (String.IsNullOrWhiteSpace(name) || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
                    name.EndsWith(".") || name.EndsWith(" ") ||
                    System.Text.RegularExpressions.Regex.IsMatch(name, @"^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)",
                        System.Text.RegularExpressions.RegexOptions.IgnoreCase)) throw new InvalidDataException();
                names[i] = name;
            }
            return names;
        }

        string Stage(string leaf, Action<Stream> write)
        {
            string folder = Path.Combine(Path.GetTempPath(), "claude-drop-" + Guid.NewGuid().ToString("N"));
            string file = Path.Combine(folder, leaf);
            Directory.CreateDirectory(folder);
            temporary.Add(file);
            using (var output = new FileStream(file, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536))
                write(output);
            return file;
        }

        static void SaveBitmap(Bitmap image, Stream output)
        {
            if ((long)image.Width * image.Height > 64000000) throw new InvalidDataException();
            image.Save(output, System.Drawing.Imaging.ImageFormat.Png);
        }

        // Packed uncompressed DIB. Validate dimensions, palette and stride before decoding.
        internal static void WriteDib(byte[] data, Stream output)
        {
            if (data.Length < 40) throw new InvalidDataException();
            int header = BitConverter.ToInt32(data, 0), w = BitConverter.ToInt32(data, 4);
            int h = BitConverter.ToInt32(data, 8), bits = BitConverter.ToUInt16(data, 14);
            int compression = BitConverter.ToInt32(data, 16), colors = BitConverter.ToInt32(data, 32);
            if (!new[] { 40, 52, 56, 108, 124 }.Contains(header) || data.Length < header ||
                w <= 0 || h == 0 || w * Math.Abs((long)h) > 64000000 ||
                BitConverter.ToUInt16(data, 12) != 1 || !new[] { 1, 4, 8, 16, 24, 32 }.Contains(bits) ||
                (compression != 0 && !(compression == 3 && (bits == 16 || bits == 32))) ||
                colors < 0 || colors > (1 << Math.Min(8, bits))) throw new InvalidDataException();
            if (colors == 0 && bits <= 8) colors = 1 << bits;
            int start = header + (header == 40 && compression == 3 ? 12 : 0) + colors * 4;
            int stride = (w * bits + 31) / 32 * 4, rows = Math.Abs(h);
            int size = checked(start + stride * rows);
            if (size > data.Length) throw new InvalidDataException();
            // Ignore embedded/linked profiles. Preserve explicit BGRA alpha in V4/V5.
            if (header >= 56 && bits == 32 && compression == 3 &&
                BitConverter.ToUInt32(data, 52) == 0xff000000 &&
                BitConverter.ToInt32(data, 40) == 0xff0000 && BitConverter.ToInt32(data, 44) == 0xff00 &&
                BitConverter.ToInt32(data, 48) == 0xff)
            {
                var pin = GCHandle.Alloc(data, GCHandleType.Pinned);
                try
                {
                    using (var image = new Bitmap(w, rows, h < 0 ? stride : -stride,
                        System.Drawing.Imaging.PixelFormat.Format32bppArgb,
                        IntPtr.Add(pin.AddrOfPinnedObject(), h < 0 ? start : size - stride)))
                        SaveBitmap(image, output);
                }
                finally { pin.Free(); }
                return;
            }
            // Normalize extended headers to BITMAPINFOHEADER, retaining channel masks.
            using (var bmp = new MemoryStream())
            {
                var writer = new BinaryWriter(bmp);
                int offset = 14 + 40 + (compression == 3 ? 12 : 0) + colors * 4;
                writer.Write((ushort)0x4d42);
                writer.Write(offset + stride * rows);
                writer.Write(0);
                writer.Write(offset);
                writer.Write(40);
                writer.Write(data, 4, 16);
                writer.Write(stride * rows);
                writer.Write(0); writer.Write(0); writer.Write(colors); writer.Write(0);
                if (compression == 3) writer.Write(data, 40, 12);
                writer.Write(data, start - colors * 4, colors * 4 + stride * rows);
                bmp.Position = 0;
                using (var image = new Bitmap(bmp)) SaveBitmap(image, output);
            }
        }

        static void WriteImage(OleData data, string format, Stream output)
        {
            if (format == DibV5 || format == DataFormats.Dib)
                WriteDib(Bytes(data, format, 256 * 1024 * 1024), output);
            else if (format == DataFormats.Bitmap)
                Read(data, format, -1, m => {
                    using (var image = Image.FromHbitmap(m.unionmember)) SaveBitmap(image, output);
                });
            else Read(data, format, -1, m => Copy(m, output, Int64.MaxValue));
        }

        // CF_HTML offsets are byte offsets. Never forward the source URL or surrounding page.
        internal static byte[] Fragment(byte[] data)
        {
            string header = Encoding.ASCII.GetString(data, 0, Math.Min(1024, data.Length));
            var offsets = System.Text.RegularExpressions.Regex.Match(header,
                @"(?m)^StartFragment:[ \t]*(\d{1,10})\r?\nEndFragment:[ \t]*(\d{1,10})\r?$");
            int start, end;
            if (!offsets.Success || !Int32.TryParse(offsets.Groups[1].Value, out start) ||
                !Int32.TryParse(offsets.Groups[2].Value, out end) || start < offsets.Index + offsets.Length ||
                end <= start || end > data.Length) throw new InvalidDataException();
            var fragment = new byte[end - start];
            Buffer.BlockCopy(data, start, fragment, 0, fragment.Length);
            return fragment;
        }

        public void Extract(OleData data, bool download = false)
        {
            // Only called on release on the STA. Windows never dereferences a URL.
            if (Has(data, Descriptor) && !Has(data, "chromium/x-ignore-file-contents"))
            {
                string[] names = Names(Bytes(data, Descriptor, 64 * 1024 * 1024));
                if (!names.Any(n => n.EndsWith(".url", StringComparison.OrdinalIgnoreCase)))
                {
                    Files = names.Select((n, i) => Stage(n, output =>
                        Read(data, Contents, i, m => Copy(m, output, Int64.MaxValue)))).ToArray();
                    return;
                }
            }
            // Some providers advertise synthesized bitmap formats they cannot render.
            foreach (var image in Images(data))
            {
                try
                {
                    var name = image == "image/jpeg" ? "image.jpg" : "image.png";
                    Files = new[] { Stage(name, output => WriteImage(data, image, output)) };
                    return;
                }
                catch (COMException) { }
                catch (InvalidDataException) { }
                catch (ArgumentException) { }
            }
            string format = Has(data, Url) ? Url : DataFormats.UnicodeText;
            Download = download && format == Url;
            if (Has(data, format))
                Text = Encoding.Unicode.GetString(Bytes(data, format, 2 * MaxText + 2)).Split('\0')[0];
            if (format != Url && Has(data, DataFormats.Html))
            {
                try { Html = Fragment(Bytes(data, DataFormats.Html, MaxText)); }
                catch (InvalidDataException) { if (String.IsNullOrEmpty(Text)) throw; }
                catch (COMException) { if (String.IsNullOrEmpty(Text)) throw; }
            }
            if (Text == null) Text = "";
            if ((Text.Length == 0 && Html == null) || Encoding.UTF8.GetByteCount(Text) > MaxText)
                throw new InvalidDataException();
        }

        public void Dispose()
        {
            foreach (string file in temporary)
            {
                try { File.Delete(file); Directory.Delete(Path.GetDirectoryName(file)); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }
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
        delegate bool WindowCallback(IntPtr hwnd, IntPtr param);
        [DllImport("user32.dll")] static extern bool EnumWindows(WindowCallback callback, IntPtr param);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr hwnd, int command);
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool FlashWindow(IntPtr hwnd, bool invert);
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

        // A browser tab starting with "Claude " is not the desktop application.
        internal static bool AppWindow(string process, string kind, string title)
        {
            if (!Matches(process, kind, title)) return false;
            string name = title.Substring(0, title.Length - " (Claude-WSL)".Length);
            return name == "Claude" || name.EndsWith(" - Claude", StringComparison.Ordinal) ||
                name.EndsWith(" — Claude", StringComparison.Ordinal);
        }

        static IntPtr FindApp() { return AppWindows().FirstOrDefault(); }

        internal static IntPtr[] AppWindows()
        {
            var found = new System.Collections.Generic.List<IntPtr>();
            // EnumWindows visits the most recently foregrounded window first.
            EnumWindows(delegate(IntPtr w, IntPtr unused) {
                if (!IsWindowVisible(w) || TextOf(w, true) != "RAIL_WINDOW") return true;
                try {
                    if (!AppWindow(Shell.Owner(w), "RAIL_WINDOW", TextOf(w, false))) return true;
                    found.Add(w);
                    return true;
                }
                catch (ArgumentException) { return true; }
                catch (InvalidOperationException) { return true; }
                catch (System.ComponentModel.Win32Exception) { return true; }
            }, IntPtr.Zero);
            return found.ToArray();
        }

        internal static void Restore(IntPtr window)
        {
            if (IsIconic(window)) ShowWindowAsync(window, 9); // SW_RESTORE
            for (int i = 0; i < 20 && IsIconic(window); ++i) Thread.Sleep(25);
            if (!SetForegroundWindow(window)) FlashWindow(window, true);
        }

        // Called only after the normal egress check. A second click during cold start
        // must not create a second set of clipboard, portal and drop hosts.
        public static bool BeginLaunch()
        {
            bool first;
            var pending = new Mutex(false, @"Local\ClaudeWSL-Desktop-Starting", out first);
            IntPtr window = FindApp();
            if (window != IntPtr.Zero || !first)
            {
                pending.Dispose();
                if (window != IntPtr.Zero) Restore(window);
                return false;
            }
            // Only keep the named handle until the first window appears. After a close
            // to background, Electron's normal second-instance handler can reopen it.
            ThreadPool.QueueUserWorkItem(delegate {
                using (pending)
                    for (int i = 0; i < 180 && FindApp() == IntPtr.Zero; ++i) Thread.Sleep(250);
            });
            return true;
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
                return IsWindowVisible(window) && !IsIconic(window) && GetWindowRect(window, out r)
                    ? Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom) : Rectangle.Empty;
            }

            internal static string Selector(IntPtr window, string title)
            {
                // With duplicate titles, only an exact one-to-one frame mapping is safe.
                var frames = new System.Collections.Generic.List<Rectangle> { BoundsOf(window) };
                if (!EnumWindows(delegate(IntPtr w, IntPtr unused) {
                    if (w != window && TextOf(w, true) == "RAIL_WINDOW" && TextOf(w, false) == title &&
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
                        !IsWindowVisible(t.Window) || IsIconic(t.Window) ||
                        (!t.Batch.DeliveringAttachment && TextOf(t.Window, false) != t.Title))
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
                    if (transfer != null || hit == origin || hit == IntPtr.Zero || TextOf(hit, true) != "RAIL_WINDOW") return;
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
                    if (!copy || pos == null || owner.closing || TextOf(target, false) != caption) return 0;
                    if (pending)
                    {
                        payload = new DropData();
                        payload.Extract(data, preview == "link" && (keys & 8) != 0);
                        if (!pending || owner.closing || TextOf(target, false) != caption ||
                            !IsWindowVisible(target) || IsIconic(target)) return 0;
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
