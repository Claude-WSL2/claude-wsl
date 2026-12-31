function showShortcuts(state) {
  const rows = $('linkRows'), fields = [];
  const changes = () => fields.filter(b => b.checked !== b.defaultChecked).map(b => (b.checked ? 'add.' : 'drop.') + b.name);
  const changed = () => { $('linksApply').disabled = !changes().length; };
  rows.replaceChildren();
  $('linksNote').hidden = true;
  for (const [id, title, part] of [['panel', '控制面板'], ...LAUNCH, ['shell', 'Linux 终端', 'core']]) {
    const available = !part || env.installed?.includes(part);
    if (!available && !state['desktop.' + id] && !state['menu.' + id]) continue;
    const row = document.createElement('tr'), name = document.createElement('th');
    const text = id === 'browser' ? 'Firefox' : title.replace(/^启动 /, '');
    name.scope = 'row'; name.textContent = text + (available ? '' : '（仅可移除）');
    row.append(name);
    for (const [place, label] of [['desktop', '桌面'], ['menu', '开始菜单']]) {
      const cell = document.createElement('td'), key = place + '.' + id;
      row.append(cell);
      if (typeof state[key] !== 'boolean' || (!available && !state[key])) {
        cell.textContent = '—'; $('linksNote').hidden = false; continue;
      }
      const box = document.createElement('input'), hit = document.createElement('label');
      box.type = 'checkbox'; box.name = key; box.defaultChecked = state[key];
      box.setAttribute('aria-label', text + ' · ' + label);
      box.onchange = changed;
      box.recommended = available && (place === 'menu' || ['panel', 'desktop', 'code', 'trial'].includes(id));
      fields.push(box); hit.append(box); cell.append(hit);
    }
    rows.append(row);
  }
  $('linksDefault').onclick = () => { for (const b of fields) b.checked = b.recommended; changed(); };
  $('linksApply').onclick = async () => {
    $('links').close();
    const result = await act('shortcuts', { changes: changes() });
    if (result?.ok) say('已更新 Windows 快捷方式。', 'ok');
    else if (result) say(result.steps.find(s => s.state === 'failed')?.detail || '更新失败，请重新打开快捷方式管理。', 'bad');
  };
  changed();
  $('links').showModal();
}
