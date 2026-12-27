// Only run this from a trusted main checkout. No PR code or branch names are executed.
const { execFileSync } = require('node:child_process');

function github(path, ...args) {
  const data = execFileSync('gh', ['api', '--hostname', 'github.com',
    'repos/Claude-WSL2/claude-wsl/' + path, ...args], {
    encoding: 'utf8', maxBuffer: 16 * 1024 * 1024, timeout: 30000
  });
  return JSON.parse(data);
}

function eligible(pr) {
  return pr.state === 'open' && pr.draft === false && pr.auto_merge != null &&
    pr.base.ref === 'main' && pr.head.ref !== 'main' && pr.head.repo?.id === pr.base.repo.id;
}

function sync({ api = github, apply = false, log = console.log } = {}) {
  const pages = api('pulls?state=open&base=main&per_page=100', '--paginate', '--slurp');
  const failed = [];
  for (const pr of pages.flat().filter(eligible)) {
    const path = 'pulls/' + pr.number;
    const sha = pr.head.sha;
    try {
      // base.sha on a PR can lag behind the actual tip of main.
      const behind = api('compare/main...' + sha + '?per_page=1', '--jq', '.behind_by');
      if (behind === 0) continue;
      if (!Number.isInteger(behind) || behind < 0) throw new Error('Invalid comparison');
      const current = api(path);
      if (!eligible(current) || current.head.sha !== sha || current.head.ref !== pr.head.ref) continue;
      if (current.mergeable !== true) {
        log('#' + pr.number + (current.mergeable === false ? ' has conflicts' : ' awaiting mergeability'));
        continue;
      }
      if (apply) api(path + '/update-branch', '--method', 'PUT', '-f', 'expected_head_sha=' + sha);
      log('#' + pr.number + (apply ? ' update requested' : ' would update') + ' (behind by ' + behind + ')');
    } catch (error) {
      log('#' + pr.number + ' ' + error.message);
      failed.push(pr.number);
    }
  }
  if (failed.length) throw new Error('Could not sync PRs: ' + failed.join(', '));
}

if (require.main === module) sync({ apply: process.argv.includes('--apply') });
module.exports = sync;
