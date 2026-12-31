const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { createPanel, listen } = require('../../panel/server.cjs');

const ok = { code: 0, out: '', err: '' };

// The caller prepares a disposable project. Never import the real system adapter.
async function startPanel(t, root, overrides = {}) {
  const dir = path.join(root, 'runtime/proxy');
  const calls = [], jobs = [];
  const log = name => async (...a) => { calls.push(name === 'ip' ? `ip ${a[0]}` : name); return ok; };
  const system = {
    distro: async () => 'running', hasProxyBinary: () => true, checkProxyProgram: async () => ok,
    protect: log('protect'), closeGate: log('close'),
    setEgressIp: log('ip'), start: log('start'), stop: log('stop'), saveJob: (_, job) => { jobs.push(job); },
    guardStatus: async () => ({ ...ok, out: JSON.stringify({ open: true, monitor_alive: true, expected_ip: '8.8.8.8', kernel_lease: 'elements = { 172.20.0.1 }' }) }),
    checks: async () => ({ ...ok, out: '[{"Name":"Node.js","Ok":true,"Detail":"22","Later":false}]' }),
    guestState: async () => ({ ...ok, out: 'complete\n["core"]' }),
    latestVersion: async () => ok,
    ...overrides,
  };
  const { server, token } = createPanel({ root, system, restart: () => calls.push('restart') });
  await listen(server, 0);
  t.after(() => { server.close(); fs.rmSync(root, { recursive: true, force: true }); });
  const port = server.address().port;
  const request = (name, data, headers = {}) => new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, path: name, method: data ? 'POST' : 'GET', headers: { 'X-Panel-Token': token, ...headers } }, res => {
      let s = ''; res.on('data', d => s += d).on('end', () => resolve({ status: res.statusCode, headers: res.headers, text: s, json: () => JSON.parse(s) }));
    });
    req.on('error', reject); req.end(data && JSON.stringify(data));
  });
  const json = f => JSON.parse(fs.readFileSync(path.join(dir, f)));
  return { url: `http://127.0.0.1:${port}/#${token}`, dir, calls, jobs, request, json };
}

module.exports = { startPanel, ok };
