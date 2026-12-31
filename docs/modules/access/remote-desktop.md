# 远程桌面

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **范围。** [Linux 控制](../../../work/linux/claude-remote-control)、[会话](../../../work/linux/claude-remote-session)、[xrdp 模板](../../../work/linux/xrdp.ini.template)，以及主机端的[任务安装](../../../work/rebuild/host/Install-DesktopTasks.ps1)、[管理脚本](../../../work/rebuild/host/programdata/ClaudeWslDesktop/Manage-Desktop.ps1)和[连接模板](../../../work/rebuild/host/templates/WSL-Desktop.rdp.in)。
- **默认关闭。** 新装和升级都不启用。登录任务注册后保持禁用，由用户用管理脚本启用。
- **权限。** 只有管理入口用 root，桌面、转发和 RDP 进程都降权。密码随机生成，只通过 `Credential` 查看，不写日志。
- **互斥。** 与 [Xfce](../../../modules/xfce/README.md) 共用 `desktop-mode.lock`。
- **站点数据。** Tailscale 地址、用户名、证书和私钥只留在本机，模板保留占位符。
- 本机 RDP 桌面已移除。`claude-remote-control` 属于 `desktop` 组件，只装 `gui` 时没有它，缺件要提示，不自动增装。

Linux 传输由 `work/tests/guest-e2e.sh` 在一次性环境覆盖。主机端没有自动测试，证书、互斥、断线和默认关闭需在隔离主机验证并单列结果。安装步骤见[主机恢复](../../../work/rebuild/host/README.md#可选远程桌面)。
