# Claude Code 与登录

从仓库根目录看，实现都在 `modules/claude-code/linux/`，由[部署清单](../../work/rebuild/guest/files.json)安装，属于基础组件。Windows 入口仍是 `Claude-WSL.cmd` 的 code、login 和 `outputs/Start-Claude-WSL.ps1`。

- **范围。** [启动命令](linux/claude-code)安装为 `/usr/local/bin/claude-code`，[安装脚本](linux/install-claude.sh)安装为 `/usr/local/bin/claude-install-user`。[默认设置](linux/settings.json)装到 `~/.claude/settings.json`。[协作说明](linux/claude-code-collaboration.md)同时安装为 `~/.claude/CLAUDE.md` 和 `~/.codex/AGENTS.md`，后者属于 `apps` 组件，保留两个目标。`claude-cli` 链接归[文件打开](../open-files/README.md)。
- **参数。** `claude-code [项目] [参数]` 只接受 `~/projects` 下的项目名，其余参数原样传递，不拼接命令字符串。在终端里不带参数时列出项目供选择，最近修改的在前。项目不存在时列出现有项目并返回 1，其余退出码来自 Claude Code。
- **安装。** 只以工作区用户运行，经固定出口下载官方安装程序，并让它使用 `/usr/local/bin/claude-retry-curl` 续传。下载失败时返回非零，旧 CLI 保持可用。
- **用户配置。** 更新不覆盖用户改过的设置，唯一例外是给自带状态栏补 `refreshInterval`，每版只补一次，由[部署器](../../work/rebuild/guest/deploy.py)的 `with_refresh` 完成。账号和会话记录由 Claude Code 自己保存，不进日志或仓库。
- 只安装基础组件时也要能进入终端并登录。

在仓库根目录运行离线测试，不下载，也不改动用户目录。

```sh
bash modules/claude-code/tests/launch.sh
python3 -B modules/claude-code/tests/test_settings.py
python3 -B work/tests/test-status-line.py
```

最后一条另外检查状态栏的出口提示。部署后的参数和配置保留用例在 `work/tests/guest-e2e.sh`，只在一次性 Linux 环境运行。**扩大排查：** 安装失败看[应用维护](../../docs/modules/app-maintenance.md)，状态栏的出口提示看[固定出口](../../docs/modules/egress.md)。
