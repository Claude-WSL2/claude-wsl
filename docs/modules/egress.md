# 固定出口守护

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [守护](../../work/linux/claude-egress-guard)、[状态栏](../../work/linux/claude-egress-line)、[工作区防火墙](../../work/linux/network.nft)、[网络核验](../../work/linux/verify-network.py)，以及 Windows 端复核用的 [verified-egress.py](../../outputs/verified-egress.py)。
- **失败即关。** 三个检测站点中至少两个返回预期 IP 才放行，任何一个返回其他地址就关闭。内核放行期限 12 秒，由监视进程续期。站点没有应答时不续期，进程停止后自动断网。
- **状态归属。** 只有守护写放行规则和 `/run/claude-egress-guard`。预期出口只存在 `/etc/claude-workspace/expected-egress-ip`，用 `set-exit` 修改。其他模块只读 `status` 或调用公开动作。
- **恢复。** 用户手动断网后不自动恢复。守护状态不明时按未通过处理。
- **不可绕过。** 新窗口、复用窗口、隔离会话和更新都要核验。`offline` 只附着现有工作区，不打开网络。
- 真实出口地址不进日志、夹具或提交，测试用文档保留地址。改动按网络风险跑全量 CI。

```sh
python3 -B work/tests/test-status-line.py
bash work/tests/apt-fixture.sh guard   # 需要 Docker，在一次性特权容器里运行
```

守护用例要包含错误出口、站点失联、手动断网、监视进程停止和路由变化。**扩大排查：** 代理侧原因看[代理](../../modules/proxy/README.md)，命名空间看[隔离工作区](workspace.md)。
