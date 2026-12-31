const launchFlags = ['nativeDialogs', 'restoreWindow', 'filePaste', 'dragDrop'];
function fillLaunch(settings) {
  for (const key of launchFlags) $(key).checked = settings[key];
  $('pointerSize').value = settings.pointerSize === 'auto' ? '' : settings.pointerSize;
  $('dragDrop').disabled = !$('filePaste').checked;
}
$('filePaste').onchange = () => { $('dragDrop').disabled = !$('filePaste').checked; };
$('launchCancel').onclick = () => $('launchDialog').close();
$('launchSettings').onclick = async () => {
  if (busy) return;
  try {
    const state = await api('launch');
    fillLaunch(state.saved);
    $('launchReset').onclick = () => fillLaunch(state.defaults);
    $('launchNote').textContent = [
      state.invalid ? '原设置文件无效，当前显示默认值。保存后会替换该文件。' : '',
      state.overrides.length ? '以下环境变量优先于保存的设置生效：' + state.overrides.join('、') : '',
    ].filter(Boolean).join(' ');
    $('launchDialog').showModal();
  } catch (e) { say(e.message, 'bad'); }
};
$('launchSave').onclick = async () => {
  if (!$('pointerSize').reportValidity()) return;
  const input = { version: 1, pointerSize: $('pointerSize').value === '' ? 'auto' : $('pointerSize').valueAsNumber };
  for (const key of launchFlags) input[key] = $(key).checked;
  $('launchSave').disabled = true;
  try {
    await api('launch', input);
    $('launchDialog').close();
    say('启动设置已保存，下次启动时生效。', 'ok');
  } catch (e) { $('launchNote').textContent = e.message; }
  finally { $('launchSave').disabled = false; }
};
