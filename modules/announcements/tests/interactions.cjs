const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { pageTest, openPage } = require('../../../work/tests/panel-page.cjs');

module.exports = function announcements(fixture, logo) {
  pageTest('the bulletin carries the full logo independently of the animated home canvas', async t => {
    const { evaluate } = await openPage(t, await fixture(t));
    assert.equal(await evaluate(() => document.querySelector('#bulletin svg g[shape-rendering]').outerHTML), logo.match(/<g .*<\/g>/)[0]);
    assert.deepEqual(await evaluate(() => [
      location.hash, getComputedStyle(document.querySelector('.tabs')).display,
      getComputedStyle($('penguin')).imageRendering, $('main').dataset.page,
      $('launchSettings').tagName, $('bulletin').tagName,
    ]), ['', 'flex', 'pixelated', 'home', 'BUTTON', 'DIALOG']);
  });

  pageTest('announcement shows the first unread edition, expands details and acknowledges only on close', async t => {
    const boot = receipt => fixture(t, {}, root => {
      const dir = path.join(root, 'panel/updates');
      fs.mkdirSync(dir, { recursive: true });
      const write = (date, title) => fs.writeFileSync(path.join(dir, date + '-123456-test.json'),
        JSON.stringify({ date, items: [{ title, icon: 'news', summary: '概要', detail: '详情', trial: true }] }));
      write('2026-12-27', '新版');
      if (receipt) {
        write('2026-12-26', '补发');
        fs.writeFileSync(path.join(root, 'runtime/update-notes-read'), receipt);
      }
    });
    const first = await boot();
    const { id } = (await first.request('/api/updates')).json();
    await first.request('/api/updates-read', { id });
    const f = await boot(fs.readFileSync(path.join(first.dir, '../update-notes-read')));
    const notes = async () => (await f.request('/api/updates')).json();
    const { evaluate, wait } = await openPage(t, f);
    await wait(() => $('bulletin').open);
    assert.deepEqual(await evaluate(() => {
      const detail = document.querySelector('#issueNotes .noteDetail');
      const before = getComputedStyle(detail).display;
      $('moreNotes').click();
      $('pastNotes').querySelector('summary').click();
      return [$('issueDate').dateTime, $('issueNotes').querySelector('h3').textContent, before,
        detail.innerText, detail.checkVisibility(), $('moreNotes').ariaExpanded];
    }), ['2026-12-26', '补发试用', 'none', '详情', true, 'true']);
    await wait(() => $('pastNotes').querySelector('h3')?.textContent === '新版试用');
    assert.equal((await notes()).unread, true);
    await evaluate(() => $('gotIt').click());
    await wait(() => completed.includes('/api/updates-read'));
    assert.equal((await notes()).unread, false);
    await evaluate(() => $('openIssue').click());
    await wait(() => $('bulletin').open);
    assert.equal(await evaluate(() => $('issueDate').dateTime), '2026-12-27');
    await evaluate(() => new Promise(resolve => {
      $('bulletin').addEventListener('close', () => resolve(), { once: true });
      $('dismissIssue').click();
    }));
    assert.deepEqual(await evaluate(() => [$('bulletin').open, requests.filter(p => p === '/api/updates-read').length]), [false, 1]);
  });
}
