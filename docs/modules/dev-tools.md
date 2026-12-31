# 开发工具环境

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [Maven 设置](../../work/linux/maven-settings.xml)和 [Gradle 设置](../../work/linux/gradle.properties)。两份配置随 `core` 安装到用户主目录，编译器和其他工具只是 `devtools` 组件的软件包，没有源码。
- **代理。** 配置只指向工作区内的 `127.0.0.1:3128`，除本机回环外不写直连例外，不写凭据。
- **组件行为不变。** 只装基础组件时配置也存在，增装 `devtools` 不改用户改过的配置。

运行 `python -B work/rebuild/guest/deploy.py check-sources` 核对来源和权限。增装由 CI 的 `Test-Windows.ps1` 的 components 用例在一次性机器覆盖。**扩大排查：** 软件包变化看[组件清单](../../work/rebuild/guest/components.json)和离线[软件锁](../../work/rebuild/base/base-lock.json)。
