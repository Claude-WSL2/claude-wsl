# 本地测试

请在完整 Git 检出的仓库根目录执行以下命令。

## 桌面集成默认在后台验证

日常测试不移动 Windows 鼠标，不抢焦点或发送宿主按键，不读取或改写系统剪贴板。遇到环境缺失、出口校验失败或后台无法覆盖的场景，直接报告具体原因和未验证项，禁止自动改用前台。需要操作用户桌面时，先说明影响范围并单独征得同意。

在 Windows 的源码检出根目录运行。需要 Python 3.10+、Windows PowerShell 5.1 和已经运行的 `Claude-WSL`，发行版内需有桌面组件（Xtigervnc、xauth、D-Bus、GTK 3 和 Python GI）。工具不会自动安装组件或启动未运行的发行版。

```powershell
python -B work/tests/background-desktop.py
python -B work/tests/background-desktop.py --live --json
```

- 默认用内存中的 Windows OLE 对象生成文本、HTML、图片和虚拟文件，通过标准输入把合成样本送入断网的 Linux 网络命名空间。在独立 X 桌面用 GTK 验证拖放接收、取消、私有剪贴板粘贴和文件对话框协议。禁用 VNC 剪贴板同步，只在内存中检查测试窗口画面。
- `--live` 在以上检查通过后额外启动真实 Claude Desktop。请先按正常流程启用隔离工作区并通过固定出口校验。测试经 `claude-workspace run` 启动，核对网络命名空间和前后出口，失败即停止，禁止回退直连。使用一次性空配置，检查窗口渲染和悬停时的数据请求后取消拖放，不使用日常登录会话，不发送消息。
- `--json` 输出结构化报告。退出码 `0` 表示所选后台检查通过，`1` 表示检查失败，`2` 表示环境不可用或参数错误。报告的 `manual` 始终列出未验证项。资源管理器、浏览器、微信和 QQ 的真实跨窗口拖动，多屏命中、遮挡和光标反馈，Windows 原生对话框外观、宿主剪贴板互通以及已登录聊天中的附件上传，均需单独验证。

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
