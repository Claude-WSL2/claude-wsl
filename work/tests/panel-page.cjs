// Drive the installed Chromium over a private DevTools pipe, never a user's browser.
const { spawn } = require('node:child_process');
const { once } = require('node:events');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { after, test } = require('node:test');
const assert = require('node:assert/strict');

const executable = process.env.PANEL_BROWSER || [
  '/usr/bin/google-chrome', '/usr/bin/chromium', '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  ...[process.env.ProgramFiles, process.env['ProgramFiles(x86)'], process.env.LOCALAPPDATA].filter(Boolean)
    .flatMap(dir => ['Google/Chrome/Application/chrome.exe', 'Microsoft/Edge/Application/msedge.exe'].map(file => path.join(dir, file))),
].find(file => fs.existsSync(file));

const startupTimeout = 30000;
function pageTest(name, run) {
  test(name, { skip: !executable && !process.env.CI && 'Set PANEL_BROWSER to Chrome or Edge',
    timeout: startupTimeout + 30000 }, run);
}

let browser;
after(() => browser?.close());
function launch() {
  assert.ok(executable, 'Headless Chrome or Edge required in CI');
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'panel-browser-'));
  const child = spawn(executable, [
    '--headless', '--remote-debugging-pipe', '--user-data-dir=' + profile, '--no-first-run',
    '--disable-background-networking', '--disable-extensions', '--disable-sync', '--disable-component-update',
    '--proxy-server=http://127.0.0.1:1', '--proxy-bypass-list=127.0.0.1', '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1',
    'about:blank',
  ], { windowsHide: true, stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'] });
  const pending = new Map(), errors = new Map();
  let id = 0, buffer = '';
  function fail(error) {
    for (const request of pending.values()) request.reject(error);
    pending.clear();
  }
  const closed = once(child, 'close').catch(fail);
  child.on('exit', () => fail(new Error('Browser exited')));
  child.stdio[3].on('error', fail);
  child.stdio[4].on('error', fail).setEncoding('utf8').on('data', chunk => {
    const messages = (buffer + chunk).split('\0');
    buffer = messages.pop();
    for (const message of messages) {
      const reply = JSON.parse(message);
      if (reply.method === 'Runtime.exceptionThrown')
        errors.get(reply.sessionId)?.push(reply.params.exceptionDetails.exception?.description || 'Page exception');
      const request = pending.get(reply.id);
      if (!request) continue;
      pending.delete(reply.id);
      if (reply.error) request.reject(new Error(reply.error.message));
      else request.resolve(reply.result);
    }
  });
  function send(method, params = {}, sessionId, timeout = 10000) {
    return new Promise((resolve, reject) => {
      const requestId = ++id;
      const timer = setTimeout(() => {
        pending.delete(requestId);
        reject(new Error(method + ' timed out'));
      }, timeout);
      pending.set(requestId, {
        resolve(value) { clearTimeout(timer); resolve(value); },
        reject(error) { clearTimeout(timer); reject(error); },
      });
      child.stdio[3].write(JSON.stringify({ id: requestId, method, params, sessionId }) + '\0');
    });
  }
  async function close() {
    const timer = setTimeout(() => child.kill(), 5000);
    try {
      await send('Browser.close').catch(() => child.kill());
      await closed;
    } finally {
      clearTimeout(timer);
      fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
    }
  }
  return { send, errors, close };
}

// Run before the unmodified HTTP document. Keep startup requests real and
// deterministic. Tests can inject synthetic responses for individual actions.
function install() {
  const request = window.fetch;
  window.setInterval = () => 0;
  window.requests = [];
  window.completed = [];
  window.failures = [];
  window.responses = {};
  document.addEventListener('securitypolicyviolation', e => failures.push(e.violatedDirective));
  window.fetch = async (url, options) => {
    requests.push(url);
    if (Object.hasOwn(responses, url)) {
      const response = Response.json(await responses[url](options));
      completed.push(url);
      return response;
    }
    if (!/^\/api\/(config|environment|status|update|updates|updates-read|launch|shortcuts)$/.test(url)) {
      failures.push('Unexpected request');
      throw new Error('Unexpected request');
    }
    const response = await request(url, options);
    completed.push(url);
    if (!response.ok) failures.push(url + ' ' + response.status);
    return response;
  };
}

async function openPage(t, fixture, setup = () => {}, data = null) {
  // Only the first target waits for Chromium to initialize a fresh profile.
  // Never retry a timed-out command or extend the waits for page interactions.
  const cold = !browser;
  const { send, errors } = browser ??= launch();
  const { targetId } = await send('Target.createTarget', { url: 'about:blank' },
    undefined, cold ? startupTimeout : undefined);
  const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
  const command = (method, params) => send(method, params, sessionId);
  errors.set(sessionId, []);
  t.after(async () => {
    const violations = await evaluate(() => window.failures || []).catch(() => ['Page unavailable']);
    await send('Target.closeTarget', { targetId });
    const caught = errors.get(sessionId);
    errors.delete(sessionId);
    assert.deepEqual([...caught, ...violations], []);
  });
  await command('Runtime.enable');
  await command('Page.enable');
  await command('Page.addScriptToEvaluateOnNewDocument', { source: '(' + install + ')();(' + setup + ')(' + JSON.stringify(data) + ');' });
  async function evaluate(fn, ...args) {
    const { result, exceptionDetails } = await command('Runtime.evaluate', {
      expression: '(' + fn + ')(... ' + JSON.stringify(args) + ')', awaitPromise: true, returnByValue: true,
    });
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description || exceptionDetails.text);
    return result.value;
  }
  async function wait(fn) {
    const end = Date.now() + 5000;
    while (!await evaluate(fn)) {
      if (Date.now() > end) throw new Error('Timed out waiting for ' + fn);
      await new Promise(resolve => setTimeout(resolve, 15));
    }
  }
  await command('Page.navigate', { url: fixture.url });
  await wait(() => location.protocol === 'http:' && document.readyState === 'complete' &&
    document.getElementById('launchSettings')?.disabled === false &&
    ['/api/status', '/api/config', '/api/environment', '/api/update'].every(url => window.completed?.includes(url)));
  return { evaluate, wait };
}

module.exports = { pageTest, openPage };
