# 更新公告

[announcements.cjs](announcements.cjs) 负责本地公告快照、排序和已读回执。新增一期遵循[公告规范](../../FEATURES.md#公告)，无需修改模块。程序版本检查和程序更新归[程序更新](../program-update/README.md)。

## 调用与状态

- 面板为每个安装根目录调用一次 `createAnnouncements(root)`。启动时读取 `panel/updates/` 中符合 `noteFile` 的文件，再读取 `panel/updates.json`。日期倒序，同日独立文件按文件名倒序排在旧刊之前，旧刊保持原顺序。文件变化在面板服务重启后生效。
- GET `/api/updates` 调用 `read()`，返回 `{ id, editions, unread, firstUnread }`。每次都重读本安装的 `runtime/update-notes-read`，首个未读下标从零开始，全部已读为 -1。页面用该下标打开补发的旧日期公告。
- 关闭公告时页面通过 POST `/api/updates-read` 交回快照 id。`markRead(id)` 匹配后写入整份快照的键并返回 true。每个键为单期 JSON.stringify 结果的 SHA-256 十六进制值，按顺序以 LF 分隔，快照 id 为这段文本的 SHA-256。沿用旧回执，重复确认内容相同。
- [面板服务](../../panel/server.cjs) 保留路由、Host、Origin、令牌、请求大小、操作互斥与错误响应，并继续导出 `noteFile` 供既有工具使用。[页面脚本](panel/view.js) 负责展示和触发回执。
- [资源清单](../../panel/assets.cjs) 将 [图标](panel/icons.html)、[入口](panel/button.html)、[弹窗](panel/view.html)、[样式](panel/view.css) 和脚本插回公共页面原位置。公共页面仅在首次状态允许时调用 `openIssue(true)`。自动打开定位首条未读，手动打开从最新一期开始。

## 故障和验证

跳过无法解析或字段不完整的公告。无有效公告时读取返回 null。回执缺失或不可读时全部视为未读，损坏行不影响其他完整键。无快照或 id 已过期时返回 false，服务响应 400，保留原回执。写入异常由服务处理，检查 runtime 写权限后重试。

在仓库根目录运行 `node --test modules/announcements/tests/announcements.test.cjs modules/announcements/tests/api.test.cjs`，仅使用 Node 和临时目录。接口、页面和公告规范运行 `node --test work/tests/test-panel.cjs`。
