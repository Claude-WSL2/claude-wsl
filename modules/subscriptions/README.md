# 订阅与选线

读取 Clash 订阅，解析策略组、测速和选线。搬动或增删文件前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **Windows。** [读取、测速和刷新](windows/subscription.cjs)、[策略组解析](windows/clash-groups.cjs)、[随附的 YAML 解析器](windows/vendor/js-yaml.min.js)。[旧入口](../../runtime/subscription.cjs)只转发，启动器每天经它刷新一次，私有文件仍在 `runtime/proxy/`。
- **工作区。** [接收脚本](linux/receive-subscription.py)和[下载脚本](linux/read-subscription.py)不安装到 Linux，每次由 Windows 端经标准输入送入，排在 [verified-egress.py](../../outputs/verified-egress.py) 之后执行。
- **接口。** 面板用 `download`、`readFile`、`readContent`、`measureDelays`、`activeRoute` 和 `refresh`，代理准备用 `parse`、`rebuild`、`pinMember`、`latencyTarget` 和 `controllerSettings`。失败时抛出不含私有内容的中文说明。
- **只输出经验证的策略。** 代理进程和配置写入归[代理](../../docs/modules/proxy.md)，出口判断归[固定出口](../../docs/modules/egress.md)。保持订阅的顺序、组策略和用户选择，`DIRECT` 等直连成员不进入线路。
- **下载。** 只收 HTTPS 公网地址，在工作区内由普通用户经固定出口读取，前后各核验一次出口，变化即作废。不从 Windows 直连。
- **隐私。** 链接、节点、密码和解析器错误片段不进日志或页面。页面只知道是否已保存。
- **刷新失败**时沿用上次内容，一小时后再试。没有保存的选择时按订阅原顺序取默认值。
- **远程绑定。** 旧入口和本模块的程序文件都在清单里，改动或加载新文件前读[远程 SSH](../../docs/modules/access/remote-ssh.md)。

```sh
node --test modules/subscriptions/tests/test-subscription.cjs
node work/tests/test-mihomo.cjs /path/to/mihomo
```

前者用模拟的 WSL 和网络执行真实的收发脚本，覆盖出口关闭、核验过期、中途变化、私有地址、跳转和截断。后者用真实的 mihomo 验证策略组和线路，需自备程序。

**扩大排查。** 页面行为运行 `node --test work/tests/test-panel.cjs`，生成的线路看[代理准备](../../runtime/prepare-proxy.cjs)。
