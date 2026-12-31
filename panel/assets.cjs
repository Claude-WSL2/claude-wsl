// Only these local files enter the page. Template markers never select paths.
const fs = require('node:fs');
const path = require('node:path');

const { checkReparsePoints } = require('../work/rebuild/guest/sources.cjs');
const root = path.dirname(__dirname);
const fragments = [
  ['launch-button.html', 'modules/launch/panel/launch-button.html'],
  ['launch.html', 'modules/launch/panel/launch.html'],
  ['launch.js', 'modules/launch/panel/launch.js'],
  ['announcements-button.html', 'modules/announcements/panel/button.html'],
  ['announcements-icons.html', 'modules/announcements/panel/icons.html'],
  ['announcements.css', 'modules/announcements/panel/view.css'],
  ['announcements.html', 'modules/announcements/panel/view.html'],
  ['announcements.js', 'modules/announcements/panel/view.js'],
  ['moved.css', 'panel/moved.css'],
  ['moved.html', 'panel/moved.html'],
  ['moved.js', 'panel/moved.js'],
  ['program-update-button.html', 'modules/program-update/panel/button.html'],
  ['program-update.html', 'modules/program-update/panel/view.html'],
  ['program-update.js', 'modules/program-update/panel/view.js'],
  ['projects-explorer.html', 'modules/projects/panel/explorer.html'],
  ['projects-explorer.js', 'modules/projects/panel/explorer.js'],
  ['projects-render-transfers.js', 'modules/projects/panel/render-transfers.js'],
  ['projects-transfers.html', 'modules/projects/panel/transfers.html'],
  ['projects-transfers.js', 'modules/projects/panel/transfers.js'],
  ['shortcuts-button.html', 'modules/shortcuts/panel/shortcuts-button.html'],
  ['shortcuts-events.js', 'modules/shortcuts/panel/shortcuts-events.js'],
  ['shortcuts.css', 'modules/shortcuts/panel/shortcuts.css'],
  ['shortcuts.html', 'modules/shortcuts/panel/shortcuts.html'],
  ['shortcuts.js', 'modules/shortcuts/panel/shortcuts.js'],
];

function validate() {
  const names = new Set(), files = new Set(['panel/index.html']);
  const asset = /^[a-z0-9]+(?:-[a-z0-9]+)*\.(html|css|js)$/;
  const directory = /^(?:modules\/(?:(?:apps|access)\/|(?!apps\/|access\/))[a-z0-9]+(?:-[a-z0-9]+)*\/)?panel$/;
  for (const [name, file] of fragments) {
    const parts = file.split('/');
    const base = parts.pop();
    if (!directory.test(parts.join('/')) || !asset.test(name) || !asset.test(base) ||
        path.extname(name) !== path.extname(base) ||
        [parts.at(-2), base].some(part => /^(con|prn|aux|nul|com\d|lpt\d)(\.|$)/.test(part)))
      throw new Error('面板资源映射无效。');
    if (files.has(file) || names.has(name)) throw new Error('面板资源重复登记：' + name);
    names.add(name);
    files.add(file);
  }
  const dirs = new Set(['.']);
  for (const file of files) {
    let dir = '.';
    for (const part of file.split('/').slice(0, -1)) {
      dir = path.join(dir, part);
      if (!fs.lstatSync(path.join(root, dir), { throwIfNoEntry: false })?.isDirectory())
        throw new Error('面板资源目录缺失或为链接：' + dir);
      dirs.add(dir);
    }
    const stat = fs.lstatSync(path.join(root, file), { throwIfNoEntry: false });
    if (!stat?.isFile() || stat.nlink !== 1) throw new Error('面板资源缺失或不是独立文件：' + file);
  }
  checkReparsePoints(root, [...dirs, ...files]);
}

function read(name) {
  const text = fs.readFileSync(path.join(root, name), 'utf8');
  if (!text.trim()) throw new Error(`面板资源为空：${name}`);
  return text;
}

function compose() {
  validate();
  let page = read('panel/index.html');
  for (const [name, file] of fragments) {
    const marker = name.endsWith('.html') ? `<!--panel:${name}-->` : `/*panel:${name}*/`;
    const parts = page.split(marker);
    if (parts.length !== 2) throw new Error(`面板占位符必须出现一次：${marker}`);
    const source = read(file);
    if (/<!--panel:|\/\*panel:|__NONCE__/.test(source)) throw new Error(`面板片段不能包含占位符：${name}`);
    page = parts[0] + source.replace(/\r?\n$/, '') + parts[1];
  }
  if (/<!--panel:|\/\*panel:/.test(page)) throw new Error('面板存在未登记的资源占位符。');
  if (page.split('__NONCE__').length !== 3 ||
      !page.includes('<style nonce="__NONCE__">') || !page.includes('<script nonce="__NONCE__">'))
    throw new Error('面板样式和脚本必须各有一个 nonce 占位符。');
  return page;
}

// Load once with server.cjs, before listening. In-place updates take effect on restart.
module.exports = compose();
