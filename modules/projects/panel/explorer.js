for (const b of $('explorer').querySelectorAll('button')) b.onclick = async () => {
  const folder = b.dataset.folder;
  let result = await act('explorer', { folder });
  if (result?.stopped) {
    if (!confirm('打开目录会启动 Claude-WSL，可能影响其他 WSL 发行版和 Docker Desktop 的网络。继续？')) return;
    result = await act('explorer', { folder, allowStart: true });
  }
  if (result?.ok) say('正在用资源管理器打开 Linux ' + b.textContent + '。', 'ok');
};
