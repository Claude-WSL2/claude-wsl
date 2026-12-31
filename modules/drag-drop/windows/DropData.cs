// Compiled with Desktop-Drop.cs by Windows PowerShell 5.1.
namespace ClaudeFilePaste
{
    using System;
    using System.Drawing;
    using System.IO;
    using System.Linq;
    using System.Runtime.InteropServices;
    using System.Runtime.InteropServices.ComTypes;
    using System.Text;
    using System.Windows.Forms;
    using OleData = System.Runtime.InteropServices.ComTypes.IDataObject;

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
}
