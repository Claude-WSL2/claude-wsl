# 程序更新

检查主线、按提交取 ZIP、预检并复制程序文件，成功后重启面板。`Claude-WSL.cmd update` 更新的是 Linux 应用，归[应用维护](../../docs/modules/app-maintenance.md)。

- **保留原路径。** [更新脚本](../../outputs/Update-Project.ps1)、[程序清单](../../outputs/program-files.list)和 `version.txt` 被历史更新器直接读取，不能搬走，也不要改成转发，所以本目录没有 Windows 实现。
- **面板接口。** [update.cjs](panel/update.cjs) 的 `createProgramUpdate` 提供 `version`、`read`、`check` 和 `apply`，对应 GET `/api/update`、POST `/api/update-check` 和 `/api/update-project`。打开面板只读本地版本，点“检查更新”才联网，结果只留在内存，一小时后失效。[页面脚本](panel/view.js)、[提示卡片](panel/view.html)和[检查按钮](panel/button.html)由[面板资源](../../FEATURES.md#面板资源)组装。命令和参数由 [system.cjs](../../panel/system.cjs) 限定。
- **重启。** 替换成功后由[面板服务](../../panel/server.cjs)按原文件名重启，继承端口和令牌。替换失败时不重启，可以直接再试。Git 检出提示使用 git pull。
- **预检。** 归档、版本、源码特征和两份清单全部通过后才替换第一个文件，失败时旧安装保持不变。取包前后核验固定出口，不跟随跳转，不直连。
- **复制。** 逐文件覆盖，`version.txt` 最后写入。没有自动回滚，中断后靠重试恢复。保留个人配置、未知文件和旧版残留文件。

```sh
node --test modules/program-update/tests/panel.cjs
```

更新脚本的测试在 Windows 运行。[升级基线](tests/update-baseline.md)说明历史样本和限制。

```powershell
python -Bu work/tests/test-update-history.py
powershell.exe -NoProfile -ExecutionPolicy Bypass -File work/tests/Test-Update.ps1 <仓库> <提交>
```

两条都测试已提交的内容，在本机运行时离线。CI 里的 `Test-Update.ps1` 会下载已发布的提交。它调用 [test-update-guard.py](tests/test-update-guard.py) 检查取包前后的出口核验，后者不单独运行。**扩大排查：** 清单或来源规则变化时看 [Linux 部署](../../work/rebuild/guest/README.md)。
