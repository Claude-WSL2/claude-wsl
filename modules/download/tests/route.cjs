const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const file = 'subscription-0123456789abcdef.yaml';
const node = (name, port, extra) => ({ name, type: 'socks5', server: '127.0.0.1', port, ...extra });
const poison = 'https://probe.invalid/do-not-contact';
const policy = () => ({
  proxies: [node('VPS', 3002, { 'dialer-proxy': 'Entry' }), node('Other', 3003), { name: 'Local', type: 'direct' }],
  'proxy-providers': {
    source: { type: 'inline', payload: [node('Relay', 3001)], 'health-check': { enable: true, url: poison } },
  },
  'proxy-groups': [
    { name: 'Main', type: 'select', proxies: ['DIRECT', 'Auto'] },
    { name: 'Auto', type: 'fallback', proxies: ['Local', 'VPS', 'Other'], url: poison },
    { name: 'Entry', type: 'load-balance', use: ['source'], url: poison },
  ],
});

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'download-route-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const runtime = path.join(root, 'runtime');
  const dir = path.join(runtime, 'proxy');
  fs.mkdirSync(dir, { recursive: true });
  for (const name of ['prepare-proxy.cjs', 'clash-groups.cjs', 'vendor'])
    fs.cpSync(path.join(__dirname, '../../../runtime', name), path.join(runtime, name), { recursive: true });
  const write = (name, value) => fs.writeFileSync(path.join(dir, name), JSON.stringify(value));
  write('exit.json', node('exit', 3004));
  fs.writeFileSync(path.join(dir, 'approved-exit.pin'), '127.0.0.1');
  const run = (nic = 'download') => spawnSync(process.execPath, [path.join(runtime, 'prepare-proxy.cjs'),
    '127.0.0.1', '127.0.0.1', nic, '--print'], { encoding: 'utf8' });
  const check = (...ports) => {
    const result = run();
    assert.equal(result.status, 0, result.stderr);
    assert.doesNotMatch(result.stdout, /probe\.invalid|DIRECT|"system|health-check|proxy-providers|proxy-groups|generate_204/);
    const config = JSON.parse(result.stdout);
    assert.deepEqual(config.rules, ['MATCH,Pinned exit']);
    assert.equal(config.dns.enable, true);
    assert.equal(config.dns['use-system-hosts'], false);
    for (const key of ['nameserver', 'default-nameserver', 'proxy-server-nameserver'])
      assert.deepEqual(config.dns[key], ['https://1.1.1.1/dns-query#Pinned exit']);
    assert.deepEqual(config.proxies.map(p => p.port), ports);
    assert.equal(config.proxies[0].name, 'Pinned exit');
    config.proxies.forEach((p, i) => assert.equal(p['dialer-proxy'], config.proxies[i + 1]?.name));
    assert.ok(!fs.existsSync(path.join(dir, 'config.yaml')));
  };
  return { root, dir, write, check, run };
}

test('download freezes the whole nested chain and preserves daily policy', t => {
  const { write, check, run } = fixture(t);
  write(file, policy());
  write('subscription.json', { file, node: 'Main', latencyGroup: 'Auto' });
  check(3004, 3002, 3001);
  const daily = JSON.parse(run('NIC').stdout);
  assert.ok(daily['proxy-groups'].some(g => g.type === 'url-test' && g.url === poison));
  assert.equal(daily['proxy-providers'].subscription['health-check'].enable, true);
  write('subscription.json', { file, node: '' });
  check(3004, 3002, 3001);
  write('exit.json', { type: 'subscription', node: 'Auto' });
  check(3002, 3001);
  write('subscription.json', { file, node: '', member: 'Other' });
  check(3003);
});

test('download never searches for a second line after an unsafe hop', t => {
  const { write, run } = fixture(t);
  write('subscription.json', { file, node: 'Main' });
  for (const change of [
    { server: 'private.invalid' }, { 'dialer-proxy': 'DIRECT' }, { 'dialer-proxy': 'missing' },
    { 'dialer-proxy': 'Main' }, { 'ech-opts': { enable: true } }, { type: 'wireguard' },
    { 'Dialer-Proxy': 'DIRECT' },
  ]) {
    const data = policy();
    Object.assign(data['proxy-providers'].source.payload[0], change);
    write(file, data);
    const result = run();
    assert.equal(result.status, 1);
    assert.equal(result.stdout, '');
    assert.match(result.stderr, /可信 IPv4/);
    assert.doesNotMatch(result.stderr, /private\.invalid|probe\.invalid/);
  }
  const ambiguous = policy();
  ambiguous.proxies.push(node('VPS', 3005));
  write(file, ambiguous);
  assert.equal(run().status, 1);
  write(file, 'unreadable');
  assert.equal(run().status, 1);
});

test('manual upstream list uses only the first hop or the fixed exit alone', t => {
  const { write, check } = fixture(t);
  write('upstreams.json', [node('first', 3001), node('second', 3002)]);
  check(3004, 3001);
  write('upstreams.json', []);
  check(3004);
});

test('image and apt generate the same frozen route and both reject a hostname relay', t => {
  const { root, dir, write, run } = fixture(t);
  const entry = path.join(root, 'outputs/Download-Proxy.cjs');
  for (const name of ['outputs/Download-Proxy.cjs', 'modules/download/windows/Download-Proxy.cjs'])
    fs.cpSync(path.join(__dirname, '../../..', name), path.join(root, name), { recursive: true });
  write('subscription.json', { file, node: 'Main' });
  const data = policy();
  write(file, data);
  const expected = JSON.parse(run().stdout);
  delete expected['interface-name'];
  const output = path.join(dir, 'download.yaml');
  for (const [mode, port] of [['--image', 17898], ['--packages', 17897]]) {
    const build = () => spawnSync(process.execPath, [entry, '127.0.0.1', String(port), '127.0.0.1', mode]);
    write(file, policy());
    assert.equal(build().status, 0);
    assert.deepEqual(JSON.parse(fs.readFileSync(output)), {
      ...expected, port, 'allow-lan': mode === '--packages', 'log-level': 'silent',
    });
    fs.unlinkSync(output);
    data['proxy-providers'].source.payload[0].server = 'private.invalid';
    write(file, data);
    assert.equal(build().status, 1);
    assert.ok(!fs.existsSync(output));
  }
});
