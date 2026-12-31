# 应用安装与维护

从仓库根目录看，Linux 实现都在 `modules/app-maintenance/linux/`，由[部署清单](../../work/rebuild/guest/files.json)安装。[outputs/Start-WSL-Maintenance.ps1](../../outputs/Start-WSL-Maintenance.ps1) 是保留的兼容入口，把参数和退出码转交给[维护窗口](windows/Start-WSL-Maintenance.ps1)。

- **范围。** [首次安装](linux/install-apps)、[工具安装](linux/install-tools.sh)、[更新](linux/update-apps)、[Claude Desktop 更新](linux/update-desktop)、[重试包装](linux/retry-curl)、维护窗口和 Claude Desktop 软件源及密钥。Claude Code 的安装脚本归 [Claude Code](../claude-code/README.md)，这里只调用 `/usr/local/bin/claude-install-user`。Windows 程序自身的升级归[程序更新](../program-update/README.md)。
- **入口。** 维护窗口先让启动器执行 `Init` 核验固定出口，再读取 WSL 网关，任一步失败即停，不启动维护命令。`-Mode` 为 Shell、UpdateApps 或 Check。
- **出口。** 只在工作区命名空间内经 `127.0.0.1:3128` 联网。软件源密钥指纹不符即停。
- **只更新已安装的内容**，不顺带安装无关应用。单个应用失败时继续其余项，在结尾列出失败项并返回 1。可以重复运行。
- **运行中的应用。** Claude Desktop 或 ChatGPT 开着时，`update-apps` 提示保存并返回 3，不强行关闭。
- **进度行。** 面板等待 `== 下载并安装应用`、`== 下载并安装更新` 这类输出，改文字时同步面板。
- 保留用户配置和版本锁。

在仓库根目录运行。前两条在断网的一次性容器中执行，第三条用替身代替启动器和 `wsl.exe`，不需要 WSL。

```sh
docker run --rm --network none -v "$PWD:/src:ro" ubuntu:24.04 bash /src/modules/app-maintenance/tests/update-apps.sh
docker run --rm --network none -v "$PWD:/src:ro" ubuntu:24.04 bash /src/modules/app-maintenance/tests/install-apps.sh
powershell.exe -NoProfile -ExecutionPolicy Bypass -File modules/app-maintenance/tests/Test-Maintenance.ps1
```

真实安装由 CI 的 `Test-Windows.ps1` 在一次性机器覆盖。**扩大排查：** 组件缺失看[组件清单](../../work/rebuild/guest/components.json)，出口核验失败看[固定出口](../../docs/modules/egress.md)。
