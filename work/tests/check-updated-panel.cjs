// Load the installed panel with a local version response and no desktop services.
const assert = require('node:assert/strict');
const path = require('node:path');
const root = process.cwd();
const { createPanel, listen } = require(path.join(root, 'panel/server.cjs'));

async function check(sha) {
  const system = { latestVersion: async () => ({ code: 0, out: sha + ' 2026-01-01' }) };
  const { server, token } = createPanel({ root, system });
  await listen(server, 0);
  try {
    const base = 'http://127.0.0.1:' + server.address().port;
    const result = await fetch(base + '/api/update-check', {
      method: 'POST', headers: { 'X-Panel-Token': token }, redirect: 'error',
    });
    assert.equal(result.status, 200);
    const state = await result.json();
    assert.equal(state.version.sha, sha);
    assert.equal(state.available, false);
    assert.equal(state.clone, false);
  } finally {
    server.close();
  }
}

check(process.argv[2]).catch(error => { console.error(error); process.exitCode = 1; });
