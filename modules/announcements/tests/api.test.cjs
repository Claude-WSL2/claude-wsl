const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { startPanel } = require('../../../work/tests/panel-api.cjs');

function fixture(t, overrides, prepare) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'announcement-api-'));
  fs.mkdirSync(path.join(root, 'runtime/proxy'), { recursive: true });
  if (overrides.version) fs.writeFileSync(path.join(root, 'version.txt'), overrides.version);
  prepare(root);
  return startPanel(t, root, overrides);
}

test('local announcements work offline and keep receipts across restarts, not across same-day changes', async t => {
  const edition = title => ({ date: '2026-12-27', items: [{ title, summary: '介绍', detail: '说明', icon: 'news' }] });
  const first = edition('第一次更新'), second = edition('第二次更新');
  const boot = (entries, read) => fixture(t, { version: '$Format:%H %cs$' }, root => {
    fs.mkdirSync(path.join(root, 'panel'));
    fs.writeFileSync(path.join(root, 'panel/updates.json'), JSON.stringify(entries));
    if (read) fs.writeFileSync(path.join(root, 'runtime/update-notes-read'), read);
  });
  const f = await boot([first]);
  const wrong = { 'X-Panel-Token': 'wrong' };
  assert.equal((await f.request('/api/updates', null, wrong)).status, 401);
  const current = (await f.request('/api/updates')).json();
  assert.deepEqual(current.editions, [first]);
  assert.equal(current.unread, true);
  const id = current.id;
  assert.equal((await f.request('/api/updates-read', { id }, wrong)).status, 401);
  assert.equal((await f.request('/api/updates')).json().unread, true);
  assert.equal((await f.request('/api/updates-read', { id })).status, 200);
  assert.equal((await f.request('/api/updates')).json().unread, false);
  const read = fs.readFileSync(path.join(f.dir, '../update-notes-read'), 'utf8');
  assert.match(read, /^[a-f0-9]{64}$/);
  const restarted = await boot([first], read);
  assert.equal((await restarted.request('/api/updates')).json().unread, false);
  const newer = await boot([second, first], read);
  assert.equal((await newer.request('/api/updates-read', { id })).status, 400);
  const next = (await newer.request('/api/updates')).json();
  assert.deepEqual(next.editions, [second, first]);
  assert.equal(next.unread, true);
  assert.notEqual(next.id, id);
});

test('independent announcements sort by date and time and late arrivals remain visible', async t => {
  const boot = (late, receipt) => fixture(t, {}, root => {
    const dir = path.join(root, 'panel/updates');
    fs.mkdirSync(dir, { recursive: true });
    const edition = (date, title) => ({ date, items: [{ title, icon: 'news', summary: '简介', detail: '详情' }] });
    const today = '2026-12-27';
    const write = (name, data) => fs.writeFileSync(path.join(dir, name), JSON.stringify(data));
    write(today + '-120000-b.json', edition(today, '中午'));
    write(today + '-130000-a.json', edition(today, '下午'));
    write(today + '-140000-bad.json', null);
    fs.writeFileSync(path.join(dir, today + '-150000-broken.json'), '{');
    fs.writeFileSync(path.join(dir, '../updates.json'), JSON.stringify([
      edition('2026-12-25', '旧刊'), edition(today, '同日旧刊')]));
    if (late) write('2026-12-26-235959-late.json', edition('2026-12-26', '补发'));
    if (receipt) fs.writeFileSync(path.join(root, 'runtime/update-notes-read'), receipt);
  });
  const first = await boot(false);
  const notes = (await first.request('/api/updates')).json();
  assert.deepEqual(notes.editions.map(e => e.items[0].title), ['下午', '中午', '同日旧刊', '旧刊']);
  await first.request('/api/updates-read', { id: notes.id });
  const read = fs.readFileSync(path.join(first.dir, '../update-notes-read'), 'utf8');
  const late = await boot(true, read);
  const next = (await late.request('/api/updates')).json();
  assert.equal(next.unread, true);
  assert.equal(next.editions[next.firstUnread].items[0].title, '补发');
  assert.equal((await late.request('/api/updates-read', { id: notes.id })).status, 400);
  await late.request('/api/updates-read', { id: next.id });
  assert.equal((await late.request('/api/updates')).json().unread, false);
});

test('missing or unreadable announcements do not block the panel', async t => {
  const f = await fixture(t, {}, root => {
    fs.mkdirSync(path.join(root, 'panel'));
    fs.writeFileSync(path.join(root, 'panel/updates.json'), '{');
  });
  assert.equal((await f.request('/api/updates')).json(), null);
  assert.equal((await f.request('/api/updates-read', {})).status, 400);
  assert.equal((await f.request('/api/status')).status, 200);
});
