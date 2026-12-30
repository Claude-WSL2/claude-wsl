// Clash-style subscriptions, from a link or a configuration file: read the nodes and policy
// groups and keep a local copy.
// mihomo itself reads the content, so every format that Clash Verge accepts works here.
const fs = require('node:fs');
const http = require('node:http');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const { createHash, randomBytes } = require('node:crypto');
const { spawn, execFile } = require('node:child_process');
const groups = require('./clash-groups.cjs');

const INFO = 'subscription.json';
const LIMIT = 20 * 1024 * 1024;
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

// Also accepts the clash://install-config?url=... links behind "import" buttons.
function parseLink(text) {
  let value = typeof text === 'string' ? text.trim() : '';
  const wrapped = /^(?:clash|clash-verge|clashmeta|mihomo):\/\/.*?[?&]url=([^&]+)/i.exec(value);
  try {
    if (wrapped) value = decodeURIComponent(wrapped[1]);
    const url = new URL(value);
    const host = url.hostname.replace(/\.$/, '');
    if (!/^https:\/\//i.test(value) || /[\x00-\x1f\\]/.test(value) || url.username || url.password ||
        !host.includes('.') || /(?:^|\.)(localhost|local|internal|lan)$/.test(host) || url.port === '0' ||
        url.href.length > 8192 || host.includes(':')) throw new Error();
    if (net.isIPv4(host)) {
      const [a, b] = host.split('.').map(Number);
      if ([0, 10, 127].includes(a) || a >= 224 || (a === 169 && b === 254) ||
          (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) ||
          (a === 100 && b >= 64 && b <= 127)) throw new Error();
    }
    return url.href;
  } catch { throw new Error('订阅链接不正确，请使用公网 HTTPS 地址，或在本机导入配置文件、手动填写线路。'); }
}

function wsl(args, input, timeout, maxBuffer) {
  return new Promise((resolve, reject) => {
    const exe = path.join(process.env.SystemRoot, 'System32', 'wsl.exe');
    const child = execFile(exe, args, { windowsHide: true, encoding: 'buffer', timeout, maxBuffer,
      env: { ...process.env, WSL_UTF8: '1', WSLENV: '' } }, (error, stdout, stderr) => {
      if (error || stderr.length) reject(new Error());
      else resolve(stdout);
    });
    child.stdin.on('error', reject).end(input);
  });
}

// Only fixed local files are executable. The final frame is opaque URL data.
// Older callers may still pass a system proxy callback. Never invoke it.
async function download(link) {
  const url = parseLink(link);
  try {
    const files = ['verified-egress.py', 'receive-subscription.py', 'read-subscription.py']
      .map(name => fs.readFileSync(path.join(__dirname, '..', 'outputs', name)));
    const names = await wsl(['--list', '--running', '--quiet'], null, 5000, 65536);
    if (!names.toString().replace(/\0/g, '').split(/\r?\n/).includes('Claude-WSL')) throw new Error();
    const data = await wsl(['-d', 'Claude-WSL', '-u', 'root', '--exec', '/usr/bin/python3', '-IB', '-c',
      'import sys; exec(sys.stdin.buffer.read(int(sys.argv[1]))); exec(sys.stdin.buffer.read(int(sys.argv[2])))',
      ...files.map(file => String(file.length))], Buffer.concat([...files, Buffer.from(url)]), 38000, LIMIT);
    if (!data.length) throw new Error();
    return data;
  } catch {
    throw new Error('无法安全读取订阅。请确认隔离工作区正在运行、固定出口已通过核验且链接有效。也可先在本机导入配置文件或手动填写线路。');
  }
}

const freePort = () => new Promise((resolve, reject) => {
  const s = net.createServer().once('error', reject).listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); });
});

const PROBE = 'https://www.gstatic.com/generate_204';
const request = (port, secret, route, timeout) => new Promise((resolve, reject) => {
  http.get({ host: '127.0.0.1', port, path: route, headers: { Authorization: `Bearer ${secret}` }, timeout }, r => {
    if (r.statusCode !== 200) { r.resume(); reject(new Error('Controller unavailable')); return; }
    let text = '';
    r.setEncoding('utf8').on('error', reject).on('data', d => { text += d; }).on('end', () => { try { resolve(JSON.parse(text)); } catch (e) { reject(e); } });
  }).on('error', reject).on('timeout', function () { this.destroy(new Error('timeout')); });
});
const query = (port, secret, suffix = '', timeout = 2000) => request(port, secret, '/providers/proxies/subscription' + suffix, timeout);

// Only trust the launcher receipt for this exact running configuration. A newly
// generated config can already be on disk before the previous process has stopped.
function appliedController(dir) {
  try {
    const bytes = fs.readFileSync(path.join(dir, 'config.yaml'));
    const receipt = JSON.parse(fs.readFileSync(path.join(dir, 'applied-config.json'), 'utf8'));
    if (createHash('sha256').update(bytes).digest('hex') !== receipt.configSha256.toLowerCase() ||
        !Number.isInteger(receipt.processId) || receipt.processId <= 0) return null;
    process.kill(receipt.processId, 0);
    const config = JSON.parse(bytes);
    const address = config['external-controller'], secret = config.secret;
    const match = /^127\.0\.0\.1:(\d{4,5})$/.exec(address);
    const version = config['proxy-providers']?.subscription?.path?.match(/^\.\/(subscription-[0-9a-f]{16}\.yaml)$/)?.[1];
    if (!match || +match[1] > 65535 || !/^[a-f0-9]{64}$/.test(secret) || !version) return null;
    return { port: +match[1], secret, version, config };
  } catch { return null; }
}

