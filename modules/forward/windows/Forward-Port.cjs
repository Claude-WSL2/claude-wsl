const net = require('node:net');
const path = require('node:path');
const childProcess = require('node:child_process');

function developmentPort(value) {
  if ((typeof value === 'number' || typeof value === 'string') && /^[1-9][0-9]{3,4}$/.test(value)) {
    const port = Number(value);
    if (port >= 1024 && port <= 65535 && port !== 3128) return port;
  }
  throw new Error('用法：.\\Claude-WSL forward 5173（端口须为 1024–65535，3128 除外）');
}

function bridge(port) {
  const wsl = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'wsl.exe');
  return childProcess.spawn(wsl, ['-d', 'Claude-WSL', '-u', 'root', '--exec', '/usr/local/sbin/claude-port-bridge', String(port)],
    { stdio: ['pipe', 'pipe', 'ignore'], windowsHide: true });
}

async function forward(value, connect = bridge) {
  const port = developmentPort(value);
  const server = net.createServer(socket => {
    let child;
    const abort = () => socket.destroy();
    socket.on('error', abort);
    try {
      child = connect(port);
    } catch {
      return abort();
    }
    socket.once('close', () => {
      if (child.exitCode == null && child.signalCode == null && !child.killed) child.kill();
    });
    child.on('error', abort);
    child.stdin.on('error', abort);
    child.stdout.on('error', abort);
    // Drain stdout before ending the client connection, even for a short-lived process.
    child.once('close', () => socket.end());
    socket.pipe(child.stdin);
    child.stdout.pipe(socket);
  });
  return new Promise((resolve, reject) => {
    server.once('error', reject).listen(port, '127.0.0.1', () => resolve(server));
  });
}

async function run(args = process.argv.slice(2)) {
  try {
    const port = developmentPort(args.length === 1 ? args[0] : undefined);
    await forward(port);
    console.log(`已转发。请在 Windows 浏览器打开 http://localhost:${port}\n只有这台电脑能访问。关闭这个窗口就会停止转发。`);
  } catch (e) {
    console.error(e.code === 'EADDRINUSE' ? `Windows 上的 ${args[0]} 端口已被占用。请让开发服务换一个端口。` : e.message);
    process.exitCode = 1;
  }
}

module.exports = { forward, run, developmentPort };
if (require.main === module) run();
