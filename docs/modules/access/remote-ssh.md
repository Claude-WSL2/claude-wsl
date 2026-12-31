# 远程 SSH 与版本绑定

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **范围。** [ClaudeWslRemote](../../../work/rebuild/host/programdata/ClaudeWslRemote/Common.ps1) 目录的安装、初始化、桥接、管理和客户端脚本。安装和重新绑定步骤见[主机恢复](../../../work/rebuild/host/README.md#远程-ssh-的版本绑定与恢复)。
- **绑定。** 安装时记录启动器、代理准备脚本和它们加载的实现的 SHA-256。清单以 `Common.ps1` 和主机恢复说明为准。初始化和桥接都先核对，缺件、路径重定向或摘要不符就保持停用。
- **改动被绑定的文件**，或让它们加载新文件前，先让绑定覆盖新的实际依赖，再更新重新绑定流程和测试。不能静默接受新文件，也不能因为迁移自动重新绑定。
- **重新绑定**由用户提供独立核验过的版本摘要，只更新管理脚本和绑定记录，不改设备、任务、服务或防火墙，不启动连接。
- 新装和升级都不主动开启远程服务。设备密钥、地址和主机身份只留在本机。

运行 `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File work/tests/Test-RemoteTrust.ps1`，只用合成文件。改清单时另跑 `python -B work/tests/test-host-stage.py`。真实服务、授权和撤销需在隔离主机验证。
