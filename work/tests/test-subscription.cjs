// Only synthetic WSL and network endpoints. Exercise the exact stdin frames.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const child = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Writable } = require('node:stream');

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
  const sub = require('../../runtime/subscription.cjs');
  for (const bad of ['http://sub.example', 'https://u:p@a.example', 'https://localhost.',
    'https://127.1', 'https://[::1]', 'https://10.0.0.1', 'https://169.254.169.254',
    'https://192.168.1.1', 'https://172.16.0.1', 'clash://install-config?url=http%3A%2F%2Fa.example']) {
    await assert.rejects(sub.download(bad, forbidden), /公网 HTTPS/);
  }
  assert.equal(calls, 0);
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
