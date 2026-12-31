# 剪贴板会话

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [Windows 端](../../outputs/Clipboard-Bridge.cs)和[启动脚本](../../outputs/Clipboard-Bridge.ps1)、[Linux 端](../../work/linux/claude-clipboard-bridge)同步 Xfce 的文本、图片和反向文件引用。独立 Claude 窗口的文件粘贴归[文件粘贴](../../modules/file-paste/README.md)。
- **会话。** 显示由 Xfce 的监管进程持有。重连只用会话标识附着到现有显示，不新建显示，并核对网络命名空间和对端用户。
- **断线。** 剪贴板断开后桌面继续运行，旧会话的数据不得进入新会话。
- **内容。** 数据只走继承的管道，不写日志，不落到公共目录。
- 旧更新器检查 `CLAUDE_CLIPBOARD_MODE=attach-v1` 和 `--attach`，保留两处原路径和协议。

运行 `powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File work/tests/Test-ClipboardBridge.ps1`，用成对管道模拟，不碰宿主剪贴板。Linux 的 `test-xfce-session.py` 和 `test-xfce-desktop.py` 由 `guest-e2e.sh` 在一次性环境运行。**扩大排查：** 桌面一起退出时看 [Xfce](../../modules/xfce/README.md)。
