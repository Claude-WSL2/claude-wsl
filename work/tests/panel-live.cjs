// Drives the real panel backend on Windows: node panel-live.cjs EXIT_SERVER PUBLIC_IP [install|resume|connect|stage]
const assert = require('node:assert/strict');
const path = require('node:path');
const { createPanel, listen } = require('../../panel/server.cjs');
const fs = require('node:fs');
const os = require('node:os');
const [server, egressIp, mode] = process.argv.slice(2);
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

async function main() {
  const panel = createPanel({ root: path.join(__dirname, '../..'), system: require('../../panel/system.cjs') });
  await listen(panel.server, 0);
  const call = async (name, data) => {
    const r = await fetch(`http://127.0.0.1:${panel.server.address().port}/api/${name}`, {
      method: data ? 'POST' : 'GET', headers: { 'X-Panel-Token': panel.token }, body: data && JSON.stringify(data) });
    return { status: r.status, body: await r.json() };
  };
  const step = async (label, name, data, ok = true) => {
    const { body } = await call(name, data);
    if (body.ok !== ok) throw new Error(`${label}: ${JSON.stringify(body, null, 1)}`);
    console.log('ok   ' + label);
    return body;
  };
  const config = { nodes: [], exit: { type: 'socks5', server, port: 11080, username: 'tester', password: 'test-password' }, egressIp };
  if (mode === 'stage') {
    require('../../panel/config.cjs').stage(path.join(__dirname, '../..'), config, true);
    return;
  }
  if (mode === 'install' || mode === 'resume') {
    const before = (await call('environment')).body;
    // WSL may still be stopping the unfinished distribution, or have started it again.
    assert.deepEqual([before.distro === 'missing', before.unfinished, before.checks.filter(c => !c.ok && !c.later)], mode === 'resume' ? [false, ['core'], []] : [true, null, []], JSON.stringify(before));
    const accepted = await call('install', { mode: mode === 'resume' ? 'update' : 'install', components: ['core'], proxy: config });
    assert.equal(accepted.status, 200, JSON.stringify(accepted.body));
    let job, percent = false;
    do { await wait(500); ({ job } = (await call('status')).body); percent ||= job.percent > 0; } while (job.running);
    console.log(job.steps.map(s => `     ${s.state} ${s.name} ${s.detail}`).join('\n'));
    if (!job.ok) throw new Error(job.log.slice(-40).join('\n'));
    assert.ok(percent || mode === 'resume', 'download progress');
    assert.equal((await call('status')).body.protected, true);
    assert.deepEqual((await call('environment')).body.installed, ['core']);
    console.log('ok   one click installs everything and verifies the fixed IP');
    await step('desktop shortcut', 'shortcuts', { changes: ['add.desktop.panel'] });
    assert.ok(fs.existsSync(path.join(os.homedir(), 'Desktop', 'Claude-WSL.lnk')));
    const marker = path.join(os.tmpdir(), 'claude wsl opened.txt');
    require('../../panel/system.cjs').open(path.join(__dirname, '../..'), `help > "${marker}"`);
    for (let i = 0; i < 40 && !(fs.existsSync(marker) && fs.readFileSync(marker, 'utf8').includes('Maintain')); i++) await wait(250);
    assert.match(fs.readFileSync(marker, 'utf8'), /Maintain/);
    console.log('ok   launch buttons open a console');
  }
  await step('apply opens the verified exit', 'apply', config);
  assert.equal((await call('status')).body.protected, true);
  assert.doesNotMatch(JSON.stringify((await call('config')).body), /test-password/);
  if (mode === 'resume' || mode === 'connect') return;  // The other modes cover the rest.
  await step('manual close', 'close', {});
  assert.equal((await call('status')).body.protected, false);
  await step('a wrong expected address is refused', 'apply', { ...config, egressIp: '8.8.8.8' }, false);
  assert.equal((await call('status')).body.protected, false);
  await step('the right address is accepted again', 'apply', { ...config, exit: { ...config.exit, password: '' } });
  assert.equal((await call('status')).body.protected, true);

  const appData = fs.mkdtempSync(path.join(os.tmpdir(), 'panel-verge-'));
  try {
    await exerciseSubscription(call, step, config, appData, path.join(__dirname, '../../runtime/proxy'));
  } finally {
    fs.rmSync(appData, { recursive: true, force: true });
    panel.server.close();
  }
}

