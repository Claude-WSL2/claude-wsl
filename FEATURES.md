# 功能索引

路径相对检出根目录。先查符号和调用点，跨端问题再沿依赖追踪。下列 Node 命令按名称筛选，仍会加载整个面板测试文件。

## 公告

[公告模块](modules/announcements/README.md) 的 `readNotes` 合并 [历史记录](panel/updates.json) 和 [独立公告](panel/updates/)，按日期、文件名倒序排列。[面板服务](panel/server.cjs) 的 GET `/api/updates` 调用 `announcements.read()`，按本安装目录的 `runtime/update-notes-read` 查找首个未读键。[公告页面脚本](modules/announcements/panel/view.js) 的 `openIssue` 自动展示 `firstUnread`，POST `/api/updates-read` 只接受当前快照 id，过期请求不会覆盖回执。

在 `panel/updates/` 新增一个 `YYYY-MM-DD-HHmmss-topic.json` 对象，24 小时制，主题用小写英文、数字和连字符。保留所有历史，安装器动态枚举，无需逐条改清单。`date` 与文件日期一致，`items` 至少一项，用中文填写 `title`、`summary`、`detail`，说明实际变化、用法和限制。`icon` 选 files、desktop、weather、network 或 news，试用项加 `"trial": true`。

独立测试用 `node --test modules/announcements/tests/announcements.test.cjs modules/announcements/tests/api.test.cjs`，接口和公告规范用 `node --test --test-name-pattern=announcement work/tests/test-panel.cjs`。检查 PR 历史时先把环境变量 `PANEL_NOTES_BASE` 设为基线提交。

## 启动

[设置按钮](modules/launch/panel/launch-button.html) 打开[启动设置](modules/launch/panel/launch.html)。[交互脚本](modules/launch/panel/launch.js) 的 `fillLaunch` 和 `launchSave` 经[服务](panel/server.cjs) GET/POST `/api/launch` 读写。[兼容入口](panel/launch.cjs) 定位配置文件，[偏好模块](modules/launch/panel/launch.cjs) 的 `save` 只保存校验过的字段到本安装的 `runtime/launch.json`。`read` 从保存值（缺失或损坏用默认值）依次应用环境变量和临时选项，返回 `effective`。[Get-LaunchPlan](outputs/Launch.ps1) 按命令选择适用项。完全退出应用再启动验证。

`pointerSize` 为 1–9999 或 auto。手动值可由 Windows 的 `XCURSOR_SIZE` 覆盖，自动值由 [Get-LaunchPointerSize](modules/launch/windows/Wslg-Pointer.ps1) 根据 Windows 和 WSLg 缩放换算。[启动器](outputs/Start-Claude-WSL.ps1) 通过 WSLENV 传递 `CLAUDE_WSLG_POINTER/u` 并恢复环境。[workspace-manager](modules/workspace/linux/workspace-manager) 优先取已有 `XCURSOR_SIZE`，清空环境、降权后由 [workspace-launch](work/linux/workspace-launch) 调用 [uses_wslg_pointer](modules/launch/linux/wslg-pointer) 识别图形命令及原生对话框的 `/usr/bin/env CLAUDE_NATIVE_DIALOGS=1` 包装，再导出合法尺寸。普通 shell 和 Xfce 不沿用该设置。

- [模块说明和三端离线交接测试](modules/launch/README.md)
- 旧入口 [Preview.cmd](outputs/Preview.cmd) 的参数由 [Start-Preview.ps1](outputs/Start-Preview.ps1) 换成临时选项，测试为 `modules/launch/tests/Test-PreviewEntry.ps1`
- 面板运行 `node --test --test-name-pattern="launch preferences" work/tests/test-panel.cjs`
- Windows 运行 `powershell.exe -NoProfile -File work/tests/Test-WslgPointer.ps1`
- Bash 运行 `bash work/tests/test-pointer-launch.sh`，仅验证筛选逻辑

## 独立 Claude 窗口

