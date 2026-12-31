# Android 接入

让 Android 模拟器或设备经固定出口上网。搬动或增删文件前先读[迁移规则](../../../MODULES.md#迁移一个模块)。

- **范围。** [桥接](linux/claude-android-bridge)启动 DNS 中继和入口服务，[入口服务](linux/android-bridge-server.py)接收 TCP 代理（17900）和 DNS（53），[可选 VPN](linux/claude-android-vpn)接收 WireGuard 设备，都属于 `android` 组件。
- **不自动启用。** 只有站点目录提供 `android-server.conf` 或 `android-bridge.enabled` 时才恢复，见[部署说明](../../../work/rebuild/guest/README.md#按使用场景恢复)。
- **出口失效。** 出口失配、放行过期或守护停止时，TCP 和 DNS 都必须停止，不能只断其中一个。入口服务对每个新连接和每次 DNS 查询都重新检查守护状态，状态超过 12 秒没有更新也算失效。已经建立的 TCP 连接由[固定出口守护](../../../work/linux/claude-egress-guard)关闭上游来断开。启动失败时提示保持模拟器离线。
- **私有参数。** 密钥、设备配置和真实地址不进仓库、日志或夹具。
- **两份规则。** 防火墙规则在桥接和 VPN 脚本里各有一份，守护重建策略时按启用标记加载另一份。改端口或标记时两处一起改，专项测试会核对。

运行 `python3 -B modules/access/android/tests/test_android.py`（Linux，只用本机回环和临时文件）。它启动真实的入口服务代码，验证出口失配、关闭、过期、状态缺失和来源不符时 TCP 与 DNS 都不转发。

守护回归运行 `bash work/tests/apt-fixture.sh guard`，需要 Docker。WireGuard、真实模拟器和防火墙实际拦截没有自动测试，需在启用了 Android 的环境单独验证。