// Keep the same port and secret across unchanged launches. Never put the
// controller credentials in the download proxy, command line or panel responses.
async function controllerSettings(dir, config) {
  const previous = appliedController(dir);
  if (previous) {
    const { secret, 'external-controller': address } = previous.config;
    if (JSON.stringify({ ...config, 'external-controller': address, secret }) === JSON.stringify(previous.config))
      return { 'external-controller': address, secret };
  }
  return { 'external-controller': '127.0.0.1:' + await freePort(), secret: randomBytes(32).toString('hex') };
}

async function activeRoute(dir) {
  const active = appliedController(dir);
  if (!active) return null;
  try {
    const { version, config, port, secret } = active;
    const { proxies } = await request(port, secret, '/proxies', 900);
    const start = config.proxies.find(p => p.name === 'Pinned exit')?.['dialer-proxy'] || 'Pinned exit';
    const path = [], seen = new Set([start]);
    let group = proxies[start];
    while (group?.now && group.type !== 'LoadBalance' && group.all?.includes(group.now)) {
      const name = group.now;
      if (seen.has(name)) return null;
      path.push(name);
      seen.add(name);
      group = Object.hasOwn(proxies, name) ? proxies[name] : null;
      // Single-node helper groups refer to themselves. Provider members may
      // have no separate entry in /proxies at all.
      if (!group || group.now === name || !group.all) return { version, path };
    }
  } catch { /* The proxy may be starting, stopping or being replaced. */ }
  return null;
}

// A short-lived mihomo without any proxy port. Never expose the controller to the page.
async function withProvider(exe, content, helpers, inspect) {
  const port = await freePort(), secret = randomBytes(16).toString('hex');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'claude-wsl-sub-'));
  let child;
  try {
    fs.writeFileSync(path.join(dir, 'nodes.yaml'), content, { mode: 0o600 });
    fs.writeFileSync(path.join(dir, 'config.yaml'), JSON.stringify({
      'external-controller': `127.0.0.1:${port}`, secret, mode: 'rule', 'log-level': 'silent', 'geo-auto-update': false, dns: { enable: false },
      'proxy-providers': { subscription: { type: 'file', path: './nodes.yaml', 'health-check': { enable: false, url: PROBE, interval: 0 } }, ...helpers.providers },
      'proxy-groups': helpers.groups.length ? helpers.groups : [{ name: 'All', type: 'select', use: ['subscription'] }], rules: ['MATCH,REJECT'],
    }), { mode: 0o600 });
    child = spawn(exe, ['-d', dir, '-f', path.join(dir, 'config.yaml')], { stdio: 'ignore', windowsHide: true });
    let failed = false;
    child.on('error', () => { failed = true; }).on('exit', () => { failed = true; });
    for (let i = 0; i < 60 && !failed; i++) {
      await wait(150);
      const answer = await query(port, secret).catch(() => null);
      if (answer?.proxies) {
        const notice = new RegExp(groups.NOTICE, 'i');
        const nodes = answer.proxies.filter(p => !groups.LOCAL_TYPES.includes(p.type.toLowerCase()) && !notice.test(p.name)).map(p => ({ name: p.name, type: p.type }));
        if (nodes.length) return await inspect(nodes, (suffix, timeout) => query(port, secret, suffix, timeout));
        break;
      }
    }
    throw new Error('订阅里没有找到可用节点。请确认是 Clash 订阅链接或 Clash 配置文件，并且套餐没有过期。');
  } finally {
    if (child && child.exitCode === null) { child.kill(); await Promise.race([new Promise(r => child.once('exit', r)), wait(3000)]); }
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
  }
}

function readContent(exe, content) {
  return withProvider(exe, content, { groups: [] }, nodes => {
    // Inline provider entries can contain credentials. Only their labels belong on the cards.
    const parsed = groups.parse(content);
    const policies = [...parsed.groups].map(([name, g]) => {
      const members = [...g.members, ...g.payload.map(p => String(p.name))];
      const latencyTarget = groups.latencyTarget(parsed.groups, name);
      return { name, type: g.type, count: members.length, members, hidden: g.hidden,
        ...(latencyTarget ? { latencyTarget } : {}) };
    });
    return { nodes, groups: policies };
  }).catch(() => {
    // Parser diagnostics may quote subscription data. Jobs persist error messages.
    throw new Error('无法读取订阅节点。请确认是有效的 Clash 订阅或配置文件，并检查套餐是否过期。');
  });
}

