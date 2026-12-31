# Chrome

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **范围。** [启动命令](../../../work/linux/claude-chrome)、[桌面项](../../../work/linux/claude-chrome.desktop)、[软件源](../../../work/linux/google-chrome.sources)及密钥，属于可选的 `apps` 组件。
- **隔离。** 入口拒绝 root 和其他网络命名空间，强制 X11，经共用的 `claude_launch.py` 启动。只走固定出口。
- **两个快捷入口。** 同一桌面项安装到应用菜单和桌面，文件名不同，保留两个目标。
- 使用独立配置，不改默认浏览器。默认链接仍由[文件打开](../../../modules/open-files/README.md)交给 Firefox。缺少 Chrome 时提示，不自动安装。

没有单独的专项测试。来源和权限运行 `python -B work/rebuild/guest/deploy.py check-sources`。迁移时先补缺少应用、独立配置和两个入口的离线用例。
