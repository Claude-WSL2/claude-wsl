// ---- new versions of this program, then of the Linux files
let update = null;
function showUpdate() {
  const v = update?.version;
  $('version').textContent = v ? '版本 ' + v.date : '';
  const program = update?.available && !update.clone, linux = !program && env?.guestOutdated && env.distro !== 'missing';
  $('news').hidden = !program && !linux;
  $('newsText').textContent = program ? `有新版本（${update.latest.date}）` : '还差一步：更新 Linux 环境';
  $('newsHint').textContent = program ? '代理设置和 Linux 里的文件都会保留，正在运行的 Claude 不受影响。' : '程序已是新版，Linux 里还是旧版。更新会关闭 Claude-WSL 里正在运行的程序，请先保存工作。';
  $('newsGo').textContent = program ? '更新程序' : '更新 Linux 环境';
  $('newsGo').onclick = program ? async () => {
    const target = update.latest.sha;
    const r = await act('update-project');
    if (!r) return;
    if (!r.ok) return say(r.steps.at(-1).detail, 'bad');
    try { sessionStorage.setItem('penguinUpdate', target); } catch {}
    say('更新完成，正在重新打开界面……', 'wait');
  } : () => $('update').click();
}
async function loadUpdate(now) {
  try { update = now ? await api('update-check', {}) : await api('update'); } catch (e) { if (now) say(e.message, 'bad'); return; }
  showUpdate();
  if (!now) return;
  if (update.error) say(update.error, 'wait');
  else if (update.clone) say('这份程序是用 Git 克隆的，请运行 git pull 更新。', 'wait');
  else if (!update.version) say('无法识别当前版本。请重新下载一次压缩包并覆盖，以后就能在这里更新。', 'wait');
  else if (!update.available) say('已经是最新版本。', 'ok');
}
$('check').onclick = () => loadUpdate(true);
// A program update restarts the server. Celebrate once in the new page, not in the one being replaced.
function welcomeVersion(version) {
  let expected;
  try {
    expected = sessionStorage.getItem('penguinUpdate');
    sessionStorage.removeItem('penguinUpdate');
  } catch {}
  if (version && expected === version) penguin('jump');
}
