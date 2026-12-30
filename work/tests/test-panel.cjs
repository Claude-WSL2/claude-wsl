// node --test work/tests/test-panel.cjs   (no WSL, proxy or network access needed)
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const project = path.join(__dirname, '../..');
const { createPanel, listen, noteFile } = require('../../panel/server.cjs');

test('the inline scripts in the panel compile', () => {
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const scripts = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)];
  assert.ok(scripts.length);
  const { Script } = require('node:vm');
  for (const [, source] of scripts) new Script(source, { filename: 'panel/index.html' });
});

const ok = { code: 0, out: '', err: '' };
const input = () => ({
  nodes: [
    { name: 'A', type: 'hysteria2', server: '198.51.100.1', port: '443', password: 'node-secret', extra: { sni: 'example.com', 'obfs-password': 'obfs-secret' } },
    { name: 'B', type: 'socks5', server: '198.51.100.2', port: 1080 },
  ],
  exit: { type: 'socks5', server: '203.0.113.1', port: '1080', username: 'u', password: 'exit-secret' }, egressIp: '8.8.8.8',
});

async function fixture(t, overrides = {}, prepare = () => {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'panel-'));
  const dir = path.join(root, 'runtime/proxy');
  fs.mkdirSync(dir, { recursive: true });
  for (const name of ['prepare-proxy.cjs', 'subscription.cjs', 'clash-groups.cjs', 'vendor']) fs.cpSync(path.join(project, 'runtime', name), path.join(root, 'runtime', name), { recursive: true });
  fs.mkdirSync(path.join(root, 'work/rebuild/guest'), { recursive: true });
  fs.copyFileSync(path.join(project, 'work/rebuild/guest/components.json'), path.join(root, 'work/rebuild/guest/components.json'));
  fs.mkdirSync(path.join(root, 'work/linux'));
  for (const file of ['work/linux/x', 'work/linux/bootstrap.sh', 'work/linux/policy-rc.d', 'work/rebuild/guest/deploy.py'])
    fs.writeFileSync(path.join(root, file), 'fixture');
  fs.writeFileSync(path.join(root, 'work/rebuild/guest/files.json'), JSON.stringify([{ component: 'core', source: 'x', path: '/x' }]));
  if (overrides.version) fs.writeFileSync(path.join(root, 'version.txt'), overrides.version);
  prepare(root);
  const calls = [], jobs = [];
  const log = name => async (...a) => { calls.push(name === 'ip' ? `ip ${a[0]}` : name); return ok; };
  const system = {
    distro: async () => 'running', hasProxyBinary: () => true, checkProxyProgram: async () => ok, protect: log('protect'), closeGate: log('close'),
    setEgressIp: log('ip'), start: log('start'), stop: log('stop'), saveJob: (_, job) => { jobs.push(job); },
    guardStatus: async () => ({ ...ok, out: JSON.stringify({ open: true, monitor_alive: true, expected_ip: '8.8.8.8', kernel_lease: 'elements = { 172.20.0.1 }' }) }),
    checks: async () => ({ ...ok, out: '[{"Name":"Node.js","Ok":true,"Detail":"22","Later":false}]' }),
    guestState: async () => ({ ...ok, out: 'complete\n["core"]' }),
    ...overrides,
  };
  const { server, token } = createPanel({ root, system, restart: () => calls.push('restart') });
  await listen(server, 0);
  t.after(() => { server.close(); fs.rmSync(root, { recursive: true, force: true }); });
  const port = server.address().port;
  const request = (name, data, headers = {}) => new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, path: name, method: data ? 'POST' : 'GET', headers: { 'X-Panel-Token': token, ...headers } }, res => {
      let s = ''; res.on('data', d => s += d).on('end', () => resolve({ status: res.statusCode, text: s, json: () => JSON.parse(s) }));
    });
    req.on('error', reject); req.end(data && JSON.stringify(data));
  });
  const json = f => JSON.parse(fs.readFileSync(path.join(dir, f)));
  return { dir, calls, jobs, request, json };
}

test('launch preferences are local, typed and never expose arbitrary environment values', async t => {
  const f = await fixture(t);
  const root = path.join(f.dir, '../..');
  const launch = require('../../panel/launch.cjs');
  const api = data => f.request('/api/launch', data);
  const { defaults } = (await api()).json();
  assert.deepEqual(launch.read(root, {}).effective, { version: 1, nativeDialogs: true, restoreWindow: true,
    filePaste: true, dragDrop: true, pointerSize: 'auto' });
  const saved = { ...defaults, nativeDialogs: false, pointerSize: 32 };
  assert.deepEqual((await api(saved)).json().saved, saved);
  for (const bad of [{ version: 2 }, { pointerSize: 0 }, { pointerSize: '24' }, { pointerSize: 1.5 },
    { pointerSize: 10000 }, { filePaste: '0' }, { env: { HTTP_PROXY: 'secret' } }, { extraArgs: [] }]) {
    assert.equal((await api({ ...saved, ...bad })).status, 400);
  }
  assert.deepEqual((await api()).json().saved, saved);
  const env = { CLAUDE_NO_FILE_PASTE: '1', CLAUDE_NO_NATIVE_DIALOGS: '0', XCURSOR_SIZE: '37', TOKEN: 'secret' };
  const state = launch.read(root, env);
  assert.deepEqual(state.effective, { ...saved, nativeDialogs: true, filePaste: false, dragDrop: false, pointerSize: 37 });
  assert.doesNotMatch(JSON.stringify(state), /secret|TOKEN/);
  assert.deepEqual(launch.read(root, env, 'pointerSize=auto,filePaste=on,nativeDialogs=off').effective, { ...saved, pointerSize: 'auto' });
  assert.throws(() => launch.read(root, env, 'HTTP_PROXY=off'));
  fs.writeFileSync(path.join(root, 'runtime/launch.json'), '{"secret":');
  const broken = (await api()).json();
  assert.equal(broken.invalid, true);
  assert.deepEqual(broken.saved, defaults);
  assert.doesNotMatch(JSON.stringify(broken), /secret/);
  assert.deepEqual(f.calls, []);
});

