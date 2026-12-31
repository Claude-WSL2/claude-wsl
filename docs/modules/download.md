# 安装下载

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [Download.ps1](../../outputs/Download.ps1) 由[安装器](../../outputs/Setup.ps1)加载，负责 Ubuntu 镜像和首装软件包用的临时代理。[Download-Proxy.cjs](../../outputs/Download-Proxy.cjs) 从已保存的代理设置生成单一线路。
- **出口。** 下载前后核验固定出口。代理失联、IP 不符、验证超时或中途变化都停止，直接访问次数必须为零，不跟随跳转。代理设置或文件摘要本身不能证明出口正确。
- **没有可信路径时**，在发起外部下载前停止，说明缺少的条件并允许续装。可用经校验的离线介质。
- **保留能力。** 断点续传、SHA-256 校验和断线恢复都要有测试。改测试时不得一起删掉这些用例。
- 面板须在缺少 Node、WebView2 或代理程序时仍能引导安装，不能形成循环依赖。

```sh
node --test work/tests/test-download-route.cjs
```

Windows 另跑 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File work/tests/Test-OfflineMihomo.ps1`。再跑 `work/tests/Test-Download.ps1`，它覆盖错误出口、线路不佳和旧的续传文件，不需要 WSL。加 `-Mihomo <程序路径>` 可另测临时代理，CI 不跑这一项。**扩大排查：** 线路生成看[代理](proxy.md)，续装看[安装](setup.md)。
