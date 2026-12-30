# 项目与文件

`Claude-WSL.cmd` 通过 `outputs/Import-to-WSL.ps1` 和 `outputs/Manage-Projects.ps1` 转发参数到 `windows/`。无需新增配置。文件选择和剪贴板由 Windows PowerShell 5.1 的 STA 进程处理。

- `import-files`、`import-folder`、`paste` 写入 `~/Downloads/Imports`，`import-project` 只接收一个目录，写入 `~/projects`，跳过链接和可再生成的依赖目录。同名项目会拒绝导入。可直接向导入脚本传入 `-Path`。
- `export [NAME]` 输出 ZIP 到 Windows 下载目录，脚本支持 `-Destination`。`clean-imports` 确认后删除列出的批次，和文件粘贴共用互斥锁。桌面自动粘贴协议仍由 `claude-clipboard-files` 负责。
- `panel/projects.cjs` 提供面板启动命令白名单和资源管理器处理程序。面板按 `panel/assets.cjs` 的固定清单在原位置组装 `explorer.*`、`transfers.*` 和 `render-transfers.js`，沿用公共按钮和启动逻辑。仅打开 home、Downloads、projects、Desktop，发行版停止时先请求确认。

`linux/` 是随 Windows 程序发布的源码。通过 `outputs/Native-Process.ps1` 以 Claude-WSL 的 claude 用户运行 `/usr/bin/python3 -I -c`，使用标准流传输，不安装到 Linux，导入 Git 仓库时使用 `/usr/bin/git`。不要把这些文件加入 guest 安装清单。

在仓库根目录运行 `node --test work/tests/test-panel.cjs`。Windows 运行 `python -B modules/projects/tests/windows.py`（临时目录和模拟选择器、剪贴板、WSL），Linux 运行 `python3 -B work/tests/test-import.py` 和 `python3 -B work/tests/test-clipboard-files.py`。
