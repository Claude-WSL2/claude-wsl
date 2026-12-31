# Android 接入

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **范围。** [桥接](../../../work/linux/claude-android-bridge)、[入口服务](../../../work/linux/android-bridge-server.py)和[可选 VPN](../../../work/linux/claude-android-vpn)，属于 `android` 组件。防火墙规则由[固定出口守护](../../../work/linux/claude-egress-guard)在启用标记存在时加载。
- **不自动启用。** 只有站点目录提供 `android-server.conf` 或 `android-bridge.enabled` 时才恢复，见[部署说明](../../../work/rebuild/guest/README.md#按使用场景恢复)。
- **出口失效。** 出口失配、放行过期或守护停止时，TCP 和 DNS 都必须停止，不能只断其中一个。启动失败时提示保持模拟器离线。
- **私有参数。** 密钥、设备配置和真实地址不进仓库、日志或夹具。
- 桥接脚本和守护各写了一份相同的规则和标记，改端口或标记时两处一起改。

没有单独的专项测试。迁移前先补过期、出口失配、TCP 与 DNS 拒绝的用例。守护回归运行 `bash work/tests/apt-fixture.sh guard`，需要 Docker。
