const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const launch = require('../../../panel/launch.cjs');

test('launch preferences preserve the saved drag choice and restrict temporary options', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), '启动 偏好-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(path.join(root, 'runtime'));
  const saved = { ...launch.read(root, {}).defaults, filePaste: false, dragDrop: true, pointerSize: 1 };
  assert.ok(launch.save(root, saved));
  const env = { XCURSOR_SIZE: '37', CLAUDE_NO_FILE_PASTE: '1' };
  assert.equal(launch.read(root, env).effective.dragDrop, false);
  assert.equal(launch.read(root, env).effective.pointerSize, 37);
  assert.deepEqual(launch.read(root, env, 'filePaste=on,pointerSize=9999').effective,
    { ...saved, filePaste: true, pointerSize: 9999 });
  assert.deepEqual(launch.read(root, {}).saved, saved);
  for (const option of ['pointerSize=01', 'pointerSize=10000', 'filePaste=true', 'filePaste=on=off',
    'nativeDialogs=on,', 'constructor=on', 'HTTP_PROXY=on']) {
    assert.throws(() => launch.read(root, env, option), /Invalid launch option/);
  }
  assert.deepEqual(fs.readdirSync(path.join(root, 'runtime')), ['launch.json']);
  const cli = spawnSync(process.execPath, [require.resolve('../../../panel/launch.cjs'), 'TOKEN=private'],
    { encoding: 'utf8' });
  assert.equal(cli.status, 1);
  assert.equal(cli.stdout, '');
  assert.equal(cli.stderr.trim(), 'Invalid launch option.');
});
