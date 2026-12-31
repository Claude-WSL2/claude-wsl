// ---- bundled update notes, independent of the online check
function noteRow(item) {
  const row = document.createElement('article'), text = document.createElement('div');
  const title = document.createElement('h3'), summary = document.createElement('p'), detail = document.createElement('p');
  title.textContent = item.title;
  if (item.trial) {
    const label = document.createElement('span');
    label.textContent = '试用';
    title.append(label);
  }
  summary.textContent = item.summary;
  detail.className = 'noteDetail';
  detail.textContent = item.detail;
  text.append(title, summary, detail);
  row.append(icon('note-' + item.icon), text);
  return row;
}
function pastIssue(edition) {
  const section = document.createElement('details'), summary = document.createElement('summary');
  summary.textContent = edition.date.replaceAll('-', '.') + '　' + edition.items[0].title;
  section.append(summary);
  section.ontoggle = () => {
    if (section.open && section.childElementCount === 1) section.append(...edition.items.map(noteRow));
  };
  return section;
}
function expandIssue(expanded) {
  $('bulletin').classList.toggle('expanded', expanded);
  $('moreNotes').setAttribute('aria-expanded', String(expanded));
  $('moreNotes').querySelector('span').textContent = expanded ? '收起详情' : '查看更新详情';
  $('issueBody').scrollTop = 0;
}
async function openIssue(automatic = false) {
  try {
    const notes = await api('updates');
    if (!notes) throw new Error('无法读取更新公告，请检查程序文件是否完整。');
    if (automatic && (!notes.unread || busy || last?.job?.running || env?.unfinished || document.hidden ||
        $('main').hidden || $('main').dataset.page !== 'home' || document.querySelector('dialog[open]'))) return;
    const dialog = $('bulletin');
    if (dialog.open) return;
    // A PR written earlier can land after a newer one. Show its announcement on first open.
    const past = notes.editions.slice();
    const [current] = past.splice(automatic ? notes.firstUnread : 0, 1);
    $('issueDate').dateTime = current.date;
    $('issueDate').textContent = current.date.replaceAll('-', '.');
    $('issueNotes').replaceChildren(...current.items.map(noteRow));
    $('archive').hidden = !past.length;
    $('pastNotes').replaceChildren(...past.map(pastIssue));
    expandIssue(false);
    dialog.onclose = () => {
      if (notes.unread) api('updates-read', { id: notes.id }).catch(() => say('未能保存已读状态，下次打开面板时可能再次显示公告。', 'wait'));
    };
    dialog.showModal();
  } catch (e) { if (!automatic) say(e.message, 'bad'); }
}
$('openIssue').onclick = () => openIssue();
$('moreNotes').onclick = () => expandIssue(!$('bulletin').classList.contains('expanded'));
$('dismissIssue').onclick = $('gotIt').onclick = () => $('bulletin').close();
