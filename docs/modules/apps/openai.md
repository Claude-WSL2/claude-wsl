# OpenAI 应用

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **范围。** [图形入口](../../../work/linux/codex-desktop-isolated)、[桌面项](../../../work/linux/chatgpt.desktop)、[软件源](../../../work/linux/chatgpt.sources)及密钥、[Computer Use 工具](../../../work/linux/computer-use-linux-mcp)和 `icon-trial-codex*.desktop`，都属于 `apps` 组件。原来的 Windows 启动器和 `prepare-openai` 等脚本已移除，不要按旧归属表恢复。
- **隔离。** 入口拒绝 root 和其他网络命名空间，参数只接受 `codex://`、`file://` 和绝对路径。启动经共用的 `claude_launch.py`。
- **缺少应用**时给出明确提示，不自动安装。更新只处理已安装的包。
- `~/.codex/config.toml` 是个人配置，不由部署覆盖。

没有单独的专项测试。来源和权限运行 `python -B work/rebuild/guest/deploy.py check-sources`，启动分派由一次性环境的 `work/tests/test-xfce-desktop.py` 覆盖。迁移时先补包校验、未安装提示和参数拒绝的离线用例。**扩大排查：** 工作区里的挂载和守护套接字看[隔离工作区](../workspace.md)。
