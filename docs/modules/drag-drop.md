# 文件拖放

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [OLE 覆盖窗口](../../outputs/Desktop-Drop.cs)负责命中、格式选择、松手和取消，[Linux 接收端](../../work/linux/claude-desktop-drop)向 Claude 发起一次性 XDND。窗口识别和恢复归桌面窗口，批次和校验归共享文件传输。
- **开关。** 依赖 `filePaste`，见[拖放](../../FEATURES.md#拖放)。保存值和生效值不同属于预期行为。
- **松手才交付。** 悬停不传内容，取消时接收方不得收到任何数据。附件只复制，不移动原件。
- **联网。** 网页链接和远程附件只经隔离工作区的固定出口下载，不从 Windows 直连。
- 两端源码都被旧更新器点名，保留原路径和 `class DesktopDrop`。

离线运行 `powershell.exe -NoProfile -STA -File work/tests/Test-ClipboardFiles.ps1` 和 Linux 的 `python3 -B work/tests/test-clipboard-files.py`。真实交付按[测试指南](../../work/tests/README.md#专项回归原生选图和-explorer-拖入)验证：先用 Ctrl+U 选第一张图，再从完整的 Explorer 拖入第二张，核对松手命中、两份文件的哈希和草稿里的两张缩略图。不发聊天，不上传。拖出要另行取证，未覆盖就写明。
