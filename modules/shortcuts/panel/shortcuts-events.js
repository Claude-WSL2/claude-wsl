$('linksCancel').onclick = () => $('links').close();
$('shortcut').onclick = async () => {
  if (busy) return;
  busy = true; buttons();
  try { showShortcuts(await api('shortcuts')); }
  catch (e) { say(e.message, 'bad'); }
  finally { busy = false; buttons(); }
};
