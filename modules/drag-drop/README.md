# 文件拖放

把资源管理器的文件，或其他应用的图片、文字和链接拖进 Claude Desktop 独立窗口。是否启用由[启动设置](../launch/README.md)的 `dragDrop` 决定，并依赖 `filePaste`。保存值和生效值不同属于预期行为，见[拖放](../../FEATURES.md#拖放)。

- **Windows。** 旧入口 [Desktop-Drop.cs](../../outputs/Desktop-Drop.cs) 的 `Surface` 负责命中、悬停提示、松手和取消，`Transfer` 发送指针位置并启动交付。[DropData.cs](windows/DropData.cs) 选择格式，读取图片、文字、链接和虚拟文件，释放时删除暂存。两者由 [Get-FileHostSource](../../outputs/Clipboard-Files.ps1) 联合编译。
- **Linux。** [接收端](../../work/linux/claude-desktop-drop)的 `Drop` 核对唯一的 Claude 窗口，发起一次性 XDND。[内容检查](linux/claude_drop_content.py)过滤富文本和链接、预测文件名并下载附件，安装为 `/usr/local/libexec/claude_drop_content.py`，只由接收端加载。测试网关也经接收端使用 `https_target`。
- **旧更新器**点名 `outputs/Desktop-Drop.cs` 和 `work/linux/claude-desktop-drop`，保留原路径、真实实现和 `class DesktopDrop`。
- **松手才交付。** 本地文件悬停时只传文件名和指针位置，其他来源不读取内容。取消时接收方不得收到任何数据。附件只复制，不移动原件。
- **联网。** 只有按住 Ctrl 松开链接才下载，且只经隔离工作区的固定出口，不跟随跳转，不从 Windows 直连。
- **边界。** 窗口识别和恢复归[桌面窗口](../desktop/README.md)，批次、哈希和发布归[共享文件传输](../../shared/file-transfer/README.md)。

在仓库根目录运行：

```powershell
powershell.exe -NoProfile -STA -File work/tests/Test-ClipboardFiles.ps1
```

Linux 运行 `python3 -B modules/drag-drop/tests/test-drop.py`。XDND 收发由 `work/tests/test-xfce-desktop.py` 的 `desktop_drop` 在一次性图形环境验证。`Test-ClipboardFiles.ps1` 的 `TestDropFormats` 同时为后台会话生成样本，留在公共测试目录。

离线测试不能证明真实松手交付。真实交付按[测试指南](../../work/tests/README.md#专项回归原生选图和-explorer-拖入)验证：先用 Ctrl+U 选第一张图，再从完整的 Explorer 拖入第二张，核对松手命中、两份文件的哈希和草稿里的两张缩略图。不发聊天，不上传。拖出要另行取证，未覆盖就写明。

**扩大排查。** 没有命中窗口看桌面窗口，文件内容或发布出错看共享文件传输，开关不生效看启动设置。
