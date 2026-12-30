const path = require('node:path');
const config = require('../../../panel/config.cjs');

function shortcutArgs(root, changes) {
  return ['-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File',
    path.join(root, 'outputs', 'Shortcuts.ps1'), ...(changes ? ['apply', '-Changes', changes.join(',')] : ['list'])];
}

function apply(input, { runJob, installedComponents, save }) {
  const changes = input?.changes;
  const valid = /^(add|drop)\.(desktop|menu)\.(panel|code|desktop|browser|files|shell|trial)$/;
  if (!Array.isArray(changes) || !changes.length || changes.length > 14 ||
      changes.some(c => typeof c !== 'string' || !valid.test(c)) ||
      new Set(changes.map(c => c.split('.').slice(1).join('.'))).size !== changes.length)
    throw new config.InputError('快捷方式选项无效。');
  return runJob('应用快捷方式', async step => {
    const parts = { code: 'core', shell: 'core', desktop: 'gui', browser: 'gui', files: 'gui', trial: 'desktop' };
    const needs = changes.filter(c => c.startsWith('add.')).map(c => parts[c.split('.')[2]]).filter(Boolean);
    if (needs.length) {
      const { installed } = await installedComponents();
      if (needs.some(part => !installed?.includes(part))) throw new Error('应用未安装或安装记录已变化，请刷新后重试。');
    }
    await step('更新桌面和开始菜单', () => save(changes));
  });
}

module.exports = { apply, shortcutArgs };
