// Only synthetic WSL and network endpoints. Exercise the exact stdin frames.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const child = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Writable } = require('node:stream');
const copyProxy = require('../../../work/tests/proxy-files.cjs');

test('subscription links use only the running, verified workspace', async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'subscription-'));
  const original = process.env.SystemRoot;
  process.env.SystemRoot ||= '/synthetic';
  t.after(() => {
    if (original === undefined) delete process.env.SystemRoot;
    fs.rmSync(dir, { recursive: true, force: true });
  });
  const url = 'https://sub.example/path?private-marker=1&x=2';
  let mode = 'ok', launches = 0, calls = 0, bypasses = 0;
  // The production boundary deliberately masks subprocess errors. Keep
  // fixture assertions outside that boundary so a broken mock cannot pass.
  const fixtures = [];
  const forbidden = () => { bypasses++; throw new Error('unexpected network'); };
  t.mock.method(global, 'fetch', forbidden);
  t.mock.method(child, 'execFile', (exe, args, opts, done) => {
    calls++;
    assert.equal(exe, path.join(process.env.SystemRoot, 'System32', 'wsl.exe'));
    assert.doesNotMatch(args.join(' '), /private-marker|sub\.example/);
    assert.ok(opts.timeout > 0 && opts.timeout <= 38000);
    if (args[0] === '--list') {
      assert.deepEqual(args, ['--list', '--running', '--quiet']);
      const names = mode === 'stopped' ? 'Claude-WSL-Test\r\n' : 'Other\r\nClaude-WSL\r\n';
      done(null, Buffer.from(names, 'utf16le'), Buffer.alloc(0));
    } else {
      launches++;
      assert.deepEqual(args.slice(0, 8), ['-d', 'Claude-WSL', '-u', 'root', '--exec', '/usr/bin/python3', '-IB', '-c']);
      assert.equal(opts.maxBuffer, 20 * 1024 * 1024);
    }
    return { stdin: new Writable({ write(data, encoding, next) {
      const [guard, receiver, reader] = args.slice(9).map(Number);
      assert.equal(data.subarray(guard + receiver + reader).toString(), url);
      const r = child.spawnSync(process.platform === 'win32' ? 'python' : 'python3',
        ['-IB', path.join(__dirname, 'subscription-fixture.py'), mode, ...args.slice(8)],
        { input: data, timeout: 5000 });
      fixtures.push({ mode, status: r.status, error: r.stderr?.toString() });
      done(mode === 'timeout' ? new Error(url) : null, r.stdout, r.stderr);
      next();
    } }) };
  });
  t.mock.method(child, 'spawn', (exe, args) => {
    assert.equal(exe, 'synthetic-reader');
    assert.equal(fs.readFileSync(path.join(args[1], 'nodes.yaml'), 'utf8'), 'response-marker');
    const proc = new (require('node:events').EventEmitter)();
    proc.exitCode = 0;
    return proc;
  });
  t.mock.method(require('node:http'), 'get', (options, callback) => {
    assert.equal(options.host, '127.0.0.1');
    const reply = require('node:stream').Readable.from(['{"proxies":[{"name":"new","type":"Socks5"}]}']);
    reply.statusCode = 200;
    callback(reply);
    return reply;
  });
  const sub = require('../windows/subscription.cjs');
  for (const bad of ['http://sub.example', 'https://u:p@a.example', 'https://localhost.',
    'https://127.1', 'https://[::1]', 'https://10.0.0.1', 'https://169.254.169.254',
    'https://192.168.1.1', 'https://172.16.0.1', 'clash://install-config?url=http%3A%2F%2Fa.example']) {
    await assert.rejects(sub.download(bad, forbidden), /公网 HTTPS/);
  }
  assert.equal(calls, 0);
  const originalRead = fs.readFileSync;
  const missing = t.mock.method(fs, 'readFileSync', (file, ...args) => {
    if (path.basename(file) === 'verified-egress.py') throw new Error('missing helper');
    return originalRead(file, ...args);
  });
  await assert.rejects(sub.download(url, forbidden), /在本机导入/);
  missing.mock.restore();
  assert.equal(calls, 0, 'missing helper must stop before WSL discovery');
  const old = Buffer.from('old');
  const file = sub.fileName(old);
  const info = JSON.stringify({ url, file });
  fs.writeFileSync(path.join(dir, sub.INFO), info);
  fs.writeFileSync(path.join(dir, file), old);
  for (mode of ['stopped', 'closed', 'one-probe', 'stale', 'gateway', 'lease', 'post', 'changed',
    'private', 'mixed', 'redirect', 'oversize', 'truncated', 'timeout']) {
    await assert.rejects(sub.refresh(dir, 'unused', forbidden), e =>
      /在本机导入/.test(e.message) && !/private-marker|sub\.example|response-marker/.test(e.message));
    if (mode === 'stopped') assert.equal(launches, 0);
    else {
      assert.equal(fixtures.at(-1)?.mode, mode);
      assert.equal(fixtures.at(-1).status, 0, fixtures.at(-1).error);
    }
    assert.equal(fs.readFileSync(path.join(dir, sub.INFO), 'utf8'), info);
    assert.deepEqual(fs.readFileSync(path.join(dir, file)), old);
  }
  mode = 'ok';
  assert.equal((await sub.download(url, forbidden)).toString(), 'response-marker');
  const updated = await sub.refresh(dir, 'synthetic-reader', forbidden);
  assert.equal(updated.nodes[0].name, 'new');
  assert.equal(fs.readFileSync(path.join(dir, sub.readInfo(dir).file), 'utf8'), 'response-marker');
  assert.equal(fs.existsSync(path.join(dir, file)), false);
  assert.equal(bypasses, 0);
});

