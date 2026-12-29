// Only preferences belong here. Never forward arbitrary command arguments or environment.
const fs = require('node:fs');
const path = require('node:path');
const { randomUUID } = require('node:crypto');

const switches = {
  nativeDialogs: 'CLAUDE_NO_NATIVE_DIALOGS',
  filePaste: 'CLAUDE_NO_FILE_PASTE',
  dragDrop: 'CLAUDE_NO_DESKTOP_DROP',
  restoreWindow: 'CLAUDE_NO_DESKTOP_WAKE',
};
const defaults = { version: 1, nativeDialogs: true, filePaste: true, dragDrop: true, restoreWindow: true, pointerSize: 'auto' };
const file = root => path.join(root, 'runtime', 'launch.json');
const size = value => typeof value === 'string' && /^[1-9][0-9]{0,3}$/.test(value);

function valid(value) {
  return value?.version === 1 && Object.keys(value).length === Object.keys(defaults).length &&
    Object.keys(switches).every(k => typeof value[k] === 'boolean') &&
    (value.pointerSize === 'auto' || (Number.isInteger(value.pointerSize) && size(String(value.pointerSize))));
}

function read(root, env = process.env, options = '') {
  let saved = defaults, invalid = false;
  try {
    const data = JSON.parse(fs.readFileSync(file(root), 'utf8').replace(/^\uFEFF/, ''));
    if (!valid(data)) throw new Error('Invalid preferences');
    saved = data;
  } catch (e) { invalid = e.code !== 'ENOENT'; }

  const effective = { ...saved }, overrides = [];
  for (const [key, variable] of Object.entries(switches)) {
    if (['0', '1'].includes(env[variable])) {
      effective[key] = env[variable] === '0';
      overrides.push(variable);
    }
  }
  if (size(env.XCURSOR_SIZE)) {
    effective.pointerSize = Number(env.XCURSOR_SIZE);
    overrides.push('XCURSOR_SIZE');
  }
  for (const option of options ? options.split(',') : []) {
    const [key, value, ...extra] = option.split('=');
    if (extra.length) throw new Error('Invalid launch option');
    if (Object.hasOwn(switches, key) && ['on', 'off'].includes(value)) effective[key] = value === 'on';
    else if (key === 'pointerSize' && (size(value) || value === 'auto'))
      effective.pointerSize = value === 'auto' ? value : Number(value);
    else throw new Error('Invalid launch option');
  }
  effective.dragDrop &&= effective.filePaste;
  return { defaults, saved, effective, overrides, invalid };
}

function save(root, value) {
  if (!valid(value)) return false;
  const target = file(root);
  const temp = target + '.' + randomUUID() + '.tmp';
  try {
    fs.writeFileSync(temp, JSON.stringify(value, null, 2) + '\n', { flag: 'wx' });
    fs.renameSync(temp, target);
  } finally { fs.rmSync(temp, { force: true }); }
  return true;
}

module.exports = { read, save };
if (require.main === module) {
  // Diagnostic output is deliberately limited to the same non-secret fields as the panel.
  try { console.log(JSON.stringify(read(path.resolve(__dirname, '..'), process.env, process.argv[2]))); }
  catch { console.error('Invalid launch option.'); process.exitCode = 1; }
}
