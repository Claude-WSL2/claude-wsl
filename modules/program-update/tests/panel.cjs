const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { startPanel, ok } = require('../../../work/tests/panel-api.cjs');

function fixture(t, { version = '', ...overrides }) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'program-update-'));
  fs.mkdirSync(path.join(root, 'runtime/proxy'), { recursive: true });
  fs.writeFileSync(path.join(root, 'version.txt'), version);
  return startPanel(t, root, overrides);
}

test('a new version is offered and installed', async t => {
  const [old, next] = ['a'.repeat(40), 'b'.repeat(40)];
  let checks = 0;
  const f = await fixture(t, { version: `${old} 2026-12-01\n`, latestVersion: async () => { checks++; return { ...ok, out: `${next} 2026-12-25` }; },
    updateProject: async (root, sha) => { f.calls.push('replace ' + sha); return ok; } });
  const cold = (await f.request('/api/update')).json();
  assert.equal(cold.version.sha, old);
  assert.equal(cold.available, false);
  assert.match((await f.request('/api/update-project', {})).text, /检查更新/);
  assert.equal(checks, 0);
  const state = (await f.request('/api/update-check', {})).json();
  assert.deepEqual([state.available, state.version.date, state.latest.date], [true, '2026-12-01', '2026-12-25']);
  await f.request('/api/update');
  assert.equal(checks, 1, 'GitHub is not asked on every page load');
  assert.equal((await f.request('/api/update-project', {})).json().ok, true);
  await new Promise(r => setTimeout(r, 600));
  assert.deepEqual(f.calls, ['replace ' + next, 'restart']);
  assert.equal((await f.request('/api/status')).json().version, old, 'the page compares this to notice the new process');
});

test('updates are refused when there is nothing to do or it is unsafe', async t => {
  const sha = 'a'.repeat(40);
  const same = await fixture(t, { version: `${sha} 2026-12-01`, latestVersion: async () => ({ ...ok, out: `${sha} 2026-12-01` }), updateProject: () => assert.fail('replaced') });
  await same.request('/api/update-check', {});
  assert.match((await same.request('/api/update-project', {})).text, /已经是最新/);
  let online = true;
  const offline = await fixture(t, { version: 'b'.repeat(40) + ' 2026-01-01',
    latestVersion: async () => online ? { ...ok, out: sha + ' 2026-12-01' } : { code: 1, out: '', err: 'x' } });
  assert.equal((await offline.request('/api/update-check', {})).json().available, true);
  online = false;
  assert.match((await offline.request('/api/update-check', {})).json().error, /固定 IP.*重试/);
  assert.equal((await offline.request('/api/update')).json().available, false);
  assert.match((await offline.request('/api/update-project', {})).text, /检查更新/);
  const clone = await fixture(t, { version: '$Format:%H %cs$', latestVersion: () => assert.fail('Git checkout') });
  fs.mkdirSync(path.join(clone.dir, '../../.git'));
  assert.equal((await clone.request('/api/update-check', {})).json().clone, true);
  assert.match((await clone.request('/api/update-project', {})).text, /git pull/);
});

test('a failed replacement keeps the running panel and can be tried again', async t => {
  const [old, next] = ['a'.repeat(40), 'b'.repeat(40)];
  let code = 1;
  const f = await fixture(t, { version: `${old} 2026-12-01`, latestVersion: async () => ({ ...ok, out: `${next} 2026-12-25` }),
    updateProject: async () => ({ ...ok, code, err: '更新包文件不完整' }) });
  await f.request('/api/update-check', {});
  const failed = (await f.request('/api/update-project', {})).json();
  assert.equal(failed.ok, false);
  assert.match(failed.steps.at(-1).detail, /更新包文件不完整/);
  await new Promise(r => setTimeout(r, 600));
  assert.deepEqual(f.calls, []);
  code = 0;
  assert.equal((await f.request('/api/update-project', {})).json().ok, true);
  await new Promise(r => setTimeout(r, 600));
  assert.deepEqual(f.calls, ['restart']);
});
