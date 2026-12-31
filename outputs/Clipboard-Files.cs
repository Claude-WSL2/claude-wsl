namespace ClaudeFilePaste
{
    using System;
    using System.Diagnostics;
    using System.IO;
    using System.Runtime.InteropServices;
    using System.Text.RegularExpressions;

    // Bind the shared batch to the isolated workspace process.
    public sealed partial class Batch
    {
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

    // Window owner lookup shared by paste, drop and desktop window matching.
    static partial class Shell
    {
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr handle, out int pid);

        public static string Owner(IntPtr h)
        {
            int pid;
            if (h == IntPtr.Zero || GetWindowThreadProcessId(h, out pid) == 0) return "";
            using (Process p = Process.GetProcessById(pid)) return p.ProcessName.ToLowerInvariant();
        }
    }
}
