const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { Script } = require('node:vm');

function installation(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'panel-assets-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const project = path.resolve(__dirname, '../..');
  const files = fs.readFileSync(path.join(project, 'outputs/program-files.list'), 'utf8');
  for (const name of files.split(/\r?\n/)) {
    if (!/^(panel|runtime|modules|shared|work\/rebuild\/guest)\//.test(name)) continue;
    const file = path.join(root, name);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.copyFileSync(path.join(project, name), file);
  }
  return root;
}

// Extend only a disposable copy of the fixed manifest, never the running server.
function register(root, entries) {
  const file = path.join(root, 'panel/assets.cjs');
  const original = fs.readFileSync(file, 'utf8');
  const start = 'const fragments = [';
  assert.ok(original.includes(start));
  fs.writeFileSync(file, original.replace(start, () => start + '...' + JSON.stringify(entries) + ','));
  return () => fs.writeFileSync(file, original);
}

test('panel assets stay at the startup version until the next process', async t => {
  const root = installation(t);
  const panel = path.join(root, 'panel');
  const modules = [
    ['demo.html', 'modules/demo/panel/view.html', '<p>demo-content</p>'],
    ['demo.css', 'modules/apps/demo/panel/view.css', '.demo{color:red}'],
    ['demo.js', 'modules/access/demo/panel/view.js', 'const demo = "$&";'],
  ];
  register(root, modules.map(([name, file]) => [name, file]));
  const index = path.join(panel, 'index.html');
  fs.writeFileSync(index, fs.readFileSync(index, 'utf8')
    .replace('</body>', '<!--panel:demo.html--></body>')
    .replace('</style>', '/*panel:demo.css*/</style>')
    .replace('</script>', '/*panel:demo.js*/</script>'));
  for (const [, file, source] of modules) {
    fs.mkdirSync(path.dirname(path.join(root, file)), { recursive: true });
    fs.writeFileSync(path.join(root, file), source);
  }
  fs.writeFileSync(path.join(panel, 'extra.js'), 'throw Error("unexpected-extra")');
  const { createPanel, listen } = require(path.join(panel, 'server.cjs'));
  const { server } = createPanel({ root, system: {} });
  await listen(server, 0);
  t.after(() => { if (server.listening) server.close(); });
  const url = 'http://127.0.0.1:' + server.address().port;
  async function get() {
    const res = await fetch(url);
    assert.equal(res.status, 200);
    const text = await res.text();
    const [, nonce] = /script-src 'nonce-([^']+)'/.exec(res.headers.get('content-security-policy'));
    assert.ok(res.headers.get('content-security-policy').includes(`style-src 'nonce-${nonce}'`));
    assert.ok(text.includes(`<style nonce="${nonce}">`) && text.includes(`<script nonce="${nonce}">`));
    assert.doesNotMatch(text, /__NONCE__|unexpected-extra|\/\*panel:|<!--panel:/);
    new Script(/<script [^>]+>([\s\S]+?)<\/script>/.exec(text)[1]);
    return { nonce, page: text.replaceAll(nonce, '__NONCE__') };
  }
  const names = ['index.html', 'moved.html', 'moved.css', 'moved.js'];
  const change = name => fs.appendFileSync(path.join(panel, name),
    name.endsWith('.html') ? `<!--new-${name}-->\n` : `/*new-${name}*/\n`);
  change(names[0]); // Even the first request must use the startup copy.
  const first = await get();
  for (const [, file, source] of modules) {
    assert.ok(first.page.includes(source));
    fs.writeFileSync(path.join(root, file), source.replace('demo', 'updated'));
  }
  for (const name of names.slice(1)) {
    assert.ok(first.page.includes(fs.readFileSync(path.join(panel, name), 'utf8').trim()));
    change(name);
  }
  const second = await get();
  assert.notEqual(first.nonce, second.nonce);
  assert.equal(first.page, second.page);
  for (const route of ['/moved.js', '/assets.cjs', '/modules/access/demo/panel/view.js', '/?file=extra.js', '/%2e%2e%2fruntime/config'])
    assert.equal((await fetch(url + route)).status, 404);
  assert.equal((await fetch(url, { headers: { Origin: 'https://invalid.example' } })).status, 403);
  assert.equal((await fetch(url + '/api/status')).status, 401);
  await new Promise(resolve => server.close(resolve));

  const next = execFileSync(process.execPath, ['-e', `
    const { createPanel, listen } = require('./panel/server.cjs');
    const { server } = createPanel({ root: process.cwd(), system: {} });
    listen(server, 0).then(async () => {
      const res = await fetch('http://127.0.0.1:' + server.address().port);
      process.stdout.write(await res.text());
    }).finally(() => server.close());
  `], { cwd: root, encoding: 'utf8', timeout: 15000 });
  for (const name of names) {
    assert.ok(!first.page.includes('new-' + name));
    assert.ok(next.includes('new-' + name));
  }
  for (const [, , source] of modules) assert.ok(next.includes(source.replace('demo', 'updated')));
});

test('panel assets reject out-of-scope mappings, duplicate names and linked parents', t => {
  const root = installation(t);
  const load = () => require(path.join(root, 'panel/assets.cjs'));
  for (const file of ['../private.js', 'C:/panel/file.js', 'panel/..\\private.js', 'panel/nul.js',
    'modules/../panel/file.js', 'modules/apps/panel/file.js', 'modules/access/a/b/panel/file.js',
    'modules/demo/tests/file.js', 'modules/demo/panel/file.css', 'modules/demo/panel/file.js:ads']) {
    const restore = register(root, [['demo.js', file]]);
    assert.throws(load, /映射无效/, file);
    restore();
  }
  const restore = register(root, [['moved.js', 'modules/demo/panel/view.js']]);
  assert.throws(load, /重复登记/);
  restore();
  register(root, [['demo.js', 'modules/demo/panel/view.js']]);
  const dir = path.join(root, 'modules/demo');
  fs.mkdirSync(dir, { recursive: true });
  fs.symlinkSync(path.join(root, 'panel'), path.join(dir, 'panel'), 'junction');
  assert.throws(load, /目录缺失或为链接/);
});

test('panel assets reject incomplete or unregistered resources before listen', t => {
  const panel = path.join(installation(t), 'panel');
  const load = () => require(path.join(panel, 'server.cjs'));
  const index = path.join(panel, 'index.html');
  const template = fs.readFileSync(index, 'utf8');
  for (const marker of ['<!--panel:moved.html-->', '/*panel:moved.css*/', '/*panel:moved.js*/', '__NONCE__']) {
    for (const replacement of ['', marker + marker]) {
      fs.writeFileSync(index, template.replace(marker, replacement));
      assert.throws(load, /占位符/);
    }
  }
  fs.writeFileSync(index, template + '<!--panel:../private.html-->');
  assert.throws(load, /未登记/);
  fs.writeFileSync(index, template);
  const js = path.join(panel, 'moved.js');
  fs.writeFileSync(js, '  ');
  assert.throws(load, /为空.*moved\.js/);
  fs.unlinkSync(js);
  assert.throws(load, /缺失.*moved\.js/);
  const outside = path.join(panel, '../private.js');
  fs.writeFileSync(outside, 'private');
  fs.linkSync(outside, js);
  assert.throws(load, /独立文件.*moved\.js/);
});
