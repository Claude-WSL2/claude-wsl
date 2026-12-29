// Used by Test-Download.ps1: node download-server.cjs FILE LOG
// A file server and an HTTP proxy. Prints their ports. files.test exists only behind the proxy.
const fs = require('node:fs');
const http = require('node:http');
const net = require('node:net');
const [file, log] = process.argv.slice(2);
const data = fs.readFileSync(file);
const note = text => fs.appendFileSync(log, text + '\n');
let cuts = 2;  // /cut breaks off twice, like a poor line.

const site = http.createServer((q, r) => {
  const start = Number(/bytes=(\d+)-/.exec(q.headers.range || '')?.[1] ?? 0);
  note(`site ${q.method} ${q.url} ${start}`);
  if (!q.headers['x-test-proxy']) note('DIRECT ' + q.url);
  if (q.url === '/probe-ok') return r.end('192.0.2.5');
  if (q.url === '/probe-wrong') return r.end('192.0.2.6');
  if (q.url === '/redirect' || q.url === '/probe-redirect') {
    r.writeHead(302, { Location: '/escaped' }); return r.end();
  }
  if (q.url === '/text') return r.end('text 中文');
  if (q.url === '/missing') { r.writeHead(404); return r.end(); }
  if (start >= data.length) { r.writeHead(416, { 'Content-Range': `bytes */${data.length}` }); return r.end(); }
  r.writeHead(start ? 206 : 200, { 'Content-Length': data.length - start, ...(start ? { 'Content-Range': `bytes ${start}-${data.length - 1}/${data.length}` } : {}) });
  if ((q.url === '/cut' && cuts-- > 0) || (q.url === '/image-cut' && start < 600000)) return r.write(data.subarray(start, start + 300000), () => setTimeout(() => r.destroy(), 100));
  r.end(data.subarray(start));
});
const proxy = http.createServer((q, r) => {  // Plain requests
  const url = new URL(q.url);
  note(`proxy ${q.url}`);
  if (url.pathname === '/probe-timeout') return;
  q.pipe(http.request({ host: '127.0.0.1', port: site.address().port, method: q.method, path: url.pathname, headers: { ...q.headers, 'x-test-proxy': 1 } }, answer => {
    r.writeHead(answer.statusCode, answer.headers);
    answer.on('error', () => r.destroy()).on('aborted', () => r.destroy()).pipe(r);
  }).on('error', () => r.destroy()));
}).on('connect', (q, client) => {  // Tunnels, which mihomo uses for every address
  note(`proxy CONNECT ${q.url}`);
  const target = net.connect(site.address().port, '127.0.0.1', () => { client.write('HTTP/1.1 200 OK\r\n\r\n'); client.pipe(target).pipe(client); });
  client.on('error', () => target.destroy());
  target.on('error', () => client.destroy());
});
site.listen(0, '127.0.0.1', () => proxy.listen(0, '127.0.0.1', () => fs.writeFileSync(log + '.ports', `${site.address().port} ${proxy.address().port}`)));
