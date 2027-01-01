# 项目与文件

`Claude-WSL.cmd` 通过 `outputs/Import-to-WSL.ps1` 和 `outputs/Manage-Projects.ps1` 转发参数到 `windows/`。无需新增配置。文件选择和剪贴板由 Windows PowerShell 5.1 的 STA 进程处理。

- `import-files`、`import-folder`、`paste` 写入 `~/Downloads/Imports`，`import-project` 只接收一个目录，写入 `~/projects`，跳过链接和可再生成的依赖目录。同名项目会拒绝导入。可直接向导入脚本传入 `-Path`。
- `export [NAME]` 输出 ZIP 到 Windows 下载目录，脚本支持 `-Destination`。`clean-imports` 确认后删除列出的批次，和文件粘贴共用互斥锁。桌面自动粘贴协议仍由 `claude-clipboard-files` 负责。
- `panel/projects.cjs` 提供面板启动命令白名单和资源管理器处理程序。面板按 `panel/assets.cjs` 的固定清单在原位置组装 `explorer.*`、`transfers.*` 和 `render-transfers.js`，沿用公共按钮和启动逻辑。仅打开 home、Downloads、projects、Desktop，发行版停止时先请求确认。

- `windows/Mount-Project.ps1` 在选完目录后立即用 `Get-ProjectPathProblem`、`ProjectDirectory.Pin` 和 `mounts.py check` 检查，说明原因并允许重选。确认共享时会全部重查，并核对目录身份。
- `windows/Preview-Imports.ps1` 是附件管理窗口，列出 `~/Downloads/Imports` 的副本，按文件名、时间和重复筛选。`outputs/Attachments.cmd`、面板的“管理导入附件”和托盘都从兼容入口 `outputs/Preview-Imports.ps1` 打开它。`linux/preview-imports.py` 在断网的命名空间中以 claude 用户清点和删除，通过标准输入接收勾选的 `ids` 和 `confirmed`，返回 `rows` 和 `busy`。Claude 正在运行、没有确认或文件已变化时拒绝删除，链接、硬链接和批次外的文件不处理。

`linux/` 是随 Windows 程序发布的源码。除附件管理直接调用 `wsl.exe` 外，都通过 `outputs/Native-Process.ps1` 以 Claude-WSL 的 claude 用户运行 `/usr/bin/python3 -I -c`，使用标准流传输，不安装到 Linux，导入 Git 仓库时使用 `/usr/bin/git`。不要把这些文件加入 guest 安装清单。

在仓库根目录运行 `node --test work/tests/test-panel.cjs`。Windows 运行 `python -B modules/projects/tests/windows_mounts.py`（模拟选择器和 WSL）和 `python -B modules/projects/tests/windows.py`（临时目录和模拟选择器、剪贴板、WSL），以及 `powershell.exe -NoProfile -STA -File modules/projects/tests/Test-PreviewImports.ps1`（模拟 WSL，不显示窗口），Linux 运行 `python3 -B modules/projects/tests/test-preview-imports.py`、`python3 -B modules/projects/tests/test_mounts.py`、`python3 -B work/tests/test-import.py` 和 `python3 -B work/tests/test-clipboard-files.py`。
