# 共享文件传输

原生选图、拖入和文件粘贴复用 `file-paste-1`。开关由启动设置管理，宿主设置 `CLAUDE_FILE_PASTE_MOVE=0` 时仅复制，传输层没有独立配置。只依赖 Windows PowerShell 5.1、.NET Framework 和 Linux Python 3 标准库及系统 libc 的 `renameat2`。

- Windows 的 [Batch](windows/Batch.cs) 用 `Prepare`、`Write` 检查来源并生成批次，`Exchange` 处理确认、取消和复核。[宿主](../../outputs/Clipboard-Files.cs) 启动受隔离的接收进程，提供目标检查与悬停回调。完成剪切复核后由[文件粘贴](../../modules/file-paste/README.md)通知 Explorer，由它决定是否移除原件。附件只复制。
- [Linux 入口](../../work/linux/claude-clipboard-files) 检查网络命名空间并选择目标。[接收器](linux/claude_file_transfer.py) 安装在同级 `/usr/local/libexec`。原生选图调用 `store`，其他文件传输通过 `exchange` 在收到同批次的 `publish` 和 `deliver` 时重新确认目标。未发布的暂存会清理，已发布的文件在后续失败时保留。
- 每批最多 100000 个顶层条目。拒绝越界路径，发布时不覆盖已有文件。复制通常进入 `~/Downloads/Imports`，剪切通常进入 `~/ClipboardFiles`，桌面和文件管理器直接接收到目标目录。

在仓库根目录运行 `python -B shared/file-transfer/tests/test-transfer.py`。Windows 验证独立编译及二进制流，Linux 验证实际发布和取消。联合测试用 `powershell.exe -NoProfile -STA -File work/tests/Test-ClipboardFiles.ps1` 和 Linux 的 `python3 -B work/tests/test-clipboard-files.py`。离线测试不覆盖真实窗口命中。
