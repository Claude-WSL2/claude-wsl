# 原生文件对话框

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [Windows 端](../../outputs/Native-Dialogs.cs)显示打开和另存为，[Linux portal](../../work/linux/claude-native-dialogs)在 Claude 私有的 D-Bus 会话里实现 FileChooser，[portals.conf](../../work/linux/portals.conf)选择后端。文件内容走共享文件传输。
- **会话。** 只服务一个隔离的 Claude Desktop，不注册到其他会话。同目录的 `claude-native-input.py` 归[输入法](../../modules/input-method/README.md)，缺失时回退共享 XIM。
- **指针。** 启用对话框的 `/usr/bin/env CLAUDE_NATIVE_DIALOGS=1` 包装必须仍被[启动](../../FEATURES.md#启动)的图形命令筛选识别。
- **取消和失败**不交付文件，另存为不覆盖未确认的目标。
- 两端源码都被旧更新器点名，保留原路径、`class NativeDialogs` 和 portal 接口名。

离线编译和协议在 Windows 运行 `powershell.exe -NoProfile -STA -File work/tests/Test-ClipboardFiles.ps1`，附件清理保护运行 `python -B work/tests/preview-safety.py`。真实交付按[测试指南](../../work/tests/README.md#专项回归原生选图和-explorer-拖入)在受守护的后台会话验证：Ctrl+U 打开、取消、另存和文件哈希。**扩大排查：** 焦点和窗口识别看桌面窗口，中文输入看输入法。
