# Claude Code 与登录

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [启动命令](../../work/linux/claude-code)、[安装脚本](../../work/linux/install-claude.sh)、[默认设置](../../work/linux/settings.json)和[协作说明](../../work/linux/claude-code-collaboration.md)。协作说明同时安装为 `~/.claude/CLAUDE.md` 和 `~/.codex/AGENTS.md`，保留两个目标。`claude-cli` 链接归[文件打开](../../modules/open-files/README.md)。
- **参数。** `claude-code [项目] [参数]` 只接受 `~/projects` 下的项目名，其余参数原样传递，不拼接命令字符串。
- **用户配置。** 更新不覆盖用户改过的设置，唯一例外是给自带状态栏补 `refreshInterval`，每版只补一次。账号和会话记录不进日志或仓库。
- 只安装基础组件时也要能进入终端并登录。旧 CLI 保持可用。

运行 `python3 -B work/tests/test-status-line.py`。参数用例在 `work/tests/guest-e2e.sh`，只在一次性 Linux 环境运行。**扩大排查：** 安装失败看[应用维护](../../modules/app-maintenance/README.md)，状态栏的出口提示看[固定出口](egress.md)。
