# Xfce 桌面

代码还在原路径。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [Windows 启动器](../../outputs/Start-Trial-Desktop.ps1)、[会话监管](../../work/linux/claude-trial-desktop)、[会话内容](../../work/linux/claude-trial-session)、[应用分派](../../work/linux/claude_trial_launch.py)、[尺寸同步](../../work/linux/claude-trial-geometry-sync)、[图标恢复](../../work/linux/claude-restore-icons)，以及同目录的 `claude-trial-*` 和 `icon-trial-*`（Codex 两项归 [OpenAI](../../modules/apps/openai/README.md)）。
- **互斥。** 先取自己的会话锁，再取所有桌面共用的 `desktop-mode.lock`。Xfce 和[远程桌面](../../modules/access/remote-desktop/README.md)不能同时占用。
- **图标。** 只补缺失的图标，保留用户改过或删除的图标和同名文件。
- **退出码。** 73 到 79 由 Windows 启动器解释给用户，新增或改义时两端一起改。磁盘写满为 80。
- **输入法**使用 Xfce 自己的总线，见[输入法](../../modules/input-method/README.md)。指针设置不作用于 Xfce。
- 多数 Linux 文件是旧更新器点名的裸来源，默认图标的安装目录也被检查。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File work/tests/Test-XfceLaunch.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File work/tests/Test-XfceUpdate.ps1
```

`test-xfce-*.py` 使用私有显示，由 `guest-e2e.sh` 在一次性 Linux 环境运行。**扩大排查：** 重连后内容不对看[剪贴板](../../modules/clipboard/README.md)，更新提示不对看面板的 `guestDigest`。
