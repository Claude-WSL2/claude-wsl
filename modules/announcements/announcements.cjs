const fs = require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');

// The archive date can repeat, and Git checkouts have no version.txt substitution.
// Keep the same snapshot until the updater restarts this process.
const noteFile = /^\d{4}-\d\d-\d\d-(?:[01]\d|2[0-3])[0-5]\d[0-5]\d-[a-z0-9]+(?:-[a-z0-9]+)*\.json$/;
function readNotes(root) {
  const dir = path.join(root, 'panel/updates');
  const editions = [];
  function load(file) {
    try { return JSON.parse(fs.readFileSync(file, 'utf8')); }
    catch { return null; } // A damaged announcement must not hide the others.
  }
  function add(entry) {
    if (/^\d{4}-\d\d-\d\d$/.test(entry?.date) && Array.isArray(entry.items) && entry.items.length &&
        entry.items.every(item => item && ['title', 'summary', 'detail', 'icon'].every(k => typeof item[k] === 'string')))
      editions.push(entry);
  }
  let names = [];
  try { names = fs.readdirSync(dir); } catch {} // Older installations only have the archive.
  for (const name of names.filter(n => noteFile.test(n)).sort().reverse()) {
    const entry = load(path.join(dir, name));
    if (entry?.date === name.slice(0, 10)) add(entry);
  }
  const archive = load(path.join(root, 'panel/updates.json'));
  if (Array.isArray(archive)) archive.forEach(add);
  if (!editions.length) return null;
  // Stable sort preserves filename order and the original order of same-day archive entries.
  editions.sort((a, b) => b.date.localeCompare(a.date));
  const keys = editions.map(entry => createHash('sha256').update(JSON.stringify(entry)).digest('hex'));
  const id = createHash('sha256').update(keys.join('\n')).digest('hex');
  return { id, editions, keys };
}

function createAnnouncements(root) {
  const notes = readNotes(root);
  // WebView2 profiles are temporary. A read receipt belongs to this installation.
  const receipt = path.join(root, 'runtime', 'update-notes-read');
  function read() {
    if (!notes) return null;
    let contents;
    try { contents = fs.readFileSync(receipt, 'utf8'); } catch {}
    const seen = new Set(contents?.split('\n'));
    const firstUnread = notes.keys.findIndex(key => !seen.has(key));
    return { id: notes.id, editions: notes.editions, unread: firstUnread >= 0, firstUnread };
  }

  function markRead(id) {
    if (!notes || id !== notes.id) return false;
    fs.writeFileSync(receipt, notes.keys.join('\n'));
    return true;
  }
  return { read, markRead };
}

module.exports = { createAnnouncements, noteFile };
