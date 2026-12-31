# Cursor 与 Devin

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **范围。** [图形入口](../../../work/linux/cursor-desktop-isolated)、[扩展备份](../../../work/linux/cursor-ext-backup)、[Java 语言服务](../../../work/linux/jdtls)、[Windows 启动器](../../../outputs/Start-Cursor-Linux-WSL.ps1)、`cursor-wslg*.desktop`、`devin-desktop.desktop` 和软件源及密钥，Linux 部分属于 `apps` 组件。通过 SSH 连接 Windows Cursor 归[本机 SSH](../../../modules/access/local-ssh/README.md)。
- **一份源码两个目标。** 图形入口同时安装为 Cursor 和 Devin 的命令，按安装名区分应用。保留两份映射和按名分派。
- **会话。** 只在现有的隔离 Xfce 会话里启动，不自行创建桌面。
- **用户数据。** 保留扩展、配置和快照。恢复支持只看计划的 `-n`，默认不带回列表以外的扩展。
- `jdtls` 复用 Cursor 的 Java 扩展，缺少扩展时提示后退出，不另行下载。

没有单独的专项测试。来源和权限运行 `python -B work/rebuild/guest/deploy.py check-sources`。迁移时先补两个安装名、缺少应用和扩展备份的离线用例。**扩大排查：** 启动后没有窗口时看 [Xfce](../../../modules/xfce/README.md)。
