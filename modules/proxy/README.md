# Windows 代理

代码还在原路径。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [面板配置](../../panel/config.cjs)校验并保存私有输入，[代理准备](../../runtime/prepare-proxy.cjs)生成 mihomo 配置，[启动器](../../outputs/Start-Claude-WSL.ps1)的 `Initialize-DedicatedProxy` 管理进程，[主机初始化](../../work/rebuild/host/Initialize-ProxyInputs.ps1)导入离线参数。
- **切换。** 先断网，再写入和重启，核验通过后才恢复。任何一步失败都关闭守护并停掉代理，不沿用半套配置。
- **配置。** 所有流量走固定出口，不提供直连规则。出口有歧义或跳过证书检查时拒绝。手动节点和固定 IP 代理只收 IPv4，避免解析时泄漏 DNS。
- **私有文件**在 `runtime/proxy/`，只由面板配置和启动器写入，权限受限。密码只回显占位符，换了服务器或端口须重新输入。
- 只在 WSL 网关地址上监听，只接受 WSL 的来源 IP。端口被其他程序占用时停止，不结束别人的进程。
- 准备脚本和启动器在远程绑定清单里，改动前读[远程 SSH](../../modules/access/remote-ssh/README.md)。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File work/tests/Test-ProxyRestart.ps1
node work/tests/test-mihomo.cjs C:\path\to\mihomo.exe
```

面板保存和校验运行 `node --test work/tests/test-panel.cjs`。**扩大排查：** 出口不放行看[固定出口](../../modules/egress/README.md)。
