# Linux 部署源

`files.json` 记录每个安装目标所属的组件、源文件、属主、组和权限。`components.json` 记录每个组件的用途、依赖和 Ubuntu 软件包。普通安装请用根目录的 `.\Claude-WSL setup`，它会调用这里的 `deploy.py`。源文件的完整性由 Git 保证，离线发布包由 `release-sha256.json` 保证。预期的公网出口地址只保存在 `/etc/claude-workspace/expected-egress-ip`，用 `claude-egress-guard set-exit` 修改。

## 来源规则

`files.json` 的 `source` 只接受以下五种写法。裸文件名从 `work/linux/` 读取，其他写法均相对仓库根目录。

- `<文件名>`
- `modules/<功能名>/linux/<文件名>`
- `modules/apps/<功能名>/linux/<文件名>`
- `modules/access/<功能名>/linux/<文件名>`
- `shared/<功能名>/linux/<文件名>`

分组仅限 `apps` 和 `access`，不能再嵌套。功能名由小写英文字母和数字组成的非空段以单个连字符连接。文件名只允许英文字母、数字、点、下划线、加号和连字符。每段均禁止末尾点和 Windows 保留设备名。只读取清单指定的普通文件，禁止链接、硬链接、重解析点和大小写冲突。同一来源可以安装到多个目标。不同目录下的同名文件按完整路径区分。例如，输入法设置来自 `modules/input-method/linux/claude-input-method-settings`，初始化脚本来自 `modules/input-method/linux/claude-input-method`。

新增来源时，把对应的仓库相对路径列入 `outputs/program-files.list`。Windows 传输和面板摘要使用同一份来源列表，另含部署脚本、两份清单、`bootstrap.sh` 和 `policy-rc.d`。离线包按 `files.json` 收集 Linux 来源，不递归收录模块说明、测试或相邻文件。

在 Windows 或 Linux 运行 `python -B work/rebuild/guest/deploy.py check-sources`。开发检出可运行 `python -B work/tests/test-guest-sources.py`。共用样本 `work/tests/guest-source-cases.json` 的 `valid` 是 [来源值, 仓库相对路径] 对，`invalid` 是逐个拒绝的来源值，`acceptedTogether` 和 `conflicts` 分别列出可共存和必须拒绝的来源组合。样本只在测试中使用。

## 只读对照

在 Windows 工作区执行只读对照。它从 stdin 传输清单与内容，在发行版内核对文件、符号链接和身份。系统不会为这次检查创建临时文件。Claude Code 在使用中会调整每模型偏好；当前实例若仅这一项不同，工具会明确报告。对新安装执行 verify 时，系统文件须完整一致，主目录里用户改过的文件只计数。安装时也不覆盖这些文件，唯一的例外是给 Claude Code 设置里自带的状态栏补上缺少的 `refreshInterval`，每个版本的 `settings.json` 只补一次。

```powershell
python work/rebuild/guest/Verify-Live.py --distro Claude-WSL
```

## 新实例

先还原软件包与工具层，再以 root 在目标发行版安装。保留 `work/rebuild/guest` 与清单所引用文件的仓库相对位置。并行演练使用文档保留地址，生效的 WSL 配置禁用磁盘自动挂载、互通和启动命令；带守护启动命令的发布配置保存在 `/etc/wsl.conf.release`。

```sh
python3 work/rebuild/guest/deploy.py install --rehearsal
python3 work/rebuild/guest/deploy.py verify --rehearsal
```

在单独的生产主机上，先准备 mode 0600、属主 root 的文件，正文仅一行预期公网 IPv4。通过既有私密通道提供真实值。安装后可用以下命令重新核对。

```sh
python3 work/rebuild/guest/deploy.py install --expected-ip-file /root/site/expected-egress-ip --with desktop,ssh
python3 work/rebuild/guest/deploy.py verify
```

首次安装生成新的 RDP TLS 身份和 Cursor SSH 主机身份。用户端需重新核对指纹。CLI 账号重新登录。Linux 用户的项目、数据库、浏览器资料、钥匙串、SSH 客户端密钥、扩展、自定义插件和历史回滚快照依原有个人备份恢复。工作站的文件导入和项目恢复是两个独立操作。

## 按使用场景恢复

Claude 的 `~/.claude/CLAUDE.md` 与 Codex 的 `~/.codex/AGENTS.md` 随部署恢复。Codex 的 `~/.codex/config.toml` 还涉及个人项目、桌面偏好、插件和 MCP 路径，可从私人备份按需还原。JDT LS 启动器已收录，运行时还需恢复或安装相应的 Cursor Java 扩展。

- **Cursor SSH**。给生产安装命令加 `--site-dir /root/site`。该目录须为 root 所有、权限 0700。在其中放置 `cursor-authorized-keys`，内容为获准连接的客户端公钥行，文件权限 0600。未提供授权时，新 SSH 服务的授权列表为空。
- **Android 分享**。同一目录可放 `android-server.conf`，内容为 WireGuard 服务端配置，权限 0600。提供该文件时，安装器恢复 VPN 与桥接启用标记。仅需要桥接时可提供空的 `android-bridge.enabled`，同样设为 0600。设备侧配置与密钥由其持有者单独保管。
- **开发数据库**。若要从空数据库开始，给安装命令加 `--fresh-dev-data`。这会初始化空的 MySQL 数据目录，在用户私有日志 `~/.local/var/mysql/log/error.log` 写入 MySQL 的临时密码，给 MinIO 生成新的本地凭据。已有的数据库和环境文件优先保留。个人项目的库表和对象存储内容需要恢复对应的数据备份。
- **复核可选项**。给生产 verify 命令传回同一 `--site-dir` 可核对已部署的 SSH 授权和 VPN 服务端配置。安装时传过 `--fresh-dev-data` 也可以在 verify 时再次指定，以检查 MySQL 初始化和本地服务凭据文件权限。
