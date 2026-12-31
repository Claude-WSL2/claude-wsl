// Both listeners use the complete route, including subscription policy and pinned DNS.
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

function main() {
  const [address, port, source, mode] = process.argv.slice(2);
  const image = mode === '--image';
  if (image ? address !== '127.0.0.1' || source !== address || port !== '17898'
            : mode !== '--packages' || port !== '17897') throw new Error();
  const runtime = path.join(__dirname, '../../..', 'runtime');
  const made = spawnSync(process.execPath, [path.join(runtime, 'prepare-proxy.cjs'), address, source, 'download', '--print'],
    { encoding: 'utf8', maxBuffer: 64 << 20, timeout: 20000 });
  if (made.status !== 0) throw new Error();
  const config = JSON.parse(made.stdout);
  delete config['interface-name']; // No adapter named "download".
  Object.assign(config, { port: Number(port), 'allow-lan': !image, 'log-level': 'silent' });
  fs.writeFileSync(path.join(runtime, 'proxy', 'download.yaml'), JSON.stringify(config), { mode: 0o600 });
}
try { main(); } catch { process.exitCode = 1; }
