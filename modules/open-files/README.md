# 浏览器与文件打开

从仓库根目录看，`work/linux/claude-browser`、`claude-files`、`claude-open-file` 保留旧更新器要求的裸来源，在原入口校验网络命名空间。Xfce 继续交给桌面会话的 `claude_trial_launch.py`。普通启动从 `/usr/local/libexec` 加载本模块的两个 Bash 片段和 `claude_open_files.py`，依赖现有工作区配置、输入法和 X11。片段由入口加载，不能单独启动。

- `xdg-open` 转给 `claude-open-file [--check] 目标…`。检查模式只输出命令数组。HTTP(S) 走 Firefox，claude 和 codex 链接走各自的桌面入口。仅接受本地文件 URI，按目录或 `file` 检出的 MIME 类型选择 Thunar 或查看器。未知协议、类型或隔离检查失败时停止。
- `gui` 提供 Firefox 偏好、mpv 配置、MIME 默认值、Firefox 和 Thunar 桌面项、D-Bus FileManager1 和注册命令。Claude Code 的 claude-cli 链接由独立桌面项处理。共享关联引用的 `claude-local-viewer.desktop` 仍由 `work/linux/` 提供，可选的 `claude-chrome.desktop` 由 [Chrome](../apps/chrome/README.md) 提供。桌面默认关联与显式调用 xdg-open 的分派各自生效。
- [部署清单](../../work/rebuild/guest/files.json) 定义目标和权限。保留 `work/linux/` 下未列为安装目标的浏览器验证和关闭脚本。更新 Linux 环境时需连同入口和辅助文件一起部署。

在仓库根目录运行 `python -B modules/open-files/tests/test_open_files.py` 和 `bash modules/open-files/tests/launch.sh`。两者均离线，不启动应用。完整桌面回归由 `work/tests/guest-e2e.sh` 在一次性 Linux 环境运行。
