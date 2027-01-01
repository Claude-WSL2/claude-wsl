# 远程 SSH 与版本绑定

让另一台已登记的设备经 Tailscale 和受限 SSH 进入隔离工作区。

代码固定在 `work/rebuild/host/programdata/ClaudeWslRemote/`，不搬到 `modules/`，说明也留在这里：

- 主机恢复包按这个目录原样发布，安装器只从自己所在的目录复制脚本，用户按这个路径安装和重新绑定。
- 程序更新不删除旧文件。如果搬走，旧路径会留下一套过期的安装和绑定脚本。

- **范围。** [ClaudeWslRemote](../../../work/rebuild/host/programdata/ClaudeWslRemote/Common.ps1) 目录的安装、初始化、桥接、管理和客户端脚本。安装和重新绑定步骤见[主机恢复](../../../work/rebuild/host/README.md#远程-ssh-的版本绑定与恢复)。
- **绑定。** 安装时记录启动器、代理准备脚本和它们加载的实现的 SHA-256。清单以 `Common.ps1` 和主机恢复说明为准。初始化和桥接都先核对，缺件、路径重定向或摘要不符就保持停用。旧版本的记录只用于重新绑定，旧路径的残留文件不能让它生效。
- **改动被绑定的文件**，或让它们加载新文件前，先让绑定覆盖新的实际依赖，再更新重新绑定流程和测试。不能静默接受新文件，也不能因为迁移自动重新绑定。
- **重新绑定**由用户提供独立核验过的版本摘要，只更新管理脚本和绑定记录，不改设备、任务、服务或防火墙，不启动连接。
- 新装和升级都不主动开启远程服务。设备密钥、地址和主机身份只留在本机。
- **授权。** 每台设备用两把不同的 Ed25519 公钥，分别进入 Windows 入口和工作区。Windows 入口的公钥限定来源地址，防火墙只放行这台设备。登记中途失败会全部撤回，撤销只影响新连接。
- **与本机 SSH 共用。** sshd、桥接和工作区授权列表归[本机 SSH](../../../modules/access/local-ssh/README.md)，这里只增删带 `claude-remote:` 标记的公钥。

在仓库根目录运行，只用合成文件：

```powershell
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File work/tests/Test-RemoteTrust.ps1
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File work/tests/Test-RemoteClients.ps1
```

前者检查版本绑定和重新绑定，后者检查设备登记、拒绝和撤销，也能用 Linux 的 `pwsh` 运行。改清单时另跑 `python -B work/tests/test-host-stage.py`。真实服务、授权和撤销需在隔离主机验证。
