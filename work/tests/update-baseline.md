# Windows 程序升级基线

组织仓库 Claude-WSL2/claude-wsl 的主线 `5d42f4c` 有 282 个跟踪文件。按 `.gitattributes` 导出的 ZIP 有 238 个文件，包含替换后的 `version.txt`（提交 SHA 和提交日期），排除 `.github/` 和 `work/tests/`。开发测试无需加入程序清单。

## 复测

在可信 Windows 检出根目录运行，需要 Git（支持 `--no-lazy-fetch`）、Python 3.10+、Node.js 22+ 和 Windows PowerShell 5.1。

```powershell
python -Bu work/tests/test-update-history.py
python -Bu work/tests/test-update-history.py --revision 5d42f4c
```

默认测试已提交的 HEAD，未提交改动不会进入候选 ZIP。第二条要求本地有基线提交。普通 CI 浅检出只运行第一条。测试以 `git archive` 生成单顶层目录的候选包，五种历史脚本各自直升同一包。只在临时目录执行。沿用 Test-XfceUpdate.ps1 的本地下载替身并禁用 Check，保留 Apply 的解压、预检、逐文件复制和清理。沿用 Test-Update.ps1 的版本、配置、批处理换行和开发文件检查，逐字节比对全部安装文件。

| 历史提交 | 该版缺件拒绝样本 |
| --- | --- |
| 283278f | outputs/Setup.ps1 |
| b0ec71a | outputs/Clipboard-Files.cs |
| 3866dee | outputs/Desktop-Drop.cs |
| b060722 | outputs/Native-Dialogs.cs |
| 5d42f4c | outputs/Launch.ps1 |

完整提交号与 `outputs/Update-Project.ps1` 的 Git blob ID 见脚本 CASES。每次执行前验证原脚本字节。夹具 `update-history.b64` 是按提交保存的 JSON 经 zlib 压缩后转为 Base64，包含原脚本、发布路径和版本记录。完整历史检出可运行以下命令，第一条只比较解码内容，第二条重新生成。普通回归不需要获取历史。

```powershell
python -B work/tests/test-update-history.py --verify-history
python -B work/tests/test-update-history.py --regenerate
```

## 现有行为和限制

- `panel/server.cjs` 的 POST `/api/update-check` 和 `/api/update-project` 经 `panel/system.cjs` 调用 PowerShell Check 和 Apply。检查主线后按 SHA 取包。Git 检出提示使用 git pull。成功后面板用原文件名重启，继承端口和令牌。`Claude-WSL.cmd update` 走 UpdateApps，Linux 应用更新另测。
- 五版都检查 Claude-WSL.cmd、panel/server.cjs、outputs/Setup.ps1 和版本前缀。283278f 的预检到此为止。后四版还检查功能源码特征、程序清单和 Linux 部署清单，范围随版本变化。每版各删表中一个文件，另用错误 SHA 申请完整包，核对报错和整个旧目录保持不变。
- 空目录和历史布局分别安装。历史路径来自对应 Git 归档，普通旧文件用占位字节，版本去掉末尾换行以区分同提交重写。合成配置覆盖 runtime/proxy/exit.json、approved-exit.pin 和 runtime/launch.json。个人文件、旧版独有文件及模拟废弃脚本都应原样留下。仅验证内容保留，不解释配置或执行残留脚本。
- 复制第十个文件后注入异常。此时目录已经部分改变，版本记录和个人文件仍在。去掉异常，用同一历史更新器在原目录重试并核对最终文件。没有自动回滚，也未模拟断电或进程被杀后自行重启。
- 空目录安装、旧版直升、重试成功后，分别从安装目录加载面板，绑定临时回环端口，用本地版本替身验证更新检查接口。未运行正式窗口、真实下载、Linux 部署或桌面启动。保留原有联网 Test-Update.ps1 和 Xfce 专项，后者还覆盖连续安装与不同缺件组合。
