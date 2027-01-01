// Shared by Setup.ps1 (one ASCII archive member per line) and the local panel.
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

const manifest = 'work/rebuild/guest/files.json';
const components = 'work/rebuild/guest/components.json';
const required = [manifest, components, 'work/rebuild/guest/deploy.py',
  'modules/setup/linux/bootstrap.sh', 'modules/setup/linux/policy-rc.d'];

function validPart(name) {
  return /^[A-Za-z0-9_.+-]+$/.test(name) && !name.endsWith('.') &&
    !/^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)/i.test(name);
}

// Keep this grammar in sync with deploy.py. Never normalize user input first.
function sourceNames(rows) {
  if (!Array.isArray(rows) || !rows.length) throw new Error('Linux 文件清单为空或格式错误');
  const names = new Map();
  const seen = new Map(required.map(file => [file.toLowerCase(), file]));
  for (const row of rows) {
    const name = row?.source;
    const parts = typeof name === 'string' ? name.split('/') : [];
    const moduleFile = (parts.length === 4 && ['modules', 'shared'].includes(parts[0]) ||
      parts.length === 5 && parts[0] === 'modules' && ['apps', 'access'].includes(parts[1])) &&
      parts.at(-2) === 'linux' && /^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(parts.at(-3)) &&
      validPart(parts.at(-3));
    if (!(parts.length === 1 || moduleFile) || !validPart(parts.at(-1)))
      throw new Error('Linux 文件来源无效');
    const file = moduleFile ? name : 'work/linux/' + name;
    const key = file.toLowerCase();
    if (seen.has(key) && seen.get(key) !== file) throw new Error('Linux 文件名大小写冲突');
    seen.set(key, file);
    names.set(name, file);
  }
  return names;
}

function guestSources(root) {
  const dirs = new Map();
  function check(file) {
    let parent = '';
    for (const part of file.split('/')) {
      if (!dirs.has(parent)) {
        const dir = path.join(root, parent);
        if (!fs.lstatSync(dir).isDirectory()) throw new Error('Linux 来源目录无效：' + parent);
        dirs.set(parent, new Set(fs.readdirSync(dir)));
      }
      if (!dirs.get(parent).has(part)) throw new Error('缺少 Linux 文件或大小写错误：' + file);
      parent = parent ? parent + '/' + part : part;
    }
    const stat = fs.lstatSync(path.join(root, file));
    if (!stat.isFile() || stat.nlink !== 1) throw new Error('Linux 来源必须是普通文件：' + file);
  }
  const decoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
  function read(file) {
    check(file);
    return decoder.decode(fs.readFileSync(path.join(root, file)));
  }
  const text = read(manifest);
  const rows = JSON.parse(text);
  const names = sourceNames(rows);
  // JSON.parse collapses duplicate keys. Count key tokens before accepting these flat records.
  const keys = text.match(/"(?:[^"\\]|\\.)*"\s*:/g);
  if (keys?.length !== rows.reduce((n, row) => n + Object.keys(row).length, 0))
    throw new Error('Linux 文件清单有重复或嵌套字段');
  const known = JSON.parse(read(components));
  const targets = new Set();
  for (const row of rows) {
    if (typeof row.component !== 'string' || !Object.hasOwn(known, row.component))
      throw new Error('Linux 安装组件无效');
    if (typeof row.path !== 'string' || !row.path.startsWith('/') || row.path.includes('\0') ||
        row.path.split('/').includes('..') || targets.has(path.posix.normalize(row.path)))
      throw new Error('Linux 安装目标无效或重复');
    targets.add(path.posix.normalize(row.path));
  }
  const files = [...new Set([...required, ...names.values()])].sort();
  for (const file of files) if (file !== manifest && file !== components) check(file);
  checkReparsePoints(root, ['.', ...[...dirs.keys()].filter(Boolean), ...files]);
  return { rows, names, files };
}

function checkReparsePoints(root, paths) {
  if (process.platform === 'win32') {
    // lstat identifies junctions and symlinks, but not every Windows reparse tag.
    execFileSync(path.join(process.env.SystemRoot, 'System32/WindowsPowerShell/v1.0/powershell.exe'),
      ['-NoProfile', '-NonInteractive', '-Command', `
        $ErrorActionPreference = 'Stop'
        while ($null -ne ($item = [Console]::ReadLine())) {
          if ([IO.File]::GetAttributes($item) -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point: $item" }
        }`], { cwd: root, windowsHide: true, input: paths.join('\n') });
  }
}

module.exports = { sourceNames, guestSources, checkReparsePoints };
if (require.main === module) {
  try { console.log(guestSources(process.argv[2]).files.join('\n')); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
