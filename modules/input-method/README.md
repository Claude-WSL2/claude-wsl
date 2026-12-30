# 输入法设置

`linux/claude-input-method-settings` 随 `gui` 组件安装到 `/usr/local/bin/claude-input-method-settings`。它先调用 [claude-input-method](../../work/linux/claude-input-method) 初始化输入法，成功后在专用运行目录中通过 X11 打开 Fcitx 5 设置，并原样传递参数。

在仓库根目录运行 `bash modules/input-method/tests/settings.sh`。测试用替身代替初始化脚本和配置工具，无需图形会话。
