# 原生文件对话框

Claude Desktop 选附件、选文件夹和保存下载时显示 Windows 对话框。是否启用由[启动设置](../launch/README.md)的 `nativeDialogs` 决定。

- **Windows。** [FileDialogs.cs](windows/FileDialogs.cs) 显示打开、选文件夹和另存为，上传所选文件，并由 `Destination` 校验后写入保存位置。旧入口 [Native-Dialogs.cs](../../outputs/Native-Dialogs.cs) 的 `RunPrepared` 启动隔离的 Claude Desktop，读取 `chooser` 请求并分派，也转发通知和生成状态。两者由 [Get-FileHostSource](../../outputs/Clipboard-Files.ps1) 联合编译。
- **Linux。** [Linux portal](../../work/linux/claude-native-dialogs) 在 Claude 私有的 D-Bus 会话里实现 FileChooser，核对请求进程，等待下载写完。[传输](linux/claude_dialog_transfer.py)解码所选文件、识别已挂载项目并发送下载，安装为 `/usr/local/libexec/claude_dialog_transfer.py`，只由 portal 加载。[portals.conf](linux/portals.conf) 为其他会话选择 GTK 后端。
- **旧更新器**点名 `outputs/Native-Dialogs.cs` 和 `work/linux/claude-native-dialogs`，保留原路径、真实实现、`class NativeDialogs` 和 portal 接口名。
- **会话。** 只服务一个隔离的 Claude Desktop，不注册到其他会话。同目录的 `claude-native-input.py` 归[输入法](../input-method/README.md)，不可用时回退共享 XIM。`preview-notify.py` 和 `preview-attention.py` 是通知功能，不属于本模块。
- **指针。** 启用对话框的 `/usr/bin/env CLAUDE_NATIVE_DIALOGS=1` 包装必须仍被[启动](../../FEATURES.md#启动)的图形命令筛选识别。
- **交付。** 所选文件按[共享文件传输](../../shared/file-transfer/README.md)的批次发布到 `~/Downloads/Imports`，只复制。已挂载项目直接打开。取消和失败不交付文件。另存为先写临时文件，核对长度和哈希，目标在确认后又有改动时拒绝覆盖。

在仓库根目录运行：

```powershell
powershell.exe -NoProfile -STA -File modules/native-dialogs/tests/Test-NativeDialogs.ps1
```

Linux 运行 `python3 -B modules/native-dialogs/tests/test-transfer.py` 和 `python3 -B modules/input-method/tests/offline.py`。`work/tests/Test-ClipboardFiles.ps1` 也会调用 Windows 专项。通知协议在 Windows 运行 `work/tests/Test-PreviewNotify.ps1`，`python -B work/tests/preview-safety.py` 还需要已部署的 Claude-WSL。

离线测试不显示对话框。真实交付按[测试指南](../../work/tests/README.md#专项回归原生选图和-explorer-拖入)在受守护的后台会话验证：Ctrl+U 打开、取消、另存和文件哈希。**扩大排查：** 焦点和窗口识别看[桌面窗口](../desktop/README.md)，中文输入看输入法，批次出错看共享文件传输。