[面板](panel/system.cjs) → [Start-App](outputs/Start-App.ps1) → [启动器](outputs/Start-Claude-WSL.ps1)。固定出口通过后，按[启动](#启动)计划的 `RestoreWindow` 调用 [DesktopDrop.BeginLaunch](outputs/Desktop-Drop.cs)，由 [DesktopWindow](modules/desktop/windows/DesktopWindow.cs) 识别 WSLg 客户端、抑制重复启动或恢复窗口。[托盘](modules/tray/windows/PreviewShell.cs) 用同一模块列出和恢复窗口。[模块说明与离线测试](modules/desktop/README.md)。

## 拖放

先看[启动](#启动)的偏好读写。页面关闭 `filePaste` 时仅禁用拖放控件，保留 `saved.dragDrop`。[read](modules/launch/panel/launch.cjs) 最后执行 `effective.dragDrop &&= effective.filePaste`，所以重新开启粘贴能恢复原选择。启动计划还限定 Claude Desktop，[启动器](outputs/Start-Claude-WSL.ps1) 检查 Linux 接收脚本可读才给 [Start-FilePasteHost](outputs/Clipboard-Files.ps1) 开启拖放。

`node --test --test-name-pattern="launch preferences|launch dialog" work/tests/test-panel.cjs` 验证保存与生效值。启动计划复用上面的 Windows 测试。

仅在交付异常时继续查 [OLE 覆盖窗口](outputs/Desktop-Drop.cs)、[格式读取](modules/drag-drop/windows/DropData.cs)、[共享文件传输](shared/file-transfer/README.md)、[Linux 分派](work/linux/claude-clipboard-files)、[拖放接收](work/linux/claude-desktop-drop) 和[内容检查](modules/drag-drop/linux/claude_drop_content.py)。边界和测试见[模块说明](modules/drag-drop/README.md)。开关测试不能证明真实松手交付。

## 文件粘贴

[PasteHost](modules/file-paste/windows/PasteHost.cs) 识别窗口、快捷键和剪切，[终端交付](modules/file-paste/linux/claude_terminal_paste.py)把路径写入已核对的提示符。入口、边界和测试见[模块说明](modules/file-paste/README.md)。

## 原生文件对话框

[Windows 对话框](modules/native-dialogs/windows/FileDialogs.cs)打开和保存文件，[启动与分派](outputs/Native-Dialogs.cs)连接 [Linux portal](work/linux/claude-native-dialogs)，[Linux 传输](modules/native-dialogs/linux/claude_dialog_transfer.py)收发内容。边界和测试见[模块说明](modules/native-dialogs/README.md)。

## 文件传输

[Windows 宿主](outputs/Clipboard-Files.ps1) 的 `Get-FileHostSource` 联合编译[隔离进程适配](outputs/Clipboard-Files.cs)、[文件粘贴](modules/file-paste/README.md)和 [Batch](shared/file-transfer/windows/Batch.cs)。[Linux 入口](work/linux/claude-clipboard-files) 选择目标，[共享接收器](shared/file-transfer/linux/claude_file_transfer.py) 负责暂存、校验与发布。原生选图也使用同一批次格式。接口和离线测试见[共享层说明](shared/file-transfer/README.md)。

## 其他入口

| 功能 | 入口及依赖 |
| --- | --- |
| Windows x64 完整包 | [离线制包与验证](work/tests/bootstrap.md)、[依赖锁](outputs/bootstrap.json)、[本地安装](modules/setup/windows/Prerequisites.ps1)（[入口](outputs/Assist.ps1)） |
| 命令、安装、程序更新 | [命令分派](Claude-WSL.cmd) → [安装](outputs/Setup.ps1)、[更新](outputs/Update-Project.ps1) 和 [程序清单](outputs/program-files.list)。[更新模块](modules/program-update/README.md)含面板接口、页面和升级测试。[安装模块](modules/setup/README.md)含[环境检查](modules/setup/windows/Checks.ps1)、[安装和续装](modules/setup/windows/Install.ps1)、[备份](modules/setup/windows/Backup.ps1)、[卸载](modules/setup/windows/Uninstall.ps1)和[旧副本清理](modules/setup/windows/OldVersions.ps1) |
| 安装下载 | [模块与测试](modules/download/README.md)：[兼容入口](outputs/Download.ps1) → [镜像下载与临时代理](modules/download/windows/Download.ps1) → [线路生成](modules/download/windows/Download-Proxy.cjs) |
| 本机开发端口转发 | [forward](modules/forward/README.md) · [Windows 入口](outputs/Forward-Port.cjs) → [转发器](modules/forward/windows/Forward-Port.cjs) → [Linux 桥接](modules/forward/linux/claude-port-bridge) |
| 面板与代理 | [页面](panel/index.html) → [资源清单](panel/assets.cjs) → [本地 API](panel/server.cjs) → [代理模块](modules/proxy/README.md)（[配置](modules/proxy/panel/config.cjs)、[订阅](modules/subscriptions/README.md)、[代理准备](modules/proxy/windows/prepare-proxy.cjs)、[进程](modules/proxy/windows/Proxy.ps1)） |
| 固定出口 | [模块与测试](modules/egress/README.md)、[守护](modules/egress/linux/claude-egress-guard)、[状态栏](modules/egress/linux/claude-egress-line) |
| 隔离与部署 | [工作区](modules/workspace/README.md)、[管理器](modules/workspace/linux/workspace-manager)、[路径与权限](work/rebuild/guest/files.json)、[组件依赖](work/rebuild/guest/components.json)。运行 `python -B work/rebuild/guest/deploy.py check-sources` |
| 项目与工具 | [项目与文件](modules/projects/README.md)（导入、粘贴、ZIP 导出、历史清理、资源管理器、实时挂载），[面板片段](modules/projects/panel/)，[挂载入口](modules/projects/windows/Mount-Project.ps1)，[管理入口](outputs/Manage-Projects.ps1)、[导入入口](outputs/Import-to-WSL.ps1) |
| Android 接入 | [模块与测试](modules/access/android/README.md)、[桥接](modules/access/android/linux/claude-android-bridge)、[入口服务](modules/access/android/linux/android-bridge-server.py)、[可选 VPN](modules/access/android/linux/claude-android-vpn) |
| 远程桌面 | [模块与测试](modules/access/remote-desktop/README.md)、[Linux 控制](modules/access/remote-desktop/linux/claude-remote-control)、[会话](modules/access/remote-desktop/linux/claude-remote-session)、[主机任务安装](work/rebuild/host/Install-DesktopTasks.ps1) |
| 本机 Cursor SSH | [模块与测试](modules/access/local-ssh/README.md)、[连接准备](modules/access/local-ssh/windows/Prepare-Isolated-SSH.ps1)（[兼容入口](outputs/Prepare-Isolated-SSH.ps1)）、[桥接](modules/access/local-ssh/linux/cursor-isolated-bridge) |
| 输入法 | [模块与测试](modules/input-method/README.md)、[共享会话](modules/input-method/linux/claude-input-method)、[原生选图会话](modules/input-method/linux/claude-native-input.py)、[Xfce](modules/input-method/linux/claude-xfce-input.sh)、[设置入口](modules/input-method/linux/claude-input-method-settings) |
| Claude Code 与登录 | [模块与测试](modules/claude-code/README.md)、[启动命令](modules/claude-code/linux/claude-code)、[安装脚本](modules/claude-code/linux/install-claude.sh)、[默认设置](modules/claude-code/linux/settings.json) |
| 快捷方式与图标 | [模块与专项测试](modules/shortcuts/README.md) → [快捷方式对话框](modules/shortcuts/panel/shortcuts.js)、[面板校验与参数](modules/shortcuts/panel/shortcuts.cjs)、[Windows 链接](modules/shortcuts/windows/Shortcuts.ps1)、[图形应用启动](modules/shortcuts/windows/Start-App.ps1) |
| 应用安装与更新 | [模块与测试](modules/app-maintenance/README.md)、[首次安装](modules/app-maintenance/linux/install-apps)、[更新](modules/app-maintenance/linux/update-apps)、[维护窗口](modules/app-maintenance/windows/Start-WSL-Maintenance.ps1)（[兼容入口](outputs/Start-WSL-Maintenance.ps1)） |
| 桌面集成 | [剪贴板](outputs/Clipboard-Bridge.ps1)（[模块与测试](modules/clipboard/README.md)）、[Xfce](outputs/Start-Trial-Desktop.ps1)（[模块与测试](modules/xfce/README.md)） |
| 托盘、回复提醒、附件管理 | [托盘与提醒](modules/tray/README.md)、[附件管理](modules/projects/windows/Preview-Imports.ps1)（[兼容入口](outputs/Preview-Imports.ps1)） |
| 浏览器与文件打开 | [模块说明](modules/open-files/README.md)、[链接与 MIME 分派](modules/open-files/linux/claude_open_files.py)、[离线测试](modules/open-files/tests/test_open_files.py) |
| 磁盘空间提示 | [Windows 检查](outputs/Disk-Space.ps1)、[Linux 写入检查](modules/workspace/linux/workspace-manager) 的 `check_disk`，失败码 80 |
| 诊断与测试 | [只读诊断](modules/diagnostics/README.md)（[兼容入口](outputs/Diagnose.ps1)、[报告与脱敏](modules/diagnostics/windows/Diagnose.ps1)、[专项测试](modules/diagnostics/tests/Test-Diagnose.ps1)）、[测试指南](work/tests/README.md)、[按路径选择测试](work/tests/select-tests.py) |

### 面板资源

服务启动时一次性组合页面，更新文件后由新进程加载。每次 GET `/` 单独生成 CSP nonce。拆分时按以下步骤保留原有执行顺序。

1. 在 [资源清单](panel/assets.cjs) 的 `fragments` 中逐项登记唯一逻辑名和相对路径，例如 `['announcements.js', 'modules/announcements/panel/view.js']`。路径只允许 `panel/`、`modules/<slug>/panel/` 和 `modules/{apps,access}/<slug>/panel/` 下的普通文件。模块名和文件主名用小写字母、数字和单连字符分隔，逻辑名和文件的扩展名一致。把每个实际路径加入 [程序清单](outputs/program-files.list)。
2. 在 [公共页面](panel/index.html) 原位置放一个对应标记，例如 `/*panel:announcements.js*/`。CSS 同样用块注释，HTML 用 `<!--panel:announcements.html-->`。片段不嵌套，不加 script、style 标签或 nonce。模板和请求都不能指定路径。
3. 运行 `node --test work/tests/test-panel.cjs`，资源专项见 [panel-assets.cjs](work/tests/panel-assets.cjs)。新模块只需登记实际使用的片段。
