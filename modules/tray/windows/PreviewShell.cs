namespace ClaudeFilePaste {
    using System;
    using System.Diagnostics;
    using System.Drawing;
    using System.IO;
    using System.Runtime.InteropServices;
    using System.Text;
    using System.Linq;
    using System.Web.Script.Serialization;
    using System.Threading;
    using System.Windows.Forms;

    public sealed class PreviewShell : IDisposable {
        [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
        [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr h,int mode);
        [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int cx,int cy,uint flags);
        [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr dpi);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [StructLayout(LayoutKind.Sequential)] struct Bounds { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h,out Bounds bounds);
        [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h,uint msg,IntPtr w,IntPtr l);
        IntPtr selected;
        IntPtr Find() {
            var windows = DesktopWindow.AppWindows();
            return windows.Contains(selected) ? selected : windows.FirstOrDefault();
        }

        readonly string location = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                                  "Claude-WSL", "window.txt");
        Rectangle previous, written;
        bool initial = true;
        DateTime retryPlacement;
        public static Rectangle Fit(Rectangle rect, Rectangle area) {
            int width = Math.Min(rect.Width, area.Width), height = Math.Min(rect.Height, area.Height);
            return new Rectangle(Math.Max(area.Left, Math.Min(rect.Left, area.Right - width)),
                                 Math.Max(area.Top, Math.Min(rect.Top, area.Bottom - height)), width, height);
        }

        static bool Reachable(Rectangle rect) {
            var top = new Rectangle(rect.Left, rect.Top, rect.Width, 40);
            return Screen.AllScreens.Any(s => {
                var visible = Rectangle.Intersect(s.WorkingArea, top);
                return visible.Width >= 120 && visible.Height >= 20;
            });
        }

        // Persist only stable single-window geometry. Do not collect conversation titles.
        void TrackWindows() {
            var windows = DesktopWindow.AppWindows();
            var front = GetForegroundWindow();
            if (windows.Contains(front)) selected = front;
            if (windows.Length == 0 || placement != null || GetAsyncKeyState(1) < 0) return;
            if (windows.Length > 1) initial = false;
            foreach (var h in windows) {
                Bounds b;
                if (IsZoomed(h) || IsIconic(h) || !GetWindowRect(h, out b)) continue;
                var rect = Rectangle.FromLTRB(b.Left,b.Top,b.Right,b.Bottom);
                if (rect.Width < 240 || rect.Height < 120) continue;
                if (!Reachable(rect) && DateTime.UtcNow >= retryPlacement) {
                    retryPlacement = DateTime.UtcNow.AddSeconds(10);
                    Place(h, Fit(rect, Screen.FromHandle(h).WorkingArea));
                    return;
                }
                if (windows.Length != 1 || !Reachable(rect)) continue;
                if (initial) {
                    initial = false;
                    try {
                        var parts = File.ReadAllText(location).Split(',').Select(int.Parse).ToArray();
                        if (parts.Length == 4 && parts.All(n => n >= -100000 && n <= 100000)
                            && parts[2] >= 240 && parts[3] >= 120) {
                            var saved = new Rectangle(parts[0],parts[1],parts[2],parts[3]);
                            var target = Fit(saved, Screen.FromRectangle(saved).WorkingArea);
                            if (!Near(b, target)) Place(h, target);
                        }
                    } catch (Exception) { /* Missing or invalid local preference. */ }
                    return;
                }
                if (rect == previous && rect != written) {
                    written = rect;
                    try {
                        Directory.CreateDirectory(Path.GetDirectoryName(location));
                        File.WriteAllText(location, String.Join(",", rect.X, rect.Y, rect.Width, rect.Height));
                    } catch (Exception) { /* A read-only profile must not interrupt Claude. */ }
                }
                previous = rect;
            }
        }

        System.Windows.Forms.Timer placement;
        void StopPlacement() {
            if(placement==null) return;
            placement.Stop();
            placement.Dispose();
            placement=null;
        }
        static bool Near(Bounds b,Rectangle target) {
            return Math.Abs(b.Left-target.Left)<=12 && Math.Abs(b.Top-target.Top)<=12 &&
                   Math.Abs(b.Right-target.Right)<=12 && Math.Abs(b.Bottom-target.Bottom)<=12;
        }
        void Layout(int mode) {
            if(dispatch.InvokeRequired) { dispatch.BeginInvoke((Action)delegate { Layout(mode); }); return; }
            StopPlacement();
            var h=Find();
            if(h==IntPtr.Zero) { Alert("请先打开 Claude 独立窗口。"); return; }
            if(mode==3 || mode==6) { ShowWindowAsync(h,mode); return; }
            var screen=Screen.FromHandle(h);
            var area=screen.WorkingArea;
            if(mode==-1) {
                var all=Screen.AllScreens;
                area=all[(Array.IndexOf(all,screen)+1)%all.Length].WorkingArea;
                area.Inflate(-area.Width/10,-area.Height/10);
            } else if(mode!=9) return;
            Place(h, area, mode == 9);
        }
        void Place(IntPtr h, Rectangle area, bool restore = false) {
            StopPlacement();
            // WSLg acknowledges restore asynchronously and may overwrite the first resize.
            if(restore || IsIconic(h) || IsZoomed(h)) ShowWindowAsync(h,9);
            int ticks=0, stable=0;
            placement=new System.Windows.Forms.Timer { Interval=160 };
            placement.Tick+=delegate {
                Bounds b;
                if(!DesktopWindow.AppWindows().Contains(h) || GetAsyncKeyState(1)<0 || !GetWindowRect(h,out b)) { StopPlacement(); return; }
                if(++ticks>16) {
                    StopPlacement();
                    Alert("窗口没有保持目标位置。请检查屏幕缩放和应用最小宽度。");
                    return;
                }
                if(IsIconic(h)||IsZoomed(h)) {
                    if(ticks==5) ShowWindowAsync(h,9);
                    return;
                }
                if(restore) {
                    if(ticks<4) return;
                    int x=Math.Max(area.Left,Math.Min(b.Left,area.Right-(b.Right-b.Left)));
                    int y=Math.Max(area.Top,Math.Min(b.Top,area.Bottom-(b.Bottom-b.Top)));
                    if(x!=b.Left || y!=b.Top) SetWindowPos(h,IntPtr.Zero,x,y,0,0,0x4015);
                    StopPlacement();
                    return;
                }
                if(Near(b,area)) {
                    if(++stable>=4) StopPlacement();
                    return;
                }
                stable=0;
                if(ticks%2==1) SetWindowPos(h,IntPtr.Zero,area.Left,area.Top,area.Width,area.Height,0x4014);
            };
            placement.Start();
        }
        // Read-only status. Neither the tray nor notification clicks can open the gate.
        ToolStripItem network;
        DateTime nextCheck;
        int querying;
        string lastStatus;
        volatile bool stopping;
        public sealed class Probe {
            public bool ok { get; set; }
            public string ip { get; set; }
            public string endpoint { get; set; }
        }
        public sealed class Guard {
            public bool open { get; set; }
            public bool monitor_alive { get; set; }
            public string expected_ip { get; set; }
            public string kernel_lease { get; set; }
            public string reason { get; set; }
            public double verified_at { get; set; }
            public Probe[] probes { get; set; }
        }
        public static string NetworkStatus(string json, double now) {
            try {
                var state = new JavaScriptSerializer().Deserialize<Guard>(json);
                if (state == null || String.IsNullOrEmpty(state.reason)) return "状态未知";
                if (state.reason == "manual_close") return "已手动断网";
                if (!state.monitor_alive) return "出口守卫未运行";
                if (!state.open) return state.reason == "recovery_checks_pending" ? "断网复核中" : "已断网";
                if (String.IsNullOrEmpty(state.kernel_lease) || !state.kernel_lease.Contains("expires") ||
                    !(now >= state.verified_at && now - state.verified_at < 12)) return "出口核验已失效";
                if (state.reason == "check_unanswered") return "正在重新核验";
                if (state.reason != "verified" || String.IsNullOrEmpty(state.expected_ip) || state.probes == null ||
                    state.probes.Any(p => p == null || (!String.IsNullOrEmpty(p.ip) && p.ip != state.expected_ip)) ||
                    state.probes.Where(p => p.ok && p.ip == state.expected_ip && !String.IsNullOrEmpty(p.endpoint))
                        .Select(p => p.endpoint).Distinct().Count() < 2) return "状态未知";
                return "固定出口正常";
            } catch (Exception) { return "状态未知"; }
        }
        static string ReadWsl(string arguments) {
            var info = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory,"wsl.exe"),arguments) {
                UseShellExecute=false, CreateNoWindow=true, RedirectStandardOutput=true,
                RedirectStandardError=true, StandardOutputEncoding=Encoding.UTF8
            };
            info.EnvironmentVariables["WSL_UTF8"]="1";
            using(var process=Process.Start(info)) {
                var result=process.StandardOutput.ReadToEndAsync();
                process.StandardError.ReadToEndAsync();
                if (!process.WaitForExit(3000)) { process.Kill(); return ""; }
                return process.ExitCode==0 && result.Wait(500) ? result.Result : "";
            }
        }
        void RefreshNetwork() {
            if (DateTime.UtcNow < nextCheck || Interlocked.Exchange(ref querying,1)!=0) return;
            nextCheck = DateTime.UtcNow.AddSeconds(5);
            ThreadPool.QueueUserWorkItem(delegate {
                string status = "状态未知";
                try {
                    if (!stopping && ReadWsl("--list --quiet --running").Replace("\0","").Split('\n')
                        .Any(line => line.Trim()=="Claude-WSL") && !stopping) {
                        var json = ReadWsl("-d Claude-WSL -u root --cd / --exec /usr/local/sbin/claude-egress-guard status");
                        status = NetworkStatus(json, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()/1000.0);
                    }
                } catch (Exception) { /* Treat timeouts and unavailable WSL as unknown. */ }
                finally { Interlocked.Exchange(ref querying,0); }
                if (stopping) return;
                try { dispatch.BeginInvoke((Action)delegate {
                    if (stopping || status==lastStatus) return;
                    network.Text="网络 · "+status;
                    bool normal = status=="固定出口正常";
                    if (!normal || lastStatus!=null)
                        Alert(normal ? "固定出口已恢复。" : status+"。请在控制面板查看网络状态。");
                    lastStatus=status;
                }); } catch(InvalidOperationException) {}
            });
        }

        readonly Thread thread;
        readonly string root;
        readonly ManualResetEvent ready=new ManualResetEvent(false);
        Control dispatch;
        NotifyIcon tray;
        DateTime last;
        ToolStripItem delivery;
        bool pendingAuto;
        string automatic="尚未收到回复事件";
        void Result(string text) {
            automatic=DateTime.Now.ToString("HH:mm:ss")+"  "+text;
            if(delivery!=null) delivery.Text="自动提醒 · "+automatic;
        }
        public void Progress(string stage) {
            if(stopping || !ready.WaitOne(0) || dispatch==null) return;
            try { dispatch.BeginInvoke((Action)delegate {
                if(stage=="observer-off") Result("无法启动生成检测");
                if(stage=="observer-ready") Result("已连接，等待回复");
                if(stage=="generating") { last=DateTime.MinValue; pendingAuto=false; Result("已检测到正在生成"); }
            }); } catch(InvalidOperationException) {}
        }
        readonly string gateway;
        readonly bool alerts;
        public PreviewShell(string folder, string gateway, bool alerts) {
            this.gateway=gateway;
            this.alerts=alerts;
            root=folder;
            thread=new Thread(Loop) { IsBackground=true };
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
        }
        void Alert(string message) { pendingAuto=false; tray.ShowBalloonTip(5000,"Claude-WSL",message,ToolTipIcon.Info); }
        [StructLayout(LayoutKind.Sequential)]
        struct Flash { public uint size; public IntPtr window; public uint flags, count, timeout; }
        [DllImport("user32.dll")] static extern bool FlashWindowEx(ref Flash info);
        void ShowNotification(IntPtr h) {
            tray.Text="Claude-WSL · 有新通知";
            if(h!=IntPtr.Zero && h!=GetForegroundWindow()) {
                var flash=new Flash { size=(uint)Marshal.SizeOf(typeof(Flash)), window=h, flags=2, count=3 };
                FlashWindowEx(ref flash);
            }
            tray.ShowBalloonTip(7000,"Claude-WSL","Claude 有新通知。点击返回窗口。",ToolTipIcon.Info);
        }
        public void Notify() {
            if(stopping || !alerts || !ready.WaitOne(0) || dispatch==null) return;
            try { dispatch.BeginInvoke((Action)delegate {
                var h=Find();
                if(DesktopWindow.AppWindows().Contains(GetForegroundWindow())) {
                    Result("已收到，Claude 在前台");
                    return;
                }

                if((DateTime.UtcNow-last).TotalSeconds<5) return;
                last=DateTime.UtcNow;
                pendingAuto=true;
                Result("已请求显示，等待系统确认");
                ShowNotification(h);
            }); } catch(InvalidOperationException) {}
        }
        void Activate() {
            tray.Text="Claude Desktop · Claude-WSL";
            var h=Find();
            if(h==IntPtr.Zero) Alert("未找到 Claude 窗口，请从面板或快捷方式重新打开。");
            else DesktopWindow.Restore(h);
        }
        void Loop() {
            try {
                SetThreadDpiAwarenessContext(new IntPtr(-4));
                using(var icon=new Icon(Path.Combine(root,@"panel\icons\desktop.ico")))
                using(var menu=new ContextMenuStrip())
                using(dispatch=new Control())
                using(tray=new NotifyIcon()) {
                    dispatch.CreateControl();
                    var handle=dispatch.Handle;
                    tray.Icon=icon; tray.Text="Claude Desktop · Claude-WSL";
                    tray.DoubleClick+=delegate { Activate(); };
                    tray.BalloonTipShown+=delegate {
                        if(pendingAuto) { pendingAuto=false; Result("Windows 已确认通知"); }
                    };
                    tray.BalloonTipClicked+=delegate { Activate(); };
                    menu.Items.Add("返回 Claude",null,delegate { Activate(); });
                    var list = new ToolStripMenuItem("选择窗口");
                    menu.Items.Add(list);
                    menu.Opening += delegate {
                        while (list.DropDownItems.Count > 0) {
                            var item = list.DropDownItems[0];
                            list.DropDownItems.RemoveAt(0);
                            item.Dispose();
                        }
                        var windows = DesktopWindow.AppWindows();
                        list.Visible = windows.Length > 1;
                        int i = 0;
                        foreach (var window in windows) {
                            var handleToOpen = window;
                            var label = "窗口 " + (++i) + " · " + Screen.FromHandle(window).DeviceName +
                                (IsIconic(window) ? "（已最小化）" : "");
                            list.DropDownItems.Add(label,null,delegate {
                                if (!DesktopWindow.AppWindows().Contains(handleToOpen)) return;
                                selected = handleToOpen;
                                Activate();
                            });
                        }
                    };
                    network = menu.Items.Add("网络 · 正在读取出口状态");
                    network.Enabled = false;
                    if(alerts)
                    {
                        delivery=menu.Items.Add("自动提醒 · "+automatic);
                        delivery.Enabled=false;
                        menu.Items.Add("测试 Windows 通知",null,delegate { pendingAuto=false; ShowNotification(Find()); });
                    }
                    else menu.Items.Add("回复提醒未启用，请检查设置和 Linux 版本").Enabled=false;
                    menu.Items.Add("移到下一块屏幕",null,delegate { Layout(-1); });
                    menu.Items.Add("最大化",null,delegate { Layout(3); });
                    menu.Items.Add("还原",null,delegate { Layout(9); });
                    menu.Items.Add("最小化",null,delegate { Layout(6); });
                    menu.Items.Add("管理导入附件…",null,delegate {
                        Process.Start(new ProcessStartInfo("powershell.exe","-NoProfile -STA -ExecutionPolicy Bypass -File \""+
                            Path.Combine(root,@"outputs\Preview-Imports.ps1")+"\"") { UseShellExecute=false, CreateNoWindow=true });
                    });
                    menu.Items.Add("拼音设置（下次启动生效）…",null,delegate {
                        var ip=gateway;
                        if(String.IsNullOrEmpty(ip)) return;
                        Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory,"wsl.exe"),
                            "-d Claude-WSL -u root --cd / --exec /usr/local/sbin/claude-workspace run "+
                            System.Net.IPAddress.Parse(ip)+" /usr/local/bin/claude-input-method-settings") {
                            UseShellExecute=false,CreateNoWindow=true });
                    });
                    var background=new ToolStripMenuItem("托盘关闭时仅最小化") { CheckOnClick=true, Checked=true };
                    menu.Items.Add(background);
                    menu.Items.Add("关闭 Claude 窗口",null,delegate {
                        if(background.Checked) { Layout(6); return; }
                        var h=Find();
                        if(DesktopWindow.AppWindows().Length > 1) {
                            Alert("请在要关闭的 Claude 窗口中点 ×。");
                            return;
                        }
                        if(h!=IntPtr.Zero) PostMessage(h,0x10,IntPtr.Zero,IntPtr.Zero);
                    });
                    menu.Items.Add("退出托盘助手",null,delegate { Application.ExitThread(); });
                    tray.ContextMenuStrip=menu; tray.Visible=true;
                    ready.Set();
                    using (var clock = new System.Windows.Forms.Timer { Interval=1000 }) {
                        clock.Tick += delegate { TrackWindows(); RefreshNetwork(); };
                        clock.Start();
                        try { Application.Run(); } finally { stopping=true; StopPlacement(); }
                    }
                }
            } catch(Exception) { ready.Set(); }
        }
        public void Dispose() {
            stopping=true;
            if(ready.WaitOne(2000) && dispatch!=null) {
                try { dispatch.BeginInvoke((Action)Application.ExitThread); } catch(InvalidOperationException) {}
            }
            if(thread.Join(2500)) ready.Dispose();
        }
    }
}
