const { test } = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');

module.exports = function register(fixture) {
  test('Explorer receives only the four fixed WSL folders, as single arguments without a shell', async t => {
    const { openFolder } = require('../../../panel/system.cjs');
    const targets = [];
    const launch = (file, args, options) => {
      assert.equal(path.basename(file), 'explorer.exe');
      assert.equal(options.shell, undefined);
      assert.equal(args.length, 1);
      targets.push(args[0]);
      const child = new (require('node:events').EventEmitter)();
      child.unref = () => {};
      queueMicrotask(() => child.emit('spawn'));
      return child;
    };
    const f = await fixture(t, { openFolder: name => openFolder(name, launch, async () => ({ isDirectory: () => true })) });
    const home = String.raw`\\wsl.localhost\Claude-WSL\home\claude`;
    for (const folder of ['home', 'Downloads', 'projects', 'Desktop']) {
      assert.equal((await f.request('/api/explorer', { folder })).json().ok, true);
    }
    for (const folder of ['..', 'projects/..', 'C:\\', '__proto__', ['home'], undefined])
      assert.equal((await f.request('/api/explorer', { folder })).status, 400);
    assert.deepEqual(targets, [home, home + '\\Downloads', home + '\\projects', home + '\\Desktop']);
    assert.deepEqual(f.calls, []);
  });

  test('Explorer skips non-directories and surfaces a failed Windows launch', async () => {
    const { openFolder } = require('../../../panel/system.cjs');
    await assert.rejects(openFolder('../private', assert.fail, assert.fail), /Invalid Linux directory/);
    const inspect = directory => async () => ({ isDirectory: () => directory });
    await assert.rejects(openFolder('Desktop', assert.fail, inspect(false)), /directory unavailable/);
    await assert.rejects(openFolder('home', () => {
      const child = new (require('node:events').EventEmitter)();
      queueMicrotask(() => child.emit('error', new Error('launch failed')));
      return child;
    }, inspect(true)), /launch failed/);
  });

  test('Explorer checks WSL before touching a share and reports failures', async t => {
    let state = 'stopped', attempts = 0;
    const f = await fixture(t, {
      distro: async () => state,
      openFolder: async () => { if (++attempts > 1) throw new Error('unavailable'); },
    });
    const open = allowStart => f.request('/api/explorer', { folder: 'projects', allowStart });
    for (const flag of [undefined, false, 'true']) assert.equal((await open(flag)).json().stopped, true);
    assert.equal(attempts, 0);
    assert.equal((await open(true)).json().ok, true);
    state = 'missing';
    assert.equal((await open(true)).status, 400);
    state = 'unknown';
    assert.equal((await open(true)).status, 503);
    assert.equal(attempts, 1);
    state = 'running';
    assert.match((await open()).json().error, /资源管理器/);
    assert.equal(attempts, 2);
  });

  test('windows whose result has to be read stay open', async t => {
    const seen = [];
    const f = await fixture(t, { open: (root, name, hold) => seen.push([name, hold]) });
    for (const name of ['code', 'import-files', 'import-folder', 'import-project', 'paste', 'export', 'diagnose']) await f.request('/api/open', { name });
    assert.deepEqual(seen, [['code', false], ['import-files', true], ['import-folder', true], ['import-project', true], ['paste', true], ['export', true], ['diagnose', true]]);
  });
};
