  $('move').replaceChildren(...MOVE.map(([title, hint, ...actions]) => {
    const row = document.createElement('div'), text = document.createElement('div'), h = document.createElement('h3'), p = document.createElement('p'), group = document.createElement('div');
    row.className = 'task'; p.className = 'dim'; group.className = 'actions'; h.textContent = title; p.textContent = hint;
    group.append(...actions.map(([name, label, full]) => { const b = button(label, '', () => launch(name)); b.setAttribute('aria-label', full); return b; }));
    text.append(h, p); row.append(text, group);
    return row;
  }));
