# Windows 代理

校验私有代理设置，生成 mihomo 配置，并受控地启动、切换和停止专用代理。搬动或增删文件前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **设置。** [面板配置](panel/config.cjs)读取、校验并整体替换私有输入，旧入口是 `panel/config.cjs`。密码只回显占位符，换了服务器或端口须重新输入。
- **配置。** [代理准备](windows/prepare-proxy.cjs)生成 mihomo 配置，旧入口 `runtime/prepare-proxy.cjs` 供启动器、安装器和离线工具调用。参数是网关、来源 IP 和物理网卡，`--check-inputs <目录>` 只校验不写入，`--print` 只输出。所有流量走固定出口，不提供直连规则。出口有歧义或跳过证书检查时拒绝。手动节点和固定 IP 代理只收 IPv4，避免解析时泄漏 DNS。
- **进程。** [Proxy.ps1](windows/Proxy.ps1) 由[启动器](../../outputs/Start-Claude-WSL.ps1)点源。`Open-ProxyLock` 串行化启动，`Initialize-DedicatedProxy` 复用或重启代理，`Stop-DedicatedProxy` 停止它。设置 `$taskWarmUp` 表示刚启动，还在找可用节点。
- **切换。** 启动器更换或重新启动代理前先让守护断网，断不了就不启动新代理，核验通过才恢复。面板先断网，再写入和重启，核验通过后才恢复。启动器里任何一步失败都关闭守护并停掉代理，守护没有应答时也照样停掉代理，不沿用半套配置。
- **状态。** 私有文件在 `runtime/proxy/`，只由面板配置、代理准备和启动器写入，权限受限。`applied-config.json` 只记录启动器亲自启动并确认监听的配置。
- 只在 WSL 网关地址上监听，只接受 WSL 的来源 IP。端口被其他程序占用时停止，不结束别人的进程。
- [主机初始化](../../work/rebuild/host/Initialize-ProxyInputs.ps1)随主机恢复包发布，留在原处。
- **远程绑定。** 启动器、`Proxy.ps1`、代理准备和它们加载的文件都在清单里，改动前读[远程 SSH](../../docs/modules/access/remote-ssh.md)。`Proxy.ps1` 不得再加载其他脚本。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File modules/proxy/tests/Test-ProxyRestart.ps1
node work/tests/test-mihomo.cjs C:\path\to\mihomo.exe
```

前者用替身程序验证并发冷启动、复用、切换和各种失败后的断网。面板保存和校验运行 `node --test work/tests/test-panel.cjs`。

**扩大排查。** 线路选择看[订阅](../subscriptions/README.md)，出口不放行看[固定出口](../egress/README.md)。
