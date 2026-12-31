# 程序更新

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [更新脚本](../../outputs/Update-Project.ps1)检查主线、按提交取 ZIP、预检并复制。面板的 `/api/update-check`、`/api/update-project` 调用它，成功后按原文件名重启。`Claude-WSL.cmd update` 更新的是 Linux 应用，归[应用维护](../../modules/app-maintenance/README.md)。
- **保留原路径。** 更新脚本、[程序清单](../../outputs/program-files.list)和 `version.txt` 被历史更新器直接读取，不能搬走。
- **预检。** 归档、版本、源码特征和两份清单全部通过后才替换第一个文件，失败时旧安装保持不变。取包前后核验固定出口，不跟随跳转，不直连。
- **复制。** 逐文件覆盖，`version.txt` 最后写入。没有自动回滚，中断后靠重试恢复。保留个人配置、未知文件和旧版残留文件。

测试在 Windows 运行，前两条离线。[升级基线](../../work/tests/update-baseline.md)说明历史样本和限制。

```powershell
python -Bu work/tests/test-update-history.py
python -B work/tests/test-update-guard.py
```

`Test-Update.ps1 <仓库> <提交>` 会下载已发布的提交，由 CI 运行。**扩大排查：** 清单或来源规则变化时看 [Linux 部署](../../work/rebuild/guest/README.md)，重启异常时看[面板服务](../../panel/server.cjs)。
