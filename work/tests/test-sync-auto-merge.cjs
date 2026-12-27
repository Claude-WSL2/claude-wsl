const test = require('node:test');
const assert = require('node:assert/strict');
const sync = require('../../.github/sync-auto-merge.cjs');

function pull(number, changes = {}) {
  return {
    number, state: 'open', draft: false, auto_merge: { merge_method: 'merge' }, mergeable: true,
    base: { ref: 'main', repo: { id: 1 } },
    head: { ref: 'feature/' + number, sha: 'sha' + number, repo: { id: 1 } },
    ...changes
  };
}

function run(pages, { latest = pull, behind = 2, apply = true, write = () => {} } = {}) {
  const writes = [];
  function api(path, ...args) {
    if (path === 'pulls?state=open&base=main&per_page=100') {
      assert.deepEqual(args, ['--paginate', '--slurp']);
      return pages;
    }
    if (/^compare\/main\.\.\.sha\d+\?per_page=1$/.test(path)) {
      assert.deepEqual(args, ['--jq', '.behind_by']);
      return behind;
    }
    if (/^pulls\/\d+$/.test(path)) return latest(Number(path.split('/')[1]));
    writes.push([path, ...args]);
    write(path);
  }
  sync({ api, apply, log() {} });
  return writes;
}

test('updates only same-repository non-draft auto-merge PRs to main across pages', () => {
  const ignored = [
    { draft: true }, { auto_merge: null }, { state: 'closed' },
    { base: { ref: 'release', repo: { id: 1 } } },
    { head: { ref: 'main', repo: { id: 1 } } },
    { head: { ref: 'fork', repo: { id: 2 } } }, { head: { repo: null } }
  ];
  const rows = ignored.map((fields, i) => pull(i + 1, fields));
  assert.deepEqual(run([rows, [pull(8)]]), [
    ['pulls/8/update-branch', '--method', 'PUT', '-f', 'expected_head_sha=sha8']
  ]);
});

test('never writes on dry runs, current branches, conflicts or concurrent changes', () => {
  const pages = [[pull(1)]];
  assert.deepEqual(run(pages, { apply: false }), []);
  assert.deepEqual(run(pages, { behind: 0, latest: () => assert.fail() }), []);
  for (const changes of [
    { state: 'closed' }, { draft: true }, { auto_merge: null }, { mergeable: false },
    { mergeable: null }, { head: { ...pull(1).head, sha: 'new' } },
    { head: { ...pull(1).head, ref: 'other' } }
  ]) {
    assert.deepEqual(run(pages, { latest: n => pull(n, changes) }), []);
  }
});

test('reports an update rejected by GitHub but still processes the next PR', () => {
  const attempts = [];
  assert.throws(() => run([[pull(1), pull(2)]], { write(path) {
    attempts.push(path);
    if (path === 'pulls/1/update-branch') throw new Error('head changed');
  } }), /Could not sync PRs: 1$/);
  assert.deepEqual(attempts, ['pulls/1/update-branch', 'pulls/2/update-branch']);
});
