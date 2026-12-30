// node work/tests/test-mihomo.cjs MIHOMO   (checks routes through policy groups with the real proxy)
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const project = path.join(__dirname, '../..');
const dgram = require('node:dgram');
const exe = path.resolve(process.argv[2]);
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
const lineReader = socket => { // Exact byte counts; SOCKS replies and payloads can arrive together.
  let data = Buffer.alloc(0), wake = () => {};
  socket.on('data', d => { data = Buffer.concat([data, d]); wake(); });
  return { async take(n) { while (data.length < n) await new Promise(r => { wake = r; }); const out = data.subarray(0, n); data = data.subarray(n); return out; }, rest: () => data };
};

// Binding port zero only finds a candidate. Check the real listener after
// mihomo starts, without probing any other process during the handoff.
const production = new Set([17897, 17898]);
// This process and its test children must ignore inherited proxy settings.
for (const key of Object.keys(process.env)) {
  if (/^(?:https?|all|no)_proxy$|^node_use_env_proxy$/i.test(key)) delete process.env[key];
}
http.globalAgent = new http.Agent();
async function freePort() {
  const server = net.createServer();
  await new Promise((resolve, reject) => server.once('error', reject).listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  await new Promise(resolve => server.close(resolve));
  assert.ok(!production.has(port));
  return port;
}

function ownsListeners(child, ...wanted) {
  assert.ok(child.pid && child.exitCode === null && child.signalCode === null, 'mihomo stopped');
  assert.ok(wanted.every(port => Number.isInteger(port) && port > 0 && !production.has(port)));
  if (process.platform === 'win32') {
    const result = spawnSync(path.join(process.env.SystemRoot, 'System32/netstat.exe'), ['-ano', '-p', 'tcp'],
      { encoding: 'utf8', windowsHide: true, timeout: 5000, maxBuffer: 8 << 20 });
    assert.equal(result.status, 0, 'cannot verify mihomo PID');
    const rows = result.stdout.split('\n').map(row => row.trim().split(/\s+/));
    return wanted.every(port => rows.some(([proto, local, remote, , pid]) =>
      proto === 'TCP' && local === '127.0.0.1:' + port && remote === '0.0.0.0:0' && Number(pid) === child.pid));
  }
  assert.equal(process.platform, 'linux');
  const dir = '/proc/' + child.pid;
  const sockets = new Set(fs.readdirSync(dir + '/fd').map(fd => {
    try { return fs.readlinkSync(dir + '/fd/' + fd); } catch { return null; }
  }));
  const rows = fs.readFileSync(dir + '/net/tcp', 'utf8').split('\n').map(row => row.trim().split(/\s+/));
  return wanted.every(port => rows.some(row => row[1] === '0100007F:' + port.toString(16).toUpperCase().padStart(4, '0')
    && row[3] === '0A' && sockets.has('socket:[' + row[9] + ']')));
}

const seen = [];
const ports = new Set();
const sockets = new Set();
// A SOCKS5 node that records who used it for which port.
async function socksNode(name, available = () => true, delay = 0) {
  const server = net.createServer(async client => {
    if (!available()) return client.destroy();
    sockets.add(client.on('error', () => {}));
    const input = lineReader(client);
    const [, methods] = await input.take(2);
    await input.take(methods);
    if (delay) await wait(delay);
    client.write(Buffer.from([5, 0]));
    const head = await input.take(4);
    const host = head[3] === 1 ? (await input.take(4)).join('.') : (await input.take((await input.take(1))[0])).toString();
    const port = (await input.take(2)).readUInt16BE();
    if (host !== '127.0.0.1' || !ports.has(port)) return client.destroy();
    seen.push(`${name}>${port}`);
    const target = net.connect(port, host).on('error', () => client.destroy());
    sockets.add(target);
    target.on('connect', () => {
      client.write(Buffer.from([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]));
      client.removeAllListeners('data');
      target.write(input.rest());
      client.pipe(target).pipe(client);
    });
  });
  return new Promise(resolve => server.listen(0, '127.0.0.1', () => resolve({ port: server.address().port, server })));
}

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'mihomo-test-'));
async function main() {
  const dir = path.join(root, 'runtime/proxy');
  for (const name of ['prepare-proxy.cjs', 'subscription.cjs', 'clash-groups.cjs', 'vendor'])
    fs.cpSync(path.join(project, 'runtime', name), path.join(root, 'runtime', name), { recursive: true });
  fs.mkdirSync(dir, { recursive: true });
  const web = http.createServer((q, r) => { r.writeHead(204); r.end(); });
  const site = await new Promise(resolve => web.listen(0, '127.0.0.1', () => resolve(web.address().port)));
  const [jp, vps, exit] = await Promise.all(['jp', 'vps', 'exit'].map(name => socksNode(name)));
  const url = `http://127.0.0.1:${site}/`;
  // Accepts connections and never answers, like a blocked line.
  const silent = net.createServer(s => sockets.add(s.on('error', () => {})));
  const blocked = await new Promise(resolve => silent.listen(0, '127.0.0.1', () => resolve(silent.address().port)));
  const node = (name, port, extra = '') => `  - {name: "${name}", type: socks5, server: 127.0.0.1, port: ${port}${extra}}`;
  const content = Buffer.from(['proxies:', node('剩余流量：1 GB', blocked), node('JP (A05) x0.01', jp.port), node('VPS dead', blocked, ', dialer-proxy: "JP (A05) x0.01"'),
    node('VPS via JP', vps.port, ', dialer-proxy: "JP (A05) x0.01"'), '  - {name: Local, type: direct}',
    node('VPS via provider', vps.port, ', dialer-proxy: Entry'),
    'proxy-providers:', '  Relays:', '    type: inline', '    payload:',
    '    ' + node('Bypass', blocked), '    ' + node('Relay', jp.port),
    'proxy-groups:',
    '  - {name: Entry, type: select, hidden: true, use: [Relays], filter: "^Relay$"}',
    '  - {name: RackNerd VPN, type: select, proxies: [DIRECT, RackNerd Auto, VPS via JP]}',
    `  - {name: RackNerd Auto, type: fallback, url: "${url}", interval: 300, timeout: 1500, proxies: [Local, VPS dead, VPS via JP]}`,
    `  - {name: Speed, type: url-test, url: "${url}", proxies: [VPS via provider]}`].join('\n'));

  for (const port of [site, blocked, jp.port, vps.port, exit.port]) ports.add(port);
  const dns = dgram.createSocket('udp4');
  await new Promise(resolve => dns.bind(0, '127.0.0.1', resolve));
  dns.on('message', (packet, peer) => {
    if (packet.length < 12) return;
    packet.writeUInt16BE(0x8183, 2); // NXDOMAIN
    dns.send(packet, peer.port, peer.address);
  });
  const resolver = [`127.0.0.1:${dns.address().port}`];
  const localDns = { enable: true, ipv6: false, 'use-system-hosts': false,
    nameserver: resolver, 'default-nameserver': resolver, 'proxy-server-nameserver': resolver };
  // Instrument only the temporary reader, including its short-lived controller.
  const reader = path.join(root, 'runtime/subscription.cjs');
  const localReader = fs.readFileSync(reader, 'utf8')
    .replace(/const PROBE = '[^']+';/, `const PROBE = '${url}';`)
    .replace('dns: { enable: false }', 'dns: ' + JSON.stringify(localDns))
    .replace('const port = await freePort(), secret', 'const port = await module.exports.freePort(), secret')
    .replace('const answer = await query(port, secret)', 'if (!module.exports.ownsListeners(child, port)) continue; const answer = await query(port, secret)');
  for (const marker of [`const PROBE = '${url}';`, JSON.stringify(localDns), 'await module.exports.freePort()', 'module.exports.ownsListeners(child, port)'])
    assert.ok(localReader.includes(marker));
  fs.writeFileSync(reader, localReader);
  const subscription = require(reader);
  Object.assign(subscription, { freePort, ownsListeners });
  const found = await subscription.readContent(exe, content);
  assert.deepEqual(found.nodes.map(n => n.name), ['JP (A05) x0.01', 'VPS dead', 'VPS via JP', 'VPS via provider']);
  assert.deepEqual(found.groups, [
    { name: 'Entry', type: 'select', count: 1, members: ['Relay'], hidden: true },
    { name: 'RackNerd VPN', type: 'select', count: 2, members: ['RackNerd Auto', 'VPS via JP'], hidden: false, latencyTarget: 'RackNerd Auto' },
    { name: 'RackNerd Auto', type: 'fallback', count: 2, members: ['VPS dead', 'VPS via JP'], hidden: false, latencyTarget: 'RackNerd Auto' },
    { name: 'Speed', type: 'url-test', count: 1, members: ['VPS via provider'], hidden: false },
  ]);

  const { stage } = require('../../panel/config.cjs');
  const loopback = Object.entries(os.networkInterfaces()).find(([, addrs]) => addrs.some(a => a.address === '127.0.0.1'))[0];
  const get = port => new Promise(resolve => http.get({ host: '127.0.0.1', port, path: url, headers: { Host: `127.0.0.1:${site}` }, agent: false, timeout: 3000 }, r => { r.resume(); resolve(r.statusCode); })
    .on('error', () => resolve(0)).on('timeout', function () { this.destroy(); }));
  const through = async (label, value, expected, source = content, verifySwitch) => {
    const available = source === content ? found : await subscription.readContent(exe, source);
    stage(root, { nodes: [], egressIp: '', ...value }, true, { name: 'test.yaml', content: source, ...available });
    const made = spawnSync(process.execPath, [path.join(root, 'runtime/prepare-proxy.cjs'), '127.0.0.1', '127.0.0.1', loopback], { encoding: 'utf8' });
    assert.equal(made.status, 0, made.stderr);
    const config = JSON.parse(fs.readFileSync(path.join(dir, 'config.yaml')));
    assert.deepEqual(config['proxy-groups'].filter(g => g.type === 'url-test').map(g => g.name),
      value.latencyGroup ? [value.latencyGroup] : value.subscription.node === 'Speed' ? ['Speed'] : []);
    assert.equal(config.port, 17897);
    assert.equal(config['bind-address'], '127.0.0.1');
    assert.match(config['external-controller'], /^127\.0\.0\.1:\d+$/);
    const controller = Number(config['external-controller'].split(':')[1]);
    config.port = await freePort();
    assert.ok(!production.has(controller) && controller !== config.port);
    config.dns = localDns;
    for (const provider of Object.values(config['proxy-providers'])) {
      const check = provider['health-check'] ??= { enable: false, interval: 0 };
      check.url = url;
      if (verifySwitch && check.enable) check.interval = 1;
    }
    for (const group of config['proxy-groups']) {
      group.url = url;
      if (verifySwitch && group.type !== 'select') group.interval = 1;
    }
    fs.writeFileSync(path.join(dir, 'config.yaml'), JSON.stringify(config));
    const child = spawn(exe, ['-d', dir, '-f', path.join(dir, 'config.yaml')], { stdio: ['ignore', 'pipe', 'inherit'], windowsHide: true });
    let log = '', failure;
    child.once('error', error => { failure = error; });
    const closed = new Promise(resolve => child.once('close', resolve));
    const ready = () => {
      if (failure) throw failure;
      return ownsListeners(child, config.port, controller);
    };
    const request = () => {
      assert.ok(ready(), 'lost mihomo listener');
      return get(config.port);
    };
    child.stdout.on('data', d => { log += d; });
    try {
      let status;
      for (let i = 0; i < 20 && status !== 204; i++) {
        await wait(400);
        if (!ready()) continue;
        seen.length = 0;
        status = await get(config.port);
        await wait(50);
      }
      assert.equal(status, 204, label + '\n' + log);
      for (const hop of expected) assert.ok(seen.includes(hop), `${label}: ${hop} missing in ${seen}`);
      if (verifySwitch) {
        const configSha256 = createHash('sha256').update(fs.readFileSync(path.join(dir, 'config.yaml'))).digest('hex').toUpperCase();
        fs.writeFileSync(path.join(dir, 'applied-config.json'), JSON.stringify({ processId: child.pid, configSha256 }));
        await verifySwitch(request, () => {
          assert.ok(ready(), 'lost mihomo controller');
          return subscription.activeRoute(dir);
        });
      }
      console.log('ok   ' + label);
    } finally {
      if (child.pid && child.exitCode === null && child.signalCode === null) child.kill();
      await closed;
    }
  };
  const fixed = { type: 'socks5', server: '127.0.0.1', port: exit.port, username: '', password: '' };
  const vpsChain = [`jp>${vps.port}`, `vps>${site}`];
  await through('a chained node is the exit', { subscription: { node: '' }, exit: { type: 'subscription', node: 'VPS via JP' } }, vpsChain);
  await through('a fallback group skips the dead line', { subscription: { node: '' }, exit: { type: 'subscription', node: 'RackNerd Auto' } }, vpsChain);
  await through('a nested group never leaves directly', { subscription: { node: '' }, exit: { type: 'subscription', node: 'RackNerd VPN' } }, vpsChain);
  await through('a group before a separate fixed exit', { subscription: { node: 'RackNerd Auto' }, exit: fixed }, [`jp>${vps.port}`, `vps>${exit.port}`, `exit>${site}`]);
  await through('an inline provider before a separate fixed exit', { subscription: { node: 'VPS via provider' }, exit: fixed },
    [`jp>${vps.port}`, `vps>${exit.port}`, `exit>${site}`]);
  const fullChain = [`jp>${vps.port}`, `vps>${exit.port}`, `exit>${site}`];
  await through('url-test keeps the relay, VPS and separate fixed exit',
    { subscription: { node: 'RackNerd VPN' }, latencyGroup: 'RackNerd Auto', exit: fixed }, fullChain);
  await through('a blank choice uses the first visible group and its nested fallback', { subscription: { node: '' }, exit: fixed }, fullChain);
  await through('the subscription can still define a speed group', { subscription: { node: 'Speed' }, exit: fixed }, fullChain);
  await through('a plain list uses its first eligible node', { subscription: { node: '' }, exit: fixed },
    [`jp>${exit.port}`, `exit>${site}`], Buffer.from(['proxies:', node('剩余流量', blocked), node('First', jp.port), node('Second', vps.port)].join('\n')));
  const links = Buffer.from(`socks://127.0.0.1:${jp.port}#First\nsocks://127.0.0.1:${vps.port}#Second`);
  await through('legacy base64 lists use a selector in subscription order', { subscription: { node: '' }, exit: fixed },
    [`jp>${exit.port}`, `exit>${site}`], Buffer.from(links.toString('base64')));
  let online = true;
  const first = await socksNode('first', () => online);
  // First also has a same-name selector wrapper. Second only exists in the provider.
  const switching = Buffer.from(['proxies:', node('First', first.port), node('Second', vps.port),
    'proxy-groups:', '  - {name: Main, type: select, proxies: [Auto, First]}',
    `  - {name: Auto, type: fallback, url: "${url}", proxies: [First, Second]}`].join('\n'));
  await through('the live route follows fallback and recovery without changing the selection',
    { subscription: { node: 'Main' }, exit: fixed }, [`first>${exit.port}`], switching, async (request, activeRoute) => {
      for (const [member, relay] of [['First', 'first'], ['Second', 'vps'], ['First', 'first']]) {
        online = member === 'First';
        let route;
        for (let i = 0; i < 80; i++) {
          route = await activeRoute();
          if (route?.path.at(-1) === member) break;
          await wait(100);
        }
        assert.deepEqual(route, { version: subscription.fileName(switching), path: ['Main', 'Auto', member] });
        seen.length = 0;
        assert.equal(await request(), 204);
        assert.ok(seen.includes(`${relay}>${exit.port}`), `reported ${member}, observed ${seen}`);
      }
    });
  const slow = await socksNode('slow', () => true, 500);
  const both = Buffer.from(switching.toString().replace(node('First', first.port), node('First', slow.port)));
  await through('url-test prefers a faster second line while the first still works',
    { subscription: { node: 'Main' }, latencyGroup: 'Auto', exit: fixed }, [`exit>${site}`], both, async (request, activeRoute) => {
      for (let i = 0; i < 80; i++) {
        if (seen.includes(`slow>${site}`) && (await activeRoute())?.path.at(-1) === 'Second') break;
        await wait(100);
      }
      assert.ok(seen.includes(`slow>${site}`), 'the slower line was probed');
      seen.length = 0;
      assert.equal(await request(), 204);
      assert.ok(seen.includes(`vps>${exit.port}`) && seen.includes(`exit>${site}`), seen.join(','));
    });
  dns.close();
  slow.server.close();
  for (const s of sockets) s.destroy();
  for (const s of [web, silent, jp.server, vps.server, exit.server, first.server]) s.close();
}
main().finally(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 5 })).then(() => process.exit(0), e => { console.error(e); process.exit(1); });
