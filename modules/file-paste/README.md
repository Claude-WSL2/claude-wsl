# 文件粘贴

把资源管理器中复制或剪切的文件粘贴到终端、Xfce 桌面、文件管理器和 WSLg 图形应用。是否启用由[启动设置](../launch/README.md)的 `filePaste` 决定。关闭时拖放暂时失效，用户保存的拖放选择不变。

- **Windows。** [PasteHost.cs](windows/PasteHost.cs) 的 `Host` 识别前台窗口、注册快捷键、显示进度并处理取消，`Shell.CutSource` 和 `Batch.CompleteMove` 确认剪切。旧入口 [Clipboard-Files.ps1](../../outputs/Clipboard-Files.ps1) 的 `Start-FilePasteHost` 联合编译并启动它，[Clipboard-Files.cs](../../outputs/Clipboard-Files.cs) 只保留各功能共用的隔离进程启动和窗口所属进程查询。桌面和拖放也调用 `Host.Matches`。
- **Linux。** [目标识别](../../work/linux/claude-clipboard-target)在 X11 里确认唯一的前台目标，[终端启动](../../work/linux/claude-clipboard-terminal)为交互终端建立独立 tmux 套接字。旧更新器点名这两份文件，保留原路径和真实实现。[终端交付](linux/claude_terminal_paste.py)核对窗格与提示符后写入路径，不按回车。它安装为 `/usr/local/libexec/claude_terminal_paste.py`，由[分派入口](../../work/linux/claude-clipboard-files)按需加载。
- **边界。** 批次、暂存、哈希和发布属于[共享文件传输](../../shared/file-transfer/README.md)。目标不唯一或中途改变时拒绝，不猜测。非交互命令保持原参数、流和退出码。
- **剪切。** 目标确认收齐并复核后才通知资源管理器，由它决定是否移除原件。通知前取消或失败，原件保留。`%LOCALAPPDATA%\Claude-WSL-Backup\clipboard` 的记录防止重复处理同一次剪切，只由本模块写入。

在仓库根目录运行：

```powershell
powershell.exe -NoProfile -STA -File work/tests/Test-ClipboardFiles.ps1
powershell.exe -NoProfile -STA -File modules/file-paste/tests/Test-ClipboardShell.ps1
```

Linux 运行 `python3 -B modules/file-paste/tests/test-terminal.py` 和 `python3 -B work/tests/test-clipboard-files.py`。[图形测试](tests/test-xfce-file-paste.py)需要一次性 Linux 图形环境。`Test-ClipboardFiles.ps1` 同时覆盖拖放、对话框和共享传输，`test-clipboard-files.py` 还覆盖后台测试工具，都留在公共测试目录。离线测试不能证明真实窗口收到文件。

**扩大排查。** 文件内容或发布出错看共享文件传输。文本和图片同步看[剪贴板](../../docs/modules/clipboard.md)。
