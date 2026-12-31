// Title, hint, then the buttons: action, text, and a full name for screen readers.
const MOVE = [
  ['导入项目', '把 Windows 里的项目复制到 ~/projects', ['import-project', '选择', '导入项目']],
  ['挂载项目', '直接访问 Windows 原目录，默认只读', ['mount-project', '挂载', '挂载项目'], ['unmount-project', '取消挂载', '查看或取消挂载']],
  ['导入文件或文件夹', '保存到 ~/Downloads/Imports', ['import-files', '文件', '导入文件'], ['import-folder', '文件夹', '导入文件夹']],
  ['粘贴截图或文件', '把剪贴板内容交给 Claude Code', ['paste', '粘贴', '粘贴截图或文件']],
  ['管理导入附件', '筛选和清理 Linux 副本', ['preview-imports', '管理', '管理附件']],
  ['导出项目', '打包成 ZIP，存到 Windows 的“下载”', ['export', '导出', '导出项目']],
];