test('the launch dialog retains drag preferences while file paste is disabled and resets locally', async t => {
  const f = await fixture(t);
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const controls = {};
  const $ = id => controls[id] ??= { showModal() {}, close() {}, reportValidity: () => true };
  const api = async (_, data) => (await f.request('/api/launch', data)).json();
  const script = html.slice(html.indexOf('const launchFlags ='), html.indexOf("$('linksCancel').onclick"));
  require('node:vm').runInNewContext(script, { $, api, busy: false, say() {} });
  await $('launchSettings').onclick();
  assert.equal($('dragDrop').checked, true);
  $('filePaste').checked = false;
  $('filePaste').onchange();
  assert.equal($('dragDrop').disabled, true);
  await $('launchSave').onclick();
  const { saved } = await api();
  assert.equal(saved.filePaste, false);
  assert.equal(saved.dragDrop, true);
  $('launchReset').onclick();
  assert.equal($('dragDrop').disabled, false);
  assert.equal((await api()).saved.filePaste, false);
  await $('launchSave').onclick();
  assert.equal((await api()).saved.filePaste, true);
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

test('apply closes the gate before changing anything and reopens last', async t => {
  const f = await fixture(t);
  fs.writeFileSync(path.join(f.dir, 'node.json'), '{"name":"old","type":"socks5","server":"198.51.100.9","port":1}');
  const r = (await f.request('/api/apply', input())).json();
  assert.equal(r.ok, true, JSON.stringify(r));
  assert.deepEqual(f.calls, ['close', 'protect', 'ip 8.8.8.8', 'start']);
  assert.deepEqual(fs.readdirSync(f.dir).sort(), ['approved-exit.pin', 'exit.json', 'upstreams.json']);
  assert.equal(f.json('exit.json').udp, false);
  // The launcher's own generator accepts the result.
  const g = spawnSync(process.execPath, [path.join(f.dir, '../prepare-proxy.cjs'), '192.0.2.1', '192.0.2.2', 'NIC'], { encoding: 'utf8' });
  assert.equal(g.status, 0, g.stderr);
  assert.deepEqual(f.json('config.yaml').rules, ['MATCH,Pinned exit']);
});

test('secrets stay on the host and are kept only for the same endpoint', async t => {
  const f = await fixture(t);
  await f.request('/api/apply', input());
  const view = await f.request('/api/config');
  assert.doesNotMatch(view.text, /secret/);
  const c = view.json();
  const keep = { nodes: c.nodes, exit: c.exit, egressIp: '' };
  keep.nodes[0].name = 'Renamed';
  assert.equal((await f.request('/api/apply', keep)).json().ok, true);
  assert.equal(f.json('upstreams.json')[0].password, 'node-secret');
  assert.equal(f.json('upstreams.json')[0]['obfs-password'], 'obfs-secret');
  assert.equal(f.json('exit.json').password, 'exit-secret');
  keep.exit.server = '203.0.113.2';
  keep.nodes[0].origin = 'Renamed';
  const moved = await f.request('/api/apply', keep);
  assert.equal(moved.status, 400);
  assert.match(moved.text, /重新输入密码/);
  assert.equal(f.json('exit.json').server, '203.0.113.1');
});

test('invalid input never touches the gate or the files', async t => {
  const f = await fixture(t);
  const bad = [
    d => { d.exit.type = 'ss'; }, d => { d.exit.username = ''; }, d => { d.nodes[0].server = 'proxy.example.com'; }, d => { d.nodes[1].name = 'A'; },
    d => { d.nodes[0].extra['skip-cert-verify'] = true; }, d => { d.nodes[0].extra['dialer-proxy'] = 'B'; },
    d => { d.exit.port = 70000; }, d => { d.exit.password = ''; }, d => { d.egressIp = '192.168.1.1'; },
    d => { d.nodes[0].name = 'DIRECT'; }, d => { d.nodes[0].type = 'direct'; },
  ];
  for (const change of bad) {
    const d = input(); change(d);
    assert.equal((await f.request('/api/apply', d)).status, 400, String(change));
  }
  assert.deepEqual(f.calls, []);
  assert.deepEqual(fs.readdirSync(f.dir), []);
});

test('a failed step stops the sequence', async t => {
  const f = await fixture(t, { closeGate: async () => ({ code: 1, out: '', err: 'nope' }) });
  const r = (await f.request('/api/apply', input())).json();
  assert.equal(r.ok, false);
  assert.deepEqual(f.calls, []);
  assert.deepEqual(fs.readdirSync(f.dir), []);
});

test('concurrent changes are refused', async t => {
  let release;
  const f = await fixture(t, { start: () => new Promise(r => { release = () => r(ok); }) });
  const first = f.request('/api/start', {});
  while (!release) await new Promise(r => setTimeout(r, 5));
  assert.equal((await f.request('/api/close', {})).status, 409);
  release();
  assert.equal((await first).json().ok, true);
});

test('the network can be closed during a download and stays closed', async t => {
  let say, release;
  const f = await fixture(t, { updateApps: (root, onText) => new Promise(r => { say = onText; release = () => r(ok); }) });
  await f.request('/api/update-apps', {});
  assert.equal((await f.request('/api/close', {})).json().ok, true);
  assert.deepEqual(f.calls, ['close']);
  say('== 下载并安装更新\n');
  assert.deepEqual(f.calls, ['close', 'close'], 'the script verified the network after the first one');
  assert.equal((await f.request('/api/stop', {})).status, 409, 'packages may be half installed');
  await f.request('/api/close', {});
  release();
  await settled(f);
  assert.equal(f.calls.length, 3, 'somebody may have opened the network again on purpose');
  const failing = await fixture(t, { closeGate: async () => ({ code: 1, out: '', err: 'nope' }), updateApps: () => new Promise(() => {}) });
  await failing.request('/api/update-apps', {});
  assert.match((await failing.request('/api/close', {})).text, /断网没有成功：nope/);
});

test('all windows share one read of the state, but never one from before a change', async t => {
  let reads = 0;
  const f = await fixture(t, { distro: async () => { reads++; await new Promise(r => setTimeout(r, 20)); return 'running'; } });
  await Promise.all([1, 2, 3].map(() => f.request('/api/status')));
  await f.request('/api/status');
  assert.equal(reads, 1);
  await f.request('/api/status?fresh');
  assert.equal(reads, 2, 'a window that becomes visible');
  await f.request('/api/start', {});
  await f.request('/api/status');
  assert.equal(reads, 3);
});

test('a WSL that does not answer is not a missing installation', async t => {
  const { distro } = require('../../panel/system.cjs');
  const late = { code: -1, out: '', err: '', timedOut: true }, none = { code: 4294967295, out: 'no distributions', err: '' };
  const ask = (...answers) => distro(async () => answers.shift() ?? assert.fail('asked too often'));
  assert.equal(await ask({ ...ok, out: 'Claude-WSL' }), 'running');
  assert.equal(await ask(none, { ...ok, out: 'Ubuntu\r\nClaude-WSL' }), 'stopped');
  assert.equal(await ask(none, { ...ok, out: 'Ubuntu' }), 'missing');
  assert.equal(await ask(late), 'unknown');
  assert.equal(await ask(none, late), 'unknown');
  assert.equal(await ask(none, none, { code: 1, out: '', err: '' }), 'missing', 'WSL without distributions, or no WSL');
  assert.equal(await ask(none, none, { ...ok, out: 'HKEY_CURRENT_USER\\...\\{1}\r\n    DistributionName    REG_SZ    Claude-WSL\r\n' }), 'unknown');

  const f = await fixture(t, { distro: async () => 'unknown', guardStatus: () => assert.fail('asked'), setup: () => assert.fail('installed') });
  assert.equal((await f.request('/api/status')).json().distro, 'unknown');
  assert.equal((await f.request('/api/install', { mode: 'install', components: [], proxy: input() })).status, 503);
  assert.equal((await f.request('/api/apply', input())).json().ok, false);
  assert.deepEqual(f.calls, []);
});

// Plays mihomo: every "name:" of the file is a node.
const reader = `#!${process.execPath}
const fs = require('node:fs'), path = require('node:path'), dir = process.argv[3];
const c = JSON.parse(fs.readFileSync(path.join(dir, 'config.yaml')));
const proxies = [...fs.readFileSync(path.join(dir, 'nodes.yaml'), 'utf8').matchAll(/name: (\\w+)/g)].map(m => ({ name: m[1], type: 'Socks5' }));
require('node:http').createServer((q, r) => r.end(JSON.stringify({ proxies }))).listen(c['external-controller'].split(':')[1], '127.0.0.1');`;

test('missing or invalid local mihomo stops before subscription download and setup, then retries', async t => {
  let valid = false;
  const download = t.mock.method(require('../../runtime/subscription.cjs'), 'download', async () => assert.fail('unexpected download'));
  const hint = '请从可信的完整安装包复制 mihomo.exe';
  const f = await fixture(t, {
    distro: async () => 'missing',
    checkProxyProgram: async () => valid ? ok : { ...ok, code: 1, out: hint },
    setup: () => assert.fail('unexpected setup'),
  });
  const result = (await f.request('/api/subscription', { url: 'https://example.invalid/sub' })).json();
  assert.equal(result.ok, false);
  assert.equal(result.steps.at(-1).detail, hint);
  assert.equal(download.mock.callCount(), 0);
  await f.request('/api/install', { mode: 'install', proxy: input() });
  assert.equal((await settled(f)).steps.at(-1).detail, hint);
  assert.equal(fs.existsSync(path.join(f.dir, 'exit.json')), false);
  assert.equal((await f.request('/api/validate', input())).status, 400);
  valid = true;
  assert.equal((await f.request('/api/validate', input())).status, 200);
});

test('every window saves the subscription that it shows', { skip: process.platform === 'win32' }, async t => {
  let verge = '';
  const f = await fixture(t, { proxyProgram: root => path.join(root, 'reader'), clashVergeConfig: () => verge });
  const root = path.join(f.dir, '../..');
  fs.writeFileSync(path.join(root, 'reader'), reader, { mode: 0o755 });
  verge = path.join(root, 'verge.yaml');
  const nodes = name => `proxies:\n  - {name: ${name}, type: socks5, server: 192.0.2.1, port: 1}\n`;
  const load = async (name, node) => (await f.request('/api/subscription', { content: nodes(node), name })).json();
  const save = id => f.request('/api/apply', { ...input(), nodes: [], subscription: { id, node: '' } });
  const saved = async () => (await f.request('/api/config')).json().subscription;

  const a = await load('1.yaml', 'A'), b = await load('2.yaml', 'B');
  assert.deepEqual([a.ok, a.nodes[0].name, b.nodes[0].name], [true, 'A', 'B'], JSON.stringify(a));
  assert.equal((await save(a.id)).json().ok, true);
  const first = await saved();
  assert.deepEqual([first.host, first.version], ['1.yaml', a.version], 'not what the other window loaded');
  assert.equal((await save(b.id)).json().ok, true);
  f.calls.length = 0;
  const conflict = await save(first.id);
  assert.equal(conflict.status, 400);
  assert.match(conflict.text, /另一个窗口/);
  assert.equal((await save()).status, 400);
  assert.equal((await f.request('/api/subscription', { id: first.id })).status, 400);
  assert.deepEqual(f.calls, [], 'the network was not touched');

  // New nodes from the same source: the page gets them and may still save.
  fs.writeFileSync(verge, nodes('old'));
  await save((await f.request('/api/subscription', { verge: true })).json().id);
  const before = await saved();
  fs.writeFileSync(verge, nodes('new'));
  const update = (await f.request('/api/subscription-update', {})).json();
  const after = await saved();
  assert.deepEqual([update.ok, update.nodes[0].name, update.version], [true, 'new', after.version]);
  assert.deepEqual([after.id === before.id, after.version === before.version], [true, false]);
  assert.equal((await save(before.id)).json().ok, true);
});

test('status trusts the kernel lease and does not boot a stopped distribution', async t => {
  const f = await fixture(t);
  assert.equal((await f.request('/api/status')).json().protected, true);
  const expired = await fixture(t, { guardStatus: async () => ({ ...ok, out: '{"open":true,"monitor_alive":true,"kernel_lease":"set {}"}' }) });
  assert.equal((await expired.request('/api/status')).json().protected, false);
  const stopped = await fixture(t, { distro: async () => 'stopped', guardStatus: () => assert.fail('booted') });
  assert.equal((await stopped.request('/api/status')).status, 200);
});

test('requests need the token and the exact host and origin', async t => {
  const f = await fixture(t);
  assert.equal((await f.request('/api/config', null, { 'X-Panel-Token': 'x' })).status, 401);
  assert.equal((await f.request('/api/config', null, { Host: 'evil.test' })).status, 403);
  assert.equal((await f.request('/api/close', {}, { Origin: 'http://evil.test' })).status, 403);
  assert.equal((await f.request('/../runtime/proxy/exit.json')).status, 404);
  assert.deepEqual(f.calls, []);
});

const generate = dir => {
  const r = spawnSync(process.execPath, [path.join(dir, '../prepare-proxy.cjs'), '192.0.2.1', '192.0.2.2', 'NIC'], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(fs.readFileSync(path.join(dir, 'config.yaml')));
};

test('an HTTP exit without a login can be reached directly', async t => {
  const f = await fixture(t);
  const r = await f.request('/api/apply', { nodes: [], exit: { type: 'http', server: '203.0.113.5', port: 8080, username: '', password: '' }, egressIp: '' });
  assert.equal(r.json().ok, true, r.text);
  const config = generate(f.dir);
  assert.equal(config['proxy-groups'], undefined);
  assert.deepEqual(config.proxies, [{ type: 'http', server: '203.0.113.5', port: 8080, name: 'Pinned exit' }]);
  assert.deepEqual(config.rules, ['MATCH,Pinned exit']);
});

test('upstreams are chained in order and the exit goes through them', async t => {
  const f = await fixture(t);
  await f.request('/api/apply', input());
  const config = generate(f.dir);
  assert.deepEqual(config['proxy-groups'][0].proxies, ['A', 'B']);
  assert.equal(config.proxies.at(-1)['dialer-proxy'], 'Upstream fallback');
  assert.equal(config.proxies.at(-1).udp, false);
});

test('a failed verification names the address that sites saw', async t => {
  const guard = ip => ({ start: async () => ({ code: 1, out: '', err: '' }), guardStatus: async () => ({ ...ok, out: JSON.stringify({ open: false, probes: [{ ip }, { ip }] }) }) });
  const wrong = await fixture(t, guard('9.9.9.9'));
  assert.match((await wrong.request('/api/start', {})).text, /9\.9\.9\.9/);
  const silent = await fixture(t, guard(null));
  assert.match((await silent.request('/api/start', {})).text, /没有响应/);
});

const settled = async f => { for (;;) { const { job } = (await f.request('/api/status')).json(); if (!job.running) return job; await new Promise(r => setTimeout(r, 10)); } };

test('installation saves the proxy, follows the script and verifies the exit', async t => {
  let distro = 'missing', seen;
  const f = await fixture(t, {
    distro: async () => distro,
    setup: async (root, args, onText) => {
      seen = args;
      onText('== 下载 Ubuntu\r\n#####   12.5%\r'); onText('\r##### 100.0%\r\n\n== 安装'); onText(' Linux 环境\nGet:1 package\n');
      distro = 'running';
      return ok;
    },
  });
  const r = await f.request('/api/install', { mode: 'install', components: ['core', 'gui'], proxy: input() });
  assert.equal(r.status, 200, r.text);
  const job = await settled(f);
  assert.equal(job.ok, true, JSON.stringify(job));
  assert.deepEqual(job.steps.map(s => s.name), ['保存代理设置', '下载 Ubuntu', '安装 Linux 环境', '确认固定 IP']);
  assert.deepEqual(seen, ['-Components', 'core,gui', '-ExpectedIp', '8.8.8.8']);
  assert.equal(f.json('exit.json').server, '203.0.113.1');
  assert.ok(job.log.includes('Get:1 package') && !job.log.some(l => l.includes('%')));
  assert.doesNotMatch(JSON.stringify(job), /secret/);
});

test('Xfce checks live files even after a successful install and never starts a stopped guest', async t => {
  let distro = 'running', probes = 0;
  const hash = require('node:crypto').createHash('sha256').update('launcher').digest('hex');
  let report = 'ready connected\n' + hash;
  const f = await fixture(t, {
    distro: async () => distro, guestState: async () => ({ ...ok, out: 'complete\n["core","desktop"]' }),
    setup: async () => ok, xfce: async () => { probes++; return { ...ok, out: report }; }
  });
  const root = path.resolve(f.dir, '../..');
  fs.mkdirSync(path.join(root, 'outputs'));
  fs.writeFileSync(path.join(root, 'outputs/Clipboard-Bridge.cs'), 'CLAUDE_CLIPBOARD_MODE=attach-v1');
  fs.writeFileSync(path.join(root, 'work/linux/claude-trial-desktop'), 'launcher');
  fs.writeFileSync(path.join(root, 'work/rebuild/guest/files.json'), JSON.stringify([
    { component: 'desktop', path: '/usr/local/bin/claude-trial-desktop', source: 'claude-trial-desktop' }
  ]));
  await f.request('/api/install', { mode: 'update' }); await settled(f);
  const env = async () => (await f.request('/api/environment')).json();
  assert.equal((await env()).guestOutdated, false);
  assert.deepEqual((await env()).xfce, { windows: true, matches: true, session: 'ready', clipboard: 'connected' });
  report = 'legacy\nmissing';
  assert.equal((await env()).guestOutdated, true);
  report = 'invalid response';
  assert.equal((await f.request('/api/xfce')).json().session, 'unknown');
  distro = 'stopped';
  const previous = probes;
  assert.equal((await f.request('/api/xfce')).json().session, 'stopped');
  assert.equal(probes, previous);
});

test('Claude Desktop starts hidden through the shortcut launcher and reports spawn failures', async t => {
  const { open } = require('../../panel/system.cjs');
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

test('Xfce starts without a console while interactive commands keep theirs', () => {
  const { open } = require('../../panel/system.cjs');
  const root = path.resolve('desktop path & test');
  const launch = (file, args, options) => ({ on: () => ({ file, args, options }) });
  const desktop = open(root, 'trial', false, '2750,-50', launch);
  assert.equal(path.basename(desktop.file), 'powershell.exe');
  assert.deepEqual(desktop.args.slice(-3), ['-File', path.join(root, 'outputs', 'Start-Trial-Desktop.ps1'), '-Detach']);
  assert.equal(desktop.options.windowsHide, true);
  assert.equal(desktop.options.stdio, 'ignore');
  assert.equal(desktop.options.env.CLAUDE_TRIAL_POINT, '2750,-50');
  const terminal = open(root, 'diagnose', true, null, launch);
  assert.equal(path.basename(terminal.file), 'cmd.exe');
  assert.equal(terminal.options.env.CLAUDE_WSL_HOLD, '1');
});

test('Explorer receives only the four fixed WSL folders, as single arguments without a shell', async t => {
  const { openFolder } = require('../../panel/system.cjs');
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
  const { openFolder } = require('../../panel/system.cjs');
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

test('only Xfce accepts a bounded numeric monitor hint', async t => {
  const points = [];
  const f = await fixture(t, { open: (_, name, hold, point) => points.push(point) });
  for (const center of [[2750,-50], [1.5,2], ['3',4], [0,100000], null])
    await f.request('/api/open', { name: 'trial', center });
  await f.request('/api/open', { name: 'browser', center: [1,2] });
  assert.deepEqual(points, ['2750,-50', null, null, null, null, null]);
});

test('a failed application does not ask for the Linux update again', async t => {
  let last = '== 更新 Linux 环境\n';
  const f = await fixture(t, { setup: async (root, args, onText) => { onText(last); return { code: 1, out: '', err: '' }; } });
  const outdated = async () => { await f.request('/api/install', { mode: 'update' }); await settled(f); return (await f.request('/api/environment')).json().guestOutdated; };
  assert.equal(await outdated(), true, 'the Linux files were not replaced');
  last += '== 核验固定 IP\n== 安装应用\n没有装上：Firefox\n';
  assert.equal(await outdated(), false);
});

test('settings of another folder are offered, taken over and used at once', async t => {
  const f = await fixture(t, { setup: async (root, args) => { f.calls.push(args.join()); return ok; },
    checks: async () => ({ ...ok, out: '[{"Name":"旧版设置","Ok":false,"Detail":"D:\\\\old","Later":true},{"Name":"旧版文件夹","Ok":false,"Detail":"D:\\\\old","Later":true}]' }) });
  assert.equal((await f.request('/api/environment')).json().oldCopy, 'D:\\old');
  assert.equal((await f.request('/api/adopt', {})).json().ok, true);
  assert.deepEqual(f.calls, ['protect', '-Adopt', 'start']);
});

test('an old copy is removed on its own, and Linux only when asked', async t => {
  let out = '[{"Name":"旧版文件夹","Ok":false,"Detail":"D:\\\\old","Later":true}]';
  const f = await fixture(t, { checks: async () => ({ ...ok, out }), setup: async (root, args) => { f.calls.push(args.join()); return ok; } });
  const noted = path.join(f.dir, '../old-folders.json');
  const e = (await f.request('/api/environment')).json();
  assert.deepEqual([e.oldFolders, e.oldCopy, e.configured], [['D:\\old'], null, false]);
  assert.deepEqual(JSON.parse(fs.readFileSync(noted)), ['D:\\old'], 'kept, because the traces of it disappear later');
  out = 'failed';
  await f.request('/api/environment');
  assert.ok(fs.existsSync(noted), 'a failed check forgets nothing');
  out = '[]';
  await f.request('/api/environment');
  assert.ok(!fs.existsSync(noted));

  const good = { confirm: true, folder: ' "D:\\old one\\" ', linux: false };
  for (const change of [{ confirm: false }, { linux: undefined }, { linux: true }, { folder: '' }, { folder: 'old' }, { folder: '-Uninstall' }, { folder: 'D:\\' }, { folder: 5 }])
    assert.equal((await f.request('/api/remove-old', { ...good, ...change })).status, 400, JSON.stringify(change));
  assert.deepEqual(f.calls, []);
  await f.request('/api/remove-old', good); await settled(f);
  await f.request('/api/remove-old', { ...good, linux: true, backup: true }); await settled(f);
  await f.request('/api/remove-old', { ...good, linux: true, backup: false }); await settled(f);
  fs.writeFileSync(path.join(f.dir, 'exit.json'), '{}');
  await f.request('/api/remove-old', good); await settled(f);
  await f.request('/api/remove-old', { ...good, linux: true, backup: true }); await settled(f);
  const only = '-RemoveOld,D:\\old one', all = `${only},-Uninstall`;
  assert.deepEqual(f.calls, [only, all, `${all},-NoBackup`, only, 'start', all], 'nothing starts after Linux is gone');
});

test('uninstalling needs a confirmation and an explicit choice about the backup', async t => {
  const f = await fixture(t, { setup: async (root, args) => { f.calls.push(args.join()); return ok; } });
  for (const bad of [{}, { confirm: true }, { backup: true }, { confirm: 'yes', backup: true }]) assert.equal((await f.request('/api/uninstall', bad)).status, 400);
  assert.deepEqual(f.calls, []);
  for (const backup of [true, false]) {
    await f.request('/api/uninstall', { confirm: true, backup });
    assert.match((await settled(f)).steps.at(-1).detail, /再删除这个文件夹/);
  }
  assert.deepEqual(f.calls, ['-Uninstall', '-Uninstall,-NoBackup']);
});

test('windows whose result has to be read stay open', async t => {
  const seen = [];
  const f = await fixture(t, { open: (root, name, hold) => seen.push([name, hold]) });
  for (const name of ['code', 'import-files', 'paste', 'export', 'diagnose']) await f.request('/api/open', { name });
  assert.deepEqual(seen, [['code', false], ['import-files', true], ['paste', true], ['export', true], ['diagnose', true]]);
});

test('applications are updated from the page, one operation at a time', async t => {
  let release;
  const f = await fixture(t, { updateApps: (root, onText) => new Promise(r => { onText('== 下载并安装更新\nGet:1 x\n'); release = () => r(ok); }) });
  const job = (await f.request('/api/update-apps', {})).json();
  assert.deepEqual(job.steps.map(s => s.name), ['启动并核验固定 IP', '下载并安装更新']);
  assert.equal((await f.request('/api/apps', {})).status, 409);
  release();
  assert.deepEqual((await settled(f)).steps.map(s => s.state), ['done', 'done']);
});

test('errors of Windows PowerShell are shown without the place in the script', async t => {
  const err = '端口 17897 被占用。\r\n所在位置 C:\\x y\\a.ps1:33 字符: 42\r\n+ ... throw\r\n+     ~~~\r\n    + CategoryInfo          : x\r\n    + FullyQualifiedErrorId : y';
  const f = await fixture(t, { start: async () => ({ code: 1, out: '', err }) });
  assert.equal((await f.request('/api/start', {})).json().steps[0].detail, '端口 17897 被占用。');
});

test('a failing script marks its step and shows the last lines', async t => {
  const f = await fixture(t, { setup: async (root, args, onText) => { onText('== 更新 Linux 环境\nsomething broke\n'); return { code: 1, out: '', err: '' }; } });
  await f.request('/api/install', { mode: 'update' });
  const job = await settled(f);
  assert.equal(job.ok, false);
  assert.deepEqual(job.steps.map(s => [s.name, s.state]), [['更新 Linux 环境', 'failed']]);
  assert.match(job.steps[0].detail, /something broke/);
  assert.deepEqual(f.jobs.map(j => [j.title, j.ok, j.log.at(-1)]), [['更新', false, 'something broke']]);
});

test('the last operations are kept for the diagnostic report', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'jobs-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const { saveJob } = require('../../panel/system.cjs');
  saveJob(root, { title: 'no runtime folder', ok: true, steps: [] });
  fs.mkdirSync(path.join(root, 'runtime'));
  for (let i = 0; i < 7; i++) saveJob(root, { title: `job ${i}`, ok: i !== 6, steps: [{ name: 's', state: 'failed', detail: 'd' }], log: ['a', 'b'] });
  const jobs = JSON.parse(fs.readFileSync(path.join(root, 'runtime/panel-jobs.json')));
  assert.deepEqual(jobs.map(j => j.title), ['job 2', 'job 3', 'job 4', 'job 5', 'job 6']);
  assert.deepEqual(jobs.map(j => j.log.length), [0, 0, 0, 0, 2]);
  assert.match(jobs[4].at, /^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d$/);
});

test('destructive and malformed installation requests are refused', async t => {
  const f = await fixture(t, { setup: () => assert.fail('started') });
  const good = { mode: 'reinstall', components: [], proxy: input(), confirm: true };
  for (const change of [{ confirm: false }, { confirm: undefined }, { components: ['core; rm'] }, { mode: 'install' }, { mode: 'x' }, { proxy: { ...input(), egressIp: '' } }])
    assert.equal((await f.request('/api/install', { ...good, ...change })).status, 400, JSON.stringify(change));
  assert.equal((await f.request('/api/open', { name: 'calc' })).status, 400);
  assert.equal((await f.request('/api/repair', { what: 'x' })).status, 400);
});

test('an installation that stopped half-way continues with the address of the page', async t => {
  const seen = [];
  const f = await fixture(t, { guestState: async () => ({ ...ok, out: 'unfinished' }), setup: async (root, args) => { seen.push(args); return ok; } });
  // Left behind by an earlier installation; the distribution knows better.
  fs.writeFileSync(path.join(f.dir, '../components.json'), '["core","gui"]');
  assert.deepEqual((await f.request('/api/environment')).json().unfinished, []);
  const refused = await f.request('/api/install', { mode: 'update', components: ['core'] });
  assert.equal(refused.status, 400);
  assert.match(refused.text, /继续安装/);
  for (const mode of ['update', 'install']) {
    await f.request('/api/install', { mode, components: ['core', 'gui'], proxy: input() });
    const job = await settled(f);
    assert.deepEqual([job.title, job.ok, job.steps[0].name], ['继续安装', true, '保存代理设置'], JSON.stringify(job));
  }
  assert.deepEqual(seen, [1, 2].map(() => ['-Components', 'core,gui', '-ExpectedIp', '8.8.8.8']));
});

test('an update downloads only components that are new', async t => {
  const seen = [];
  let state = 'complete\n["core"]';
  const f = await fixture(t, { distro: async () => 'stopped', guestState: async () => ({ ...ok, out: state }), setup: async (root, args) => { seen.push(args); return ok; } });
  const update = async components => { await f.request('/api/install', { mode: 'update', components }); await settled(f); };
  await update(['core', 'ssh']);
  state = 'complete';  // The first releases kept no list.
  await update(['core']);
  assert.deepEqual(seen, [['-Components', 'ssh'], []]);
});

test('the environment lists components without starting a stopped distribution', async t => {
  const f = await fixture(t, { distro: async () => 'stopped', guestState: () => assert.fail('booted') });
  const record = value => fs.writeFileSync(path.join(f.dir, '../components.json'), value);
  let e = (await f.request('/api/environment')).json();
  assert.deepEqual([e.installed, e.unfinished], [null, null], 'nobody knows yet');
  record('{"unfinished":["core","gui"]}');
  e = (await f.request('/api/environment')).json();
  assert.deepEqual([e.installed, e.unfinished, e.guestOutdated], [null, ['core', 'gui'], false]);
  record('["core","gui"]');
  e = (await f.request('/api/environment')).json();
  assert.deepEqual([e.installed, e.unfinished], [['core', 'gui'], null]);
  assert.equal(e.components[0].name, 'core');
  assert.equal(e.checks[0].ok, true);
});

test('subscription links are parsed like Clash imports', () => {
  const { parseLink } = require('../../runtime/subscription.cjs');
  assert.equal(parseLink(' https://a.example/s?token=1&x=2 '), 'https://a.example/s?token=1&x=2');
  assert.equal(parseLink('clash://install-config?url=https%3A%2F%2Fa.example%2Fs%3Ftoken%3D1&name=n'), 'https://a.example/s?token=1');
  for (const bad of ['', 'abc', 'file:///etc/passwd', 'ftp://a.example']) assert.throws(() => parseLink(bad), /订阅链接不正确/);
});

test('a saved subscription feeds the fixed exit and hides its token', async t => {
  const f = await fixture(t);
  const config = require('../../panel/config.cjs');
  const root = path.join(f.dir, '../..');
  const pending = { url: 'https://airport.example/s?token=TOKEN', content: Buffer.from('proxies: []'), nodes: [{ name: '🇭🇰 HK (1) `x`' }, { name: 'Static' }] };
  const { exit } = input();
  const save = (value, p = pending) => config.stage(root, { nodes: [], egressIp: '', ...value }, true, p);
  fs.writeFileSync(path.join(f.dir, 'upstreams.json'), '[]');

  save({ subscription: { node: '' }, exit });
  let c = generate(f.dir);
  assert.equal(c['proxy-groups'][0].type, 'select');
  assert.deepEqual(c['proxy-groups'][0].use, ['subscription']);
  assert.equal(c.proxies[0]['dialer-proxy'], c['proxy-groups'][0].name);
  assert.deepEqual(c.rules, ['MATCH,Pinned exit']);
  assert.ok(!c.dns['proxy-server-nameserver'].some(s => s.includes('#')), 'node names resolve before the exit works');
  assert.ok(c.dns.nameserver.every(s => s.endsWith('#Pinned exit')), 'everything else resolves behind the exit');
  assert.equal(fs.existsSync(path.join(f.dir, 'upstreams.json')), false);
  const view = await f.request('/api/config');
  assert.doesNotMatch(view.text, /TOKEN/);
  assert.equal(view.json().subscription.host, 'airport.example');

  // Later changes reuse the stored nodes without loading the link again.
  save({ subscription: { node: '🇭🇰 HK (1) `x`' }, exit: { ...exit, password: '' } }, null);
  c = generate(f.dir);
  assert.equal(c['proxy-groups'][0].filter, '^🇭🇰 HK \\(1\\) \\x60x\\x60$');

  save({ subscription: { node: '' }, exit: { type: 'subscription', node: 'Static' } });
  c = generate(f.dir);
  assert.deepEqual(c.proxies, []);
  assert.deepEqual([c['proxy-groups'][0].name, c['proxy-groups'][0].filter], ['Pinned exit', '^Static$']);

  assert.throws(() => save({ subscription: { node: 'missing' }, exit }), /不在订阅里/);
  assert.throws(() => save({ subscription: null, exit: { type: 'subscription', node: 'Static' } }), /需要先读取订阅/);
  save({ subscription: null, exit });
  assert.ok(!fs.readdirSync(f.dir).some(n => n.startsWith('subscription')), 'removing it deletes the cached nodes');
});

test('policy groups keep their order and chains and never leave directly', async t => {
  const f = await fixture(t);
  const config = require('../../panel/config.cjs');
  const groups = require('../../runtime/clash-groups.cjs');
  const content = Buffer.from(`
proxies:
  - {name: JP, type: ss}
  - {name: HK, type: ss}
  - {name: B, type: vless, dialer-proxy: Entry}
  - {name: A, type: vless, dialer-proxy: JP}
  - {name: 剩余流量, type: ss}
  - {name: Out, type: direct}
proxy-groups:
  - {name: Auto, type: fallback, interval: 60, proxies: [DIRECT, B, Out, A, 剩余流量, missing]}
  - {name: Entry, type: url-test, include-all: true, filter: '(?i)hk\`^JP$'}
  - {name: Only direct, type: select, proxies: [DIRECT, Out]}
  - {name: Nested, type: select, proxies: [Only direct, Auto]}
  - {name: Loop, type: select, proxies: [Loop]}
  - {name: Pinned exit, type: select, proxies: [A]}
`);
  const parsed = groups.parse(content);
  assert.deepEqual([...parsed.groups].map(([n, g]) => [n, g.members]), [['Auto', ['B', 'A']], ['Entry', ['HK', 'JP']], ['Nested', ['Auto']]]);
  const pending = { path: 'C:\\x\\clash-verge.yaml', content, nodes: [{ name: 'A' }], groups: [{ name: 'Nested' }] };
  config.stage(path.join(f.dir, '../..'), { nodes: [], egressIp: '', subscription: { node: '' }, exit: { type: 'subscription', node: 'Nested' } }, true, pending);
  const made = generate(f.dir)['proxy-groups'];
  assert.deepEqual(made[0], { name: 'Pinned exit', type: 'select', proxies: ['Nested'] });
  assert.deepEqual(made.map(g => g.name).sort(), ['Auto', 'Entry', 'JP', 'Nested', 'Pinned exit']);
  assert.equal(made.find(g => g.name === 'Auto').filter, '^B$`^A$');
  assert.doesNotMatch(JSON.stringify(made), /DIRECT|"Out"/);
  const view = (await f.request('/api/config')).json();
  assert.deepEqual([view.subscription.host, view.subscription.refreshable, view.exit.node], ['Clash Verge 当前配置', true, 'Nested']);
  for (const other of ['', 'dm1lc3M6Ly9hYmM=', 'a: [']) assert.equal(groups.parse(Buffer.from(other)).groups.size, 0);
});

test('the latency checkbox follows the selected group and never applies to a fixed node or subscription exit', () => {
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const script = html.slice(html.indexOf('let latencyGroup;'), html.indexOf('function chooseLine(')) +
    html.slice(html.indexOf('function collect()'), html.indexOf('async function loadConfig()'));
  const elements = { byLatency: {}, latencyRow: {}, latencyHint: {}, nodes: { children: [] }, policies: { querySelectorAll: () => [] } };
  const ctx = {
    $: id => elements[id], F: { xType: {}, xServer: {}, xPort: { value: '1080' }, xUser: {}, xPass: {}, egress: {} },
    sub: { groups: [{ name: 'Outer', latencyTarget: 'Auto' }], nodes: [{ name: 'A' }] },
    wantedNode: 'Outer', wantedExit: 'A', kind: () => 'proxy', choice: () => ctx.wantedNode,
    updateSelection: () => ctx.showLatency(),
  };
  require('node:vm').runInNewContext(script, ctx);
  ctx.showLatency();
  assert.equal(elements.latencyRow.hidden, false);
  assert.equal(elements.byLatency.checked, false);
  elements.byLatency.checked = true;
  elements.byLatency.onchange();
  assert.equal(ctx.collect().latencyGroup, 'Auto');
  ctx.wantedNode = 'A';
  ctx.showLatency();
  assert.equal(elements.latencyRow.hidden, true);
  assert.equal(ctx.collect().latencyGroup, undefined);
  ctx.wantedNode = 'Outer';
  ctx.kind = () => 'subscription';
  ctx.showLatency();
  assert.equal(elements.latencyRow.hidden, true);
  assert.equal(ctx.collect().latencyGroup, undefined);
});

test('latency routing persists only for the chosen fallback before a separate exit', async t => {
  const f = await fixture(t);
  const config = require('../../panel/config.cjs');
  const content = Buffer.from(`proxies:
  - {name: A, type: socks5, dialer-proxy: Relay}
  - {name: B, type: socks5}
  - {name: C, type: socks5}
proxy-groups:
  - {name: Main, type: select, proxies: [Auto, B]}
  - {name: Auto, type: fallback, proxies: [A, B], interval: 60, expected-status: 204}
  - {name: Relay, type: fallback, proxies: [B, C]}
`);
  const pending = { name: 'test.yaml', content, nodes: [], groups: [{ name: 'Main' }] };
  const save = (patch, source) => config.stage(path.join(f.dir, '../..'),
    { ...input(), nodes: [], subscription: { node: 'Main' }, ...patch }, true, source);
  save({}, pending);
  const before = generate(f.dir);
  save({ latencyGroup: 'Auto' });
  assert.equal((await f.request('/api/config')).json().latencyGroup, 'Auto');
  const after = generate(f.dir);
  const policy = c => c['proxy-groups'].find(g => g.name === 'Auto');
  assert.deepEqual(policy(after), { ...policy(before), type: 'url-test', interval: 10, tolerance: 300 });
  assert.equal(after['proxy-groups'].find(g => g.name === 'Relay').type, 'fallback');
  for (const key of ['proxies', 'rules', 'dns', 'proxy-providers']) assert.deepEqual(after[key], before[key]);
  assert.throws(() => save({ latencyGroup: 'Relay' }), /未通过/);
  assert.throws(() => save({ latencyGroup: 'Auto', exit: { type: 'subscription', node: 'Main' } }), /单独设置/);
  assert.equal(policy(generate(f.dir)).type, 'url-test');
  save({});
  assert.deepEqual(policy(generate(f.dir)), policy(before));
  assert.equal(f.json('subscription.json').latencyGroup, undefined);
});

test('the first visible group keeps its policy and only the relays needed by its members', async t => {
  const f = await fixture(t);
  const content = Buffer.from(`
proxies:
  - {name: VPS, type: vless, dialer-proxy: Entry}
proxy-providers:
  subscription:
    type: inline
    payload:
      - {name: JP 1, type: ss}
      - {name: JP 2, type: ss}
      - {name: JP 3, type: direct}
      - {name: JP 4, type: vmess}
      - {name: HK, type: ss}
      - {name: JP 剩余流量, type: ss}
  External: {type: http, url: https://invalid.example/, payload: [{name: JP 5, type: ss}]}
  Unused: {type: inline, payload: [{name: Other, type: ss}]}
proxy-groups:
  - {name: Entry, hidden: true, type: select, use: [subscription, External], filter: '(?i)^jp', exclude-filter: '2$', exclude-type: vmess}
  - {name: Empty, type: select, use: [subscription], filter: '^JP 3$'}
  - {name: Preferred, type: fallback, proxies: [VPS]}
  - {name: OtherGroup, type: select, use: [Unused]}
`);
  const parsed = require('../../runtime/clash-groups.cjs').parse(content);
  assert.deepEqual([...parsed.nodes.keys()], ['VPS']);
  assert.deepEqual([...parsed.groups.keys()], ['Entry', 'Preferred', 'OtherGroup']);
  const pending = { name: 'chain.yaml', content, nodes: [{ name: 'VPS' }], groups: [] };
  require('../../panel/config.cjs').stage(path.join(f.dir, '../..'),
    { ...input(), nodes: [], subscription: { node: '' } }, true, pending);
  const config = generate(f.dir);
  const [selector, policy, entry] = config['proxy-groups'];
  assert.deepEqual(selector.proxies, ['Preferred']);
  assert.equal(policy.type, 'fallback');
  assert.equal(policy.filter, '^VPS$');
  assert.equal(entry.name, 'Entry');
  assert.equal(config['proxy-providers'].subscription.type, 'file');
  assert.equal(Object.keys(config['proxy-providers']).length, 2);
  assert.deepEqual(config['proxy-providers'][entry.use[0]], { type: 'inline', payload: [{ name: 'JP 1', type: 'ss' }] });
  assert.deepEqual(config.rules, ['MATCH,Pinned exit']);
});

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

test('cold panel GETs stay local without a running distribution', async t => {
  for (const distro of ['missing', 'stopped']) {
    const calls = [];
    const blocked = name => async () => { calls.push(name); throw new Error(name); };
    const f = await fixture(t, {
      distro: async () => distro, latestVersion: blocked('check'), updateProject: blocked('apply'),
      guestState: blocked('guest'), guardStatus: blocked('guard'),
    });
    for (const route of ['/', '/api/config', '/api/status', '/api/environment', '/api/updates', '/api/update']) {
      assert.equal((await f.request(route)).status, 200, route);
    }
    assert.deepEqual([...calls, ...f.calls], []);
  }
});

test('a new version is offered, installed and followed by the Linux files', async t => {
  const [old, next] = ['a'.repeat(40), 'b'.repeat(40)];
  let checks = 0;
  const f = await fixture(t, { version: `${old} 2026-12-01\n`, latestVersion: async () => { checks++; return { ...ok, out: `${next} 2026-12-25` }; },
    updateProject: async (root, sha) => { f.calls.push('replace ' + sha); return ok; }, setup: async () => ok });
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

  assert.equal((await f.request('/api/environment')).json().guestOutdated, true);
  await f.request('/api/install', { mode: 'update' });
  await settled(f);
  assert.equal((await f.request('/api/environment')).json().guestOutdated, false);
  fs.writeFileSync(path.join(f.dir, '../../work/linux/x'), 'changed');
  assert.equal((await f.request('/api/environment')).json().guestOutdated, true);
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

test('Ubuntu images require the final exit even when package downloads can use the system proxy', async t => {
  const f = await fixture(t);
  const root = path.join(f.dir, '../..');
  fs.mkdirSync(path.join(root, 'outputs'));
  fs.copyFileSync(path.join(project, 'outputs/Download-Proxy.cjs'), path.join(root, 'outputs/Download-Proxy.cjs'));
  const make = (...more) => {
    const r = spawnSync(process.execPath, [path.join(root, 'outputs/Download-Proxy.cjs'), '192.0.2.1', '17897', '192.0.2.2', 'http://archive.ubuntu.com/ubuntu/', ...more], { encoding: 'utf8' });
    return { ...r, config: r.status === 0 && f.json('download.yaml') };
  };
  const makeImage = () => spawnSync(process.execPath, [path.join(root, 'outputs/Download-Proxy.cjs'),
    '127.0.0.1', '17898', '127.0.0.1', '--image', 'http://127.0.0.1:7890'], { encoding: 'utf8' });
  assert.equal(makeImage().status, 1, 'a system proxy alone cannot carry image downloads');
  const last = c => c['proxy-groups'].at(-1).proxies;
  assert.equal(make().status, 1, 'nothing to use');
  assert.deepEqual(fs.readdirSync(f.dir), []);

  let { config } = make('http://127.0.0.1:7890');
  assert.deepEqual(config.proxies, [{ name: 'Windows system proxy', type: 'http', server: '127.0.0.1', port: 7890 }]);
  assert.deepEqual([config['bind-address'], config['lan-allowed-ips']], ['192.0.2.1', ['192.0.2.2/32']]);

  await f.request('/api/apply', input());
  const image = makeImage();
  assert.equal(image.status, 0);
  assert.doesNotMatch(image.stdout + image.stderr, /secret|198\.51/);
  const pinned = f.json('download.yaml');
  assert.equal(pinned['allow-lan'], false);
  assert.deepEqual(pinned.rules, ['MATCH,Pinned exit']);
  assert.equal(pinned.proxies.find(p => p.name === 'Pinned exit')['dialer-proxy'], 'Upstream fallback');
  assert.equal(pinned['interface-name'], undefined);
  const r = make('http://127.0.0.1:7890');
  assert.deepEqual(last(r.config), ['Windows system proxy', 'Upstream fallback']);
  assert.doesNotMatch(JSON.stringify(r.config), /exit-secret/);
  assert.doesNotMatch(r.stdout + r.stderr, /secret|198\.51/);
  assert.ok(!fs.existsSync(path.join(f.dir, 'config.yaml')), 'the files of the dedicated proxy stay as they are');

  await f.request('/api/apply', { ...input(), nodes: [] });
  ({ config } = make());
  assert.deepEqual([last(config), config.proxies.length], [['Pinned exit'], 1]);
});

const announcementExempt = file => file.startsWith('work/tests/') || file.startsWith('.github/');
const developerGuides = ['AGENTS.md', 'FEATURES.md'];
const moduleDevelopment = /^(?:modules\/(?:(?:apps|access)\/|(?!apps\/|access\/))|shared\/)[^/]+\/(?:README\.md$|tests\/)/;
const excludedFromRelease = file => announcementExempt(file) || developerGuides.includes(file) || moduleDevelopment.test(file);
const moduleRoots = ['modules/example', 'modules/apps/example', 'modules/access/example', 'shared/example'];
const moduleDevFiles = moduleRoots.flatMap(root => [root + '/README.md', root + '/tests/unit/run.py']);

test('shared guide links resolve in a Git checkout', () => {
  for (const file of developerGuides) {
    const source = fs.readFileSync(path.join(project, file), 'utf8');
    for (const [, target] of source.matchAll(/\]\(([^)]+)\)/g)) {
      const [name, section] = target.split('#');
      const dest = path.join(project, name || file);
      assert.ok(fs.existsSync(dest), target);
      if (section) assert.ok(fs.readFileSync(dest, 'utf8').split(/\r?\n/).includes('## ' + section), target);
    }
  }
});

test('the list of program files covers the release and excludes development tools', () => {
  // Removing an old copy deletes only what is listed.
  const { status, stdout, stderr } = spawnSync('git', ['ls-files', '-z'], { cwd: project, encoding: 'utf8' });
  assert.equal(status, 0, stderr);
  const listed = fs.readFileSync(path.join(project, 'outputs/program-files.list'), 'utf8').split('\n');
  assert.deepEqual(listed.filter(excludedFromRelease), []);
  const examples = moduleRoots.flatMap(root => ['LICENSE', 'tests.cjs', 'src/README.md', 'src/tests/run.py']
    .map(name => root + '/' + name));
  examples.push('modules/apps/tests/run.cjs', 'modules/access/tests/LICENSE');
  for (const file of examples) assert.equal(excludedFromRelease(file), false, file);
  for (const file of moduleDevFiles) assert.equal(excludedFromRelease(file), true, file);
  const attrs = spawnSync('git', ['check-attr', '-z', '--stdin', 'export-ignore'],
    { cwd: project, encoding: 'utf8', input: stdout + [...examples, ...moduleDevFiles].join('\0') + '\0' });
  assert.equal(attrs.status, 0, attrs.stderr);
  const fields = attrs.stdout.split('\0');
  for (let i = 0; i < fields.length - 1; i += 3) {
    const file = fields[i];
    // Directory attributes are not inherited by children in git check-attr.
    if (!announcementExempt(file)) assert.equal(fields[i + 2] === 'set', excludedFromRelease(file), file);
  }
  // Setup enumerates the running copy's announcement directory independently.
  const dynamic = fs.readdirSync(path.join(project, 'panel/updates')).filter(n => noteFile.test(n));
  listed.push(...dynamic.map(n => 'panel/updates/' + n));
  assert.deepEqual(stdout.split('\0').filter(f => f && !excludedFromRelease(f) && !listed.includes(f)), []);
});

test('the page knows whether the panel has its own window', async t => {
  const f = await fixture(t);
  assert.equal((await f.request('/api/status')).json().window, false);
});

test('removing an old copy requires a choice when multiple folders exist', () => {
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const controls = {};
  const $ = id => controls[id] ??= { replaceChildren() {}, showModal() {} };
  const env = { oldFolders: ['D:/one', 'D:/two'] };
  const source = html.slice(html.indexOf("$('drop').onclick ="), html.indexOf("$('dropNo').onclick ="));
  require('node:vm').runInNewContext(source, { $, env, Option: class {} });
  $('drop').onclick();
  assert.equal($('dropFolder').value, '');
  assert.equal($('dropYes').disabled, true);
  $('dropFolder').value = env.oldFolders[1];
  $('dropFolder').oninput();
  assert.equal($('dropYes').disabled, false);
  $('dropLinux').checked = true;
  $('dropLinux').onchange();
  assert.equal($('dropYes').disabled, true);
  env.oldFolders.pop();
  $('drop').onclick();
  assert.equal($('dropFolder').value, env.oldFolders[0]);
});

test('the page has every element that its script looks up', () => {
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const ids = [...html.matchAll(/\sid="([^"$]+)"/g)].map(m => m[1]);
  assert.equal(new Set(ids).size, ids.length, 'duplicate id');
  const missing = [...html.matchAll(/\$\('([^']+)'\)/g)].map(m => m[1]).filter(id => !ids.includes(id));
  assert.deepEqual([...new Set(missing)], []);
  // The policy of the server blocks inline styles and handlers.
  assert.doesNotMatch(html, /<[^>]+\s(?:style|on[a-z]+)="/);
});

test('navigation switches immediately, restores each scroll position and still refreshes proxy data', () => {
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const pages = ['home', 'proxy', 'parts', 'care'].map(value => ({
    value, hasAttribute() { return this.current; }, setAttribute() { this.current = true; },
    removeAttribute() { this.current = false; }, focus() { focused = this.value; },
  }));
  let focused, loads = 0, routes = 0;
  const tabs = { querySelectorAll: () => pages, querySelector: () => null };
  const main = { dataset: { page: 'home' }, scrollTop: 0 };
  const source = html.slice(html.indexOf('const reduceMotion ='), html.indexOf("$('begin').onclick"));
  require('node:vm').runInNewContext(source, {
    $: id => id === 'main' ? main : { querySelector: () => tabs, getAnimations: () => [] },
    document: {}, window: { addEventListener() {} }, matchMedia: () => ({ matches: true, addEventListener() {} }),
    performance, needNodes() { loads++; }, refreshRoute() { routes++; },
  });
  const press = key => tabs.onkeydown({ key, target: pages.find(b => b.current), preventDefault() {} });
  main.scrollTop = 141;
  press('ArrowRight');
  assert.equal(main.dataset.page, 'proxy');
  assert.equal(focused, 'proxy');
  assert.equal(main.scrollTop, 0);
  main.scrollTop = 280;
  press('End');
  assert.equal(main.dataset.page, 'care');
  press('ArrowRight');
  assert.equal(main.scrollTop, 141);
  pages[1].onclick();
  assert.equal(main.scrollTop, 280);
  assert.equal(loads, 2);
  assert.equal(routes, 2);
  press('Home');
  assert.deepEqual(pages.filter(b => b.current).map(b => b.value), ['home']);
});

test('one undo restores the whole dependency change and leaves unrelated or installed components alone', () => {
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const components = Object.entries(JSON.parse(fs.readFileSync(path.join(project, 'work/rebuild/guest/components.json'))))
    .map(([name, component]) => ({ name, ...component }));
  const boxes = Object.fromEntries(components.map(({ name }) => [name, { value: name, checked: false }]));
  boxes.core.checked = boxes.core.disabled = true;
  boxes.ssh.checked = true;
  const parts = { querySelector: selector => boxes[selector.slice(7, -1)] };
  const source = html.slice(html.indexOf('const box = name =>'), html.indexOf('const chosen ='));
  const context = { $: () => parts, env: { components }, busy: false, last: null,
    document: { addEventListener() {} }, reduceMotion: { matches: true } };
  require('node:vm').runInNewContext(source, context);
  const toggle = input => { input.checked = !input.checked; context.changePart(input); };
  const press = key => parts.onkeydown({ key, ctrlKey: true, preventDefault() {} });
  const selected = () => ['core', 'gui', 'desktop', 'apps', 'ssh'].filter(name => boxes[name].checked);
  toggle(boxes.apps);
  assert.deepEqual(selected(), ['core', 'gui', 'desktop', 'apps', 'ssh']);
  toggle(boxes.gui);
  assert.deepEqual(selected(), ['core', 'ssh']);
  press('z');
  assert.deepEqual(selected(), ['core', 'gui', 'desktop', 'apps', 'ssh']);
  press('y');
  assert.deepEqual(selected(), ['core', 'ssh']);
  press('z');
  press('z');
  toggle(boxes.desktop);
  press('y');
  assert.deepEqual(selected(), ['core', 'gui', 'desktop', 'ssh']);
});

function penguinFixture(storage = new Map()) {
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const [, width, height] = /<canvas id="penguin" width="(\d+)" height="(\d+)"/.exec(html).map(Number);
  const pixels = new Map(), listeners = {};
  let now = 0, tick, observe;
  const ctx = {
    clearRect() { pixels.clear(); },
    fillRect(x, y, w, h) {
      assert.ok(this.fillStyle && x >= 0 && y >= 0 && x + w <= width && y + h <= height);
      for (let i = x; i < x + w; i++) for (let j = y; j < y + h; j++) pixels.set(`${i},${j}`, this.fillStyle);
    },
  };
  const canvas = { width, height, dataset: {}, getContext: () => ctx };
  const media = { matches: false, addEventListener(_, listener) { this.change = listener; } };
  const elements = { penguin: canvas };
  const env = {
    $: id => elements[id] ??= { replaceChildren() {} }, inWindow: false, go() {},
    document: { addEventListener(name, fn) { listeners[name] = fn; }, createElement: () => ({ append() {} }) },
    sessionStorage: { getItem: k => storage.get(k), setItem: (k, v) => storage.set(k, v), removeItem: k => storage.delete(k) },
    busy: false, env: null, setupSeen: false, buttons() {}, poll() {}, say() {}, verdict() {},
    setInterval() {}, clearInterval() {},
    matchMedia: () => media, performance: { now: () => now },
    IntersectionObserver: class { constructor(fn) { observe = fn; } observe() {} },
    setTimeout(fn) { tick = fn; return fn; }, clearTimeout(fn) { if (tick === fn) tick = null; },
  };
  const script = html.slice(html.indexOf('function createPenguin('), html.indexOf('const form =')) +
    html.slice(html.indexOf('function showStatus('), html.indexOf('let last = null;')) +
    html.slice(html.indexOf('let update = null, running;'), html.indexOf('async function loadUpdate(')) +
    html.slice(html.indexOf('async function act('), html.indexOf("$('start').onclick =")) +
    'update = { available: true, latest: { sha: "next" } }; showUpdate();';
  require('node:vm').runInNewContext(script, env);
  const visible = value => observe([{ isIntersecting: value }]);
  visible(true);
  return {
    pixels, media, visible, listeners, job: env.showJob, move: () => canvas.dataset.move,
    status: version => env.showStatus({ version, distro: 'missing' }),
    update(api) { env.api = api; return elements.newsGo.onclick(); },
    advance(ms) { now += ms; tick?.(); },
  };
}

test('the bulletin carries the full logo independently of the animated home canvas', () => {
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const logo = fs.readFileSync(path.join(project, 'panel/logo.svg'), 'utf8');
  const bulletin = html.split('<dialog id="bulletin"')[1].split('</dialog>')[0];
  assert.ok(bulletin.includes(logo.slice(logo.indexOf('<g '), logo.indexOf('</svg>'))));
});

test('the penguin at rest matches logo.svg including the outline, even during jobs with motion reduced', () => {
  const f = penguinFixture(), wanted = new Map();
  const logo = fs.readFileSync(path.join(project, 'panel/logo.svg'), 'utf8');
  for (const [, ...v] of logo.matchAll(/<rect x="(\d+)" y="(\d+)" width="(\d+)" height="(\d+)" fill="(#\w+)"/g)) {
    const [x, y, w, h] = v.slice(0, 4).map(n => n / 8);
    for (let i = 0; i < w; i++) for (let j = 0; j < h; j++) wanted.set(`${8 + x + i},${11 + y + j}`, v[4]);
  }
  assert.ok(wanted.size);
  assert.deepEqual(f.pixels, wanted);
  f.advance(800);
  assert.notDeepEqual(f.pixels, wanted);
  f.media.matches = true; f.media.change();
  f.job({ title: '安装', running: true, steps: [] });
  f.advance(800);
  assert.deepEqual(f.pixels, wanted);
  f.media.matches = false; f.media.change();
  assert.equal(f.move(), 'type');
});

test('the penguin greets once, looks around, dozes after a minute and wakes on input', () => {
  const f = penguinFixture();
  f.job(null);
  assert.equal(f.move(), 'wave');
  f.advance(32 * 40);
  assert.equal(f.pixels.get('17,23'), '#1F1E1D', 'left eye stays open during the wink');
  assert.equal(f.pixels.get('27,23'), '#D97757');
  assert.equal(f.pixels.get('27,24'), '#1F1E1D');
  assert.equal(f.pixels.get('27,17'), '#FAF9F5');
  f.advance(48 * 40);
  assert.equal(f.move(), 'idle');
  f.advance(15 * 40);
  assert.equal(f.pixels.get('17,23'), '#1F1E1D', 'the lower eyes turn left');
  assert.equal(f.pixels.get('19,23'), '#D97757');
  assert.equal(f.pixels.get('18,17'), '#FAF9F5', 'the white dots stay in place');
  assert.equal(f.pixels.get('25,19'), '#F2B84B', 'the beak stays in place');
  f.advance(14 * 40);
  assert.equal(f.pixels.get('18,23'), '#D97757', 'the lower eyes blink');
  assert.equal(f.pixels.get('17,25'), '#1F1E1D');
  assert.equal(f.pixels.get('18,17'), '#FAF9F5');
  f.advance(60000);
  assert.equal(f.move(), 'sleep');
  f.job(null);
  assert.equal(f.move(), 'sleep', 'polling is not input');
  f.listeners.keydown();
  assert.equal(f.move(), 'idle');
  f.visible(false);
  const snapshot = new Map(f.pixels);
  f.advance(2000);
  assert.deepEqual(f.pixels, snapshot);
});

test('jobs interrupt the greeting and only a new successful install or update triggers a jump', () => {
  const f = penguinFixture();
  const run = title => f.job({ title, running: true, steps: [] });
  const done = (title, ok, direct) => f.job({ title, running: false, ok, steps: [] }, direct);
  done('安装', true);
  assert.equal(f.move(), 'wave', 'previous result on page load');
  run('更新应用和系统补丁');
  assert.equal(f.move(), 'type');
  done('更新应用和系统补丁', true);
  f.advance(880);
  assert.equal(f.move(), 'jump');
  assert.ok(f.pixels.has('20,1'), 'top of the jump');
  done('更新应用和系统补丁', true);
  f.advance(2320);
  assert.equal(f.move(), 'idle');
  run('安装');
  done('安装', false);
  assert.equal(f.move(), 'idle');
  for (const title of ['恢复网络', '卸载', '立即断网']) {
    run(title); assert.equal(f.move(), 'walk');
    done(title, true); assert.equal(f.move(), 'idle');
  }
  run('更新订阅');
  assert.equal(f.move(), 'idle');
  done('更新订阅', true);
  done('更新', true, true);
  assert.equal(f.move(), 'jump', 'completed before the first poll');
});

test('a greeting pauses off screen and a jump queued in the background gets its full duration', () => {
  const f = penguinFixture();
  f.advance(600);
  const greeting = new Map(f.pixels);
  f.visible(false);
  f.advance(5000);
  f.visible(true);
  assert.equal(f.move(), 'wave');
  assert.deepEqual(f.pixels, greeting);
  f.visible(false);
  f.advance(1000);
  f.job({ title: '安装', ok: true, steps: [] }, true);
  f.advance(8000);
  f.visible(true);
  f.advance(880);
  assert.equal(f.move(), 'jump');
  assert.ok(f.pixels.has('20,1'));
  f.advance(2320);
  assert.equal(f.move(), 'idle');
});

test('a fast program update types before the first poll and celebrates only on the new version', async () => {
  const storage = new Map(), f = penguinFixture(storage);
  f.status('old');
  f.advance(4000);
  let finish;
  const request = f.update(() => new Promise(resolve => { finish = resolve; }));
  assert.equal(f.move(), 'type');
  f.status('old');
  assert.equal(f.move(), 'type', 'an older status response must not interrupt typing');
  finish({ title: '更新程序', ok: true, steps: [] });
  await request;
  assert.equal(f.move(), 'idle');
  const other = penguinFixture(new Map(storage));
  other.status('other');
  assert.equal(other.move(), 'wave');
  const next = penguinFixture(storage);
  next.status('next');
  assert.equal(next.move(), 'jump');
  next.advance(3200);
  next.status('next');
  assert.equal(next.move(), 'idle');
  const reopened = penguinFixture(storage);
  reopened.status('next');
  assert.equal(reopened.move(), 'wave');
  await reopened.update(async () => ({ title: '更新程序', ok: false, steps: [{ state: 'failed' }] }));
  assert.equal(storage.size, 0);
  assert.equal(reopened.move(), 'idle');
});

test('subscription cards show nested policies in order without listing hidden relays twice', () => {
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const helpers = html.slice(html.indexOf('function policySections('), html.indexOf('function renderPolicies('));
  const { policySections, initialChoice } = require('node:vm').runInNewContext(helpers + '\n({ policySections, initialChoice })');
  const groups = [
    { name: 'Entry', type: 'select', hidden: true, members: ['Relay'] },
    { name: 'Main', type: 'select', members: ['Auto', 'A'] },
    { name: 'Auto', type: 'fallback', members: ['B', 'A'] },
  ];
  const nodes = ['A', 'B', 'C'].map(name => ({ name, type: 'Vless' }));
  const top = new Map(nodes.map(n => [n.name, n.type]));
  const sections = policySections({ nodes, groups });
  assert.deepEqual(sections.map(s => s.name), ['Main', 'Auto', '其他节点']);
  assert.deepEqual(sections.map(s => s.members), [['Auto', 'A'], ['B', 'A'], ['C']]);
  assert.equal(initialChoice(sections, top, new Map(groups.map(g => [g.name, g]))), 'Auto');
  assert.equal(initialChoice(policySections({ nodes, groups: [] }), top, new Map()), 'A');
  assert.equal(initialChoice(policySections({ nodes, groups: [groups[2]] }), top, new Map()), 'Auto');
  assert.doesNotMatch(html, /自动选择最快的节点|id="subNode"|id="exitNode"/);
});

test('the selected automatic group stays highlighted when pinning and restoring a shared node', () => {
  const html = fs.readFileSync(path.join(project, 'panel/index.html'), 'utf8');
  const source = html.slice(html.indexOf('const kind = () => F.exitKind'), html.indexOf('function policySections('));
  const card = (name, pinGroup, header = false) => ({
    dataset: { name, pinGroup }, classList: { contains: () => header },
    setAttribute(key, value) { this[key] = value; },
  });
  const cards = [card('Auto'), card('Auto', '', true), card('B', 'Auto'), card('B', 'Other'), card('B')];
  const context = {
    F: { exitKind: { value: 'proxy' } }, wantedNode: 'Auto', sub: {},
    document: { createElement: () => ({}) },
    $: () => ({ replaceChildren() {}, querySelectorAll: selector => selector === '[data-fallback]' ? [] : cards }),
  };
  const choose = require('node:vm').runInNewContext(source + '\nchooseLine', context);
  choose('Auto', 'B');
  assert.deepEqual(cards.map(c => c['aria-pressed']), ['true', 'true', 'true', 'false', 'false']);
  assert.equal(cards[1].textContent, '恢复自动');
  choose('Auto', '');
  assert.deepEqual(cards.map(c => c['aria-pressed']), ['true', 'true', 'false', 'false', 'false']);
  assert.equal(cards[1].textContent, '✓ 已选此组');
});

test('pinning a member keeps its group through save and restores the original policy', async t => {
  const f = await fixture(t);
  const config = require('../../panel/config.cjs');
  const root = path.join(f.dir, '../..');
  const content = Buffer.from(`
proxies:
  - {name: A, type: socks5}
  - {name: B, type: socks5, dialer-proxy: Relay}
  - {name: Relay, type: socks5}
proxy-groups:
  - {name: Main, type: select, proxies: [Auto, B]}
  - {name: Auto, type: fallback, proxies: [A, B]}
`);
  const form = { ...input(), nodes: [], subscription: { node: 'Auto', member: 'B' } };
  config.stage(root, form, true, { name: 'test.yaml', content, nodes: [], groups: [{ name: 'Auto' }] });
  const view = (await f.request('/api/config')).json().subscription;
  assert.deepEqual([view.node, view.member], ['Auto', 'B']);
  const policies = () => generate(f.dir)['proxy-groups'];
  const pinned = policies();
  assert.deepEqual(pinned[0].proxies, ['Auto']);
  assert.deepEqual(pinned.find(g => g.name === 'Auto'), { name: 'Auto', type: 'select', use: ['subscription'], filter: '^B$' });
  assert.ok(pinned.some(g => g.name === 'Relay'));
  for (const member of ['Relay', 'DIRECT', 'missing']) {
    assert.throws(() => config.stage(root, { ...form, subscription: { node: 'Auto', member } }, true), config.InputError);
  }
  assert.deepEqual(policies(), pinned);
  config.stage(root, { ...form, latencyGroup: 'Auto' }, true);
  assert.deepEqual(policies().find(g => g.name === 'Auto'), pinned.find(g => g.name === 'Auto'));
  assert.equal((await f.request('/api/config')).json().latencyGroup, 'Auto');
  config.stage(root, { ...form, latencyGroup: 'Auto', subscription: { node: 'Auto' } }, true);
  assert.equal(policies().find(g => g.name === 'Auto').type, 'url-test');
  form.exit = { type: 'subscription', node: 'Auto' };
  form.subscription = { node: '', member: 'A' };
  config.stage(root, form, true);
  assert.equal(policies().find(g => g.name === 'Auto').filter, '^A$');
  delete form.subscription.member;
  config.stage(root, form, true);
  const restored = policies().find(g => g.name === 'Auto');
  assert.deepEqual([restored.type, restored.filter], ['fallback', '^A$`^B$']);
  assert.equal(f.json('subscription.json').member, undefined);
});

test('automatic groups can pin inline members without affecting other groups', () => {
  const clash = require('../../runtime/clash-groups.cjs');
  const parsed = clash.parse(`
proxy-providers:
  pool: {type: inline, payload: [{name: A, type: ss}, {name: B, type: ss}]}
proxy-groups:
  - {name: Speed, type: url-test, use: [pool]}
  - {name: Balance, type: load-balance, use: [pool]}
  - {name: Main, type: select, proxies: [Speed, Balance]}
`);
  assert.throws(() => clash.pinMember(parsed, 'Main', 'Speed'));
  assert.throws(() => clash.pinMember(parsed, 'Speed', 'removed'));
  clash.pinMember(parsed, 'Speed', 'B');
  assert.equal(parsed.groups.get('Balance').payload.length, 2);
  clash.pinMember(parsed, 'Balance', 'A');
  const made = clash.rebuild(parsed, ['Main']);
  assert.deepEqual(Object.values(made.providers).map(p => p.payload.map(n => n.name)), [['B'], ['A']]);
});

test('live route follows only the applied process and never returns its controller credentials', async t => {
  const f = await fixture(t);
  const route = async () => (await f.request('/api/active-route')).json();
  assert.equal(await route(), null);
  const root = path.join(f.dir, '../..');
  const pending = { name: 'example.yaml', content: Buffer.from(`
proxies:
  - {name: A, type: socks5}
  - {name: B, type: socks5}
proxy-groups:
  - {name: Main, type: select, proxies: [Auto, B]}
  - {name: Auto, type: fallback, proxies: [A, B]}
`), nodes: [{ name: 'A' }, { name: 'B' }], groups: [] };
  require('../../panel/config.cjs').stage(root, { ...input(), nodes: [], subscription: { node: '' } }, true, pending);
  const cfg = generate(f.dir);
  const version = f.json('subscription.json').file;
  const addr = cfg['external-controller'];
  assert.match(addr, /^127\.0\.0\.1:\d+$/);
  assert.match(cfg.secret, /^[a-f0-9]{64}$/);
  let current = 'A', calls = 0;
  const controller = http.createServer((req, res) => {
    calls++;
    assert.equal(req.url, '/proxies');
    assert.ok(req.headers.authorization === 'Bearer ' + cfg.secret);
    res.end(JSON.stringify({ proxies: {
      'Upstream fallback': { now: 'Main', all: ['Main'] },
      Main: { now: 'Auto', all: ['Auto', 'B'] },
      Auto: { now: current, all: ['A', 'B'] },
      B: { now: 'B', all: ['B'] },
      private: { server: 'hidden.example' },
    } }));
  });
  await listen(controller, Number(addr.split(':')[1]));
  t.after(() => controller.close());
  assert.equal(await route(), null, 'no launcher receipt');
  const receipt = path.join(f.dir, 'applied-config.json');
  const configSha256 = require('node:crypto').createHash('sha256').update(fs.readFileSync(path.join(f.dir, 'config.yaml'))).digest('hex').toUpperCase();
  fs.writeFileSync(receipt, JSON.stringify({ processId: process.pid, configSha256 }));
  assert.deepEqual(generate(f.dir), cfg, 'unchanged launches reuse the running controller');
  assert.deepEqual(await route(), { version, path: ['Main', 'Auto', 'A'] });
  current = 'B';
  assert.deepEqual(await route(), { version, path: ['Main', 'Auto', 'B'] });
  current = '';
  assert.equal(await route(), null, 'no active member');
  fs.writeFileSync(receipt, JSON.stringify({ processId: process.pid, configSha256: 'stale' }));
  assert.equal(await route(), null);
  assert.equal(calls, 3);
  const printed = spawnSync(process.execPath, [path.join(root, 'runtime/prepare-proxy.cjs'), '192.0.2.1', '192.0.2.2', 'NIC', '--print']);
  assert.equal(JSON.parse(printed.stdout)['external-controller'], '');
  assert.ok(!printed.stdout.includes(cfg.secret));
});

test('manual delay checks are bound to the displayed subscription and never apply it', async t => {
  const sub = require('../../runtime/subscription.cjs');
  const f = await fixture(t, { proxyProgram: () => 'mock' });
  const content = Buffer.from('proxies: [{ name: A, type: socks5, server: 192.0.2.1, port: 1 }]');
  const version = sub.fileName(content);
  const info = { name: 'demo.yaml', file: version, node: 'A' };
  fs.writeFileSync(path.join(f.dir, version), content);
  fs.writeFileSync(path.join(f.dir, sub.INFO), JSON.stringify(info));
  const check = patch => f.request('/api/subscription-delay', { id: sub.sourceId(info), version, names: ['A'], ...patch });
  const result = [{ name: 'A', ms: 123 }];
  const measure = t.mock.method(sub, 'measureDelays', async (exe, bytes, names) => {
    assert.deepEqual(bytes, content);
    assert.deepEqual(names, ['A']);
    return result;
  });
  for (const patch of [{ id: 'gone' }, { version: 'old' }, { names: [] }, { names: ['A', 'A'] },
    { names: Array.from({ length: 33 }, (_, i) => String(i)) }])
    assert.equal((await check(patch)).status, 400);
  assert.equal(measure.mock.callCount(), 0);
  assert.deepEqual((await check()).json(), { delays: result });
  assert.deepEqual(f.json(sub.INFO), info);
  assert.deepEqual(f.calls, []);
});

test('panel announcements have a valid date, icon and new user-facing text', () => {
  const notes = JSON.parse(fs.readFileSync(path.join(project, 'panel/updates.json'), 'utf8'));
  assert.ok(Array.isArray(notes) && notes.length);
  const seen = new Set();
  const dir = path.join(project, 'panel/updates');
  const files = fs.readdirSync(dir);
  assert.ok(files.length);
  for (const name of files) {
    assert.match(name, noteFile);
    const file = path.join(dir, name);
    assert.ok(fs.lstatSync(file).isFile(), name);
    const entry = JSON.parse(fs.readFileSync(file, 'utf8'));
    assert.equal(entry.date, name.slice(0, 10), name);
    notes.unshift(entry);
  }
  for (const { date, items } of notes.reverse()) {
    assert.match(date, /^\d{4}-\d\d-\d\d$/);
    assert.equal(new Date(date).toISOString().slice(0, 10), date);
    assert.ok(Array.isArray(items) && items.length, date);
    const before = seen.size;
    for (const { icon, title, summary, detail, trial } of items) {
      assert.ok(['files', 'desktop', 'weather', 'network', 'news'].includes(icon), date);
      if (trial !== undefined) assert.equal(typeof trial, 'boolean');
      const copy = [title, summary, detail];
      assert.ok(copy.every(s => typeof s === 'string' && s.trim()), date);
      seen.add(JSON.stringify(copy.map(s => s.trim())));
    }
    assert.ok(seen.size > before, date + ' 的公告需要新增说明，不能只换日期或图标');
  }
});

const notesBase = process.env.PANEL_NOTES_BASE;
function checkAnnouncements(changes) {
  // --no-renames exposes both sides of a move across the release boundary.
  if (changes.length && changes.every(([, file]) => announcementExempt(file))) return;
  const notes = changes.filter(([, file]) => file === 'panel/updates.json' || file.startsWith('panel/updates/'));
  assert.equal(notes.length, 1, '发布更新只新增一期公告，不修改历史记录');
  const [[status, file]] = notes;
  assert.equal(status, 'A', '请在 panel/updates/ 新增一期公告，保留所有历史文件');
  assert.equal(path.posix.dirname(file), 'panel/updates');
  assert.match(path.posix.basename(file), noteFile);
}

test('only development changes can omit the announcement', () => {
  const dev = [['A', 'work/tests/tool.py'], ['M', '.github/workflows/test.yml']];
  const note = ['A', 'panel/updates/2026-12-28-150000-example.json'];
  checkAnnouncements(dev);
  for (const file of [...developerGuides, ...moduleDevFiles]) {
    assert.throws(() => checkAnnouncements([['A', file]]));
    assert.throws(() => checkAnnouncements([...dev, ['M', file]]));
    checkAnnouncements([...dev, ['M', file], note]);
  }
  checkAnnouncements([...dev, ['M', 'outputs/Setup.ps1'], note]);
  for (const file of ['work/tests-old/tool.py', 'work/linux/tool', 'README.md', 'panel/updates.json', note[1]]) {
    assert.throws(() => checkAnnouncements([...dev, ['D', file]]));
  }
  assert.throws(() => checkAnnouncements([...dev, note, ['M', 'panel/updates.json']]));
});

test('a PR to main preserves announcement history', { skip: !notesBase }, () => {
  const result = spawnSync('git', ['diff', '--no-renames', '--name-status', '-z', notesBase, '--'],
    { cwd: project, encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  const fields = result.stdout.split('\0');
  assert.equal(fields.pop(), '');
  assert.equal(fields.length % 2, 0);
  const changes = [];
  for (let i = 0; i < fields.length; i += 2) changes.push([fields[i], fields[i + 1]]);
  checkAnnouncements(changes);
});

const { sourceNames, guestSources } = require('../rebuild/guest/sources.cjs');
test('guest source spelling, portability and collisions agree with the deployer', () => {
  const release = guestSources(project);
  const program = fs.readFileSync(path.join(project, 'outputs/program-files.list'), 'utf8').split('\n');
  for (const name of release.files) assert.ok(program.includes(name), name);
  const names = values => sourceNames(values.map(source => ({ source })));
  for (const bad of [null, {}, [], [null], [{}]]) assert.throws(() => sourceNames(bad));
  for (const bad of ['../x', 'CON.txt', 'modules/X/linux/a', 'modules/x/linux/a/b', 'modules/x/linux/lpt0'])
    assert.throws(() => names([bad]));
  assert.throws(() => names(['x', 'X']));
  assert.equal(names(['x', 'x']).size, 1);
  const cases = process.env.GUEST_SOURCE_CASES || path.join(__dirname, 'guest-source-cases.json');
  if (process.env.GUEST_SOURCE_CASES || fs.existsSync(cases)) {
    const samples = JSON.parse(fs.readFileSync(cases));
    for (const [source, file] of samples.valid) assert.equal(names([source]).get(source), file);
    for (const bad of samples.invalid) assert.throws(() => names([bad]));
    for (const values of samples.acceptedTogether) assert.doesNotThrow(() => names(values));
    for (const values of samples.conflicts) assert.throws(() => names(values));
  }
});

test('guest transfer validates before staging and sends only the declared binary files', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), '安装 目录-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const file = name => path.join(root, name);
  const manifest = 'work/rebuild/guest/files.json';
  const mod = 'modules/demo/linux/x';
  const expected = [manifest, 'work/rebuild/guest/components.json', 'work/rebuild/guest/deploy.py',
    'work/linux/bootstrap.sh', 'work/linux/policy-rc.d', 'work/linux/x', mod];
  for (const name of [...expected, 'runtime/proxy/private', 'modules/demo/README.md', mod + '.test',
    'work/linux/private', 'work/rebuild/guest/debug.py']) {
    fs.mkdirSync(path.dirname(file(name)), { recursive: true });
    fs.writeFileSync(file(name), Buffer.from([0, 255, 13, 10, 128]));
  }
  fs.writeFileSync(file('work/rebuild/guest/components.json'), '{"core":{}}');
  fs.copyFileSync(path.join(project, 'work/rebuild/guest/sources.cjs'), file('work/rebuild/guest/sources.cjs'));
  const windows = process.platform === 'win32';
  const env = { ...process.env };
  if (!windows) {
    fs.mkdirSync(file('System32'));
    fs.symlinkSync('/usr/bin/tar', file('System32/tar.exe'));
    fs.symlinkSync(process.execPath, file('System32/node.exe'));
    env.SystemRoot = root;
    env.PATH = file('System32') + ':' + env.PATH;
  }
  const archive = file('out.tar');
  const run = () => spawnSync(windows ? 'powershell.exe' : 'pwsh',
    ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(__dirname, 'Test-GuestTransfer.ps1'), root, archive],
    { env, encoding: 'utf8' });
  const write = sources => fs.writeFileSync(file(manifest), JSON.stringify(sources.map((source, i) => ({ component: 'core', source, path: '/' + i }))));
  fs.writeFileSync(file(manifest), '[{"component":"core","source":"../unsafe","source":"x","path":"/x"}]');
  assert.throws(() => guestSources(root));
  write(['x', mod, 'missing']);
  assert.notEqual(run().status, 0);
  assert.ok(!fs.existsSync(archive + '.started'));
  write(['x', mod, mod]);
  const result = run();
  assert.equal(result.status, 0, result.stderr);
  const list = spawnSync('tar', ['-tf', archive], { encoding: 'utf8' });
  assert.deepEqual(list.stdout.trim().split(/\r?\n/).sort(), expected.sort());
  assert.deepEqual(spawnSync('tar', ['-xOf', archive, mod]).stdout, fs.readFileSync(file(mod)));
  write(['X']);
  assert.throws(() => guestSources(root));
  write([mod]);
  fs.linkSync(file(mod), file('alias'));
  assert.throws(() => guestSources(root));
  fs.unlinkSync(file('alias'));
  fs.renameSync(file('modules/demo'), file('real'));
  fs.symlinkSync(file('real'), file('modules/demo'), windows ? 'junction' : 'dir');
  assert.throws(() => guestSources(root));
  fs.unlinkSync(file('modules/demo'));
  fs.renameSync(file('real'), file('modules/demo'));
  fs.unlinkSync(file('work/linux/policy-rc.d'));
  assert.throws(() => guestSources(root));
});

test('module changes affect the Linux version and Xfce hashes, unrelated files do not', async t => {
  const hash = require('node:crypto').createHash('sha256').update('launcher').digest('hex');
  const f = await fixture(t, {
    distro: async () => 'running', guestState: async () => ({ ...ok, out: 'complete\n["core","desktop"]' }),
    setup: async () => ok, xfce: async () => ({ ...ok, out: 'ready connected\n' + hash })
  });
  const file = name => path.resolve(f.dir, '../..', name);
  fs.mkdirSync(file('outputs'));
  fs.writeFileSync(file('outputs/Clipboard-Bridge.cs'), '');
  const source = 'modules/demo/linux/claude-trial-desktop';
  fs.mkdirSync(path.dirname(file(source)), { recursive: true });
  fs.writeFileSync(file(source), 'launcher');
  fs.writeFileSync(file('work/rebuild/guest/files.json'), JSON.stringify([{ component: 'desktop', source, path: '/usr/local/bin/launcher' }]));
  await f.request('/api/install', { mode: 'update' }); await settled(f);
  const env = async () => (await f.request('/api/environment')).json();
  for (const name of ['modules/demo/README.md', source + '.test', 'work/rebuild/guest/README.md', 'work/linux/x'])
    fs.writeFileSync(file(name), 'unrelated');
  assert.equal((await env()).guestOutdated, false);
  assert.equal((await env()).xfce.matches, true);
  fs.writeFileSync(file(source), 'changed');
  assert.equal((await env()).xfce.matches, false);
  fs.unlinkSync(file('outputs/Clipboard-Bridge.cs')); // Isolate the digest from the live comparison.
  assert.equal((await env()).guestOutdated, true);
  fs.unlinkSync(file(source));
  assert.equal((await env()).guestOutdated, true);
});