async function exerciseSubscription(call, step, config, appData, dir) {
  const { server } = config.exit;
  // The usual setup: a subscription node first, then the fixed exit.
  const host = server.replaceAll('.', '-') + '.sslip.io';  // Real subscriptions use host names.
  const node = (name, address) => `  - {name: "${name}", type: ss, server: ${address}, port: 19001, cipher: aes-128-gcm, password: node-password}`;
  const nodes = ['proxies:', node('剩余流量：88 GB', '192.0.2.1'), node('🇭🇰 香港 01', server), node('🇯🇵 日本 (02)', host), '  - {name: 断线, type: ss, server: 192.0.2.1, port: 9, cipher: aes-128-gcm, password: x}',
    'proxy-groups:', '  - {name: 自动 Auto, type: fallback, timeout: 2000, proxies: [DIRECT, 断线, "🇯🇵 日本 (02)"]}'].join('\n');
  let requests = 0;
  const feed = require('node:http').createServer((q, r) => { requests++; r.writeHead(403).end(); });
  feed.listen(0, '127.0.0.1');
  await require('node:events').once(feed, 'listening');
  try {
    const url = 'http://127.0.0.1:' + feed.address().port + '/sub?token=SECRET';
    const rejected = await call('subscription', { url });
    assert.equal(rejected.status, 400);
    assert.match(rejected.body.error, /HTTPS/);
    assert.doesNotMatch(JSON.stringify(rejected.body), /SECRET/);
  } finally {
    await new Promise(resolve => feed.close(resolve));
  }
  assert.equal(requests, 0, 'HTTP must be rejected before contacting the feed');

  const verge = path.join(appData, 'clash-verge', 'clash-verge.yaml');
  fs.mkdirSync(path.dirname(verge));
  fs.writeFileSync(verge, nodes);
  // Only the import needs APPDATA. The launcher must use the saved absolute
  // path and inherit its normal environment for WSL and exit verification.
  const previous = process.env.APPDATA;
  let loaded;
  try {
    process.env.APPDATA = appData;
    assert.equal(require('../../panel/system.cjs').clashVergeConfig(), verge);
    loaded = (await call('subscription', { verge: true })).body;
  } finally {
    if (previous === undefined) delete process.env.APPDATA;
    else process.env.APPDATA = previous;
  }
  assert.deepEqual(loaded.nodes?.map(n => n.name), ['🇭🇰 香港 01', '🇯🇵 日本 (02)', '断线'], JSON.stringify(loaded));
  assert.deepEqual(loaded.groups, [{ name: '自动 Auto', type: 'fallback', count: 2, members: ['断线', '🇯🇵 日本 (02)'], hidden: false, latencyTarget: '自动 Auto' }]);
  const through = { ...config, nodes: [], exit: { ...config.exit, password: '' } };
  await step('subscription, default fallback group, fixed exit', 'apply', { ...through, subscription: { id: loaded.id, node: '' } });
  await step('subscription, chosen node with a host name, fixed exit', 'apply', { ...through, subscription: { id: loaded.id, node: '🇯🇵 日本 (02)' } });
  assert.doesNotMatch(JSON.stringify((await call('config')).body), /SECRET/);
  await step('a node of the subscription is the fixed exit', 'apply', { ...through, subscription: { id: loaded.id, node: '' }, exit: { type: 'subscription', node: '🇭🇰 香港 01' } });
  await step('a policy group is the fixed exit and skips a dead line', 'apply', { ...through, subscription: { id: loaded.id, node: '' }, exit: { type: 'subscription', node: '自动 Auto' } });
  const info = path.join(dir, 'subscription.json');
  const snapshot = expected => {
    const saved = JSON.parse(fs.readFileSync(info, 'utf8'));
    assert.equal(saved.path, verge);
    assert.equal(saved.url, undefined);
    assert.equal(saved.file, require('../../runtime/subscription.cjs').fileName(expected));
    assert.equal(fs.readFileSync(path.join(dir, saved.file), 'utf8'), expected);
    return saved;
  };
  const initial = snapshot(nodes);
  // Change a usable node without touching the selected group or its chain.
  const one = nodes.replace('🇭🇰 香港 01', 'Daily');
  const two = nodes.replace('🇭🇰 香港 01', 'Manual');
  fs.writeFileSync(verge, one);
  const old = new Date(Date.now() - 48 * 3600 * 1000);
  fs.utimesSync(info, old, old);
  await step('start with an old subscription', 'start', {});
  const refreshed = snapshot(one);
  assert.ok(refreshed.updatedAt > initial.updatedAt);
  assert.equal((await call('status')).body.protected, true);
  fs.writeFileSync(verge, two);
  await step('another start on the same day', 'start', {});
  assert.deepEqual(snapshot(one), refreshed, 'no second automatic refresh today');
  const manualResult = await step('manual refresh', 'subscription-update', {});
  assert.equal(manualResult.nodes[0].name, 'Manual');
  const latest = snapshot(two);
  assert.equal(manualResult.version, latest.file);
  assert.ok(latest.updatedAt > refreshed.updatedAt);
  assert.equal((await call('status')).body.protected, true);
  await step('back to the plain exit', 'apply', { ...config, subscription: null });
}
module.exports = { exerciseSubscription };
if (require.main === module) main().then(() => process.exit(0), e => { console.error(e.message); process.exit(1); });
