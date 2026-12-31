# 本机 Cursor SSH

代码还在原路径。搬动前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **范围。** [连接入口](../../../outputs/Connect-Isolated-SSH.cmd)、[准备脚本](../../../outputs/Prepare-Isolated-SSH.ps1)、[Cursor 启动器](../../../outputs/Start-Cursor-Claude-WSL.ps1)、[桥接](../../../work/linux/cursor-isolated-bridge)、[sshd 启动](../../../work/linux/cursor-isolated-sshd)、[sshd 配置](../../../work/linux/cursor-sshd_config)和[客户端模板](../../../work/rebuild/host/profile/ssh_config_claude_wsl)。Linux 部分属于 `ssh` 组件。
- **出口。** 桥接前只读检查守护，关闭或监视进程失效时拒绝，不自行恢复网络。需要手动处理的状态不自动重开。
- **数据流。** 准备过程的输出只写标准错误，标准输入输出留给 SSH 的二进制流。
- **身份。** 主机密钥首次安装时生成，用户核对指纹后固定。授权列表默认为空，公钥由 `--site-dir` 提供，见[部署说明](../../../work/rebuild/guest/README.md#按使用场景恢复)。不改用户已有的 SSH 配置和密钥。
- `Run /usr/local/bin/cursor-isolated-sshd` 也是远程 SSH 的启动路径，不得让它加载图形、指针或其他未绑定的文件。

代理重启和 sshd 启动顺序运行 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File work/tests/Test-ProxyRestart.ps1`。未授权拒绝和出口失效需要另补用例。**扩大排查：** 摘要不符看[远程 SSH](../../../modules/access/remote-ssh/README.md)。
