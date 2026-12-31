# 订阅与选线

代码还在原路径。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [读取、测速和刷新](../../runtime/subscription.cjs)、[策略组解析](../../runtime/clash-groups.cjs)、[随附的 YAML 解析器](../../runtime/vendor/js-yaml.min.js)，以及经工作区下载的 [receive-subscription.py](../../outputs/receive-subscription.py) 和 [read-subscription.py](../../outputs/read-subscription.py)。
- **只输出经验证的策略。** 代理进程和配置写入归[代理](../../modules/proxy/README.md)，出口判断归[固定出口](../../modules/egress/README.md)。保持订阅的顺序、组策略和用户选择。
- **下载。** 只收 HTTPS 公网地址，在工作区内由普通用户经固定出口读取，前后各核验一次出口，变化即作废。不从 Windows 直连。
- **隐私。** 链接、节点、密码和解析器错误片段不进日志或页面。页面只知道是否已保存。
- 每日刷新失败时沿用上次内容。没有保存的选择时按订阅原顺序取默认值。
- 这些文件在远程绑定清单里，改动前读[远程 SSH](../../modules/access/remote-ssh/README.md)。

```sh
node --test work/tests/test-subscription.cjs
node work/tests/test-mihomo.cjs /path/to/mihomo
```

**扩大排查：** 页面行为运行 `node --test work/tests/test-panel.cjs`，生成的线路看[代理准备](../../runtime/prepare-proxy.cjs)。
