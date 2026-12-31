const fs = require('node:fs');
const path = require('node:path');
const { spawn } = require('node:child_process');

const commands = Object.freeze(['import-files', 'import-folder', 'import-project', 'paste', 'export', 'mount-project', 'unmount-project']);
const folders = ['home', 'Downloads', 'projects', 'Desktop'];

function explorer({ system, settledDistro, busy, forget, InputError }) {
  return async input => {
    const { folder, allowStart } = input ?? {};
    if (!folders.includes(folder)) throw new InputError('请选择有效的 Linux 目录。');
    const distro = await settledDistro();
    if (busy()) throw Object.assign(new Error('另一项操作正在进行。'), { status: 409 });
    if (distro === 'missing') throw new InputError('请先安装 Claude-WSL。');
    // Even checking the UNC path can start a stopped distribution.
    if (distro === 'stopped' && allowStart !== true) return { stopped: true };
    try {
      await system.openFolder(folder);
      return { ok: true };
    } catch {
      throw Object.assign(new Error('无法用资源管理器打开该目录。请确认 Linux 目录存在且不是符号链接，并检查 WSL 共享是否可用。'), { status: 502 });
    } finally { forget(); }
  };
}

function createOpenFolder(windows, DISTRO) {
  return async function openFolder(folder, launch = spawn, inspect = fs.promises.lstat) {
    if (!folders.includes(folder)) throw new Error('Invalid Linux directory');
    const home = `\\\\wsl.localhost\\${DISTRO}\\home\\claude`;
    const target = folder === 'home' ? home : path.win32.join(home, folder);
    // Explorer may fall back to an unrelated folder if the target is missing.
    if (!(await inspect(target)).isDirectory()) throw new Error('Linux directory unavailable');
    await new Promise((resolve, reject) => {
      const child = launch(path.join(windows, 'explorer.exe'), [target], { stdio: 'ignore' });
      child.once('error', reject);
      child.once('spawn', () => { child.unref(); resolve(); });
    });
  };
}

module.exports = { commands, explorer, createOpenFolder };
