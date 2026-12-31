# 只读诊断

面板“维护 → 生成诊断报告”和 `Claude-WSL.cmd diagnose` 都通过 [兼容入口](../../outputs/Diagnose.ps1) 调用 [Windows 实现](windows/Diagnose.ps1)。`-Root` 指定项目，`-Near` 辅助查找，`-OutputDirectory` 优先指定报告目录，`-NoOpen` 禁止自动打开。旧参数 `-Start`、`-NoStart` 均不启动发行版。点源配合 `-DefineOnly` 只加载定义。

模块无独立配置。Windows PowerShell 5.1 可独立生成 UTF-8 BOM、CRLF 文本报告。项目文件指纹来自 [程序清单](../../outputs/program-files.list)，模块仅显示汇总指纹及缺件数。面板任务、代理配置、日志和出口守卫记录归各自组件管理。读取限时，脱敏依据不足时省略日志。只对已确认运行的发行版执行内嵌只读脚本。历史出口记录不能证明当前连通性，诊断不做外部探测。分享前请复核报告。

在仓库根目录运行 [专项测试](tests/Test-Diagnose.ps1)，Windows 用临时项目和模拟探针，Linux 另测模拟 WSL 的停止、运行和查询失败场景。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File work/tests/Test-Diagnose.ps1
pwsh -NoProfile -File work/tests/Test-Diagnose.ps1
```

给旧版生成独立诊断工具时，在测试命令末尾加 `-SingleFile <输出路径.cmd>`。该模式只打包完整实现，运行生成的 CMD 无需模块目录。
