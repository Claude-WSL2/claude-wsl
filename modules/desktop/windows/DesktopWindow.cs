namespace ClaudeFilePaste
{
    using System;
    using System.Linq;
    using System.Runtime.InteropServices;
    using System.Text;
    using System.Threading;

    public static class DesktopWindow
    {
        internal delegate bool WindowCallback(IntPtr hwnd, IntPtr param);
        [DllImport("user32.dll")] internal static extern bool EnumWindows(WindowCallback callback, IntPtr param);
        [DllImport("user32.dll")] internal static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll")] internal static extern bool IsIconic(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr hwnd, int command);
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool FlashWindow(IntPtr hwnd, bool invert);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern int GetClassName(IntPtr hwnd, StringBuilder text, int size);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int size);

        internal static string TextOf(IntPtr w, bool kind)
        {
            var b = new StringBuilder(1024);
            if (kind) GetClassName(w, b, b.Capacity);
            else GetWindowText(w, b, b.Capacity);
            return b.ToString();
        }

        internal static bool Matches(string process, string kind, string title)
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
    }
}
