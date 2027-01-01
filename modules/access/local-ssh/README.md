# 本机 Cursor SSH

让 Windows 上的 Cursor 通过 SSH 进入隔离工作区。搬动或增删文件前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **Windows。** [准备脚本](windows/Prepare-Isolated-SSH.ps1)确认守护和 sshd 就绪，[Cursor 启动器](windows/Start-Cursor-Claude-WSL.ps1)启动 sshd、试连后打开 Cursor。`outputs/` 的 [Connect-Isolated-SSH.cmd](../../../outputs/Connect-Isolated-SSH.cmd)、`Prepare-Isolated-SSH.ps1` 和 `Start-Cursor-Claude-WSL.ps1` 是用户 SSH 配置和快捷方式用到的旧路径，不能删。
- **Linux。** [桥接](linux/cursor-isolated-bridge)、[sshd 启动](linux/cursor-isolated-sshd)和 [sshd 配置](linux/cursor-sshd_config)属于 `ssh` 组件，安装位置见[清单](../../../work/rebuild/guest/files.json)。[客户端模板](../../../work/rebuild/host/profile/ssh_config_claude_wsl)随主机恢复包发布，留在原处。
- **出口。** 桥接前只读检查守护，关闭或监视进程失效时拒绝，不自行恢复网络。需要手动处理的状态不自动重开。
- **数据流。** 准备过程的输出只写标准错误，标准输入输出留给 SSH 的二进制流。
- **身份。** 主机密钥首次安装时生成，用户核对指纹后固定。授权列表默认为空，公钥由 `--site-dir` 提供，见[部署说明](../../../work/rebuild/guest/README.md#按使用场景恢复)。不改用户已有的 SSH 配置和密钥。
- **与远程 SSH 共用。** `Run /usr/local/bin/cursor-isolated-sshd` 也是远程 SSH 的启动路径，桥接和授权列表也由它使用。不得让这条路径加载图形、指针或其他未绑定的文件。

在仓库根目录运行：

```sh
python3 -B modules/access/local-ssh/tests/test_local_ssh.py
powershell.exe -NoProfile -ExecutionPolicy Bypass -File modules/access/local-ssh/tests/Test-LocalSsh.ps1
```

前者在 Linux 用普通用户启动临时 sshd，验证未授权拒绝、出口失效时不建立连接。后者用模拟的 WSL 验证准备过程，也能用 Linux 的 `pwsh` 运行。代理重启和 sshd 启动顺序由 `work/tests/Test-ProxyRestart.ps1` 覆盖。这些测试不能证明真实 Cursor 能连上。

**扩大排查。** 摘要不符看[远程 SSH](../../../docs/modules/access/remote-ssh.md)，守护状态不对看[固定出口](../../../docs/modules/egress.md)。
