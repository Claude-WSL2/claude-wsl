# 模块边界与迁移

单仓库，源码按功能集中，统一发布。每个功能的 Windows、Linux、面板代码和专项测试放进同一模块。用户入口、安装组件和更新渠道不变。

## 怎样读

1. 读 [AGENTS.md](AGENTS.md)，在[模块表](#模块表)找到要改的模块，只读它的说明和说明里点到的代码。
2. 一个对话只做一个能独立验收的模块或边界。先核对最新 main 和未合并的 PR，避免两个对话同时改同一入口。
3. 遇到测试失败、共享状态、部署路径、网络校验或跨模块行为，再按说明的“扩大排查”继续读。历史公告、生成物和长日志用到时才查。
4. 结束时交接改动、测试证据、PR、未验证项和下一项依赖。

## 边界规则

- 只调用其他模块公开的函数、命令或消息，不读写它的私有配置。跨语言接口写清输入、输出、错误、状态归属，以及旧版缺少该能力时的行为。
- 一个状态只有一个写入方。面板和启动器负责组合，底层传输和网络守护不反向加载上层页面。需要通知时由调用方传回调或结果。
- 两个以上功能实际复用的代码才放进 `shared/`。业务实现只维护一份，旧路径只留必要的校验、转发和接口。
- 模块说明写用户动作、代码、接口、状态归属、常见故障、最小测试和扩大排查的条件，只写实际存在的层。专项测试要能单独运行，也要被聚合入口和 CI 执行。

## 迁移一个模块

一个 PR 只切换一个边界，并同时更新入口、说明、测试和清单。

- **旧版直升。** 每个合入版本都要能从五种历史更新器直接升级。[更新器](outputs/Update-Project.ps1)点名的程序入口、源码特征和 22 个 Linux 裸来源保留原名、原路径和真实实现，不能用注释、空文件或两份实现应付检查。
- **三份清单各管一件事。** [程序清单](outputs/program-files.list)管在线归档，[files.json](work/rebuild/guest/files.json) 管 Linux 来源、目标和权限，[components.json](work/rebuild/guest/components.json) 管选装和软件包。[主机清单](work/rebuild/host/release-files.json)只管离线主机文件。搬动来源时保持安装目标、属主、权限和组件不变，写法见[部署说明](work/rebuild/guest/README.md#来源规则)。
- **旧文件。** 更新不会删除用户磁盘上的旧文件。移走或删掉程序文件后，运行 `python3 -B modules/setup/tests/retired_files.py --write`，卸载旧版时才能清理干净。
- **远程绑定。** 远程 SSH 记录了启动、代理和订阅文件的摘要。改动这些文件或让它们加载新文件前，先读[远程 SSH](docs/modules/access/remote-ssh.md)。
- **验证。** 运行模块专项测试、`python -B work/rebuild/guest/deploy.py check-sources`、`python -B work/tests/test-guest-sources.py`、`node --test work/tests/test-panel.cjs`。改动清单或旧入口时，在 Windows 另跑 `python -Bu work/tests/test-update-history.py` 和 `python -B work/tests/test-host-stage.py`。
- **失败。** 停止这一项，保留旧入口。撤销代码时同步撤销来源变更，保留已发布的公告。不以删除发行版代替回退，不回退直连。没有介质、专用环境或守护时标为未验证，不用其他结果代替。

## 模块表

“原路径”表示代码还没搬，说明暂放 `docs/modules/`，里面列出现在的位置。迁移时随代码移到模块目录的 `README.md`，并改这里的链接。不要提前在 `modules/` 建只有说明的目录，否则源码包会带上空目录，卸载旧版时删不干净。阶段是建议的依赖顺序，网络和安装核心最后动。

| 阶段 | 模块 | 状态 |
| --- | --- | --- |
| 1 | [Linux 部署](work/rebuild/guest/README.md)、[离线重建](work/rebuild/README.md)、[主机恢复](work/rebuild/host/README.md) | 固定位置，不搬 |
| 1 | [程序更新](modules/program-update/README.md) | 已迁移，更新脚本留在原路径 |
| 1 | [安装下载](modules/download/README.md) | 已迁移 |
| 2 | 面板外壳见[面板资源](FEATURES.md#面板资源) | 固定在 `panel/`，不搬 |
| 2 | [更新公告](modules/announcements/README.md) | 已迁移 |
| 3 | [启动设置](modules/launch/README.md)、[诊断](modules/diagnostics/README.md)、[快捷方式](modules/shortcuts/README.md)、[项目与文件](modules/projects/README.md)、[端口转发](modules/forward/README.md) | 已迁移 |
| 4 | [输入法](modules/input-method/README.md)、[浏览器与文件打开](modules/open-files/README.md) | 已迁移 |
| 4 | [桌面窗口](modules/desktop/README.md)、[共享文件传输](shared/file-transfer/README.md)、[文件粘贴](modules/file-paste/README.md)、[原生文件对话框](modules/native-dialogs/README.md)、[文件拖放](modules/drag-drop/README.md) | 已迁移 |
| 5 | [剪贴板](modules/clipboard/README.md)、[Xfce](modules/xfce/README.md)、[Claude Code](modules/claude-code/README.md)、[应用维护](modules/app-maintenance/README.md) | 已迁移 |
| 5 | [托盘与提醒](modules/tray/README.md) | 已迁移 |
| 5 | [OpenAI](modules/apps/openai/README.md)、[Cursor 与 Devin](modules/apps/cursor/README.md)、[Chrome](modules/apps/chrome/README.md)、[开发工具](modules/dev-tools/README.md)、[开发数据库](modules/dev-data/README.md) | 已迁移 |
| 6 | [本机 SSH](modules/access/local-ssh/README.md)、[远程桌面](modules/access/remote-desktop/README.md)、[Android](modules/access/android/README.md) | 已迁移 |
| 6 | [远程 SSH](docs/modules/access/remote-ssh.md) | 固定在主机恢复目录，不搬 |
| 7 | [订阅](modules/subscriptions/README.md)、[代理](modules/proxy/README.md)、[固定出口](modules/egress/README.md)、[隔离工作区](modules/workspace/README.md) | 已迁移 |
| 7 | [安装与卸载](modules/setup/README.md) | 已迁移，入口留在原路径 |
| 8 | 整包验收见[测试指南](work/tests/README.md)和[升级基线](modules/program-update/tests/update-baseline.md) | 每次发布前按需复测 |

本机 RDP 桌面和 T3 启动器已从仓库移除，不再列为模块。

## 公共文件

模块目录里的文件归该模块。`outputs/`、`work/linux/`、`runtime/` 中留在原路径的文件各归一个模块，写在它的说明里。其余文件按下表维护。

| 文件 | 说明 |
| --- | --- |
| `panel/*`、`panel/webview2/*`、`outputs/Window.*` | 面板外壳和窗口，见[面板资源](FEATURES.md#面板资源) |
| `panel/icons/*` | [快捷方式](modules/shortcuts/README.md) |
| `panel/updates/*` | [更新公告](modules/announcements/README.md) |
| `work/rebuild/*` | [离线重建](work/rebuild/README.md)、[基础镜像](work/rebuild/base/README.md)、[主机恢复](work/rebuild/host/README.md)、[Linux 部署](work/rebuild/guest/README.md) |
| `work/tests/*`、`.github/*` | [测试指南](work/tests/README.md)，只转发的旧测试入口归对应模块 |
| 根目录 | [AGENTS.md](AGENTS.md)，`Claude-WSL.cmd` 归[安装](modules/setup/README.md)，`version.txt` 归[程序更新](modules/program-update/README.md) |

`python3 -B work/tests/test-modules.py` 检查归属、说明里的链接和路径，CI 也会运行。
