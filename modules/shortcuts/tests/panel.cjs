const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { startPanel, ok } = require('../../../work/tests/panel-api.cjs');
const { shortcutArgs } = require('../panel/shortcuts.cjs');

function fixture(t, overrides) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'shortcuts-'));
  fs.mkdirSync(path.join(root, 'runtime/proxy'), { recursive: true });
  return startPanel(t, root, overrides);
}

test('shortcut arguments preserve the script path and pass a single change list', () => {
  const root = path.resolve('path & spaces');
  const args = ['-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', path.join(root, 'outputs', 'Shortcuts.ps1')];
  assert.deepEqual(shortcutArgs(root), [...args, 'list']);
  assert.deepEqual(shortcutArgs(root, ['add.menu.code', 'drop.desktop.files']),
    [...args, 'apply', '-Changes', 'add.menu.code,drop.desktop.files']);
});

test('shortcut listing and removal skip guest probes and propagate Windows errors', async t => {
  let probes = 0;
  const f = await fixture(t, {
    distro: async () => { probes++; return 'stopped'; },
    guestState: async () => { probes++; throw new Error('Unexpected start'); },
    shortcuts: async () => ({ ...ok, code: 1, err: 'blocked' }),
  });
  const response = await f.request('/api/shortcuts');
  assert.equal(response.status, 502);
  assert.deepEqual(response.json(), { error: 'blocked' });
  const result = await f.request('/api/shortcuts', { changes: ['drop.menu.desktop'] });
  assert.equal(result.json().ok, false);
  assert.equal(probes, 0);
});

test('shortcut changes are limited to known apps and locations, never arbitrary launch commands', async t => {
  const writes = [];
  const f = await fixture(t, {
    shortcuts: async (_, changes) => {
      if (changes) writes.push(changes);
      return { ...ok, out: '{"desktop.code":true,"menu.shell":null}' };
    },
  });
  const request = changes => f.request('/api/shortcuts', { changes });
  assert.deepEqual((await f.request('/api/shortcuts')).json(), { 'desktop.code': true, 'menu.shell': null });
  for (const bad of [[], [1], ['add.desktop.code --help'], ['add.desktop.code,add.menu.shell'], ['add.desktop.maintenance'],
    ['add.desktop.code', 'drop.desktop.code'], ['add.unknown.panel'], ['drop.menu.unknown'], 'add.menu.code']) {
    assert.equal((await request(bad)).status, 400);
  }
  for (const missing of ['desktop', 'browser', 'files', 'trial']) {
    assert.equal((await request(['add.menu.' + missing])).json().ok, false);
  }
  const allowed = ['add.menu.shell', 'add.desktop.code', 'drop.desktop.files'];
  assert.equal((await request(allowed)).json().ok, true);
  assert.deepEqual(writes, [allowed]);
});

test('shortcuts use the saved component list without starting a stopped guest', async t => {
  const writes = [];
  const f = await fixture(t, {
    distro: async () => 'stopped',
    guestState: async () => { throw new Error('Unexpected guest start'); },
    shortcuts: async (_, edits) => { writes.push(edits); return ok; },
  });
  const save = changes => f.request('/api/shortcuts', { changes });
  assert.equal((await save(['add.desktop.panel'])).json().ok, true);
  assert.equal((await save(['add.desktop.code'])).json().ok, false);
  fs.writeFileSync(path.join(f.dir, '../components.json'), '["core","gui","desktop"]');
  const edits = ['add.menu.trial', 'add.desktop.desktop', 'add.menu.browser', 'add.menu.files'];
  assert.equal((await save(edits)).json().ok, true);
  assert.deepEqual(writes, [['add.desktop.panel'], edits]);
});

test('Claude Desktop starts hidden through the shortcut launcher and reports spawn failures', async t => {
  const { open } = require('../../../panel/system.cjs');
  const { EventEmitter } = require('node:events');
  const root = path.resolve('desktop path & test');
  await open(root, 'desktop', false, null, (file, args, opts) => {
    assert.equal(path.basename(file), 'powershell.exe');
    assert.deepEqual(args.slice(-4), ['-File', path.join(root, 'outputs', 'Start-App.ps1'), 'desktop', '-Detach']);
    assert.equal(opts.windowsHide, true);
    assert.equal(opts.stdio, 'ignore');
    assert.equal(opts.shell, undefined);
    const child = new EventEmitter();
    process.nextTick(() => child.emit('exit', 0));
    return child;
  });
  const f = await fixture(t, { open: () => open(root, 'desktop', false, null, () => {
    const child = new EventEmitter();
    process.nextTick(() => child.emit('error', new Error('ENOENT')));
    return child;
  }) });
  assert.match((await f.request('/api/open', { name: 'desktop' })).json().error, /PowerShell/);
});
