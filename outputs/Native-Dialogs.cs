// Compiled with modules/native-dialogs/windows/FileDialogs.cs by Windows PowerShell 5.1.
namespace ClaudeFilePaste
{
    using System;
    using System.Diagnostics;
    using System.IO;
    using System.Text;
    using System.Web.Script.Serialization;
    using System.Windows.Forms;

    // Start the isolated Claude Desktop and dispatch its chooser requests.
    public static partial class NativeDialogs
    {
        public static int Run(string gateway)
        {
            return Run(gateway, null, null);
        }

        public static int Run(string gateway, Action notify, Action<string> progress)
        {
            // Legacy direct callers without the PowerShell launcher.
            string command = " /usr/bin/env CLAUDE_NATIVE_DIALOGS=1";
            if (notify != null)
                command += Environment.GetEnvironmentVariable("CLAUDE_NO_DESKTOP_ATTENTION") == "1"
                    ? " CLAUDE_DESKTOP_ALERTS=standard" : " CLAUDE_DESKTOP_ALERTS=auto";
            if (Environment.GetEnvironmentVariable("CLAUDE_DESKTOP_XIM") == "1")
                command += " CLAUDE_DESKTOP_XIM=1";
            command += " /usr/local/bin/claude-desktop";
            return RunPrepared("-d Claude-WSL -u root --cd / --exec /usr/local/sbin/claude-workspace run " +
                    System.Net.IPAddress.Parse(gateway) + command, notify, progress);
        }

        public static int RunPrepared(string arguments)
        {
            return RunPrepared(arguments, null, null);
        }

        public static int RunPrepared(string arguments, Action notify, Action<string> progress)
        {
            Application.EnableVisualStyles();
            var start = new ProcessStartInfo {
                FileName = Path.Combine(Environment.SystemDirectory, "wsl.exe"),
                Arguments = arguments,
                UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true,
                RedirectStandardOutput = true, StandardOutputEncoding = new UTF8Encoding(false)
            };
            using (var peer = Process.Start(start))
            {
                var output = peer.StandardInput;
                output.NewLine = "\n";
                var json = new JavaScriptSerializer();
                string line;
                while ((line = peer.StandardOutput.ReadLine()) != null)
                {
                    if (!line.StartsWith("chooser ", StringComparison.Ordinal)) continue;
                    Request request = json.Deserialize<Request>(line.Substring(8));
                    if (request.action == "observer-off" || request.action == "observer-ready" || request.action == "generating") {
                        if (progress != null) progress(request.action);
                        continue;
                    }
                    if (request.action == "notify") { if (notify != null) notify(); continue; }
                    if (request.action == "error") { Warn("Claude 未收到所选文件，请检查 Linux 空间和文件类型。"); continue; }
                    try
                    {
                        if (request.action == "open") Choose(request, output);
                        else if (request.action == "save") Save(request, peer.StandardOutput, output);
                    }
                    catch (Exception)
                    {
                        if (peer.HasExited) break;
                        output.WriteLine("!");
                        Warn("无法使用该路径。请使用本地磁盘，检查文件权限并避开链接或未下载的云端文件。");
                    }
                }
                peer.WaitForExit();
                return peer.ExitCode;
            }
        }
    }
}
