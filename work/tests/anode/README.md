# 用 Anode 验证真实 WSLg 桌面

在已部署的 Windows 主机上，从源码根目录运行以下命令。首条不发推理请求，第二条最多转发一次客户端内置连接探测，可能计费。两者都不向网关提交图片或聊天。

```powershell
python -B work/tests/background-desktop.py --live --target linux --json
python -B work/tests/background-desktop.py --send --target linux
```

## 首次部署

1. 准备支持 RDP 子会话的 Windows 专业版、Windows PowerShell 5.1、Python 3.10+、Pillow、WSL2 和 WSLg。日常工作区需要已经运行并通过固定出口验证。按项目 README 配置专用 Gateway 凭据。镜像生成器针对 x86-64 Ubuntu 24.04、Python 3.12 和已安装的 Claude Desktop。预留约 7 GB 临时空间。
2. 从 [Anode v0.11.5](https://github.com/skulitom/Anode/releases/tag/v0.11.5) 获取 Windows x64 归档，用 `gh attestation verify anode-windows-x64.zip --repo skulitom/Anode --source-ref refs/tags/v0.11.5` 校验后，将 anode.exe 和 LICENSE 放入 `%LOCALAPPDATA%\Claude-WSL-Anode`。入口核对固定的可执行文件 SHA-256。先用 `anode doctor` 检查子会话支持。当前流程要求子会话已允许、RDP 关闭、默认端口 3389 空闲、TermService 和 UmRdpService 已运行。其他策略下停止并报告。
3. 仅首次运行 `python -B work/tests/anode/runner.py --provision`，在 UAC 中确认本机管理员脚本。不要从提权终端运行整个测试。工具从已安装的系统文件生成最小镜像，不导出日常主目录。新用户首次引导选择 Engineering。遇到已有同名用户、配置冲突或未知页面时停止，禁止删除日常发行版。已部署用户直接使用上面的测试入口。不要重复导入。
4. 测试专用标准账户为 `CWDesktopTest`。随机口令以用户级 DPAPI 保护，保存在本机状态目录的 test-logon.xml，account.sid 用于识别账户和启用默认路由。请勿提交、复制或单独删除这些文件。测试系统存放在 `C:\Users\CWDesktopTest\AppData\Local\Claude-WSL-Test-Distro`。它在独立用户下注册为 `Claude-WSL`，使正式桥接程序可直接工作。日常用户下的同名发行版和 Claude-WSL-Test 均不作为测试目标。每轮同步桥接代码，客户端二进制保留部署时版本。

## 每次运行

- 每轮需要 UAC 确认。守护脚本先添加所有配置文件的 TCP 和 UDP 3389 入站阻断，再临时启用防火墙配置、远程桌面和测试账户。期间其他网络服务可能受防火墙影响。退出或控制器消失后禁用账户、关闭 RDP、恢复配置，最长 20 分钟。若监听未关闭，保留阻断并报告。发生断电或强制结束管理员进程时，请检查账户状态、3389、临时 CW-Anode 规则及防火墙配置后再运行。
- Anode 创建隐藏的交互子会话，宿主用户仅负责编排。测试账户运行 WSLg、Claude 和 Windows 桥接程序。操作前检查会话号、指针保护、隐藏状态与目标窗口。仅在子会话内发送键鼠事件，通过 Windows UI Automation 填写文件名并调用打开按钮，不读写日常剪贴板。Anode 本身共享宿主用户资源，不具有虚拟机级安全隔离。请只用受信任的脚本和合成样本。
- 测试 WSL 禁用网络、Windows 挂载与互操作。真实模型列表和可选的一次探测由日常 Linux 隔离工作区代发，前后核对固定出口，运行中持续检查。只通过管道交换允许的内容，测试用户不持有真实 API Key。任一检查失败立即停止，不回退直连、前台或旧桌面。默认模式屏蔽推理，界面可能出现网关警告。
- 用 Claude 上传快捷键 Ctrl+U 调用 Windows 原生打开窗口，再从同一测试账户的独立 WinForms 窗口拖入第二张图片。脚本核对正式 OLE 目标、Copy、两份 SHA-256 和两张缩略图，并移除测试草稿。当前验证针对 1440×900、Claude Desktop 20.3155.2、中文或英文文件对话框。UI 变化可能导致无法验证。
- 已实测同账户 OLE 跨窗口传输。Anode 宿主账户的资源管理器跨身份拖入测试账户未成功。微信、QQ、多屏、另存为和外部文件上传 API 均不在此检查内。真实聊天与图片提交仍由专门的 `--chat` 流程验证，不作为本次桌面测试的通过依据。