// Measure only the requested subscription nodes, independently of the running proxy
// and any separately purchased exit. A failed probe never changes the selected route.
async function measureDelays(exe, content, names) {
  const parsed = groups.parse(content);
  const helpers = groups.rebuild(parsed, names.map(name => parsed.nodes.get(name)).filter(Boolean));
  for (const g of helpers.groups) if (g.url) Object.assign(g, { url: PROBE, interval: 0, lazy: true, 'expected-status': '204' });
  return withProvider(exe, content, helpers, async (nodes, get) => {
    const available = new Set(nodes.map(n => n.name));
    if (names.some(name => !available.has(name))) throw new Error('Unknown node');
    const measured = new Map();
    for (let i = 0; i < names.length; i += 6) {
      await Promise.all(names.slice(i, i + 6).map(async name => {
        const suffix = '/' + encodeURIComponent(name) + '/healthcheck?timeout=5000&expected=204&url=' + encodeURIComponent(PROBE);
        const answer = await get(suffix, 6000).catch(() => null);
        if (Number.isFinite(answer?.delay) && answer.delay > 0) measured.set(name, answer.delay);
      }));
    }
    // mihomo returns elapsed time even on an unexpected HTTP status. Only the
    // per-URL result says whether this particular check actually received 204.
    const { proxies } = await get();
    const good = new Set(proxies.filter(p => p.extra?.[PROBE]?.alive).map(p => p.name));
    return names.map(name => ({ name, ms: good.has(name) && measured.get(name) || null }));
  });
}

function readFile(file) {
  try {
    if (fs.statSync(file).size > LIMIT) throw new Error();
    return fs.readFileSync(file);
  } catch { throw new Error('无法读取 Clash Verge 的配置。请确认 Clash Verge 已安装并启用了配置。'); }
}
// What the page may show. The rest of a link is an account token.
const label = info => (info.url ? new URL(info.url).hostname : info.path ? 'Clash Verge 当前配置' : info.name);

const fileName = content => `subscription-${createHash('sha256').update(content).digest('hex').slice(0, 16)}.yaml`;
// Tells two saved subscriptions apart. New nodes from the same source keep it, and it does not reveal the link.
const sourceId = info => createHash('sha256').update(JSON.stringify(info.url ? ['url', info.url] : info.path ? ['path', info.path] : ['file', info.name, info.file])).digest('hex').slice(0, 16);
function readInfo(dir) {
  try { return JSON.parse(fs.readFileSync(path.join(dir, INFO), 'utf8')); } catch (e) { if (e.code === 'ENOENT') return null; throw new Error('subscription.json 无法读取。'); }
}
function removeOldFiles(dir, keep) {
  for (const name of fs.readdirSync(dir)) if (/^subscription-[0-9a-f]{16}\.yaml$/.test(name) && name !== keep) fs.rmSync(path.join(dir, name), { force: true });
}

// Replace the cached nodes only with content that mihomo accepts. The file name carries the
// digest, so the generated configuration changes and the launcher restarts the proxy.
async function refresh(dir, exe) {
  const info = readInfo(dir);
  // A file that the user picked by hand has no source to read again.
  if (!info?.url && !info?.path) return null;
  const content = info.url ? await download(info.url) : readFile(info.path);
  const found = await readContent(exe, content);
  if (info.latencyGroup && !found.groups.some(g => g.name === info.node && g.latencyTarget === info.latencyGroup))
    throw new Error('自动选线的策略组已变化，已保留原订阅。请重新选择线路。');
  const wanted = [info.node, info.exitNode].filter(Boolean);
  const missing = wanted.find(name => ![...found.nodes, ...found.groups].some(n => n.name === name));
  if (missing) throw new Error('新的订阅里没有原来的线路，已保留原来的节点。请重新选择。');
  if (info.member !== undefined) groups.pinMember(groups.parse(content), info.exitNode || info.node, info.member);
  const file = fileName(content);
  // A running mihomo watches this file and would start all its checks again.
  if (!fs.existsSync(path.join(dir, file))) fs.writeFileSync(path.join(dir, file), content, { mode: 0o600 });
  const temp = path.join(dir, INFO + '.new');
  fs.writeFileSync(temp, JSON.stringify({ ...info, file, updatedAt: Date.now() }, null, 2), { mode: 0o600 });
  fs.renameSync(temp, path.join(dir, INFO));
  removeOldFiles(dir, file);
  return { ...found, version: file };
}

module.exports = { INFO, parseLink, download, readFile, readContent, measureDelays, controllerSettings, activeRoute, label, fileName, sourceId, readInfo, refresh, removeOldFiles };

// The launcher calls this once a day. A failed update keeps the previous nodes.
if (require.main === module) {
  const dir = path.join(__dirname, 'proxy');
  refresh(dir, path.join(dir, 'mihomo.exe')).then(() => process.exit(0), () => {
    // Try again in an hour instead of delaying every start.
    const hour = 3600 * 1000, file = path.join(dir, INFO);
    if (fs.existsSync(file)) fs.utimesSync(file, new Date(), new Date(Date.now() - 23 * hour));
    console.error('订阅更新失败，已保留原配置。请检查隔离工作区和固定出口，或在本机导入文件、手动填写线路。');
    process.exit(1);
  });
}
