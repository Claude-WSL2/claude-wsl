using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using ClaudeClipboard;

// Compiled with modules/clipboard/windows/ClipboardContent.cs by Windows PowerShell 5.1.
public static class ClaudeClipboardBridge
{
    [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
    static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = 134217728 };
    static string lastHash;
    static long revision;
    static uint sequence;
    static bool ready;
    static StreamWriter log;
    static bool ShareFiles;

    static void Log(string text) { log.WriteLine(DateTime.Now.ToString("s") + " " + text); log.Flush(); }
    static void Send(Process peer, string kind, byte[] bytes)
    {
        var line = Json.Serialize(new { kind = kind, data = bytes == null ? "" : Convert.ToBase64String(bytes),
                                        revision = revision + 1, files = ShareFiles });
        // Bound writes if a detached Linux reader dies or stops consuming.
        var write = peer.StandardInput.WriteLineAsync(line);
        if (!write.Wait(15000)) throw new TimeoutException("Clipboard write timed out");
        ++revision;
        Log("Windows -> desktop: " + kind);
    }
    static void PollWindows(Process peer, bool attached)
    {
        uint current = GetClipboardSequenceNumber();
        if (ready && current != sequence)
        {
            string kind;
            byte[] bytes;
            try
            {
                bytes = ClipboardContent.Read(out kind);
                if (bytes != null && bytes.Length > (Json.MaxJsonLength - 128) / 4 * 3)
                    throw new InvalidDataException("Oversized clipboard item");
            }
            catch (ExternalException) { return; } // Native clipboard busy.
            catch (Exception error)
            {
                Log("Skipped Windows clipboard item: " + error.GetType().Name);
                if (revision == 0) Send(peer, "init", null);
                sequence = current;
                return;
            }
            uint after = GetClipboardSequenceNumber();
            if (current != after) return; // Clipboard changed while being rendered; retry.
            string hash = bytes == null ? null : ClipboardContent.Hash(kind, bytes);
            if (attached || hash != lastHash || revision == 0)
            {
                Send(peer, kind, bytes);
                lastHash = hash;
            }
            sequence = after;
        }
    }
    static void Receive(Dictionary<string, object> message, string kind)
    {
        object number = message["base"];
        if (!(number is int || number is long) || Convert.ToInt64(number) != revision) return;
        if (!ClipboardContent.Write(message, kind, ShareFiles, delegate { return sequence == GetClipboardSequenceNumber(); })) return;
        sequence = GetClipboardSequenceNumber();
        // Fingerprint the actual Windows representation, including image normalization.
        string actualKind;
        var actual = ClipboardContent.Read(out actualKind);
        lastHash = actual == null ? null : ClipboardContent.Hash(actualKind, actual);
        sequence = GetClipboardSequenceNumber();
        Log("Desktop -> Windows: " + kind);
    }
    static Process Start(string prefix, string command)
    {
        return Process.Start(new ProcessStartInfo {
            FileName = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "wsl.exe"),
            Arguments = prefix + " " + command,
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
        });
    }

    // A legacy peer sends ready directly. Only the Trial supervisor may
    // announce a private attachment, never a clipboard process.
    static string Pump(Process peer, Process desktop, bool offer, bool reconnect)
    {
        lastHash = null;
        revision = 0;
        ready = false;
        var pending = peer.StandardOutput.ReadLineAsync();
        var started = Stopwatch.StartNew();
        int busy = 0;
        while (!peer.HasExited && (desktop == null || !desktop.HasExited))
        {
            if (desktop != null && !ready && started.Elapsed.TotalSeconds > 20)
                throw new TimeoutException("Clipboard handshake timed out");
            if (offer && !notified && !ready && started.Elapsed.TotalSeconds > 45)
            {
                // Keep the pipe open. Slow or legacy guests can still greet us.
                NotifyPaused();
            }
            if (ready) PollWindows(peer, desktop != null);
            if (pending.IsCompleted)
            {
                string line = pending.GetAwaiter().GetResult();
                if (line == null) break;
                Dictionary<string, object> message;
                string kind;
                try
                {
                    message = Json.DeserializeObject(line) as Dictionary<string, object>;
                    kind = (string)message["kind"];
                    if (offer && !ready && kind == "unavailable")
                    {
                        NotifyPaused();
                        return null;
                    }
                    if (offer && !ready && kind == "session")
                    {
                        var id = (string)message["id"];
                        if (id == null || !Regex.IsMatch(id, @"\A[a-f0-9]{32}\z"))
                            throw new InvalidDataException("Invalid session");
                        return id;
                    }
                    if (ready && kind != "ready") Receive(message, kind);
                }
                catch (ExternalException)
                {
                    if (++busy <= 5) { Thread.Sleep(75); continue; }
                    Log("Skipped busy clipboard item");
                    kind = null;
                }
                catch (Exception error)
                {
                    // Invalid JSON, unsupported format, Base64, UTF-8 or GDI+
                    // image errors affect just this frame. Never log payloads.
                    Log("Skipped clipboard item: " + error.GetType().Name);
                    kind = null;
                }
                if (!ready && kind == "ready")
                {
                    sequence = GetClipboardSequenceNumber();
                    if (reconnect) Send(peer, "init", null);
                    else sequence = unchecked(sequence - 1);
                    ready = true;
                    Log(reconnect ? "Reconnected" : "Connected");
                }
                busy = 0;
                pending = peer.StandardOutput.ReadLineAsync();
            }
            Thread.Sleep(75);
        }
        return null;
    }

    static void StopPeer(Process peer)
    {
        // Only for a dedicated clipboard child, never the desktop owner.
        try { peer.StandardInput.Close(); } catch (Exception) { }
        if (!peer.WaitForExit(1500)) { peer.Kill(); peer.WaitForExit(1500); }
    }

    static bool notified;
    static void NotifyPaused()
    {
        if (notified) return;
        notified = true;
        Log("Clipboard sharing paused");
        var notice = new Thread(delegate() {
            MessageBox.Show("\u8de8\u7cfb\u7edf\u526a\u8d34\u677f\u540c\u6b65\u6682\u4e0d\u53ef\u7528\u3002" +
                "\u82e5\u6301\u7eed\u65e0\u6cd5\u590d\u539f\uff0c\u8bf7\u4fdd\u5b58\u5de5\u4f5c\u540e\u91cd\u65b0\u6253\u5f00 Xfce \u684c\u9762\u3002",
                "Claude-WSL", MessageBoxButtons.OK, MessageBoxIcon.Information);
        });
        notice.IsBackground = true;
        notice.Start();
    }

    static void Attach(string prefix, Process desktop, string id)
    {
        int[] delays = { 1000, 2500, 5000 };
        // After the session greeting only the supervisor writes to this pipe.
        // Its closing message or EOF cancels retries before Xfce teardown ends.
        var closing = desktop.StandardOutput.ReadLineAsync();
        int failures = 0;
        bool reconnect = false;
        while (!desktop.HasExited && !closing.IsCompleted)
        {
            var lifetime = Stopwatch.StartNew();
            ready = false;
            try
            {
                using (var peer = Start(prefix, "/usr/local/libexec/claude-clipboard-bridge --attach " + id))
                {
                    peer.BeginErrorReadLine();
                    try { Pump(peer, desktop, false, reconnect); }
                    finally { StopPeer(peer); }
                }
            }
            catch (Exception error) { Log("Clipboard disconnected: " + error.GetType().Name); }
            if (desktop.HasExited || closing.IsCompleted) return;
            if (ready && lifetime.Elapsed.TotalSeconds >= 30) failures = 0;
            reconnect = true;
            if (failures == delays.Length)
            {
                if (closing.Wait(1200) || desktop.HasExited) return;
                NotifyPaused();
                return;
            }
            if (closing.Wait(delays[failures++])) return;
        }
    }

    public static int Run(string prefix, string logPath) { return Run(prefix, logPath, true); }
    public static int Run(string prefix, string logPath, bool shareFiles)
    {
        ShareFiles = shareFiles;
        Environment.SetEnvironmentVariable("WSL_UTF8", "1");
        notified = false;
        string size = Environment.GetEnvironmentVariable("CLAUDE_TRIAL_SIZE") ?? "";
        string geometry = Regex.IsMatch(size, @"\A[0-9]{3,4}x[0-9]{3,4}\z") ? "CLAUDE_TRIAL_SIZE=" + size + " " : "";
        string command = geometry + "CLAUDE_CLIPBOARD_MODE=attach-v1 /usr/local/bin/claude-trial-desktop";
        using (log = new StreamWriter(logPath, true, Encoding.UTF8))
        using (var peer = Start(prefix, command))
        {
            var errors = peer.StandardError.ReadToEndAsync();
            try
            {
                var id = Pump(peer, null, true, false);
                if (id != null) Attach(prefix, peer, id);
            }
            catch (Exception error)
            {
                Log("Bridge failure: " + error.GetType().Name);
            }
            finally
            {
                try { peer.StandardInput.Close(); } catch (Exception) { }
                // Old Linux versions can still own both pipes. A clipboard
                // error must never result in killing the trial launcher.
                peer.WaitForExit();
            }
            if (peer.ExitCode != 0 && errors.Wait(2000))
            {
                string details = errors.GetAwaiter().GetResult();
                if (details.Length > 8192) details = details.Substring(details.Length - 8192);
                if (!String.IsNullOrWhiteSpace(details)) Console.Error.WriteLine(details.Trim());
            }
            Log("Disconnected; exit=" + peer.ExitCode);
            return peer.ExitCode;
        }
    }
}



