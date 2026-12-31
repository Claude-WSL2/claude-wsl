# 剪贴板会话

在 Windows 和 Xfce 桌面之间同步文本、图片，以及从 Xfce 复制到 Windows 的文件引用。从 Windows 粘贴文件归[文件粘贴](../file-paste/README.md)，两者由同一个启动脚本拉起。`filePaste` 关闭时不同步文件引用，文本和图片照常。

- **Windows。** [启动脚本](../../outputs/Clipboard-Bridge.ps1)联合编译两份源码。[Clipboard-Bridge.cs](../../outputs/Clipboard-Bridge.cs) 的 `Run` 启动桌面，`Pump` 核对版本号并轮询剪贴板，`Attach` 负责重连。[ClipboardContent.cs](windows/ClipboardContent.cs) 的 `Read` 读取图片和文字，`Write` 校验并写入对端内容，不接触进程和日志。
- **Linux。** [剪贴板端](../../work/linux/claude-clipboard-bridge)附着会话、收发消息并持有选区。[内容处理](linux/claude_clipboard_content.py)解码、编码并检查文件列表，安装为 `/usr/local/libexec/claude_clipboard_content.py`，只由剪贴板端加载。
- **会话。** 显示由 [Xfce](../../docs/modules/xfce.md) 的监管进程持有。重连只用会话标识附着到现有显示，不新建显示，并核对网络命名空间和对端用户。
- **断线。** 剪贴板断开后桌面继续运行，旧会话的数据不得进入新会话。连续四次失败后只提示一次。
- **内容。** 数据只走继承的管道，不写日志，不落到公共目录。文件只传相对主目录的路径，由资源管理器粘贴时读取。任一项是链接、特殊文件或在主目录外，整份列表都不传。
- **旧更新器**检查 `CLAUDE_CLIPBOARD_MODE=attach-v1` 和 `--attach`，两个原路径保留真实实现和协议。面板用同一标记判断 Windows 端版本。

在仓库根目录运行：

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File modules/clipboard/tests/Test-ClipboardBridge.ps1
```

它用成对管道模拟，不碰宿主剪贴板。Linux 运行 `python3 -B modules/clipboard/tests/test-content.py`。GTK 收发由 `work/tests/test-xfce-desktop.py` 的 `clipboard` 验证，会话交接由 `work/tests/test-xfce-session.py` 验证，两者都由 `guest-e2e.sh` 在一次性环境运行。这些测试不能证明真实桌面上的同步。

**扩大排查。** 桌面一起退出时看 Xfce，粘贴 Windows 文件出错看文件粘贴。
