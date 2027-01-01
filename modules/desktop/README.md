# 独立 Claude 窗口

仅处理单独运行 `/usr/local/bin/claude-desktop` 的 Windows 入口。面板和快捷方式沿用 `outputs/Start-App.ps1 desktop`。偏好由 `panel/launch.cjs` 从 `runtime/launch.json` 读取，支持 `CLAUDE_NO_DESKTOP_WAKE` 和临时 `restoreWindow=on/off`。启动器先校验固定出口，失败即停。

- `outputs/Clipboard-Files.ps1` 的 `Get-FileHostSource` 按需拼接源码，`Initialize-FileHost` 一次编译。拖放（`-DesktopDrop`）和托盘（`-DesktopShell`）都会带上本模块的 `windows/DesktopWindow.cs`。复用 `Host.Matches` 和 `Shell.Owner`。文件传输见[共享模块](../../shared/file-transfer/README.md)，OLE 覆盖归[文件拖放](../drag-drop/README.md)，托盘归[托盘与提醒](../tray/README.md)。
- Linux 入口 `work/linux/claude-desktop-isolated` 安装为 `/usr/local/bin/claude-desktop`，菜单项是 `work/linux/claude-desktop.desktop`。两者和共用的启动参数 `work/linux/claude_launch.py` 都归本模块，旧更新器点名前者，所以留在原路径。
- `DesktopDrop.BeginLaunch()` 转调 `DesktopWindow.BeginLaunch()`。返回 true 继续隔离启动，false 表示已有窗口或正在启动。会话互斥句柄保留到出现窗口或约 45 秒。最小化时尝试恢复，Windows 拒绝前置时闪烁提示。
- `AppWindows()` 按最近使用的顺序返回全部 Claude 窗口，`Restore()` 恢复并前置，供 [托盘](../tray/windows/PreviewShell.cs) 使用。
- `AppWindow` 在拖放匹配条件上再核对 Claude 标题结尾。只枚举可见的 WSLg RAIL 窗口，排除面板 WebView2 和 OLE 覆盖窗。识别依赖进程、窗口类和标题，窗口关闭到后台后由客户端处理再次启动。

在仓库根目录运行 `python -B work/tests/test-desktop-launch.py`（Windows PowerShell 5.1、Node.js、Python 3.10+、pywin32）。[测试](tests/test-desktop-launch.py) 使用非交互窗口站和模拟 WSL，无法验证真实焦点或拖放交付。联合编译和窗口筛选另跑 `powershell.exe -NoProfile -STA -File work/tests/Test-ClipboardFiles.ps1`。
