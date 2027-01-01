# 安装、备份与卸载

检查环境、安装和续装、增装组件、备份恢复、卸载，以及清理旧副本。清理旧副本、备份恢复和卸载已迁入本模块，其余代码还在原路径。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [安装器](../../outputs/Setup.ps1)、[环境准备](../../outputs/Assist.ps1)、[首装脚本](../../work/linux/bootstrap.sh)、[服务策略](../../work/linux/policy-rc.d)和[软件源](../../work/linux/ubuntu.sources)。保留 `Setup.ps1` 的参数和 `Claude-WSL.cmd` 原命令。
- **首装联网。** 只走已核验的固定出口或经校验的离线介质，见[安装下载](../../modules/download/README.md)。首装脚本忽略已有的 apt 代理例外，不跟随跳转。
- **传输。** 只发送清单批准的 Linux 来源、首装文件和部署工具，保持相对路径。不发送整个 `modules/`、`runtime/`、开发资料或凭据。`bootstrap.sh` 在部署前引用同级的 `policy-rc.d`，两者一起移动。
- **续装。** 任何阶段中断都能继续，不丢失个人文件。增装只加所需依赖，不改用户的组件选择。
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

备份和卸载运行 `pwsh -NoProfile -File modules/setup/tests/Test-Backup.ps1`（仅 Linux，用本机文件夹代替 Linux 环境）。首装脚本运行 `bash work/tests/test-apt.sh`。续装用 `work/tests/setup-resume.sh`（需要 Docker、pwsh 和 Ubuntu 镜像）。`Test-Windows.ps1` 的八类用例会改动系统，只在一次性机器运行。**扩大排查：** 部署和权限看 [Linux 部署](../../work/rebuild/guest/README.md)。
