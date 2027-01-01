# 隔离工作区

在没有路由的网络命名空间里运行所有应用，只留固定出口这一条路。搬动或增删文件前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **Linux。** [管理器](linux/workspace-manager)、[登录检查](linux/workspace-login)，以及 [DNS](linux/dnscrypt-proxy.toml)、[解析](linux/resolv.conf)、[shell](linux/profile.sh)、[apt](linux/apt-proxy.conf)、[SSH 代理](linux/ssh-proxy.conf)和 [WSL](linux/wsl.conf) 配置都属于核心组件，安装位置见[清单](../../work/rebuild/guest/files.json)。`resolv.conf` 有两个安装目标，都要保留。
- **Windows。** [启动器](../../outputs/Start-Claude-WSL.ps1)和[进程调用](../../outputs/Native-Process.ps1)留在原路径。启动器是公开入口，也在远程 SSH 的绑定清单里。[workspace-launch](../../work/linux/workspace-launch) 是旧更新器点名的文件，同样不搬，其中的指针筛选归[启动设置](../launch/README.md)。
- **顺序。** 先由[固定出口守护](../egress/README.md)放行，再初始化命名空间，最后启动程序。复用已有窗口也要先核验。守护拒绝时不创建命名空间、不启动转发，也不启动程序。
- **隔离。** `claude-work` 里只有回环接口，没有路由，禁用 IPv6。只经 `127.0.0.1:3128` 和本地 DNS 出网。初始化到一半失败时删除命名空间，不留给下次复用。发现多余的接口、路由或缺少防火墙时拒绝启动。
- **降权。** 应用以 `claude` 运行，清空环境和能力，禁止提权，并遮住 WSL 共享挂载。新增环境变量要逐项放行。
- **磁盘空间。** `outputs/Disk-Space.ps1` 在启动前检查 Windows 剩余空间，管理器的 `check_disk` 检查 Linux 能否写入，写不进返回 80。
- **自检和 Node。** `work/linux/verify-desktop-isolation.py` 安装为 `claude-verify-desktop`，核对图形应用也在隔离环境里。`work/linux/claude-node` 由 `profile.sh` 放进 PATH，只隐藏 Node 的代理警告。
- **离线和停止。** `offline` 只附着已有的工作区，不做检查，不启动转发，也不打开网络。读取状态不启动已停止的发行版。

```sh
python3 -B modules/workspace/tests/test_workspace.py
bash modules/workspace/tests/test-disk-check.sh
bash work/tests/apt-fixture.sh   # 需要 Docker
```

第一条不需要 root，用模拟的守护和系统命令运行真实管理器，检查拒绝和失败时什么都没有启动。第三条使用真实的命名空间。真实 WSL 由 CI 的 `Test-Windows.ps1` 覆盖。

**扩大排查。** 图形应用没有窗口看[启动设置](../launch/README.md)，代理和出口看[代理](../proxy/README.md)与[固定出口守护](../egress/README.md)。
