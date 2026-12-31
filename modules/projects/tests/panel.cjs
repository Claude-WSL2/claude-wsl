const { test } = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');

const { pageTest, openPage } = require('../../../work/tests/panel-page.cjs');

module.exports = function register(fixture) {
  pageTest('project controls send only their command and respect Explorer cancellation', async t => {
    const { evaluate } = await openPage(t, await fixture(t));
    const seen = await evaluate(async () => {
      const calls = [];
      responses['/api/open'] = options => { calls.push(JSON.parse(options.body)); return { ok: true }; };
      for (const b of $('move').querySelectorAll('button')) await b.onclick();
      responses['/api/explorer'] = options => {
        const body = JSON.parse(options.body);
        calls.push(body);
        return body.allowStart ? { ok: true } : { stopped: true };
      };
      const projects = $('explorer').querySelector('[data-folder="projects"]');
      window.confirm = () => false;
      await projects.onclick();
      window.confirm = () => true;
      await projects.onclick();
      return calls;
    });
    assert.deepEqual(seen, [
      { name: 'import-project' }, { name: 'mount-project' }, { name: 'unmount-project' }, { name: 'import-files' }, { name: 'import-folder' },
      { name: 'paste' }, { name: 'preview-imports' }, { name: 'export' },
      { folder: 'projects' }, { folder: 'projects' }, { folder: 'projects', allowStart: true },
    ]);
  });

  test('project commands reject unknown actions and report launch failure without retry', async t => {
    const calls = [];
    const f = await fixture(t, { open: async (_, name, hold, point) => {
      calls.push([name, hold, point]);
      throw new Error('private launch detail');
    } });
    for (const name of ['import-unknown', 'clean-imports', 'export & calc', ['paste']])
      assert.equal((await f.request('/api/open', { name })).status, 400);
    const result = await f.request('/api/open', { name: 'import-project', center: [1, 2] });
    assert.equal(result.status, 400);
    assert.match(result.json().error, /无法启动 Windows 启动器/);
    assert.doesNotMatch(result.text, /private launch detail/);
    assert.deepEqual(calls, [['import-project', true, null]]);
  });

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
    for (const name of ['code', 'import-files', 'import-folder', 'import-project', 'mount-project', 'unmount-project', 'paste', 'export', 'diagnose']) await f.request('/api/open', { name });
    assert.deepEqual(seen, [['code', false], ['import-files', true], ['import-folder', true], ['import-project', true], ['mount-project', true], ['unmount-project', true], ['paste', true], ['export', true], ['diagnose', true]]);
  });
};
