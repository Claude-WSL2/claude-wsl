// Version of this program and its replacement. outputs/Update-Project.ps1 does the transfer.
const fs = require('node:fs');
const path = require('node:path');

// Written by GitHub into its archives. A clone has a placeholder instead.
function readVersion(root) {
  let text = '';
  try { text = fs.readFileSync(path.join(root, 'version.txt'), 'utf8'); } catch {}
  const found = /^([0-9a-f]{40}) (\d{4}-\d\d-\d\d)/.exec(text);
  return found && { sha: found[1], date: found[2] };
}

function createProgramUpdate({ root, system, runJob, restart, InputError }) {
  const version = readVersion(root);
  let latest = null; // { sha, date, at }

  // Opening the panel reads local state only. Only an explicit check can refresh it.
  function read() {
    const local = { version, clone: fs.existsSync(path.join(root, '.git')), available: false };
    if (local.clone || !latest || Date.now() - latest.at > 3600 * 1000) return local;
    return { ...local, latest: { sha: latest.sha, date: latest.date }, available: Boolean(version && version.sha !== latest.sha) };
  }

  async function check() {
    const local = read();
    if (local.clone) return local;
    latest = null;
    const r = await system.latestVersion(root);
    const found = /([0-9a-f]{40}) (\d{4}-\d\d-\d\d)/.exec(r.out);
    if (r.code !== 0 || !found) return { ...read(), error: '未能通过隔离工作区检查 GitHub。请启动 Claude-WSL，确认固定 IP 验证通过后重试。' };
    latest = { sha: found[1], date: found[2], at: Date.now() };
    return read();
  }

  async function apply() {
    const state = read();
    if (state.clone) throw new InputError('这份程序是用 Git 克隆的，请运行 git pull 更新。');
    if (!state.latest) throw new InputError('请先点击“检查更新”获取最新版本。');
    if (!state.available) throw new InputError('已经是最新版本。');
    const result = await runJob('更新程序', step => step('下载新版并替换程序文件', () => system.updateProject(root, state.latest.sha)), { closable: true });
    // The new files only take effect in a new process. The page reloads when it answers.
    if (result.ok) setTimeout(restart, 500);
    return result;
  }
  return { version, read, check, apply };
}

module.exports = { createProgramUpdate };
