# 安装、备份与卸载

检查环境、安装和续装、增装组件、备份恢复、卸载，以及清理旧副本。搬动或增删文件前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **入口。** [Setup.ps1](../../outputs/Setup.ps1) 和 [Assist.ps1](../../outputs/Assist.ps1) 留在原路径，参数和 `Claude-WSL.cmd` 原命令不变。`Setup.ps1` 定义路径、决定步骤，再调用点源进来的本模块函数。
- **环境检查。** [Checks.ps1](windows/Checks.ps1) 只读，不启动发行版、代理或服务。`Later` 表示安装过程会处理，不阻止安装。`-CheckOnly -Json` 供面板读取。
- **前置组件。** [Prerequisites.ps1](windows/Prerequisites.ps1) 由[环境准备](../../outputs/Assist.ps1)点源，用[依赖锁](../../outputs/bootstrap.json)里的本地介质安装 WebView2 和 WSL 2，先核对 SHA-256 和微软签名。缺介质时停止，不下载。改 NAT 前备份 `.wslconfig`。
- **本地代理程序。** [LocalProxy.ps1](windows/LocalProxy.ps1) 只从本机文件安装 mihomo，并添加只允许本地子网访问的防火墙规则。
- **首装联网。** 只走已核验的固定出口或经校验的离线介质，见[安装下载](../download/README.md)。[首装脚本](linux/bootstrap.sh)忽略已有的 apt 代理例外，不跟随跳转。下载失败时 apt 自动重试两次，每次都走同一个代理，每条 apt 命令前后都核验出口。
- **传输。** 只发送清单批准的 Linux 来源、首装文件和部署工具，保持相对路径。不发送整个 `modules/`、`runtime/`、开发资料或凭据。`bootstrap.sh` 在部署前引用同级的 [policy-rc.d](linux/policy-rc.d) 和[软件源](linux/ubuntu.sources)，三者一起移动。
- **安装、续装和增装。** [Install.ps1](windows/Install.ps1) 下载或导入 Ubuntu，传输来源并运行首装脚本。任何阶段中断都能继续，不丢失个人文件。增装只加所需依赖，不改用户的组件选择。
- **备份和恢复。** [Backup.ps1](windows/Backup.ps1) 把个人文件存到 `%LOCALAPPDATA%\Claude-WSL-Backup`。写完并完整读回后才改成正式文件名。`pending.json` 指向还没恢复的备份，恢复成功后才删除，再次失败也不会被新的空备份替换。实时挂载的项目不进备份。
- **删除。** [Uninstall.ps1](windows/Uninstall.ps1) 负责重装前删除 Linux，以及完整卸载。备份失败、没有确认或 Linux 删不掉时停止，保留代理设置。
- **旧副本。** [OldVersions.ps1](windows/OldVersions.ps1) 由安装器点源，负责找到其他文件夹里的版本、沿用它的设置和清理它。只删可信清单里的已知文件，保留 Git 检出、未知文件、用户数据和链接，占用时停止。不按目录递归删除，不执行残留脚本。入口文件最后删，中断后可以重来。
- **已移走的文件。** 更新只覆盖，不删除，所以移走或删掉的程序文件会留在用户磁盘上。[retired-files.list](windows/retired-files.list) 记录它们的路径和每个已发布内容的 SHA-256（换行统一为 LF）。清理时内容对得上才移入回收站，改过的保留。移走或删掉程序文件后运行 `python3 -B modules/setup/tests/retired_files.py --write` 更新清单，需要完整的 Git 历史，CI 会核对。
- **命令入口。** `Claude-WSL.cmd` 先清空 `PSModulePath`，再启动 Windows PowerShell 5.1。否则从 PowerShell 7 运行时会带入 7 的模块路径，5.1 找不到 `Get-FileHash`，启动器随即失败并断网。新的 `.cmd` 入口同样处理。
- 兼容 Windows PowerShell 5.1、中文路径和二进制流。系统级改动先说明再取得确认。

```powershell
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File modules/setup/tests/Test-OldVersions.ps1
powershell.exe -NoProfile -File work/tests/Test-Bootstrap.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File work/tests/Test-PowerShell7Parent.ps1   # 需要 PowerShell 7
```

备份和卸载运行 `pwsh -NoProfile -File modules/setup/tests/Test-Backup.ps1`（仅 Linux，用本机文件夹代替 Linux 环境）。首装脚本运行 `bash modules/setup/tests/test-apt.sh`。续装用 `work/tests/setup-resume.sh`（需要 Docker、pwsh 和 Ubuntu 镜像）。`Test-Windows.ps1` 的八类用例会改动系统，只在一次性机器运行。**扩大排查：** 部署和权限看 [Linux 部署](../../work/rebuild/guest/README.md)。
