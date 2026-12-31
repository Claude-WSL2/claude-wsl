# Claude-WSL 开发入口

目标是在网络隔离和固定 IP 出口下，让 Claude Desktop 用起来像 Windows 原生应用。先用 `git status -sb`、`git diff` 核对检出和已有修改。从最新 main 建独立分支，保留他人工作。新增功能先评估可行性、收益和风险，不可行或不值得就说明原因并停止。优先复用项目代码、平台原生接口和现有工具。

## 按任务查找

从检出根目录运行命令。只读[功能索引](FEATURES.md)的相关段落，按符号找实现和专项测试。迁移时同步修正入口。

| 任务 | 从这里开始 |
| --- | --- |
| 更新公告、首次未读 | [公告](FEATURES.md#公告) |
| 启动设置、指针尺寸、缩放、原生选图 | [启动](FEATURES.md#启动) |
| 剪贴板、关闭文件粘贴影响拖放 | [拖放](FEATURES.md#拖放) |
| 安装更新、面板、代理隔离、项目、桌面、诊断 | [其他入口](FEATURES.md#其他入口) |

## 安全与回归

- 保留隔离和固定出口校验，失败即停，禁止回退直连。凭据、订阅、真实出口和个人数据不得进入日志、夹具或提交。系统代理和 WSL 操作可能影响其他发行版及 Docker，先核实范围。`Test-Windows.ps1` 仅限一次性环境。
- 优先离线测试。真实交互从 Claude Desktop 入口在受守护的隔离后台会话验证，不占用日常桌面或剪贴板，不发聊天或上传。失败就停止并报告未覆盖项。拖放须核实来源、松手命中和接收内容，取消时不得交付。
- 保持 Windows PowerShell 5.1 兼容和原编码、BOM，遵循 `.gitattributes`。用户操作或限制变化同步中文 [README](README.md)。程序文件变更核对 [清单](outputs/program-files.list)，Linux 路径、权限和依赖核对[部署说明](work/rebuild/guest/README.md)。发布程序不得依赖开发资料。
- 仅全部位于 `work/tests/`、`.github/` 的变更免公告。其余 PR 按[公告](FEATURES.md#公告)新增一期。运行专项测试、`node --test work/tests/test-panel.cjs` 和 `git diff --check`。按[CI](.github/workflows/test.yml)补充回归。只提交任务文件，向 main 提 PR，说明原因、影响和验证，启用自动合并，不绕过保护。

旧检出首次切换或拉取前，先把忽略的同名 AGENTS.md 移到仓库外并核对备份。个人环境说明留在父工作区，勿覆盖共享文件或提交本机配置。
