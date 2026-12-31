// Compiled with outputs/Clipboard-Bridge.cs by Windows PowerShell 5.1.
namespace ClaudeClipboard
{
    using System;
    using System.Collections.Generic;
    using System.Drawing;
    using System.Drawing.Imaging;
    using System.IO;
    using System.Security.Cryptography;
    using System.Text;
    using System.Text.RegularExpressions;
    using System.Windows.Forms;

    // Windows clipboard formats and peer messages. The bridge owns processes, revisions and logs.
    public static class ClipboardContent
    {
        public static string Hash(string kind, byte[] data)
        {
            using (var sha = SHA256.Create()) { return kind + ":" + Convert.ToBase64String(sha.ComputeHash(data)); }
        }
        public static byte[] Read(out string kind)
        {
            var data = Clipboard.GetDataObject();
            kind = "init";
            if (data == null || data.GetDataPresent(DataFormats.FileDrop, false)) return null;
            // Use the native bitmap path for screenshots; PNG covers image-only apps.
            if (data.GetDataPresent(DataFormats.Bitmap))
            {
                var image = data.GetData(DataFormats.Bitmap) as Image;
                if (image != null)
                {
                    using (image)
                    using (var png = new MemoryStream()) { image.Save(png, ImageFormat.Png); kind = "image"; return png.ToArray(); }
                }
            }
            if (data.GetDataPresent("PNG"))
            {
                var stream = data.GetData("PNG") as Stream;
                if (stream != null)
                {
                    using (var bytes = new MemoryStream()) { stream.Position = 0; stream.CopyTo(bytes); kind = "image"; return bytes.ToArray(); }
                }
            }
            if (data.GetDataPresent(DataFormats.UnicodeText))
            {
                var value = data.GetData(DataFormats.UnicodeText) as string;
                if (value == null) return null;
                kind = "text"; return Encoding.UTF8.GetBytes(value);
            }
            return null;
        }
        static void SetFiles(DataObject data, object[] names)
        {
            // The peer can supply only relative names, never a Windows drive,
            // network server or distro. Explorer reads the contents on paste.
            const string home = @"\\wsl.localhost\Claude-WSL\home\claude";
            if (names == null || names.Length == 0 || names.Length > 4096)
                throw new InvalidDataException("Invalid file list");
            var paths = new string[names.Length];
            var checkedPaths = new HashSet<string>(StringComparer.Ordinal);
            for (int i = 0; i < paths.Length; ++i)
            {
                string path = home;
                string name = names[i] as string;
                if (String.IsNullOrEmpty(name) || name.Length > 4096)
                    throw new InvalidDataException("Invalid relative path");
                foreach (string part in name.Split('/'))
                {
                    if (part.Length == 0 || part.Length > 255 || part.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
                        part.EndsWith(".", StringComparison.Ordinal) || part.EndsWith(" ", StringComparison.Ordinal) ||
                        Regex.IsMatch(part, @"\A(CON|PRN|AUX|NUL|(?:COM|LPT)[0-9\u00b9\u00b2\u00b3]) *(?:\.|\z)",
                                      RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
                        throw new InvalidDataException("Invalid file name");
                    path += @"\" + part;
                    if (checkedPaths.Add(path) &&
                        (File.GetAttributes(path) & (FileAttributes.ReparsePoint | FileAttributes.Device)) != 0)
                        throw new InvalidDataException("Unsupported file type");
                }
                paths[i] = path;
            }
            data.SetData(DataFormats.FileDrop, false, paths);
            data.SetData("Preferred DropEffect", false, new MemoryStream(BitConverter.GetBytes(1))); // COPY
            data.SetData("Claude-WSL.XfceFiles", false, new MemoryStream(new byte[] { 1 }));
        }
        // False when another copy arrived while a file list was checked.
        public static bool Write(Dictionary<string, object> message, string kind, bool shareFiles, Func<bool> unchanged)
        {
            var data = new DataObject();
            if (kind == "files")
            {
                if (!shareFiles) throw new InvalidDataException("Invalid file list");
                SetFiles(data, message["paths"] as object[]);
                // A large list can take time to validate over the WSL share.
                if (!unchanged()) return false;
                Clipboard.SetDataObject(data, true, 5, 100);
            }
            else if (kind == "text")
            {
                var bytes = Convert.FromBase64String((string)message["data"]);
                var text = new UTF8Encoding(false, true).GetString(bytes);
                if (text.IndexOf('\0') >= 0) throw new InvalidDataException("Invalid text");
                data.SetText(text, TextDataFormat.UnicodeText);
                Clipboard.SetDataObject(data, true, 5, 100);
            }
            else if (kind == "image")
            {
                var bytes = Convert.FromBase64String((string)message["data"]);
                using (var png = new MemoryStream(bytes))
                using (var image = Image.FromStream(png))
                using (var bitmap = new Bitmap(image))
                {
                    data.SetImage(bitmap);
                    data.SetData("PNG", false, png);
                    png.Position = 0;
                    Clipboard.SetDataObject(data, true, 5, 100);
                }
            }
            else throw new InvalidDataException("Unsupported peer format");
            return true;
        }
    }
}
