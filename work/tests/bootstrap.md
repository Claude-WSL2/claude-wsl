# 制作 Windows x64 完整包

在可信、干净的候选提交根目录用 Git 和 Python 3.10+ 运行。输入目录只需按 [锁文件](../../outputs/bootstrap.json) 中的 file 放置四份原件，另放对应源码标签根目录的 LICENSE，分别命名为 mihomo-LICENSE 和 WSL-LICENSE。不要把私有运行目录当介质。使用支持硬链接的本地 NTFS 输出目录，每次指定新文件名。

```powershell
python -B work/tests/bootstrap.py D:\dist\candidate.zip --inputs D:\media
python -B work/tests/bootstrap.py D:\dist\candidate.zip
python -B work/tests/test-bootstrap.py
powershell.exe -NoProfile -File work/tests/Test-Bootstrap.ps1
python -B work/tests/test-bootstrap.py D:\dist\candidate.zip
```

第二条只需同一提交和相邻的 .zip.sha256。最后一条在校验后执行包内 Node，请只对可信候选运行。它在临时副本中以探针替代窗口，运行真实 Claude-WSL.cmd panel，检查有无系统 Node 时都选用私有 Node。随后清空子进程 PATH，以选中的程序启动面板服务，仅请求回环首页，不打开窗口。PowerShell 测试模拟签名和安装进程，不安装系统组件。

程序来自 HEAD 的 git archive、程序清单和独立公告，version.txt 保留提交与日期。只从锁定的 ZIP 取固定成员，原样保存微软介质。runtime/bootstrap/sources.json 记录该包构建时的依赖来源，sha256.json 记录除自身以外的全部文件。校验按提交和锁重新生成预期值，不能用包内自报的摘要替代。ZIP 使用固定时间与无压缩存储。相邻摘要用于传输检查，分发时另经可信渠道公布 SHA-256。

Windows 新装 CI 另用 `python -B work/tests/test-bootstrap.py --runner` 从托管运行器工具缓存或 PATH 选择已安装的 x64 Node 22，在临时目录模拟完整包。缺少该版本即失败，不下载。实包验证还要求精确版本与锁定摘要匹配。

## 放行前

- 合并后在目标 main 提交重新构建，复核公告、版本、签名、许可和外部摘要。在干净 x64 Windows 断网验证面板、WebView2、UAC、取消和重启，再验证现有安装的升级。不要用带实际配置的目录制包。
- 升级依赖时通过核验出口获取官方原件和对应许可，复核上游摘要、微软数字签名、版本、架构、来源及提取后的摘要，一起更新锁，重新构建。WebView2 记录的是安装器文件版本，具体介质由 SHA-256 锁定。不得根据本机文件自动更新锁。
- 核准 Node 及其第三方声明、mihomo GPLv3 的完整对应源码和构建材料提供方式、WSL MSI 所含组件的再分发权利与通知，以及 WebView2 Evergreen Standalone 的微软再分发条款。上游源码链接和仓库 LICENSE 本身不足以完成全部义务。未落实前仅作内部候选，不公开分发。
