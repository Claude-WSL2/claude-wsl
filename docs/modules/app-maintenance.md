# 应用安装与维护

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [首次安装](../../work/linux/install-apps)、[工具安装](../../work/linux/install-tools.sh)、[更新](../../work/linux/update-apps)、[Claude Desktop 更新](../../work/linux/update-desktop)、[重试包装](../../work/linux/retry-curl)、[维护窗口](../../outputs/Start-WSL-Maintenance.ps1)和 Claude Desktop 软件源及密钥。Windows 程序自身的升级归[程序更新](../../modules/program-update/README.md)。
- **出口。** 只在工作区命名空间内经 `127.0.0.1:3128` 联网，先通过固定出口核验。软件源密钥指纹不符即停。
- **只更新已安装的内容**，不顺带安装无关应用。单个应用失败时继续其余项，并在结尾列出失败项。可以重复运行。
- **运行中的应用。** Claude Desktop 或 ChatGPT 开着时停止并提示保存，不强行关闭。
- **进度行。** 面板等待 `== 下载并安装应用`、`== 下载并安装更新` 这类输出，改文字时同步面板。
- 保留用户配置和版本锁。

离线运行 `docker run --rm --network none -v "$PWD:/src:ro" ubuntu:24.04 bash /src/work/tests/test-update-apps.sh`。真实安装由 CI 的 `Test-Windows.ps1` 在一次性机器覆盖。**扩大排查：** 组件缺失看[组件清单](../../work/rebuild/guest/components.json)。
