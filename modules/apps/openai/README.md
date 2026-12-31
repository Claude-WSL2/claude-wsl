# OpenAI 应用

ChatGPT（含 Codex）的隔离入口和配套文件，属于 `apps` 组件。只提供入口，应用本身需另装。搬动或增删文件前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **入口。** [codex-desktop-isolated](linux/codex-desktop-isolated) 由[应用菜单](linux/chatgpt.desktop)、桌面图标和 `codex://` 链接调用。拒绝 root 和其他网络命名空间，参数只接受 `codex://`、`file://` 和绝对路径，再交给共用的 `claude_launch.py`。缺少 `/usr/bin/chatgpt` 时提示后退出，不自动安装。
- **桌面图标。** `icon-trial-codex*.desktop` 经 Xfce 的 `claude-trial-app` 按 `codex-desktop`、`codex-cli` 分派，改动作名要两边同步。Codex 命令行装在用户主目录。
- **软件源。** [chatgpt.sources](linux/chatgpt.sources) 用同目录的密钥核对签名，经固定出口下载。更新只处理已安装的包。
- **Computer Use。** [启动脚本](linux/computer-use-linux-mcp)从指定 `DISPLAY` 的桌面进程读取当前 D-Bus 地址，找不到时沿用继承的环境并在 stderr 说明。
- **个人配置。** `~/.codex/config.toml` 不由部署覆盖。

运行 `python3 -B modules/apps/openai/tests/test_openai.py`（Linux，离线，不启动应用）。启动分派另由一次性环境的 `work/tests/test-xfce-desktop.py` 覆盖。**扩大排查：** 工作区里的挂载和守护套接字看[隔离工作区](../../../docs/modules/workspace.md)。
