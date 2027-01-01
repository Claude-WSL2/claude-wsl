# 托盘与提醒

Claude Desktop 独立窗口的托盘菜单、窗口位置、出口状态和回复提醒。

- **Windows。** [PreviewShell.cs](windows/PreviewShell.cs) 的 `PreviewShell` 提供托盘菜单，记住和恢复窗口位置，读取出口状态并显示 Windows 通知。它由 [Get-FileHostSource](../../outputs/Clipboard-Files.ps1) 的 `-DesktopShell` 联合编译，[启动器](../../outputs/Start-Claude-WSL.ps1)按环境变量决定是否启用。
- **Linux。** [preview-notify.py](linux/preview-notify.py) 接收 Claude 的桌面通知，[preview-attention.py](linux/preview-attention.py) 观察停止按钮，判断回复是否结束。两者由[原生对话框](../native-dialogs/README.md)的 portal 注入运行，不能单独执行。
- **接口。** Linux 端只发出 `observer-ready`、`observer-off`、`generating` 和 `notify`，不带通知正文。Windows 端由 `Progress` 和 `Notify` 接收。旧 Linux 环境没有 `preview-notify.py` 时，托盘照常显示，只停用回复提醒。
- **边界。** 窗口识别和恢复归[桌面窗口](../desktop/README.md)。托盘只读取出口状态，不能打开或放行网络。附件管理归[项目与文件](../projects/README.md)，托盘只打开它。
- **状态。** `%LOCALAPPDATA%\Claude-WSL\window.txt` 只由托盘写入，只存窗口位置，不收集会话标题。
- **安装目标** `/usr/local/libexec/preview-notify.py` 和 `preview-attention.py` 被启动器和 portal 按名称查找，保持不变。

在仓库根目录运行：

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File modules/tray/tests/Test-PreviewNotify.ps1
```

它检查提醒协议、出口状态文字和离屏坐标，不显示托盘。`python3 -B modules/tray/tests/test-notify.py` 在私有会话总线检查通知协议，Linux 直接运行，需要 `python3-gi` 和 `dbus-run-session`，Windows 上借用已部署的 Claude-WSL。已部署 Claude-WSL 时再运行 `python -B modules/tray/tests/preview-attention.py`，检查停止按钮的识别。这些测试不验证 Windows 横幅是否可见。

**扩大排查。** 托盘没有出现时看启动器的 `CLAUDE_NO_DESKTOP_TRAY`，收不到提醒时先确认 Linux 环境已更新、原生对话框已启用。
