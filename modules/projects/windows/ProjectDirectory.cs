// Hold every component without FILE_SHARE_DELETE through the DrvFS mount.
using System;
using System.IO;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public sealed class ProjectDirectory : IDisposable
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security,
                                             uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandle(SafeFileHandle handle, out Info info);
    [StructLayout(LayoutKind.Sequential)]
    struct Info {
        public uint attributes, createdLow, createdHigh, accessLow, accessHigh, writtenLow,
                    writtenHigh, volume, sizeHigh, sizeLow, links, indexHigh, indexLow;
    }
    readonly List<SafeFileHandle> handles = new List<SafeFileHandle>();
    public string Pin(string path)
    {
        var drive = new DriveInfo(Path.GetPathRoot(path));
        if (drive.DriveType != DriveType.Fixed || drive.DriveFormat != "NTFS")
            throw new IOException("只支持本机 NTFS 固定磁盘。");
        string part = drive.Name;
        Info info = new Info();
        foreach (string name in path.Substring(part.Length).Split('\\')) {
            part = Path.Combine(part, name);
            var handle = CreateFile(part, 0x80, 3, IntPtr.Zero, 3, 0x02200000, IntPtr.Zero);
            handles.Add(handle);
            if (handle.IsInvalid || !GetFileInformationByHandle(handle, out info) ||
                (info.attributes & 0x410) != 0x10)
                throw new IOException("请检查目录权限并避开链接、联接和云端占位符。");
        }
        return String.Format("{0}:{1}:{2}:{3}:{4}", info.volume, info.indexHigh, info.indexLow,
                             info.createdHigh, info.createdLow);
    }
    public void Dispose() { foreach (var handle in handles) handle.Dispose(); }
}
