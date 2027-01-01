# Xfce 桌面

打开、找回和关闭 Xfce 桌面，管理它的尺寸、图标和应用冲突。

- **Windows。** 入口 [Start-Trial-Desktop.ps1](../../outputs/Start-Trial-Desktop.ps1) 决定启动顺序，持有互斥锁并写日志。[Trial-Session.ps1](windows/Trial-Session.ps1) 查找和找回窗口、询问是否重开、解释退出码。[TrialWindow.cs](windows/TrialWindow.cs) 识别窗口并计算初始尺寸，不移动 WSLg 窗口。启动前，`outputs/Check-WSLg-Display.ps1` 把 WSLg 显示状态写进日志，有异常也不阻止启动。
- **Linux。** [会话监管](../../work/linux/claude-trial-desktop)持有锁、Xephyr 和剪贴板会话标识，[会话内容](../../work/linux/claude-trial-session)启动窗口管理器、面板和桌面，[尺寸同步](linux/claude-trial-geometry-sync)在窗口缩放后刷新屏幕边界。[终端](linux/claude-trial-shell)用[自己的环境](linux/claude-trial-bashrc)启动。
- **应用。** [入口](../../work/linux/claude-trial-app)和[分派](../../work/linux/claude_trial_launch.py)检查桌面外是否已有同一应用，冲突时让用户选择重试或取消。
- **互斥。** 先取自己的会话锁，再取所有桌面共用的 `desktop-mode.lock`。Xfce 和[远程桌面](../access/remote-desktop/README.md)不能同时占用。
- **图标。** [图标恢复](../../work/linux/claude-restore-icons)（菜单项 `claude-restore-icons.desktop`）只补 `work/linux/icon-trial-*.desktop` 里缺失的图标，保留用户改过或删除的图标和同名文件。`icon-trial-codex*` 归 OpenAI 模块。
- **退出码。** 73 到 79 由 `Get-TrialFailure` 和启动器解释给用户，新增或改义时两端一起改。磁盘写满为 80。
- **输入法**使用 Xfce 自己的总线，见[输入法](../input-method/README.md)。指针设置不作用于 Xfce。
- **旧更新器**点名启动器和 `work/linux/` 下的其余文件，并检查默认图标的安装目录，所以保留原路径和真实实现。只有尺寸同步、终端和它的环境文件可以搬。

在仓库根目录运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File modules/xfce/tests/Test-XfceLaunch.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File work/tests/Test-XfceUpdate.ps1
```

`Test-XfceLaunch.ps1` 也能用 Linux 的 `pwsh` 运行。`Test-XfceUpdate.ps1` 同时检查更新器，留在公共测试目录。Linux 运行 `python3 -B modules/xfce/tests/test-session.py`，验证锁、退出码和会话交接。[尺寸测试](tests/test-geometry.py)和 `work/tests/test-xfce-desktop.py` 使用私有显示，由 `guest-e2e.sh` 在一次性环境运行。这些测试不能证明真实 WSLg 窗口可见。

**扩大排查。** 重连后内容不对看[剪贴板](../clipboard/README.md)，更新提示不对看面板的 `guestDigest`。
