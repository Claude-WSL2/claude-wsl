# 隔离工作区

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [Windows 启动器](../../outputs/Start-Claude-WSL.ps1)、[进程调用](../../outputs/Native-Process.ps1)、[工作区管理器](../../work/linux/workspace-manager)、[登录检查](../../work/linux/workspace-login)，以及 `work/linux/` 下的 DNS、解析、shell、apt、SSH 代理和 `wsl.conf` 配置。`workspace-launch` 的指针筛选归启动设置。
- **顺序。** 先由[固定出口守护](../../modules/egress/README.md)放行，再初始化命名空间，最后启动程序。复用已有窗口也要先核验。
- **隔离。** `claude-work` 里只有回环接口，没有路由，禁用 IPv6。只经 `127.0.0.1:3128` 和本地 DNS 出网。初始化到一半失败时删除命名空间，不留给下次复用。
- **降权。** 应用以 `claude` 运行，清空环境和能力，禁止提权，并遮住 WSL 共享挂载。新增环境变量要逐项放行。
- **离线和停止。** `offline` 不做检查也不打开网络。读取状态不启动已停止的发行版。
- 启动器在远程绑定清单里，`workspace-launch` 是旧更新器点名的裸来源。`resolv.conf` 有两个安装目标，都要保留。

```sh
bash work/tests/test-disk-check.sh
bash work/tests/test-pointer-launch.sh
```

完整验证运行 `bash work/tests/apt-fixture.sh`（需要 Docker），再由 CI 的 `Test-Windows.ps1` 覆盖真实 WSL。**扩大排查：** 图形应用没有窗口看启动设置和桌面窗口。