test('Windows panel scenario uses one automatic and one manual file refresh', async t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'panel-live-offline-'));
  const dir = path.join(root, 'runtime', 'proxy');
  const appData = path.join(root, 'roaming');
  const original = process.env.APPDATA;
  fs.mkdirSync(dir, { recursive: true });
  copyProxy(root);
  fs.mkdirSync(appData);
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));

  // Keep the real panel, file reader, cache and group parser. Simulate only
  // the mihomo controller, launcher schedule and isolated system operations.
  let nodes;
  const reads = [];
  t.mock.method(child, 'spawn', (exe, args) => {
    assert.equal(exe, 'synthetic-reader');
    const yaml = require('../windows/vendor/js-yaml.min.js');
    nodes = yaml.load(fs.readFileSync(path.join(args[1], 'nodes.yaml'), 'utf8')).proxies;
    reads.push(nodes[1].name);
    return Object.assign(new (require('node:events').EventEmitter)(), { exitCode: 0 });
  });
  t.mock.method(require('node:http'), 'get', (options, callback) => {
    assert.equal(options.host, '127.0.0.1');
    const reply = require('node:stream').Readable.from([JSON.stringify({ proxies: nodes })]);
    reply.statusCode = 200;
    callback(reply);
    return reply;
  });
  delete require.cache[require.resolve('../windows/subscription.cjs')];
  const sub = require('../windows/subscription.cjs');
  const { createPanel, listen } = require('../../../panel/server.cjs');
  const { exerciseSubscription } = require('../../../work/tests/panel-live.cjs');
  const ok = () => ({ code: 0 });
  const system = {
    clashVergeConfig: require('../../../panel/system.cjs').clashVergeConfig,
    distro: async () => 'running', closeGate: ok, protect: ok, setEgressIp: ok,
    hasProxyBinary: () => true, checkProxyProgram: ok, proxyProgram: () => 'synthetic-reader',
    guardStatus: async () => ({ code: 0, out: JSON.stringify({
      open: true, monitor_alive: true, kernel_lease: 'elements = { fixture }',
    }) }),
    start: async () => {
      assert.equal(process.env.APPDATA, original);
      const info = path.join(dir, sub.INFO);
      if (fs.existsSync(info) && Date.now() - fs.statSync(info).mtimeMs > 86400000)
        await sub.refresh(dir, system.proxyProgram());
      return ok();
    },
  };
  const panel = createPanel({ root, system });
  await listen(panel.server, 0);
  t.after(() => panel.server.close());
  const call = async (name, data) => {
    const response = await fetch('http://127.0.0.1:' + panel.server.address().port + '/api/' + name, {
      method: data ? 'POST' : 'GET', headers: { 'X-Panel-Token': panel.token }, body: data && JSON.stringify(data),
    });
    return { status: response.status, body: await response.json() };
  };
  const step = async (label, name, data) => {
    const { body } = await call(name, data);
    assert.equal(body.ok, true, label + JSON.stringify(body));
    return body;
  };
  const config = { nodes: [], exit: { type: 'socks5', server: '192.0.2.1', port: 11080,
    username: 'tester', password: 'test-password' }, egressIp: '8.8.8.8' };
  await step('initial exit', 'apply', config);
  await exerciseSubscription(call, step, config, appData, dir);
  assert.deepEqual(reads, ['🇭🇰 香港 01', 'Daily', 'Manual']);
  assert.equal(process.env.APPDATA, original);
});

test('the daily entry keeps the previous nodes after a failure and retries in an hour', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'subscription-daily-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  copyProxy(root);
  const dir = path.join(root, 'runtime/proxy');
  fs.mkdirSync(dir);
  const sub = require('../windows/subscription.cjs');
  const old = Buffer.from('old');
  const info = JSON.stringify({ path: path.join(root, 'private-marker.yaml'), file: sub.fileName(old) });
  fs.writeFileSync(path.join(dir, sub.INFO), info);
  fs.writeFileSync(path.join(dir, sub.fileName(old)), old);
  const run = child.spawnSync(process.execPath, [path.join(root, 'runtime/subscription.cjs')], { encoding: 'utf8' });
  assert.equal(run.status, 1);
  assert.match(run.stderr, /已保留原配置/);
  assert.doesNotMatch(run.stdout + run.stderr, /private-marker/);
  assert.equal(fs.readFileSync(path.join(dir, sub.INFO), 'utf8'), info);
  assert.deepEqual(fs.readFileSync(path.join(dir, sub.fileName(old))), old);
  const age = Date.now() - fs.statSync(path.join(dir, sub.INFO)).mtimeMs;
  assert.ok(age > 22.9 * 3600 * 1000 && age < 23.1 * 3600 * 1000);
  // Without a source to read again there is nothing to do, and the file stays as it is.
  fs.writeFileSync(path.join(dir, sub.INFO), JSON.stringify({ name: 'nodes.yaml', file: sub.fileName(old) }));
  assert.equal(child.spawnSync(process.execPath, [path.join(root, 'runtime/subscription.cjs')]).status, 0);
});
