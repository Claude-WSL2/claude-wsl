# 本地测试

请在完整 Git 检出的仓库根目录执行以下命令。

## 桌面集成默认在后台验证

工具不切换日常桌面、不向宿主发送键鼠输入、不读写宿主剪贴板。无法隔离、缺少依赖或验证失败时停止并报告，不会改用日常窗口。需要操作用户桌面时，先说明范围并单独征得同意。

### 真实 WSLg 窗口和资源管理器拖放

调试 Windows 原生文件选择、跨窗口拖放和 WSLg Claude 附件显示时，默认使用独立的 [Anode WSLg 测试工具](https://github.com/ya-hu666/anode-wslg-tests)。首次使用按该仓库说明安装守护任务、配置专用账户和离线测试发行版。测试期间会临时启用 RDP 并阻断外部 3389 端口，结束后恢复系统设置。

先启动日常 Linux 隔离工作区，确认固定 IP 出口校验通过。以下示例假定两个仓库在同一父目录下。在**实际被测的可信 Claude-WSL 检出根目录**用普通 PowerShell 运行。工具读取当前工作区的桥接源码，包括未提交的修改。

```powershell
$env:CLAUDE_WSL_ROOT = (Get-Location).Path
Push-Location -LiteralPath '..\anode-wslg-tests' -ErrorAction Stop
try { python -Bu harness/runner.py } finally { Pop-Location }
```

在 Anode 隐藏子会话内，工具先用 Ctrl+U 打开原生文件选择器选取一张合成 PNG，再从完整的 `explorer.exe` 窗口拖入另一张 PNG。检查松开时是否命中正式覆盖窗口、Linux 收到的两份文件是否分别与源文件的 SHA-256 匹配，以及 Claude 草稿是否显示两张缩略图。

测试 WSL 使用 `networkingMode=none`。默认只经已校验的隔离工作区读取网关模型列表，不提交聊天或上传样本。出口校验失败立即停止，禁止直连。

Explorer 和 OLE 覆盖窗口使用同一 Windows 账户。原生文件选择器、传输用的 `wsl.exe` 和 WSLg 使用专用账户 `CWDesktopTest`。测试仅在临时编译的传输代码中适配进程登录身份。通过结果不涵盖跨账户直接 OLE 拖放、多屏或不同 DPI。需要对照时，可在独立测试仓库中加 `--source folder-view` 单独验证嵌入式文件夹视图，不自动回退。详见[运行边界与故障检查](https://github.com/ya-hu666/anode-wslg-tests/blob/main/harness/README.md)。

### 断网协议检查和双端客户端测试

在 Windows 源码检出根目录运行，使用 Python 3.10+ 和 Windows PowerShell 5.1。无参数默认断网，使用内存 OLE 对象和独立 Linux 桌面验证拖放、悬停取消、私有粘贴及文件选择协议。

```powershell
python -B work/tests/background-desktop.py
python -B work/tests/background-desktop.py --live --json
python -B work/tests/background-desktop.py --chat --target windows
python -B work/tests/background-desktop.py --chat --target linux
```

| 真实客户端测试 | 每个选中客户端的验证范围 | 可能计费的请求上限 |
| --- | --- | --- |
| `--live` | 启动独立窗口，读取网关模型列表。阻止推理，客户端可能显示连接错误 | 0 |
| `--send` | 额外放行一次客户端内置连接探测，最多输出 1 个 token | 1 |
| `--chat` | 连接探测后，在新聊天输入框填写带随机标记的文字，附上合成的蓝色 PNG 并提交，核对网关回复 | 2 |

省略 `--target` 时默认两端顺序运行，先 Linux 后 Windows。任一步失败即停止。只验证某一端时指定 `--target windows` 或 `--target linux`。不会为失败请求自动重发，手工重跑可能再次计费。测试会话可能保留在独立测试资料中。

- **Windows 版使用 Windows 本机网络**，不经过 WSL，不要求 WSL 启动。需要 Windows Claude MSIX 和当前 Python 环境的 `pywin32`。工具创建独立的非交互窗口站和私有桌面，只在其中通过 UI Automation 和私有剪贴板操作测试进程。测试配置位于 `%LOCALAPPDATA%\Claude-WSL-Gateway-Tests\Private`。首次引导选择 Engineering。客户端控件按英文版识别，控件改变时停止。
- **Linux 版仅通过固定出口联网**。先按正常流程启用隔离工作区并通过固定 IP 校验。需要已运行的 `Claude-WSL`、Xtigervnc、xauth、D-Bus、GTK 3、Python GI 和 XTest。经 `claude-workspace run` 启动，验证回环网络命名空间及前后固定出口，禁止直连。使用私有 X 桌面和 `/home/claude/.local/state/claude-wsl-gateway-tests`，关闭 VNC 剪贴板同步。真实聊天测试通过 XDND 拖入图片，其他模式仅测试悬停和取消。新建环境如仍停在工作角色引导页，聊天测试会报告未收到样本。

### 首次配置真实 Gateway

1. 在 Windows Claude 选择[第三方 Gateway](https://claude.com/docs/third-party/claude-desktop/gateway)。工具读取 `%LOCALAPPDATA%\Claude-3p\configLibrary` 中已应用的地址和认证方式，无须打开日常窗口。支持公网 HTTPS 域名、443 端口、Bearer 或 x-api-key 认证。网关需支持 `GET /v1/models`，聊天测试还需要支持图像的 Claude 模型和 `POST /v1/messages`。
2. 在本机交互式 PowerShell 运行 `python -B work/tests/background-desktop.py --configure-gateway`。核对域名后输入专用 Key，勿通过聊天或命令行参数传入。工具用当前 Windows 用户的 DPAPI 加密，保存在 `%LOCALAPPDATA%\Claude-WSL-TestGateway`，绑定所选配置、地址和认证方式。切换配置或轮换密钥后重新运行。测试窗口只持有临时本地凭据，真实 Key 不写入 Linux 配置。
3. 使用 `--live` 检查启动，再按需要选用 `--send` 或 `--chat`。本地测试服务只允许本轮标记和逐字节匹配的 64×64 PNG 出现在同一条用户消息时提交聊天。向网关只发送这两项及必要的模型参数，最多输出 32 个 token，不转发历史、工具定义或其他文件。图片随消息内嵌上传。工具核对真实 OK 回复并转换为客户端事件流，Windows 端还核对聊天页上的标记与回复，Linux 自动判定止于回复已交给客户端。
4. 添加 `--json` 可输出结构化报告。退出码 `0` 表示所选检查通过，`1` 表示检查失败，`2` 表示环境不可用、结果无法确认或参数错误。`manual` 列出 `background-desktop.py` 未覆盖的项目。完整 Explorer 跨窗口拖放按上方的 [WSLg 专项](#真实-wslg-窗口和资源管理器拖放)验证。多屏命中、宿主剪贴板互通、其他文件类型和独立文件上传 API 需另行验证。

## 其他专项测试

```sh
node --test work/tests/test-panel.cjs
node work/tests/test-mihomo.cjs /path/to/mihomo
python3 work/tests/test-import.py
python3 work/tests/test-clipboard-files.py
powershell.exe -NoProfile -STA -File work/tests/Test-ClipboardFiles.ps1
powershell.exe -NoProfile -STA -File work/tests/Test-ClipboardShell.ps1
pwsh -NoProfile -File work/tests/Test-Diagnose.ps1
pwsh -NoProfile -File work/tests/Test-XfceLaunch.ps1
docker run --rm --privileged -v "$PWD:/src:ro" ubuntu:24.04 bash /src/work/tests/guest-e2e.sh
work/tests/setup-resume.sh /path/to/ubuntu-24.04-wsl-amd64.wsl   # 安装中断后的继续和重装，需要 Docker 和 pwsh
```

在 Windows 上另外运行 `powershell.exe -NoProfile -File .\work\tests\Test-ProxyRestart.ps1` 和 `Test-Window.ps1`。GitHub Actions 还会在真实的 Windows 和 WSL 2 上运行 `Test-Windows.ps1`，覆盖安装、面板、隔离、导入、应用安装和更新。它会改动系统，只适合一次性机器。
