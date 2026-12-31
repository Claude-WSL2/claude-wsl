# 远程桌面

让已登录 Tailscale 的设备用 RDP 打开隔离工作区里的 Xfce。搬动或增删文件前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **Linux。** [控制](linux/claude-remote-control)提供 `ensure`、`stop`、`credential` 和 `status`，[会话](linux/claude-remote-session)持有虚拟屏幕和密码，[xrdp 模板](linux/xrdp.ini.template)只监听 WSL 地址。都属于 `desktop` 组件。
- **主机端。** [任务安装](../../../work/rebuild/host/Install-DesktopTasks.ps1)、[管理脚本](../../../work/rebuild/host/programdata/ClaudeWslDesktop/Manage-Desktop.ps1)和[连接模板](../../../work/rebuild/host/templates/WSL-Desktop.rdp.in)按主机恢复包的目录发布，安装器从同级目录复制文件，所以留在 `work/rebuild/host/`。
- **默认关闭。** 新装和升级都不启用。安装器写入两处 `disabled` 标记，登录任务见到标记就退出，由用户用管理脚本启用。
- **权限。** 只有管理入口用 root，桌面、转发和 RDP 进程都降权。密码随机生成，只通过 `Credential` 查看，不写日志。
- **互斥。** 与 [Xfce](../../xfce/README.md) 共用 `desktop-mode.lock`。
- **站点数据。** Tailscale 地址、用户名、证书和私钥只留在本机，模板保留占位符。
- `claude-remote-control` 只随 `desktop` 组件安装，只装 `gui` 时没有它，缺件要提示，不自动增装。

在仓库根目录运行：

```sh
python3 -B modules/access/remote-desktop/tests/test_remote_desktop.py
powershell.exe -NoProfile -ExecutionPolicy Bypass -File modules/access/remote-desktop/tests/Test-DesktopTasks.ps1
```

前者在 Linux 验证桌面互斥、网络命名空间核对，以及桌面未就绪时不开放入口。后者用模拟的计划任务验证安装后保持关闭，也能用 Linux 的 `pwsh` 运行。真实 RDP 传输和[密码检查](tests/vnc-auth.py)由 `work/tests/guest-e2e.sh` 在一次性环境覆盖。证书、Tailscale 入口和断线恢复没有自动测试，需在隔离主机验证并单列结果。安装步骤见[主机恢复](../../../work/rebuild/host/README.md#可选远程桌面)。
