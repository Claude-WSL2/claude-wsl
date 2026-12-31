# 文件粘贴

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [目标识别](../../work/linux/claude-clipboard-target)在 X11 里确认唯一的前台目标，[终端交接](../../work/linux/claude-clipboard-terminal)用独立 tmux 套接字定位窗格。Windows 宿主是 [Clipboard-Files.ps1](../../outputs/Clipboard-Files.ps1)。批次、暂存、哈希和取消属于共享文件传输，不在这里重复实现。
- **开关。** 是否启用由[启动设置](../../FEATURES.md#启动)的 `filePaste` 决定。关闭时拖放暂时失效，用户保存的拖放选择不变。
- **剪切。** 原件由 Windows 资源管理器决定是否移除，只在目标确认收齐后通知它。取消或失败时原件保留。
- **终端。** 非交互命令保持原参数、流和退出码。目标不唯一或已改变时拒绝，不猜测。
- 两份 Linux 文件是旧更新器点名的裸来源，保留原名和真实实现。

```powershell
powershell.exe -NoProfile -STA -File work/tests/Test-ClipboardFiles.ps1
powershell.exe -NoProfile -STA -File work/tests/Test-ClipboardShell.ps1
```

Linux 运行 `python3 -B work/tests/test-clipboard-files.py`。`test-xfce-file-paste.py` 需要一次性 Linux 图形环境。离线测试不能证明真实窗口收到文件。**扩大排查：** 文件内容或发布出错看[传输接收端](../../work/linux/claude-clipboard-files)，文本和图片同步看[剪贴板](clipboard.md)。
