const test = require('node:test');
const assert = require('node:assert/strict');
const { once } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const net = require('node:net');
const cp = require('node:child_process');
const { spawn, spawnSync } = cp;
const entry = require.resolve('../../../outputs/Forward-Port.cjs');
const { forward } = require(entry);
const { developmentPort } = require('../windows/Forward-Port.cjs');
const host = '127.0.0.1';

test('Windows and Linux accept the same single decimal port and preserve guest privileges', () => {
  const bash = process.platform === 'win32'
    ? path.resolve(cp.execFileSync('git', ['--exec-path'], {encoding:'utf8'}).trim(), '../../../bin/bash.exe')
    : '/bin/bash';
  // Intercept exec before it can enter a real namespace. Never invoke Windows bash.exe (WSL).
  const script = fs.readFileSync(path.join(__dirname, '../linux/claude-port-bridge'), 'utf8');
  assert.match(script, /"\$EUID" == 0/);
  const fixture = script.replace('"$EUID"', '"0"').replace('exec /usr/sbin/ip', "printf '%s\\n' /usr/sbin/ip");
  assert.ok(!fixture.includes('exec /usr/sbin/ip'));
  const check = args => spawnSync(bash, ['--noprofile', '--norc', '-s'],
    {input:args.map((_, i) => 'set -- "$@" "$ARG' + i + '"\n').join('') + fixture,
      encoding:'utf8', env:{...process.env, BASH_ENV:'', ARG0:args[0], ARG1:args[1]}});
  for (const port of ['1024', '3127', '3129', '5173', '65535']) {
    assert.equal(developmentPort(port), Number(port));
    const r = check([port]);
    assert.equal(r.status, 0, String(r.error || r.stderr));
    assert.deepEqual(r.stdout.trim().split(/\r?\n/), [
      '/usr/sbin/ip', 'netns', 'exec', 'claude-work', '/usr/bin/setpriv', '--reuid=claude',
      '--regid=claude', '--init-groups', '--no-new-privs', '--bounding-set=-all', '--inh-caps=-all',
      '--ambient-caps=-all', '/usr/bin/socat', 'STDIO', 'TCP4:127.0.0.1:' + port + ',connect-timeout=10'
    ]);
  }
  for (const args of [[], ['5173', 'extra'], ...['', '0', '80', '1023', '3128', '65536', '-5173',
    '05173', '5173 ', '1e4', '0x1435', '5173.0', 'x', '5173\n'].map(x => [x])]) {
    const r = check(args);
    assert.equal(r.status, 1, JSON.stringify(args));
    assert.equal(r.stdout, '');
    const cli = spawnSync(process.execPath, [entry, ...args], {encoding:'utf8', timeout:3000});
    assert.equal(cli.status, 1, JSON.stringify(args));
    assert.match(cli.stderr, /forward 5173/);
  }
});

async function reserve(t) {
  const server = net.createServer().listen(0, host);
  t.after(() => server.close());
  await once(server, 'listening');
  return server;
}

async function open(t, connect) {
  const temp = await reserve(t);
  const { port } = temp.address();
  await new Promise(resolve => temp.close(resolve));
  const server = await forward(port, connect);
  t.after(() => server.close());
  assert.equal(server.address().address, host);
  const socket = net.connect(port, host);
  t.after(() => socket.destroy());
  return socket;
}

test('invalid API ports and occupied listener fail before spawning', async t => {
  for (const value of [0, 3128, '3128', -1, 65536, 1.5, ['5173'], null, 'pipe'])
    await assert.rejects(forward(value), /forward 5173/);
  const temp = await reserve(t);
  const port = temp.address().port;
  await assert.rejects(forward(port), {code:'EADDRINUSE'});
  const cli = spawnSync(process.execPath, [entry, port], {encoding:'utf8', timeout:3000});
  assert.equal(cli.status, 1);
  assert.match(cli.stderr, /端口已被占用/);
});

test('one WSL bridge per connection, binary round trip and source exit', {timeout:10000}, async t => {
  let call;
  t.mock.method(cp, 'spawn', (...args) => {
    call = args;
    return spawn(process.execPath, ['-e', 'process.stdin.once("data", b => process.stdout.end(b, () => process.exit()))']);
  });
  const socket = await open(t);
  await once(socket, 'connect');
  const port = socket.remotePort;
  const bytes = Buffer.from([0, 255, 13, 10, 128]);
  socket.write(bytes);
  const data = [];
  for await (const chunk of socket) data.push(chunk);
  assert.deepEqual(Buffer.concat(data), bytes);
  assert.equal(path.basename(call[0]), 'wsl.exe');
  assert.deepEqual(call[1], ['-d', 'Claude-WSL', '-u', 'root', '--exec', '/usr/local/sbin/claude-port-bridge', String(port)]);
  assert.deepEqual(call[2], {stdio:['pipe','pipe','ignore'], windowsHide:true});
});

test('disconnect terminates a running bridge', {timeout:10000}, async t => {
  let stopped;
  const socket = await open(t, () => {
    const child = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)']);
    t.after(() => child.kill());
    stopped = once(child, 'close');
    return child;
  });
  await once(socket, 'connect');
  socket.destroy();
  await stopped;
});

test('connection errors close the client', {timeout:10000}, async t => {
  for (const connect of [() => { throw Error('fixture'); }, () => spawn(path.join(__dirname, 'missing-program'))]) {
    const socket = await open(t, connect);
    socket.resume();
    await once(socket, 'close');
  }
});
