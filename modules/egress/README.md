# 固定出口守护

核验公网出口，只在地址正确时按期限放行网络。搬动或增删文件前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **Linux。** [守护](linux/claude-egress-guard)、[状态栏](linux/claude-egress-line)、[工作区防火墙](linux/network.nft)和[网络核验](linux/verify-network.py)属于核心组件，安装位置见[清单](../../work/rebuild/guest/files.json)。
- **Windows 端复核。** [verified-egress.py](../../outputs/verified-egress.py) 由程序更新和订阅读取经标准输入送入 Linux。更新器从自己旁边读取它，远程 SSH 也绑定了它的摘要，所以留在原路径。
- **动作。** `boot` 只加载拒绝规则，`ensure` 和 `resume` 核验后放行，`close` 断网，`set-exit` 更换预期出口，`remove` 在停止发行版前移除规则，`remote-policy` 更新远程桌面规则，`explain` 输出一行中文说明，`status` 输出 JSON。核验失败时退出码非零。
- **新连接。** 应用打开的新连接可能走另一个出口，所以监视进程每轮至少用一条新连接核验，没有新连接通过就不续期。另一个站点沿用旧连接，避免链路较慢时误断网。
- **更换代理。** 启动器更换代理前运行 `close proxy_restarted`。之前联网的会在新代理核验通过后自动恢复，手动断网的保持关闭。
- **失败即关。** 三个检测站点中至少两个返回预期 IP 才放行，任何一个返回其他地址就关闭。内核放行期限 12 秒，由监视进程续期。站点没有应答时不续期，进程停止后自动断网。预期地址无法读取时，任何应答都不算通过。
- **状态归属。** 只有守护写放行规则和 `/run/claude-egress-guard`。预期出口只存在 `/etc/claude-workspace/expected-egress-ip`，用 `set-exit` 修改。其他模块只读 `status` 或调用公开动作。
- **监视进程。** 其他程序按命令行识别它。更换出口后它在原进程里读取新地址并重建检测子进程，不重新执行自己，否则会有一瞬间被当作已停止。
- **恢复。** 用户手动断网后不自动恢复。守护状态不明时按未通过处理。
- **不可绕过。** 新窗口、复用窗口、隔离会话和更新都要核验。`offline` 只附着现有工作区，不打开网络。
- 真实出口地址不进日志、夹具或提交，测试用公共或文档保留地址。改动按网络风险跑全量 CI。

```sh
python3 -B modules/egress/tests/test_egress.py
python3 -B modules/egress/tests/test-status-line.py
bash work/tests/apt-fixture.sh guard   # 需要 Docker，在一次性特权容器里运行
```

第一条不需要 root，用模拟的防火墙运行真实守护，覆盖错误出口、站点失联、手动断网、监视进程停止、路由消失、更换出口、更换代理，以及只有新连接换了出口。第三条使用真实的 nftables 和网络命名空间。

**扩大排查。** 代理侧原因看[代理](../proxy/README.md)，命名空间看[隔离工作区](../workspace/README.md)。
