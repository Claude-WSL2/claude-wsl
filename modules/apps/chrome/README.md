# Chrome

可选的 Google Chrome 隔离入口，属于 `apps` 组件，应用本身需另装。搬动或增删文件前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **入口。** [claude-chrome](linux/claude-chrome) 拒绝 root 和其他网络命名空间，强制 X11，再交给共用的 `claude_launch.py`，只走固定出口。缺少 `/usr/bin/google-chrome-stable` 时提示后退出，不自动安装。
- **独立配置。** 使用 `~/.config/google-chrome-claude-workspace`，不读写 Chrome 的默认配置目录。
- **两个快捷入口。** 同一个[桌面项](linux/claude-chrome.desktop)安装到应用菜单和桌面，文件名不同，保留两个目标。
- **默认浏览器。** 归[文件打开](../../open-files/README.md)。`xdg-open` 的网页链接始终交给 Firefox。直接读取 `mimeapps.list` 的桌面程序优先用 Chrome，没装时用 Firefox。终端的 `BROWSER` 由 `modules/workspace/linux/bashrc` 设置，只在 Chrome 已安装时指向本入口。
- **软件源。** [google-chrome.sources](linux/google-chrome.sources) 用同目录的密钥核对签名。更新只处理已安装的包。

运行 `python3 -B modules/apps/chrome/tests/test_chrome.py`（Linux，离线，不启动浏览器）。启动参数另由一次性环境的 `work/tests/test-xfce-desktop.py` 覆盖。
