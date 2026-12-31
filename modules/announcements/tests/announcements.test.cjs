const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { createAnnouncements } = require('../announcements.cjs');

const edition = (title, date = '2026-12-27') => ({
  date, items: [{ title, summary: '简介', detail: '详情', icon: 'news' }],
});

function install(t, archive) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'announcements-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const dir = path.join(root, 'panel/updates');
  fs.mkdirSync(dir, { recursive: true });
  fs.mkdirSync(path.join(root, 'runtime'));
  fs.writeFileSync(path.join(root, 'panel/updates.json'), JSON.stringify(archive));
  return {
    start: () => createAnnouncements(root),
    receipt: path.join(root, 'runtime/update-notes-read'),
    add: (name, entry) => fs.writeFileSync(path.join(dir, name), JSON.stringify(entry)),
  };
}

test('announcements preserve same-day archive order after files sorted by descending name', t => {
  const archive = [edition('甲'), edition('乙')];
  const f = install(t, archive);
  const a = edition('早'), b = edition('晚甲'), c = edition('晚乙');
  f.add('2026-12-27-110000-a.json', a);
  f.add('2026-12-27-120000-a.json', b);
  f.add('2026-12-27-120000-b.json', c);
  f.add('2026-12-27-240000-invalid.json', a);
  f.add('2026-12-28-110000-mismatch.json', a);
  f.add('2026-12-27-140000-broken.json', { date: a.date, items: [null] });
  assert.deepEqual(f.start().read().editions, [c, b, a, ...archive]);
});

test('announcements retain the running snapshot and locate a backfill after restart', t => {
  const today = edition('今'), old = edition('旧', '2026-12-25');
  const f = install(t, [today, old]);
  const running = f.start();
  const { id } = running.read();
  assert.equal(running.markRead(id), true);
  const before = fs.readFileSync(f.receipt);
  const late = edition('补发', '2026-12-26');
  f.add('2026-12-26-235959-late.json', late);
  assert.equal(running.read().firstUnread, -1);
  const next = f.start();
  const notes = next.read();
  assert.equal(notes.firstUnread, 1);
  assert.deepEqual(notes.editions[notes.firstUnread], late);
  assert.equal(next.markRead(id), false);
  assert.deepEqual(fs.readFileSync(f.receipt), before);
  assert.equal(next.markRead(notes.id), true);
  const saved = fs.readFileSync(f.receipt);
  assert.equal(next.markRead(notes.id), true);
  assert.deepEqual(fs.readFileSync(f.receipt), saved);
  assert.equal(f.start().read().unread, false);
});

test('announcements honor intact legacy receipt lines only within their installation', t => {
  const entries = [edition('甲'), edition('乙')];
  const a = install(t, entries), b = install(t, entries);
  const keys = entries.map(entry => createHash('sha256').update(JSON.stringify(entry)).digest('hex'));
  fs.writeFileSync(a.receipt, keys[0] + '\nbroken\n' + keys[1].slice(0, 12));
  const local = a.start(), other = b.start();
  assert.equal(local.read().firstUnread, 1);
  assert.equal(other.read().firstUnread, 0);
  assert.equal(local.markRead(local.read().id), true);
  assert.equal(fs.readFileSync(a.receipt, 'utf8'), keys.join('\n'));
  assert.equal(fs.existsSync(b.receipt), false);
  assert.equal(other.read().unread, true);
  fs.writeFileSync(a.receipt, 'corrupt');
  assert.equal(local.read().firstUnread, 0);
});
