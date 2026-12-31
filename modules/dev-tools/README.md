# 开发工具环境

Maven 和 Gradle 的代理默认值。编译器、make 和 pip 只是 `devtools` 组件的软件包，没有源码。搬动文件前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [Maven 设置](linux/maven-settings.xml)安装为 `~/.m2/settings.xml`，[Gradle 设置](linux/gradle.properties)安装为 `~/.gradle/gradle.properties`，都属于 `core` 组件，权限 0600。Maven、Gradle 本身由用户另装。
- **代理。** 只指向工作区内的 `127.0.0.1:3128`，除本机回环外不写直连例外，不写凭据。
- **组件行为。** 只装基础组件时配置也存在，增装 `devtools` 只加软件包。用户改过的配置由部署器保留。

运行 `python3 -B modules/dev-tools/tests/test_dev_tools.py`（离线）。增装由 CI 的 `Test-Windows.ps1` 的 components 用例在一次性机器覆盖。**扩大排查：** 软件包变化看[组件清单](../../work/rebuild/guest/components.json)和离线[软件锁](../../work/rebuild/base/base-lock.json)。
