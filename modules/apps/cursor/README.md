# Cursor 与 Devin

在隔离 Xfce 桌面里运行 Linux 版 Cursor 和 Devin 的入口与配套工具，Linux 部分属于 `apps` 组件，应用本身需另装。Windows 版 Cursor 通过 SSH 接入归[本机 SSH](../../../docs/modules/access/local-ssh.md)。搬动或增删文件前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **一份源码两个目标。** [cursor-desktop-isolated](linux/cursor-desktop-isolated) 同时安装为 `/usr/local/bin/cursor-desktop-isolated` 和 `~/.local/bin/devin-desktop-isolated`，按安装名区分应用、链接协议和配置目录。保留两份映射。Devin 的程序路径带版本号，升级时与[桌面项](linux/devin-desktop.desktop)一起改。
- **启动顺序。** 核对网络命名空间和参数，应用没有安装时提示并返回 1。再查找唯一的 Xfce 会话，没有则返回 20，`--check-desktop` 只做这一步。应用已在 Xfce 外运行返回 21，正在启动返回 22。入口不自行创建桌面。
- **Windows 启动器。** `outputs/Start-Cursor-Linux-WSL.ps1` 是稳定入口，转到[模块实现](windows/Start-Cursor-Linux-WSL.ps1)。收到 20 时打开 Xfce 并等待。这一步调用 `$PSHOME\pwsh.exe`，所以需用 PowerShell 7 运行。日志写在 `outputs/`。
- **扩展备份。** [cursor-ext-backup](linux/cursor-ext-backup) 的 `restore -n` 只显示计划。默认只恢复仍在列表里的扩展，`--all` 才带回其余扩展。保留用户的扩展、配置和快照。
- **Java 语言服务。** [jdtls](linux/jdtls) 复用 Cursor 的 Java 扩展，缺少时提示后返回 127，不另行下载。
- **软件源。** [cursor.sources](linux/cursor.sources) 用同目录的密钥核对签名。

在仓库根目录运行，均离线，不启动应用。第二条需要 PowerShell 7。

```sh
python3 -B modules/apps/cursor/tests/test_cursor.py
pwsh -NoProfile -File modules/apps/cursor/tests/Test-CursorLaunch.ps1
```

第二条不覆盖收到 20 后打开 Xfce 的分支。**扩大排查：** 启动后没有窗口时看 [Xfce](../../../docs/modules/xfce.md)。
