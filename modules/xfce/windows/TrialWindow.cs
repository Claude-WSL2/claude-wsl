// Compiled by Initialize-TrialWindow in Windows PowerShell 5.1.
using System;
using System.Diagnostics;
using System.Drawing;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using System.Runtime.InteropServices;
public static class TrialWindow {
    delegate bool Callback(IntPtr hwnd, IntPtr arg);
    [DllImport("user32.dll")] static extern bool EnumWindows(Callback callback, IntPtr arg);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr w, StringBuilder text, int count);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr w);
    [DllImport("user32.dll")] static extern bool IsHungAppWindow(IntPtr w);
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr w, int command);
    [StructLayout(LayoutKind.Sequential)] struct Bounds { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr w, out Bounds rect);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr w);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out int pid);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr w, uint msg, IntPtr command, IntPtr arg);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr w);
    [DllImport("user32.dll")] static extern bool FlashWindow(IntPtr w, bool invert);
    public static bool MatchesTitle(string title) {
        const string warning = "[WARN:COPY MODE] ";
        if (title.StartsWith(warning, StringComparison.Ordinal)) title = title.Substring(warning.Length);
        return title.StartsWith("Claude-WSL Desktop (Trial)", StringComparison.Ordinal);
    }
    static Rectangle WorkArea() {
        var point = (Environment.GetEnvironmentVariable("CLAUDE_TRIAL_POINT") ?? "").Split(',');
        int x, y;
        if (point.Length == 2 && Int32.TryParse(point[0], out x) && Int32.TryParse(point[1], out y))
            return Screen.FromPoint(new Point(x, y)).WorkingArea;
        return Screen.PrimaryScreen.WorkingArea;
    }
    public static string SizeFor(int width, int height) {
        return Math.Max(480, Math.Min(1440, width - 40)) + "x" + Math.Max(320, Math.Min(900, height - 88));
    }
    public static string InitialSize() {
        var area = WorkArea();
        return SizeFor(area.Width, area.Height);
    }
    public static bool Matches(string host, string title) {
        return (host == "msrdc" || host == "mstsc" || host == "wslg") &&
            MatchesTitle(title);
    }
    public static bool Reachable(Rectangle box, Rectangle area) {
        var part = Rectangle.Intersect(box, area);
        return part.Width >= Math.Min(240, box.Width) && part.Height >= Math.Min(120, box.Height)
            && box.Top >= area.Top - 10 && box.Top < area.Bottom - 32;
    }
    static bool Visible(Rectangle box) {
        if (box.Width <= 0 || box.Height <= 0) return false;
        foreach (var display in Screen.AllScreens)
            if (Reachable(box, display.WorkingArea)) return true;
        return false;
    }
    static Rectangle ReadBox(IntPtr w) {
        Bounds r;
        return GetWindowRect(w, out r) ? Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom) : Rectangle.Empty;
    }
    public static bool Restore(bool initial) {
        bool found = false;
        EnumWindows(delegate(IntPtr w, IntPtr unused) {
            var title = new StringBuilder(512);
            GetWindowText(w, title, title.Capacity);
            string name = title.ToString();
            if (!MatchesTitle(name) || IsHungAppWindow(w)) return true;
            int pid;
            if (GetWindowThreadProcessId(w, out pid) == 0) return true;
            try {
                using (var process = Process.GetProcessById(pid))
                    if (!Matches(process.ProcessName.ToLowerInvariant(), name)) return true;
            } catch (ArgumentException) { return true; }
              catch (InvalidOperationException) { return true; }
              catch (System.ComponentModel.Win32Exception) { return true; }
            if (IsIconic(w) || !IsWindowVisible(w)) ShowWindowAsync(w, IsIconic(w) ? 9 : 5);
            for (int i = 0; i < 10 && (IsIconic(w) || !IsWindowVisible(w)); i++) Thread.Sleep(25);
            if (IsIconic(w) || !IsWindowVisible(w)) return true;
            var box = ReadBox(w);
            if (box.IsEmpty) return true;
            // Moving only the Windows RAIL surface leaves WSLg hit testing at
            // the old origin (microsoft/wslg#324). Let WSLg place new windows.
            if (!Visible(box)) {
                if (initial || IsZoomed(w)) return true;
                // Ask the client to maximize through its normal system menu.
                if (!PostMessage(w, 0x0112, new IntPtr(0xF030), IntPtr.Zero)) return true;
                for (int i = 0; i < 20 && !Visible(ReadBox(w)); i++) Thread.Sleep(25);
                if (!Visible(ReadBox(w))) return true;
            }
            if (!SetForegroundWindow(w)) FlashWindow(w, true);
            found = true;
            return false;
        }, IntPtr.Zero);
        return found;
    }
}
