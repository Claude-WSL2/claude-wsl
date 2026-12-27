<img src="panel/logo.svg" alt="Claude-WSL logo" width="96">

# Claude-WSL

Claude-WSL 的首要目标是**在保持网络隔离和固定公网 IPv4 出口的前提下，让 Claude Desktop 在 Windows 上用起来像原生应用**。

Claude Desktop 运行在独立的 WSL 2 发行版中。你指定固定出口，Claude-WSL 持续核对实际地址，检测到不符时立即切断工作环境的网络。项目同时支持 Claude Code、Firefox 和 Linux 桌面。

**[下载 Windows x64 压缩包](https://github.com/Claude-WSL2/claude-wsl/archive/refs/heads/main.zip)** · [安装](#安装) · [让 AI 协助安装](#让-ai-协助安装) · [日常使用](#日常使用) · [出错时](#出错时) · [更新](#更新) · [卸载](#卸载) · [网络限制](#网络隔离与限制)

> [!IMPORTANT]
> Claude-WSL 运行时，共享网络的其他 WSL 2 发行版和 Docker Desktop 也会失去直连能力。需要恢复时，先保存 Claude-WSL 里的工作，再点“状态” → “全部停止”。关闭面板不会停止已启动的环境。

## 项目目标与取舍

优先完善 Claude Desktop 的日常操作，包括从资源管理器拖放、选择附件、保存下载、复制粘贴、跨屏使用窗口和接收通知。目标是让用户在熟悉的 Windows 界面完成这些操作，无需手动转换路径或在两个桌面之间搬运文件。各功能的实际支持范围见下文。

评估新功能时，先确认 Claude 的联网操作始终经过隔离环境和指定出口。代理不可用或出口校验失败时，不得回退到直连，也不得把联网请求转交给未受同等保护的 Windows 程序。满足这一前提后，优先复用 Windows 原生控件和 Claude 自身的交互。验收时从真实 Claude Desktop 入口检查操作、取消与失败后的行为，并复核出口状态。

## 安装

准备一台 **x64 Windows 10 或 11** 电脑和一个**固定出口**。WSL 2 需要使用 NAT 模式，不支持 ARM 或镜像网络。如果只用 Claude Code，安装时可取消勾选“图形界面”。

| 你已有的线路 | 在“代理设置”里怎么填 |
| --- | --- |
| 可直接连接的 SOCKS5 或 HTTP 固定 IP 代理 | 订阅留空。选“我单独买了固定 IP 代理”，用“快速填写”粘贴供应商信息，核对类型和端口 |
| 需要先经过其他节点才能连上固定 IP 代理 | 先粘贴链接并点“读取订阅”，或展开“没有订阅？手动填写节点”，再填写单独购买的固定 IP 代理 |
| 订阅里的节点或策略组本身提供固定出口 | 读取订阅后选“订阅里的节点或策略组就是固定 IP”，再选对应节点或组。组内所有线路必须共用同一个出口 IPv4 |

1. **打开面板。** 将压缩包解压到长期保留的文件夹，双击 `Claude-WSL.cmd`。缺少 WSL 时点“自动安装 WSL”，按提示重启电脑后重新打开面板。若需“改为 NAT 模式”，先保存所有 WSL 和 Docker 任务，这一步会关闭所有 WSL 实例。
2. **选择线路。** 点“开始设置”，根据上表填写“代理设置”。如果在 Clash Verge 里自建了策略组，点“从 Clash Verge 导入”。点“使用此组”保留订阅的切换策略，点具体节点则固定使用该线路。
3. **确认最终出口 IP。** 填写目标网站应当看到的公网 IPv4。代理服务器的连接地址和出口地址可能不同，请向供应商核实。
4. **选择安装内容。** 点“下一步：选择安装内容”。默认包含 Claude Code 和图形应用，需要完整桌面时再勾选“Xfce 桌面”。点“开始安装”，按提示确认管理员权限。安装完成前请保持面板打开。
5. **验证安装。** 等待应用安装完成，在“状态”页确认显示 **固定 IP 已生效**，再点“启动 Claude Code”。首次使用按提示登录，能进入交互界面即可开始工作。

<details>
<summary>首次启动与安装下载会使用哪些网络？</summary>

控制面板使用 WebView2。缺少 Node.js 或 WebView2 时，启动器会尝试自动下载。WebView2 无法安装时，面板会尝试在浏览器里打开。

下载 Ubuntu 等安装文件时，程序会尝试可用的代理（包括系统代理、环境变量指定的代理或面板中的节点），失败后可能直连。下载中断后支持续传。读取订阅前需要先下载 mihomo，这一步还不能使用订阅里的节点。如果无法直连 GitHub，可在启动前打开 Clash Verge 的系统代理。

装好 Linux 环境后，程序会核验固定出口，再安装 Claude 等应用。[运行时的网络规则](#网络隔离与限制)也适用于这些应用。

</details>

## 让 AI 协助安装

把下面这段话发给能操作本机 Windows 的 AI 助手。订阅链接、代理密码和登录信息只在本机界面填写。

```text
请帮我在 Windows 上安装 Claude-WSL（https://github.com/Claude-WSL2/claude-wsl）。
优先使用已有的程序目录。找不到时，下载仓库的 main 分支压缩包并解压到长期保留的目录。
在程序目录用 PowerShell 运行 .\Claude-WSL.cmd check，区分“缺少”和“待办”。
如果发现已有安装或未完成的安装，请先报告状态并保留现有文件。
说明对其他 WSL 和 Docker 的影响，再用 .\Claude-WSL.cmd panel 打开控制面板。
由我填写代理和出口、选择组件、确认提权并登录。不要读取或展示 runtime/proxy 下的凭据。
未经我确认，不要改系统代理或 WSL 网络模式、关闭全部 WSL、重装或卸载。
等我完成安装后，用 .\Claude-WSL.cmd status 核验网络，回复时隐藏 IP。
只有显示“网络正常”才算通过，不能只看退出码。
请让我确认 Claude Code 能进入交互界面。分别报告网络和应用状态，未验证时说明原因。
```

- `check` 只检查环境。首次安装时，mihomo、防火墙规则、发行版和代理配置显示“待办”属于正常情况。缺少 Node.js 时可先打开面板，让启动器尝试下载。
- `panel` 和 `setup` 都只打开控制面板。命令返回后，仍需在面板完成安装。
- `status` 显示“网络正常”才表示出口核验通过。“未运行”也可能返回退出码 0。应用能否启动需要另行确认。

## 日常使用

在“状态”页启动应用和管理项目。习惯用 PowerShell 的用户可以直接查看[命令行](#命令行)。

**从 Windows 直接启动应用**。在“安装内容”页点“管理 Windows 快捷方式”，为控制面板、Claude Desktop、Claude Code、Firefox、文件管理器、Linux 终端和 Xfce 桌面分别勾选“桌面”或“开始菜单”，点“应用更改”。只会为已识别的组件提供新入口。开始菜单中的快捷方式放在当前用户的 Claude-WSL 文件夹里。文件管理器、Linux 终端和 Xfce 桌面的快捷方式名称分别以 File Manager、Linux Terminal 和 Xfce Desktop 结尾。启动应用仍会核验网络出口。

取消勾选可以移除对应的快捷方式。点“恢复默认”会为所有可用应用选中开始菜单，并为控制面板、Claude Desktop、Claude Code 和 Xfce 选中桌面，点“应用更改”后才生效。更新会保留选择，手动删除的快捷方式不会自动补回。已改名、移动或更改启动目标的快捷方式需自行管理。

| 想做什么 | 操作 |
| --- | --- |
| 在 Windows 里查看 Linux 文件 | 在“用 Windows 资源管理器打开”下点“主目录”“下载”或“项目”。安装 Xfce 后还可点“桌面”。发行版已停止时，确认后才会启动 |
| 在 Claude Code 里处理 Windows 项目 | 在“导入项目”右侧点“选择”，再选项目文件夹。导入的是 Linux 副本，修改不会自动写回 Windows |
| 把项目带回 Windows | 在“导出项目”右侧点“导出”，将 ZIP 保存到 Windows 的“下载”文件夹 |
| 把截图或文件交给 Claude Code | 在“粘贴截图或文件”右侧点“粘贴”，再到 Claude Code 中粘贴 Linux 路径。也可用[文件粘贴快捷键](#双向复制文件) |
| 使用完整桌面 | 安装 [Xfce 桌面组件](#组件)后点“Xfce 桌面”。参见[桌面与输入](#桌面与输入) |
| 暂时断开网络 | 点“立即断网”。手动断网后不会自动恢复，点“恢复网络”或启动应用会重新核验出口 |
| 结束本次使用 | 保存工作后点“全部停止”。这会关闭 Claude-WSL 内的所有程序，包括 tmux 任务 |

资源管理器通过 `\\wsl.localhost\Claude-WSL\home\claude` 访问 Linux 原件，可以双向拖放文件。直接拖入的文件不会经过面板的导入检查。修改、移动或删除会直接影响原件，请等文件传输完成后再点“全部停止”。

## 出错时

| 现象 | 下一步 |
| --- | --- |
| 安装中断或误关面板 | 重新打开面板，核对设置后点“继续安装”。无需先删除环境 |
| Linux 已装好，固定 IP 核验失败 | 检查线路和“最终出口 IP”，确认后点“保存并应用”。不要把陌生的检测地址直接填成预期出口 |
| 固定 IP 已生效，应用没有装完 | 在“安装内容”页点“重新安装应用” |
| 休眠唤醒后显示“正在重新核验” | 等待自动复核。持续失败时查看“状态”页的断网原因，再点“恢复网络” |
| 窗口打不开，提示磁盘空间不足或写不进去 | 按[C 盘空间不足](#c-盘空间不足)清理，再点“全部停止”重新打开 |
| Xfce 窗口找不到或意外退出 | 先[找回 Xfce 窗口](#找回-xfce-窗口)，确认重启前保存工作 |

仍未解决时，点“维护” → “**生成诊断报告**”。面板打不开时，在程序文件夹里打开 PowerShell，运行 `.\Claude-WSL.cmd diagnose`。即使安装中断、WSL 无法启动或没有管理员权限，也可以收集诊断信息。

报告包含安装进度、网络、代理、出口守卫状态和近期错误，保存在 Windows 的“下载”文件夹，完成后自动打开。程序会过滤密码、订阅链接、节点、公网 IP、用户名和 Wi-Fi 名。报告不会自动上传，分享前请再检查一遍。

## 更新

已安装 Claude-WSL 的用户更新程序后，首次打开面板会看到新公告。点“查看更新详情”可展开说明、回看往期公告。关闭后，本机记住已读内容，同一天有新公告也会再次提示。随时可以点面板上方的“更新公告”离线查看，首次安装前也能看。

1. **更新程序。** 面板打开时会自动检查版本，也可以点“检查更新”。点“更新程序”后，面板会替换 Windows 程序文件并刷新，保留代理设置和正在运行的 Claude。用 Git 克隆的用户请在仓库里运行 `git pull`，再双击 `Claude-WSL.cmd`。
2. **更新 Linux 环境。** 面板提示时再执行。这会关闭 Claude-WSL 里的程序，请先保存工作。需要添加组件时，在“安装内容”中勾选后点“更新”。
3. **更新应用和系统补丁。** 在“维护”页更新 Ubuntu 安全补丁、Node.js、Firefox 和 Claude Desktop，在“查看详细记录”中对比版本。Claude Code 会自行更新。

如果程序提示新版文件不兼容，当前文件会保留。请记下目标版本和文件名，等待兼容版本发布后再试，无需重装 WSL。

<details>
<summary>旧版没有更新按钮，或已解压到新目录</summary>

下载新版压缩包并解压覆盖原文件夹，双击 `Claude-WSL.cmd` 后点“更新”。如果解压到了新文件夹，请在新版面板点“沿用旧版设置”，确认可用后再点“卸载旧版”。从浏览器版更新后，新窗口会自动打开，可以关闭原网页。

</details>

## 重装与备份

安装中断请先试“继续安装”。确实需要清空环境时，在“维护”页点“删除并重新安装”。重装会执行 `wsl --shutdown`，请先保存所有 WSL 和 Docker Desktop 任务。

> [!WARNING]
> 自动备份只包含 `/home/claude` 下的 `projects`、`ClipboardFiles`、`.claude`、`.claude.json`、`.gitconfig` 和 `.ssh`。下载目录、桌面、数据库和其他未备份的数据会永久丢失，请先另存。

个人备份保存在 `%LOCALAPPDATA%\Claude-WSL-Backup`，重装后会自动恢复。备份可能包含登录信息和 SSH 私钥，请妥善保管，确认恢复成功后再按需删除。

## 卸载

如果部署过远程 SSH，请先按[主机说明](work/rebuild/host/README.md)在管理员 PowerShell 中运行 `Manage-Remote.ps1 -Action Uninstall`。

| 在“维护”页选择 | 会删除什么 | 会保留什么 |
| --- | --- | --- |
| 卸载旧版 | 旧目录中清单内的程序文件移到回收站，已识别的代理设置永久删除 | 新版、共用的 Linux 环境及旧目录中清单外的文件 |
| 卸载旧版并勾选“完整删除：连 Linux 环境一起删除” | 同时删除新旧版本共用的 Linux 环境 | 新版程序及其代理设置。要继续使用需重新安装 Linux 环境 |
| 卸载 | Linux 环境、代理设置、防火墙规则及本安装在桌面和开始菜单中的快捷方式 | 个人备份。关闭窗口后可自行删除程序文件夹 |

找不到旧版时，可以手动填写旧文件夹的位置。涉及删除 Linux 环境的选项默认先[备份个人文件](#重装与备份)，请先核对备份范围。

## 组件

默认勾选基础环境和图形界面。选择 Xfce 桌面会同时安装图形界面。以后也可以[添加组件](#更新)，主目录里改过的配置会保留。

| 组件 | 内容 |
| --- | --- |
| `core` | 隔离网络、出口守卫、终端和 Claude Code。始终安装 |
| `gui` | Claude Desktop、Firefox、文件管理器、中文输入法 |
| `desktop` | 独立的 Xfce 桌面，可经 RDP 在本机或 Tailscale 远程使用 |
| `ssh` | 隔离环境内的 SSH 服务，供 Windows 上的 Cursor 或 T3 Code 接入 |
| `devtools` | C/C++ 编译器、make 和 pip。部分 npm、Python 包安装时需要 |
| `apps` | Cursor、Codex、ChatGPT、Devin、Chrome 的隔离启动器，应用本身需另装 |
| `android` | 把安卓模拟器或设备接入同一出口 |
| `devdata` | MySQL、Redis、MinIO 的启动脚本。程序文件只在离线发布包中 |

## 桌面与输入

### Claude Desktop 免密启动

更新 Linux 环境并完全退出旧版 Claude Desktop 后，从控制面板或 Xfce 打开 Claude 默认不再弹出 **Unlock Keyring**。无需保存密钥环密码。已有的 GNOME 密钥环和其他应用的设置保持不变。首次切换可能需要重新登录 Claude 账号。

Claude Desktop 使用 Electron 的 `--password-store=basic`，本机保存的登录凭据不再受系统密钥环保护。请妥善保管 Linux 用户目录和个人备份，避免在共享账户中使用。

### 独立窗口的鼠标指针

更新 Windows 程序和 Linux 环境后，完全退出应用再打开。独立窗口按 Windows 指针大小和启动时鼠标所在屏幕的缩放比例选择指针尺寸，扣除 WSLg 已应用的缩放。无法确认 WSLg 比例时只采用基础尺寸。实际大小取决于 Linux 指针主题，窗口移到另一块屏幕后不会实时调整。

如需手动指定尺寸，可在启动前在 Windows PowerShell 设置 `$env:XCURSOR_SIZE = '24'`，再从同一终端运行 `.\Claude-WSL.cmd browser` 等命令。用 `Remove-Item Env:XCURSOR_SIZE` 恢复自动选择。Xfce 桌面沿用自己的设置。

### Xfce 桌面和图标

在控制面板点“**Xfce 桌面**”或运行 `.\Claude-WSL.cmd trial`，启动时不会另开命令行窗口。要查看下载目录，点“文件与下载”。保存工作后，点桌面窗口右上角的 **×** 即可退出，桌面内的应用也会关闭。

新窗口按控制面板所在屏幕的可用区域计算大小，默认最大为 1440×900。位置由 WSLg 决定，避免 Windows 强制居中导致鼠标点击错位。已有窗口会保留原布局。如果拔掉显示器后窗口只剩一条边，再点一次“Xfce 桌面”可尝试最大化找回窗口。

控制面板会检查 Windows 桥接、运行中 Linux 的桌面文件和当前会话。提示文件不一致时，请确认使用的是预期的程序目录，保存工作后再更新 Linux 环境。若只是旧会话，先保存并重新打开桌面。发行版停止时不会为这项检查启动它。

首次安装桌面组件时提供“文件与下载”“终端与 Code”、Firefox 和 Claude 四个快捷方式。删除后，重开桌面或更新 Linux 环境都不会自动补回。用 Xfce 应用菜单或应用查找器打开“**恢复默认桌面图标**”，勾选缺失项或点“全选”，再点“恢复所选”。已有文件和自定义快捷方式会保留。

### C 盘空间不足

C 盘或虚拟磁盘所在的盘写满后，Linux 仍会显示还有很多空间，但很快会变成只读。这时 Xfce 和其他窗口打不开，最近保存的内容也可能丢失。

剩余不到 500 MB 时，程序不会再打开新窗口，并会说明是哪个盘。不到 2 GB 时，面板的“状态”页会提醒。`shell` 和 `offline` 仍可使用，方便查看和保存工作。

1. 在 Windows 里清理这个盘，至少留出 5 GB。只在 Linux 里删文件，Windows 的空间不会变多。
2. 保存工作，在面板点“全部停止”。只清理、不停止的话，窗口还是打不开。
3. 重新打开。还是打不开时生成诊断报告，里面会写明剩余空间和 Linux 磁盘能否写入。

### 找回 Xfce 窗口

再次点“Xfce 桌面”会尝试恢复已有窗口。启动期间请稍候。如果窗口一直没有出现，再点一次，启动器会在找不到可用窗口时询问是否重启当前 Xfce 会话。默认保留会话。确认重启会关闭桌面内的应用，未保存的工作可能丢失。其他 WSL 发行版不受影响。

**只看到任务栏图标，或者窗口空白、点不动**：一分钟内再点一次“Xfce 桌面”，选“是”就会关闭并重新打开。如果 Linux 里已经启动、Windows 却一直没有窗口，启动器会询问是否重启 Claude-WSL。这会关闭里面所有程序，请先保存工作。

**提示图形显示（WSLg）没有运行或没有响应**：先点“全部停止”再打开 Xfce。还是不行，就在 PowerShell 里运行 `wsl --update`，然后重启电脑。原因不清楚时点“生成诊断报告”，里面有 Xfce 的启动记录和图形显示的状态。

如果桌面意外退出，可在 Windows 的 `outputs/trial-desktop-launch-*.log` 和 Linux 的 `/run/claude-workspace/input-method/trial-desktop/desktop.log` 中查找 `Xephyr exited unexpectedly`。其中 `before ready` 表示启动时失败，`after ready` 表示桌面就绪后中断。该行会记录 Xephyr 的退出码或终止信号。`Run exit code` 是启动器的退出码。

点 **×** 关闭已就绪的桌面时，日志里可能同时出现 `Xephyr exited unexpectedly after ready: exit code 1` 和 `Run exit code 74`。遇到这组记录，启动器会保留日志，不弹错误框。其他原因造成的相同断开也只记录日志。

### Xfce 中英文输入

如果中文在高分屏上偏小，打开 Xfce 应用查找器，运行 `xfce4-appearance-settings`，在字体设置中调整 DPI。可尝试 96、120 或 144。切换显示器时程序会保留你的字体和面板设置。

在桌面内点一下输入框，按 **Ctrl + 空格** 在英文和中文拼音之间切换。试着输入 `nihao`，按空格选中“你好”。如果 Windows 拦截了快捷键，可试 **Ctrl + Shift + 空格**。默认按输入框分别记忆状态。

从桌面图标、应用菜单或终端打开文件和链接时，窗口会沿用当前桌面的输入环境。如果提示 Claude 或 Firefox 已在桌面外运行，请保存工作，完全退出控制面板单独打开的 Linux 版应用，再点“重试”。点“取消”可保留原窗口。

### Xfce 剪贴板

Windows 与 Xfce 可以双向复制文字和图片。单次复制失败时可重新复制。如果只有剪贴板连接中断，桌面会保留，程序会自动尝试重连。重连后从**下一次复制**开始同步，断线期间的内容需要重新复制。若提示同步已暂停，请保存工作后关闭并重开 Xfce。

自动重连需要 Windows 程序和 Linux 环境都更新到支持此功能的版本。请先保存工作再更新 Linux 环境，更新会关闭当前桌面。

直接在支持图片的应用中粘贴截图可得到图片。用控制面板的“粘贴截图或文件”会把文件保存到 `~/Downloads/Imports` 并尝试复制 Linux 路径。如果剪贴板被占用，导入窗口中仍会显示已保存的路径。

## 在 Claude Desktop 中打开和保存 Windows 文件（试用）

更新 Windows 程序和 Linux 环境，完全退出 Claude Desktop，再通过 Windows 快捷方式或 `Claude-WSL.cmd desktop` 打开独立窗口。

- **上传附件**。在聊天输入框点“+” → “上传”，在 Windows 窗口中按住 Ctrl 或 Shift 选择多个文件。确认后，程序将所选内容复制到隔离环境的 `~/Downloads/Imports` 批次目录，核验后交给 Claude。Windows 原件保留，同批次重名的副本会追加编号。Claude 可能在发送消息前上传附件。
- **保存下载**。点击 Claude 生成文件的下载按钮，选择 Windows 目录和文件名。遇到同名文件时，可确认覆盖、返回改名或取消。下载先写入临时文件，校验长度与 SHA-256 后才提交。如果目标在传输期间发生变化，程序会停止保存。请等文件出现在目标目录后再退出。
- 请选择本地固定磁盘上的文件和目录。网络路径、重解析点和未下载的云端文件不受支持。一次处理一个选择或保存请求。Claude 的附件格式和大小限制仍然适用。
- 仅接管独立窗口的文件选择请求。Claude 的联网和下载仍通过隔离环境及固定出口。启动前设置 Windows 环境变量 `CLAUDE_NO_NATIVE_DIALOGS=1` 可恢复 Linux 对话框。只更新 Windows 程序时，旧 Linux 环境继续使用原有窗口。

## 从 Windows 拖放到 Claude Desktop（试用）

更新 Windows 程序和 Linux 环境后，关闭并重新运行 `Claude-WSL.cmd desktop`，打开独立的 WSLg 窗口。用鼠标左键从其他 Windows 窗口拖入内容。程序按来源提供的数据格式处理，窗口移动、调整大小或换到不同缩放的屏幕时，会自动跟踪位置。

- **文件和图片**。拖到 Claude 聊天区。支持本地文件和文件夹、提供文件内容的虚拟文件、PNG、JPEG，以及 Windows 位图（DIB、DIBV5、Bitmap）。位图会转为 PNG。虚拟文件和图片在松手后读取，传输结束后清理 Windows 临时副本。
- **文字和网址**。拖到输入框，单独拖入网址默认按文字插入。文字单次最多 16 MiB（UTF-8）。
- **网页选区**。来源提供 HTML 时，保留选区中的 HTTP 和 HTTPS 超链接、行内代码、删除线和列表，去掉脚本、事件、样式和嵌入图片。拖入选区不会访问链接。HTML 与纯文本内容不一致时优先保留选中的文字。实测 Windows 和 Linux 版 Claude 都会忽略 HTML 加粗、斜体和下划线，程序不自动改写为 Markdown。普通文字的 Ctrl+V 粘贴继续由 WSLg 处理。
- **下载链接作为附件**。来源提供网址且悬停提示可下载时，按住 **Ctrl** 拖到聊天区再松开鼠标。仅支持可直接下载的 HTTPS 域名链接（443 端口，单个文件最多 64 MiB）。请求只在 Linux 隔离环境通过现有固定出口代理发出，失败即停止。不会携带浏览器登录信息、跟随跳转或下载 HTML 页面。需要登录或跳转时，可先保存文件再拖入。
- **窗口和取消**。先匹配窗口标题，重名时再核对各窗口的相对位置和大小。不能唯一确定目标时停止，请先最小化其他同名窗口。拖出窗口或按 Esc 可在松手前取消。较慢的传输会显示托盘进度，可点击图标停止。已经交给 Claude 的附件需在对话中移除。
- **来源兼容性**。已实测 Chrome 本地测试页的图片、文字和链接，以及资源管理器的文件。微信、QQ 尚待手动实测，能否拖入取决于客户端提供的数据格式。

- 拖入本地文件时，悬停会把文件名交给隔离环境，拖出窗口可取消。松手并确认目标后才复制内容到 `~/Downloads/Imports` 下的批次目录。Windows 原件保留。Claude 可能立即上传附件，请先确认当前对话和文件。拖放不会发送消息。
- 文件夹按原目录结构复制，包含隐藏文件和空目录。桥接层将每个选中的顶层项目交给 Claude，由当前界面决定是否接收。请留意目录中的敏感内容。文件系统链接和未下载的云端文件无法复制。只支持独立窗口。未看到附件时请先检查对话和导入目录，再尝试 **Ctrl+C** 和 **Ctrl+V**。
- 启动前在 Windows 设置 `CLAUDE_NO_DESKTOP_DROP=1` 可单独关闭拖放。`CLAUDE_NO_FILE_PASTE=1` 同时关闭文件粘贴和拖放。

## 双向复制文件

文件粘贴功能仍在试用。先更新 Windows 程序和 Linux 环境，再重新打开 Xfce 或独立窗口。建议先用 **Ctrl+C** 复制。**从 Windows 剪切到 Linux 可能移走原件**，从 Xfce 粘贴到 Windows 则始终复制。

### 从 Xfce 复制文件到 Windows（试用）

在桌面或桌面内的 Thunar 文件管理器中选中文件、文件夹或两者的组合，按 **Ctrl+C**。切到 Windows 资源管理器，打开目标文件夹，按 **Ctrl+V**。

- 剪贴板只保存文件路径。粘贴时，资源管理器通过 WSL 共享路径读取内容。完成前请保持 Claude-WSL 运行，不要改名、移动或删除原件。
- **粘贴到 Windows 时只复制**，即使在 Xfce 按了 Ctrl+X 也会保留 Linux 原件。在 Xfce 内粘贴仍按原来的复制或剪切操作执行。
- 每次最多选 4096 项，须位于 Linux 主目录（/home/claude）内。请避开符号链接、网络位置和 Windows 不支持的文件名。若所选项目无法同步，Windows 剪贴板可能仍是上一次的内容。文件夹内的同名冲突、长路径或读取失败由资源管理器提示。
- 启动前在 Windows 设置 `CLAUDE_NO_FILE_PASTE=1` 可停用双向文件粘贴，文字和图片仍可同步。

### 从 Windows 粘贴文件到 Linux（试用）

在资源管理器选中本地文件、文件夹或两者的组合，按 **Ctrl+C**，切到目标位置再粘贴。只复制到剪贴板不会传输文件。

| 目标 | 快捷键 | 结果 |
| --- | --- | --- |
| Xfce 桌面空白处 | Ctrl+V | 放到 `~/Desktop` |
| Thunar 文件管理器 | Ctrl+V | 放到当前标签页的实际目录。会短暂选中地址栏，改变 Linux 的鼠标中键选区。仅支持主目录内可验证的本地目录 |
| 项目启动的 Bash、Claude Code 交互提示符 | Ctrl+Shift+V，独立终端也可用 Ctrl+V | 在光标处插入 Linux 路径，不发送回车 |
| 支持粘贴文件列表的图形应用 | Ctrl+V | 提供 Linux 文件列表。是否添加附件、接受文件夹或完成上传，请在应用内核对 |

备用键为 **Ctrl+Alt+V**。快捷键只在检测到文件列表并匹配前台窗口时尝试注册，若与系统或应用冲突可能无效。传输期间请保持焦点，较大任务可单击托盘图标取消。取消或失败时可能已有部分文件保存，重试前请检查目标目录。同名文件会保留两份，如 `报告 (2).pdf`。

- 终端和附件的复制文件存放在 `~/Downloads/Imports/<批次>/`，清理导入记录会删除这些文件。剪切到这两类位置会保存到 `~/ClipboardFiles/<批次>/`，纳入个人文件备份。桌面及自行选择的目录按原备份范围处理，重装前请另存未备份的文件。
- **Ctrl+X 会移动文件**。如需始终保留 Windows 原件，请用 Ctrl+C，或在启动前设置 `CLAUDE_FILE_PASTE_MOVE=0`。整批落盘、读回校验、交付和来源复查通过后，由资源管理器处理原件。应用请求文件列表不代表上传成功。结果不明时核对两端，程序不会重放删除。
- 不支持网络路径、链接、未下载的占位文件。加密文件和带附加数据流的文件请使用复制。输入状态、窗口标题或会话无法确认时，请使用面板“粘贴截图或文件”或 `Claude-WSL.cmd paste`。旧导入命令保持原有行为。
- 交互终端使用独立的 tmux 会话，标题和滚动行为可能变化。带参数的命令、第三方终端、自定义提示符或无法识别的输入界面可能无法使用快捷键。启动前在 Windows 设置 `CLAUDE_NO_FILE_PASTE=1` 可停用新增监听和独立终端包装。

<details>
<summary>文件粘贴的实机验证范围</summary>

在 Windows 11 26300、WSL 3.0.5 上用临时样本验证过资源管理器到 Xephyr 桌面、独立 Thunar 4.18.8、Firefox 162 本地页面和 Windows Terminal 中 Bash 提示符的移动。已在私有 tmux 3.4 会话验证 Bash 和 Claude Code 2.1.352 的输入，在已登录的 Claude Desktop 输入区确认了测试附件，在本机 mstsc 会话确认了 Thunar 当前目录的文件移动。以上检查不覆盖第三方应用上传或自定义快捷键。

</details>

## 命令行

在程序文件夹打开 PowerShell，运行 `.\Claude-WSL.cmd help` 查看全部命令。

| 想做的事 | 命令 |
| --- | --- |
| 启动 Claude Code、Claude Desktop 或 Xfce | `.\Claude-WSL code`、`.\Claude-WSL desktop`、`.\Claude-WSL trial` |
| 在某个项目里启动，或继续上次的对话 | `.\Claude-WSL code my-app`、`.\Claude-WSL code my-app --continue` |
| 把 Windows 上的项目放进 `projects` | `.\Claude-WSL import-project`。跳过 `node_modules` 等可重新生成的目录 |
| 把截图或复制的文件交给 Claude Code | `.\Claude-WSL paste`，再到 Claude Code 里粘贴路径 |
| 把项目导出成 ZIP | `.\Claude-WSL export my-app`，保存在 Windows 的“下载”文件夹 |
| 在 Windows 浏览器打开开发服务 | `.\Claude-WSL forward 5173`，再打开 `http://localhost:5173` |
| 断网时接回 tmux 里的任务 | `.\Claude-WSL offline` |
| 查看断网原因 | `.\Claude-WSL status`。Claude Code 的状态栏也会显示 |
| 在隔离环境的 root 终端安装软件包 | `.\Claude-WSL maintenance`，再运行 `apt-get install maven` |
| 清理以前导入的文件 | `.\Claude-WSL clean-imports` |

**导入 Git 工作树**时，如果项目根目录的 `.git` 文件指向外部仓库，导入只保留工作区文件，会跳过这个指针并提示。需要分支和历史时，先导入主仓库，再在 WSL 内用 `git worktree add` 创建工作树。未提交的改动需要另行复制。

`clean-imports` 只清理已经完成的导入批次。导出时如果无法读取项目中的目录，`export` 会报告路径并取消生成 ZIP。

要让任务在关掉窗口后继续，运行 `.\Claude-WSL shell`，用 `tmux new -s my-app` 开一个会话，在里面运行 `claude`。关掉窗口后，再打开 `shell` 运行 `tmux attach -t my-app` 就能接回来。“全部停止”和重启电脑仍会结束任务。

网络核验不通过时 `shell` 打不开。运行 `.\Claude-WSL offline`，同样可以用 `tmux attach` 接回、保存或停止已有的任务。它不会恢复网络。

## 网络隔离与限制

```text
Claude Code / Claude Desktop / Firefox → 出口守卫 → 可选的中转节点 → 固定出口 → 网站
```

工作环境里的应用看不到 Windows 磁盘，所在网络空间只有回环网卡。联网使用代理 `http://127.0.0.1:3128`。git、SSH、npm、Maven、Gradle 和 Node 的 `fetch` 已经设置好，不认代理的程序会提示“Network is unreachable”。开发服务在外面打不开也是隔离的结果，请用[命令行](#命令行)中的 `forward`。

出口守卫每 5 秒从两个站点核对出口 IP，其中一个没响应时由第三个站点顶上。地址不符立即断网，凑不齐两个正确答复时先重试，距上次核验超过 12 秒仍不行就断网。电脑休眠或网络短暂中断后，连续三次核对正确会自动恢复。守卫本身停止后，内核也会在 12 秒内自动断网。

- 所有 WSL 2 发行版共用一个网络。Claude-WSL 运行时，其他发行版（包括 Docker Desktop 的）也不能直接联网。在界面点“全部停止”后恢复。如果此前用 `wsl --terminate` 等方式结束了发行版，请先保存所有 WSL 和 Docker 任务，再运行 `wsl --shutdown` 恢复。
- 发行版名 `Claude-WSL`、Linux 账户 `claude`（UID 1000）和端口 17897 是固定的。
- 单独购买的固定 IP 代理和手动填写的节点须用 IPv4 地址。订阅里的节点可以用域名。
- 订阅节点的域名由 Windows 直接向公共 DNS 查询，其他域名都在固定出口之后解析。
- 订阅每天更新一次，从 Clash Verge 导入的配置也会每天重新读取。更新失败时继续使用原来的节点。用“选择配置文件”导入的不会自动更新。
- 订阅按策略组展示。没有指定上游时，默认使用第一个可见策略组，没有可见组时使用第一个可用候选节点。程序不再额外创建全订阅测速组，订阅自带的按顺序切换（`fallback`）、延迟优选（`url-test`）和负载均衡（`load-balance`）仍可使用。
- 单独配置固定 IP 代理时，选择至少有两条线路的顺序切换组，或跟随首项指向该组的手动组，勾选「按延迟自动选线（url-test）」并保存。Mihomo 每 10 秒测试组内前置线路，当前线路可用时，其他线路快超过 300 毫秒才切换。测速不含单独配置的固定出口。取消勾选并保存即可恢复订阅原策略。
- 手动选择组（`select`）默认跟随第一项。点成员卡片可直接选择子组或节点，保存后生效。选择独立固定 IP 代理时，订阅只负责上游线路。选择订阅本身作为固定出口时，需要单独指定出口节点或组。
- 点击自动组（`fallback`、`url-test`、`load-balance`）内的线路并保存，可保留组名并只使用指定成员。该成员断线时不会改走组内其他线路。点击组头的“恢复自动”并保存，即可恢复原有策略。之前勾选的延迟优选也会恢复。若指定的是子组，子组仍按自己的策略运行。
- “测延迟”只测试当前分组中显示的订阅节点到测试站点的连接，不经过另填的固定 IP 代理，也不会改变选择。测试结果不代表完整出口的延迟。
- 代理设置页用蓝色表示表单里选择的线路，绿色“使用中”表示 Claude-WSL 专用代理当前为新连接选中的节点。页面可见时每秒读取一次，切换后已有连接可能还在用旧节点。代理未运行、订阅版本不一致或策略没有唯一当前节点时不显示绿色标记。此状态从本机专用代理读取，与 Windows Clash 独立。
- 策略组保留成员顺序和链式关系（`dialer-proxy`），排除“直连”。订阅标记为隐藏的组不单独显示，仍可作为前置代理。策略组可通过 `use` 引用内嵌提供器（`type: inline`），不加载外部 HTTP 和文件提供器。
- 固定出口不能代替服务商的使用条款和地区限制。

默认时区为 UTC。要修改，在 `maintenance` 里运行 `echo Asia/Tokyo > /etc/claude-workspace/timezone`，新开的窗口生效。

## 开发与测试

每个 PR 在 [panel/updates/](panel/updates/) 新增一个 JSON 文件，文件里只写一期公告对象。文件名用 `YYYY-MM-DD-HHmmss-简短主题.json`，时间采用 24 小时制，主题用小写英文字母、数字和连字符。例如 [2026-12-27-170335-independent-notes.json](panel/updates/2026-12-27-170335-independent-notes.json)。文件名日期须与 `date` 一致，无需改动程序文件清单。

面板合并读取独立文件和旧版 `panel/updates.json`，按日期倒序展示。同日先按文件名倒序，再按旧档案中的顺序展示。较早编写的公告晚合入时，自动弹窗优先展示未读公告。CI 检查新增文件和文案，禁止改写或删除历史公告。旧分支同步主线时，把本次新增的对象移到独立文件，旧档案保持与主线一致。

每期用 `date`（YYYY-MM-DD）记录日期，`items` 至少写一项。用 `title` 和 `summary` 告诉用户改了什么，在 `detail` 写明用法、限制或是否需要更新 Linux 环境。`icon` 可选 `files`、`desktop`、`weather`、`network` 或 `news`，试用功能加上 `"trial": true`。

<details>
<summary>仓库目录</summary>

| 目录 | 内容 |
| --- | --- |
| `outputs/` | Windows 端脚本 |
| `panel/` | 控制面板。`panel/webview2/` 是微软的 WebView2 组件，用来显示窗口 |
| `runtime/` | 代理配置生成器。`runtime/proxy/` 存放本机凭据，不进入 Git |
| `work/linux/` | Linux 端文件 |
| `work/rebuild/guest/` | 组件清单和部署工具，见[说明](work/rebuild/guest/README.md) |
| `work/rebuild/` | 离线发布包，见[说明](work/rebuild/README.md)。远程桌面和远程 SSH 见[主机说明](work/rebuild/host/README.md) |
| `work/tests/` | 测试 |

</details>

<details>
<summary>本地测试与 CI</summary>

#### 桌面集成默认在后台验证

工具不切换日常桌面、不向宿主发送键鼠输入、不读写宿主剪贴板。无法隔离、缺少依赖或验证失败时停止并报告，不会改用日常窗口。需要操作用户桌面时，先说明范围并单独征得同意。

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

#### 首次配置真实 Gateway

1. 在 Windows Claude 选择[第三方 Gateway](https://claude.com/docs/third-party/claude-desktop/gateway)。工具读取 `%LOCALAPPDATA%\Claude-3p\configLibrary` 中已应用的地址和认证方式，无须打开日常窗口。支持公网 HTTPS 域名、443 端口、Bearer 或 x-api-key 认证。网关需支持 `GET /v1/models`，聊天测试还需要支持图像的 Claude 模型和 `POST /v1/messages`。
2. 在本机交互式 PowerShell 运行 `python -B work/tests/background-desktop.py --configure-gateway`。核对域名后输入专用 Key，勿通过聊天或命令行参数传入。工具用当前 Windows 用户的 DPAPI 加密，保存在 `%LOCALAPPDATA%\Claude-WSL-TestGateway`，绑定所选配置、地址和认证方式。切换配置或轮换密钥后重新运行。测试窗口只持有临时本地凭据，真实 Key 不写入 Linux 配置。
3. 使用 `--live` 检查启动，再按需要选用 `--send` 或 `--chat`。本地测试服务只允许本轮标记和逐字节匹配的 64×64 PNG 出现在同一条用户消息时提交聊天。向网关只发送这两项及必要的模型参数，最多输出 32 个 token，不转发历史、工具定义或其他文件。图片随消息内嵌上传。工具核对真实 OK 回复并转换为客户端事件流，Windows 端还核对聊天页上的标记与回复，Linux 自动判定止于回复已交给客户端。
4. 添加 `--json` 可输出结构化报告。退出码 `0` 表示所选检查通过，`1` 表示检查失败，`2` 表示环境不可用、结果无法确认或参数错误。`manual` 列出未覆盖项目。真实来源跨窗口拖放、多屏命中、宿主剪贴板互通、其他文件类型和独立文件上传 API 需另行验证。

#### 其他专项测试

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

每个 PR 聚焦一个主题。超过 500 行增删时，请在 PR 里说明拆分方式或需要一起提交的原因。测试随实现一起提交。草稿不会自动入队。

- 功能分支推送不重复跑 CI。PR 用共同祖先到分支最新提交的差异选测。用 `python work/tests/select-tests.py panel/index.html` 预览。面板服务端仍覆盖 Windows 和 WSL 新装。
- 除新增本期公告外，只修改已有的 `README.md`、`LICENSE` 或 `panel/index.html` 时，PR 和合并队列都可走快速检查，保留面板测试、内联脚本语法、选测、导入、剪贴板和部署源校验。队列会逐个核对本次候选包含的所有排队提交。混入其他路径、其他增删或改名、文件类型或权限变化、无法核对队列信息时，队列执行全量。快速路径以 3 分钟内合入为目标，实际耗时受运行器和前序 PR 影响。
- 工作流、安装、部署清单、更新和网络隔离改动跑全量。最新提交说明含 `[full]` 或添加 `ci:full` 也可强制全量。风险标签提示涉及的模块，不能用低风险标签跳过路径选中的任务。
- `pr-gate` 核对计划与结果，失败、取消、缺失或意外跳过都会阻止通过。同仓库指定管理员的非草稿 PR 自动开启合并。队列在最新主线上测试临时合并提交，通过后 squash 合并并删除来源分支。只有真实冲突需要手动解决。
- 主线推送、每天 UTC 03:17 和手动运行 test 都执行全量。Ubuntu 和 mihomo 按上游摘要缓存，使用前复核。首次失败后 CI health 对同仓库的失败任务重试一次。若队列已移除 PR，修复后重新入队。持续失败的测试仍阻塞合并。
- 每天 UTC 04:47 在 Actions 的 CI health 摘要查看最近 20 次运行的耗时分位数、失败率和超过 14 天未更新的 PR。排查反复失败的任务时保留原检查。

</details>

## 安全

不要提交访问令牌、SSH 私钥、订阅链接或真实出口地址。Claude、Anthropic、Cursor、OpenAI 等名称和商标归各自所有者，本项目与这些公司没有隶属关系。

本项目采用 [MIT 许可证](LICENSE)。
