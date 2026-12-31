# 托盘与提醒

代码还在原路径。迁移时把本文移到 `modules/tray/README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [Preview-Shell.cs](../../outputs/Preview-Shell.cs) 的 `PreviewShell` 提供托盘菜单、窗口位置、出口状态和 Windows 通知。[preview-notify.py](../../work/linux/preview-notify.py) 接收 Claude 的桌面通知，[preview-attention.py](../../work/linux/preview-attention.py) 观察停止按钮，判断回复是否结束。
- **加载。** [Clipboard-Files.ps1](../../outputs/Clipboard-Files.ps1) 的 `-DesktopShell` 联合编译托盘，[启动器](../../outputs/Start-Claude-WSL.ps1)按环境变量决定是否启用。两份 Linux 文件由[原生对话框](../../modules/native-dialogs/README.md)的 portal 注入运行，不能单独执行。
- **边界。** 窗口识别和恢复归[桌面窗口](../../modules/desktop/README.md)。托盘只读取出口状态，不能打开或放行网络。附件管理归[项目与文件](../../modules/projects/README.md)，托盘只打开它。
- **状态。** `%LOCALAPPDATA%\Claude-WSL\window.txt` 只由托盘写入，只存窗口位置，不收集会话标题。
- **安装目标** `/usr/local/libexec/preview-notify.py` 和 `preview-attention.py` 被启动器检查，搬动来源时不变。

运行 `powershell.exe -NoProfile -STA -File work/tests/Test-PreviewNotify.ps1`。已部署 Claude-WSL 时再运行 `python -B work/tests/preview-attention.py`。这些测试不验证 Windows 横幅是否可见。
