# 启动偏好与 WSLg 指针

[设置按钮](panel/launch-button.html)、[对话框](panel/launch.html) 和[交互脚本](panel/launch.js) 由[资源清单](../../panel/assets.cjs) 在原位置组装，沿用公共控件样式和脚本作用域。面板通过 `/api/launch` 调用 [兼容入口](../../panel/launch.cjs)。它接收安装根目录并定位 `runtime/launch.json`，CLI 仍接收一个逗号分隔的临时选项字符串。[偏好模块](panel/launch.cjs) 接收文件路径，只读写白名单字段。临时选项优先于环境，环境优先于保存值。关闭文件粘贴只让拖放暂时失效，保留用户保存的拖放选择。

[Launch.ps1](../../outputs/Launch.ps1) 按命令决定是否调用偏好 CLI，构造工作区参数并限制原生选择器包装。远程 SSH 的 `Run /usr/local/bin/cursor-isolated-sshd` 不加载偏好和指针代码。维持此边界，变更远程实际加载的文件时同步核对绑定清单。

自动尺寸由 [Windows 实现](windows/Wslg-Pointer.ps1) 根据 DPI 和最近的 WSLg 布局换算。启动器临时追加 `CLAUDE_WSLG_POINTER/u` 并在退出时恢复环境。工作区管理器优先取已有的 `XCURSOR_SIZE`，清空环境并降权后将尺寸作为首个参数交给 [workspace-launch](../../work/linux/workspace-launch)。旧更新器要求此来源使用裸文件名且在原路径有真实文件，因此保留入口和安装目标。入口从固定路径加载 [图形命令筛选](linux/wslg-pointer)，只对允许的命令导出合法尺寸。普通 Shell 和 Xfce 不继承。两份文件随核心组件一起部署。

[Preview.cmd](../../outputs/Preview.cmd) 和 [Start-Preview.ps1](../../outputs/Start-Preview.ps1) 是固定在原路径的兼容入口，归本模块维护。它们把 `-NoTray`、`-NoPaste` 等旧参数换成同名的 `CLAUDE_NO_*` 或 `CLAUDE_DESKTOP_XIM` 环境变量，再交给 [Start-App.ps1](../../outputs/Start-App.ps1)，不绕过启动器的出口校验，也不写入保存的偏好。`-Check` 只核对出口守卫状态并编译桌面组件，不启动应用。

## 离线检查

从仓库根目录运行。组合测试使用 Windows PowerShell 5.1 和 Git for Windows 自带的 Bash，在临时目录截取启动器交接参数，不调用 WSL 或桌面。

```powershell
node --test modules/launch/tests/test-launch.cjs
powershell.exe -NoProfile -File modules/launch/tests/Test-WslgPointer.ps1
node --test modules/launch/tests/test-handoff.cjs
powershell.exe -NoProfile -File modules/launch/tests/Test-PreviewEntry.ps1
```

在 Linux 或 Git Bash 运行 `bash modules/launch/tests/test-pointer-launch.sh`。原聚合入口见[功能索引](../../FEATURES.md#启动)。
