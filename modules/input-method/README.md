# Fcitx 5 输入法

`gui` 提供 D-Bus、Fcitx 5、拼音、GTK 3 前端、Qt 设置和 Python GI。`linux/fcitx5-profile`、`linux/fcitx5-config` 安装为 claude 的 `~/.config/fcitx5/{profile,config}`（0600）。默认英文，Ctrl + 空格切换拼音。更新沿用部署器对个人配置的保护。

- 独立窗口先调用 `/usr/local/bin/claude-input-method`，校验网络命名空间，在 `/run/claude-workspace/input-method` 加锁并复用总线及服务，失败返回非零。`claude-input-method-settings` 初始化成功才把参数交给 X11 下的设置工具。
- 启用 Windows 文件选择器时，`claude-native-dialogs` 在 Claude 自己的 D-Bus 会话加载同目录的 `claude-native-input.py`。只复制普通配置到临时目录，核对服务 PID 后使用 Fcitx。服务缺失或未取得名称时沿用共享 XIM。改设置后须完全退出 Claude 再启动。
- `desktop` 依赖 `gui`。`claude-trial-session` 加载 `/usr/local/libexec/claude-xfce-input.sh`，在 Xfce 私有总线上后台启动输入法。仅守护进程使用主配置目录，桌面保留自己的配置。各会话均停用 Wayland 插件与云拼音。

在仓库根目录运行离线测试，不启动桌面。真实 D-Bus 与 Fcitx 回归由一次性 Linux 环境的 `work/tests/test-xfce-desktop.py` 调用 `tests/native.py`。

```sh
bash modules/input-method/tests/settings.sh
bash modules/input-method/tests/shared.sh
bash work/tests/xfce-input.sh
python -B modules/input-method/tests/offline.py
```
