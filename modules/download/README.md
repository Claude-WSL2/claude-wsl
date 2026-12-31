# 安装下载

[安装器](../../outputs/Setup.ps1)点源[兼容入口](../../outputs/Download.ps1)，再由它加载 [Windows 实现](windows/Download.ps1)，负责 Ubuntu 镜像和首装软件包用的临时代理。函数和代理状态留在调用方的作用域。

- **接口。** `Start-DownloadProxy` 启动临时代理，监听成功后设置 `$downloadProxy`，`Stop-DownloadProxy` 停止并清理。`Get-ImageManifest` 和 `Save-ImageDownload` 读取清单、下载镜像，失败时抛出中文说明。[线路生成](windows/Download-Proxy.cjs)的旧入口是 `outputs/Download-Proxy.cjs`，沿用地址、端口、来源和 `--image` 或 `--packages` 四个参数，失败时退出码为 1。
- **状态。** 模块只写 `runtime/proxy/download.yaml`，停止时删除。代理设置由面板保存，这里只经 `runtime/prepare-proxy.cjs` 读取，生成单一线路。镜像未下载完时保留为目标旁的 `.part` 文件。
- **出口。** 下载前后核验固定出口。代理失联、IP 不符、验证超时或中途变化都停止，直接访问次数必须为零，不跟随跳转。代理设置或文件摘要本身不能证明出口正确。
- **没有可信路径时**，在发起外部下载前停止，说明缺少的条件并允许续装。可用经校验的离线介质。
- **保留能力。** 断点续传、SHA-256 校验和断线恢复都要有测试。改测试时不得一起删掉这些用例。
- 面板须在缺少 Node、WebView2 或代理程序时仍能引导安装，不能形成循环依赖。

```sh
node --test work/tests/test-download-route.cjs
```

`work/tests/` 下的同名测试转到本模块的 `tests/`。Windows 另跑 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File work/tests/Test-OfflineMihomo.ps1`。再跑 [Test-Download.ps1](tests/Test-Download.ps1)，它覆盖代理失联、错误出口、线路不佳、断点续传、校验错误和旧的续传文件，不需要 WSL，也可在 Linux 用 `pwsh` 运行。加 `-Mihomo <程序路径>` 可另测临时代理，CI 不跑这一项。**扩大排查：** 线路生成看[代理](../../docs/modules/proxy.md)，续装看[安装](../../docs/modules/setup.md)。
