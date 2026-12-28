namespace ClaudeFilePaste {
    using System;
    using System.Diagnostics;
    using System.Drawing;
    using System.IO;
    using System.Runtime.InteropServices;
    using System.Text;
    using System.Threading;
    using System.Windows.Forms;

    public sealed class PreviewShell : IDisposable {
        delegate bool EnumProc(IntPtr h, IntPtr data);
        [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc fn, IntPtr data);
        [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h,StringBuilder text,int n);
        [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h,StringBuilder text,int n);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr h,int mode);
        [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int cx,int cy,uint flags);
        [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr dpi);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [StructLayout(LayoutKind.Sequential)] struct Bounds { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h,out Bounds bounds);
        [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h,uint msg,IntPtr w,IntPtr l);
        static IntPtr Find() {
            IntPtr found=IntPtr.Zero;
            int count=0;
            EnumWindows(delegate(IntPtr h,IntPtr data) {
                try {
                    if (!IsWindowVisible(h)) return true;
                    var kind=new StringBuilder(128);
                    GetClassName(h,kind,128);
                    if(kind.ToString()!="RAIL_WINDOW") return true;
                    var title=new StringBuilder(2048);
                    GetWindowText(h,title,2048);
                    if(DesktopDrop.Matches(Shell.Owner(h),kind.ToString(),title.ToString())) {
                        found=h; count++;
                    }
                } catch (ArgumentException) {} catch (InvalidOperationException) {} catch (System.ComponentModel.Win32Exception) {}
                return true;
            },IntPtr.Zero);
            return count==1 ? found : IntPtr.Zero;
        }
        public static bool Wake() {
            var h=Find();
            if(h==IntPtr.Zero) return false;
            if(IsIconic(h)) ShowWindowAsync(h,9);
            return SetForegroundWindow(h);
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
            if(h==IntPtr.Zero) { Alert("请先打开唯一的 Claude 独立窗口。"); return; }
            if(mode==3 || mode==6) { ShowWindowAsync(h,mode); return; }
            var screen=Screen.FromHandle(h);
            var area=screen.WorkingArea;
            if(mode==-1) {
                var all=Screen.AllScreens;
                area=all[(Array.IndexOf(all,screen)+1)%all.Length].WorkingArea;
                area.Inflate(-area.Width/10,-area.Height/10);
            } else if(mode!=9) return;
            // WSLg acknowledges restore asynchronously and may overwrite the first resize.
            if(mode==9 || IsIconic(h) || IsZoomed(h)) ShowWindowAsync(h,9);
            int ticks=0, stable=0;
            placement=new System.Windows.Forms.Timer { Interval=160 };
            placement.Tick+=delegate {
                Bounds b;
                if(Find()!=h || !GetWindowRect(h,out b)) { StopPlacement(); return; }
                if(++ticks>16) {
                    StopPlacement();
                    Alert("窗口没有保持目标位置。请检查屏幕缩放和应用最小宽度。");
                    return;
                }
                if(IsIconic(h)||IsZoomed(h)) {
                    if(ticks==5) ShowWindowAsync(h,9);
                    return;
                }
                if(mode==9) {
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
            if(!ready.WaitOne(0) || dispatch==null) return;
            try { dispatch.BeginInvoke((Action)delegate {
                if(stage=="observer-off") Result("无法启动生成检测");
                if(stage=="observer-ready") Result("已连接，等待回复");
                if(stage=="generating") { last=DateTime.MinValue; pendingAuto=false; Result("已检测到正在生成"); }
            }); } catch(InvalidOperationException) {}
        }
        public PreviewShell(string folder) {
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
            if(Environment.GetEnvironmentVariable("CLAUDE_NO_PREVIEW_NOTIFY")=="1" || !ready.WaitOne(0) || dispatch==null) return;
            try { dispatch.BeginInvoke((Action)delegate {
                var h=Find();
                if(h!=IntPtr.Zero && h==GetForegroundWindow() && !IsIconic(h)) {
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
            tray.Text="Claude-WSL · 本地体验";
            if(!Wake()) Alert("未能唤醒唯一窗口。请检查任务栏，或重新运行体验入口。");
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
                    tray.Icon=icon; tray.Text="Claude-WSL · 本地体验";
                    tray.DoubleClick+=delegate { Activate(); };
                    tray.BalloonTipShown+=delegate {
                        if(pendingAuto) { pendingAuto=false; Result("Windows 已确认通知"); }
                    };
                    tray.BalloonTipClicked+=delegate { Activate(); };
                    menu.Items.Add("返回 Claude",null,delegate { Activate(); });
                    if(Environment.GetEnvironmentVariable("CLAUDE_NO_PREVIEW_NOTIFY")!="1")
                    {
                        delivery=menu.Items.Add("自动提醒 · "+automatic);
                        delivery.Enabled=false;
                        menu.Items.Add("测试 Windows 通知",null,delegate { pendingAuto=false; ShowNotification(Find()); });
                    }
                    menu.Items.Add("移到下一块屏幕",null,delegate { Layout(-1); });
                    menu.Items.Add("最大化",null,delegate { Layout(3); });
                    menu.Items.Add("还原",null,delegate { Layout(9); });
                    menu.Items.Add("最小化",null,delegate { Layout(6); });
                    menu.Items.Add("管理导入附件…",null,delegate {
                        Process.Start(new ProcessStartInfo("powershell.exe","-NoProfile -STA -ExecutionPolicy Bypass -File \""+
                            Path.Combine(root,@"outputs\Preview-Imports.ps1")+"\"") { UseShellExecute=false, CreateNoWindow=true });
                    });
                    menu.Items.Add("拼音设置（下次启动生效）…",null,delegate {
                        var ip=Environment.GetEnvironmentVariable("CW_PREVIEW_GATEWAY");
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
                        if(h!=IntPtr.Zero) PostMessage(h,0x10,IntPtr.Zero,IntPtr.Zero);
                    });
                    menu.Items.Add("退出托盘助手",null,delegate { Application.ExitThread(); });
                    tray.ContextMenuStrip=menu; tray.Visible=true;
                    ready.Set();
                    try { Application.Run(); } finally { StopPlacement(); }
                }
            } catch(Exception) { ready.Set(); }
        }
        public void Dispose() {
            if(ready.WaitOne(2000) && dispatch!=null) {
                try { dispatch.BeginInvoke((Action)Application.ExitThread); } catch(InvalidOperationException) {}
            }
            if(thread.Join(2500)) ready.Dispose();
        }
    }
}
