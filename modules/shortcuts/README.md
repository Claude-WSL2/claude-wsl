# Windows 快捷方式与图标

- [Shortcuts.ps1](windows/Shortcuts.ps1) 通过原入口 `outputs/Shortcuts.ps1` 接受 `list`、`apply -Changes`、`redirect -Previous`、`refresh`、`remove`。使用 Windows PowerShell 5.1 和 WScript.Shell，仅管理当前用户桌面与开始菜单 Programs 下的 Claude-WSL 文件夹。位置偏好保存在快捷方式本身。列表中的 null 表示位置不可用或名称被占用。
- 已安装的链接继续引用 `panel/icons/*.ico` 和 `outputs/Start-App.ps1`。[图形应用分发](windows/Start-App.ps1) 沿用 Start-Claude-WSL 和 Start-Trial-Desktop 的隔离启动流程。控制面板、Code 和终端走 Claude-WSL.cmd。面板图标由 `panel/logo.ico`（网页用 `panel/logo.svg`） 按内容散列缓存到 `runtime/window`，刷新保留自定义图标。
- [面板](panel/shortcuts.cjs) 为 GET/POST `/api/shortcuts` 生成 PowerShell 参数。POST 的 changes 数组只能对每个位置和应用提交一次 add 或 drop，例如 `add.menu.code`。新增 Code、终端需要 core，Claude Desktop、Firefox、文件管理器需要 gui，Xfce 需要 desktop。安装状态由面板服务提供，WSL 已停止时只查 `runtime/components.json`。列举、移除和添加面板入口无需检查组件。

[资源清单](../../panel/assets.cjs) 按原位置插入 [按钮](panel/shortcuts-button.html)、[对话框](panel/shortcuts.html)、[样式](panel/shortcuts.css)、[列表与保存](panel/shortcuts.js) 和 [事件绑定](panel/shortcuts-events.js)。脚本与主页面共享 LAUNCH、env、api 和 act，沿用页面的忙碌状态与 CSP。

在检出根目录运行。Windows 专项使用临时目录模拟两个位置和启动器，面板专项使用本地接口替身。

```powershell
powershell.exe -NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File work/tests/Test-PanelIcons.ps1
node --test modules/shortcuts/tests/panel.cjs
```
