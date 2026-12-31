const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { Script } = require('node:vm');
const { pageTest, openPage } = require('./panel-page.cjs');
const logo = fs.readFileSync(path.join(__dirname, '../../panel/logo.svg'), 'utf8');

module.exports = function interactions(fixture) {
  test('the inline scripts in the panel compile with fresh matching CSP nonces', async t => {
    const f = await fixture(t);
    assert.equal((await f.request('/', null, { Host: 'evil.test' })).status, 403);
    assert.equal((await f.request('/', null, { Origin: 'http://evil.test' })).status, 403);
    assert.equal((await f.request('/api/status', null, { 'X-Panel-Token': '' })).status, 401);
    const load = async () => {
      const { status, headers, text } = await f.request('/');
      assert.equal(status, 200);
      assert.match(headers['content-type'], /^text\/html/);
      assert.equal(headers['cache-control'], 'no-store');
      const csp = headers['content-security-policy'];
      const [, nonce] = /script-src 'nonce-([^']+)'/.exec(csp);
      assert.equal(csp, "default-src 'none'; script-src 'nonce-" + nonce + "'; style-src 'nonce-" + nonce +
        "'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'");
      assert.doesNotMatch(text, /__NONCE__|<[^>]+\s(?:style|on[a-z]+)\s*=/i);
      for (const kind of ['style', 'script']) {
        const tags = [...text.matchAll(new RegExp('<' + kind + '\\b([^>]*)>([\\s\\S]*?)</' + kind + '>', 'gi'))];
        assert.ok(tags.length);
        for (const [, attrs, source] of tags) {
          assert.equal(/\bnonce="([^"]+)"/.exec(attrs)?.[1], nonce);
          assert.ok(source.trim());
          if (kind === 'script') new Script(source, { filename: 'panel/' });
        }
      }
      return nonce;
    };
    assert.notEqual(await load(), await load());
  });

  test('the page has every element that its script looks up', async t => {
    const f = await fixture(t);
    const { text } = await f.request('/');
    const ids = [...text.matchAll(/\sid="([^"$]+)"/g)].map(m => m[1]);
    assert.equal(new Set(ids).size, ids.length, 'duplicate id');
    const missing = [...text.matchAll(/\$\('([^']+)'\)/g)].map(m => m[1]).filter(id => !ids.includes(id));
    assert.deepEqual([...new Set(missing)], []);
  });

  pageTest('missing mihomo is shown only after an explicit negative status', async t => {
    const { evaluate } = await openPage(t, await fixture(t));
    assert.deepEqual(await evaluate(() => {
      const state = proxyBinary => {
        buttons(proxyBinary === null ? null : { distro: 'running', proxyBinary });
        return [$('missingProxy').hidden, $('start').disabled, $('apply').disabled];
      };
      return [state(null), state(false), state(true)];
    }), [[true, true, true], [false, true, true], [true, false, false]]);
  });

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

  pageTest('the launch dialog retains drag preferences while file paste is disabled and resets locally', async t => {
    const f = await fixture(t);
    const { evaluate, wait } = await openPage(t, f);
    assert.equal(await evaluate(() => {
      document.querySelector('.tabs [value=parts]').click();
      return $('launchSettings').checkVisibility();
    }), true);
    const saved = async () => (await f.request('/api/launch')).json().saved;
    const open = async () => {
      await evaluate(() => $('launchSettings').click());
      await wait(() => $('launchDialog').open);
    };
    const save = async () => {
      await evaluate(() => $('launchSave').click());
      await wait(() => !$('launchDialog').open);
    };
    await open();
    assert.deepEqual(await evaluate(() => {
      $('filePaste').click();
      $('pointerSize').value = '32';
      return [$('dragDrop').checked, $('dragDrop').disabled];
    }), [true, true]);
    await save();
    const state = await saved();
    assert.deepEqual([state.filePaste, state.dragDrop, state.pointerSize], [false, true, 32]);
    await open();
    assert.equal(await evaluate(() => $('pointerSize').value), '32');
    await evaluate(() => $('launchReset').click());
    assert.deepEqual(await evaluate(() => [$('dragDrop').disabled, $('pointerSize').value]), [false, '']);
    assert.deepEqual(await saved(), state);
    await save();
    assert.equal((await saved()).filePaste, true);
  });

  pageTest('removing an old copy requires a choice when multiple folders exist', async t => {
    const folders = ['D:/one', 'D:/two'];
    const f = await fixture(t, { checks: async () => ({ out: JSON.stringify(folders.map(Detail =>
      ({ Name: '旧版文件夹', Detail, Ok: true }))) }) });
    const { evaluate } = await openPage(t, f);
    assert.deepEqual(await evaluate(() => {
      document.querySelector('.tabs [value=care]').click();
      $('drop').click();
      const states = [$('dropOld').open, $('dropFolder').value, $('dropYes').disabled];
      $('dropFolder').value = $('dropList').options[1].value;
      $('dropFolder').dispatchEvent(new Event('input'));
      states.push($('dropYes').disabled);
      $('dropLinux').click();
      states.push($('dropYes').disabled);
      $('dropNo').click();
      return states;
    }), [true, '', true, false, true]);
    folders.pop();
    assert.equal(await evaluate(async () => {
      await loadEnvironment();
      $('drop').click();
      return $('dropFolder').value;
    }), folders[0]);
  });

  pageTest('one undo restores the whole dependency change and leaves unrelated or installed components alone', async t => {
    const { evaluate } = await openPage(t, await fixture(t));
    const states = await evaluate(() => {
      document.querySelector('.tabs [value=parts]').click();
      const parts = $('parts');
      const toggle = name => parts.querySelector('input[value="' + name + '"]').click();
      const selected = () => ['core', 'gui', 'desktop', 'apps', 'ssh'].filter(name => parts.querySelector('input[value="' + name + '"]').checked);
      const press = key => parts.dispatchEvent(new KeyboardEvent('keydown', { key, ctrlKey: true }));
      toggle('ssh');
      toggle('apps');
      const snapshots = [selected()];
      toggle('gui');
      snapshots.push(selected());
      press('z');
      snapshots.push(selected());
      press('y');
      snapshots.push(selected());
      press('z');
      press('z');
      toggle('desktop');
      press('y');
      snapshots.push(selected());
      return snapshots;
    });
    const all = ['core', 'gui', 'desktop', 'apps', 'ssh'], base = ['core', 'ssh'];
    assert.deepEqual(states, [all, base, all, base, ['core', 'gui', 'desktop', 'ssh']]);
  });

  pageTest('navigation switches immediately, restores each scroll position and still refreshes proxy data', async t => {
    const { evaluate, wait } = await openPage(t, await fixture(t), () => {
      const saved = { version: 'one', id: 'local', host: 'fixture' };
      responses['/api/config'] = () => ({ nodes: [], subscription: saved });
      responses['/api/subscription'] = () => ({
        ...saved, ok: true, groups: [], nodes: ['A', 'B'].map(name => ({ name, type: 'Vless' })),
      });
      const routes = ['A', 'B'];
      responses['/api/active-route'] = () => ({ version: saved.version, path: [routes.shift()] });
      window.press = key => document.querySelector('.tabs [aria-current]')
        .dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }));
    });
    assert.deepEqual(await evaluate(() => {
      const main = $('main');
      // Give both views room to scroll even on a tall viewport.
      for (const page of ['home', 'proxy']) {
        const section = main.querySelector('section[data-on=' + page + ']');
        section.append(...Array.from({ length: 100 }, () => document.createElement('br')));
      }
      main.scrollTop = 141;
      press('ArrowRight');
      return [main.dataset.page, document.activeElement.value, main.scrollTop];
    }), ['proxy', 'proxy', 0]);
    await wait(() => $('liveRoute').textContent.endsWith('A'));
    assert.deepEqual(await evaluate(() => {
      const main = $('main');
      main.scrollTop = 280;
      press('End');
      const result = [main.dataset.page];
      press('ArrowRight');
      result.push(main.scrollTop);
      document.querySelector('.tabs [value=proxy]').click();
      result.push(main.scrollTop);
      return result;
    }), ['care', 141, 280]);
    await wait(() => $('liveRoute').textContent.endsWith('B'));
    assert.deepEqual(await evaluate(() => {
      press('Home');
      return [...document.querySelectorAll('.tabs [aria-current]')].map(b => b.value);
    }), ['home']);
  });

  const main = { name: 'Main', type: 'select', members: ['Auto', 'A'], latencyTarget: 'Auto' };
  const auto = { name: 'Auto', type: 'fallback', members: ['B', 'A'] };
  async function subscription(t, groups) {
    const page = await openPage(t, await fixture(t));
    await page.evaluate(groups => {
      document.querySelector('.tabs [value=proxy]').click();
      responses['/api/subscription'] = () => ({
        ok: true, id: 'local', version: 'one', host: 'fixture', groups,
        nodes: ['A', 'B', 'C'].map(name => ({ name, type: 'Vless' })),
      });
      $('subUrl').value = 'fixture';
      $('subLoad').click();
    }, groups);
    await page.wait(() => $('policies').querySelectorAll('.member').length > 0);
    return page;
  }

  pageTest('the latency checkbox follows the selected group and never applies to a fixed node or subscription exit', async t => {
    const { evaluate } = await subscription(t, [main, auto]);
    assert.deepEqual(await evaluate(() => {
      const group = document.querySelector('.chooseGroup[data-name=Main]');
      group.click();
      const result = [$('latencyRow').hidden, $('byLatency').checked];
      $('byLatency').click();
      result.push(collect().latencyGroup);
      document.querySelector('[data-group=Main] [data-name=A]').click();
      result.push($('latencyRow').hidden, collect().latencyGroup === undefined);
      group.click();
      document.querySelector('input[name=exitKind][value=subscription]').click();
      document.querySelector('[data-group=Main] [data-name=A]').click();
      result.push($('latencyRow').hidden, collect().latencyGroup === undefined);
      return result;
    }), [false, false, 'Auto', true, true, true, true]);
  });

  pageTest('subscription cards show nested policies in order without listing hidden relays twice', async t => {
    const { evaluate } = await subscription(t, [{ name: 'Entry', type: 'select', hidden: true, members: ['Relay'] }, main, auto]);
    assert.deepEqual(await evaluate(() => [...document.querySelectorAll('#policies .policy')].map(section => [
      section.querySelector('.policyTitle span').firstChild.textContent,
      [...section.querySelectorAll('[data-member]')].map(card => card.dataset.member),
    ])), [['Main', ['Auto', 'A']], ['Auto', ['B', 'A']], ['其他节点', ['C']]]);
    assert.equal(await evaluate(() => collect().subscription.node), 'Auto');
    assert.equal(await evaluate(() => Boolean($('subNode') || $('exitNode') ||
      document.body.innerText.includes('自动选择最快的节点'))), false);
    for (const [groups, expected] of [[[], 'A'], [[auto], 'Auto']]) {
      const page = await subscription(t, groups);
      assert.equal(await page.evaluate(() => collect().subscription.node), expected);
    }
  });

  pageTest('the selected automatic group stays highlighted when pinning and restoring a shared node', async t => {
    const { evaluate } = await subscription(t, [{ ...main, members: ['Auto', 'B'] }, auto, { ...auto, name: 'Other' }]);
    const states = await evaluate(() => {
      const cards = ['.member[data-name=Auto]', '.chooseGroup[data-name=Auto]', '[data-pin-group=Auto][data-name=B]',
        '[data-pin-group=Other][data-name=B]', '[data-group=Main] [data-name=B]'].map(selector => document.querySelector(selector));
      const snapshot = () => [cards.map(card => card.ariaPressed), cards[1].textContent];
      cards[2].click();
      const pinned = snapshot();
      cards[1].click();
      return [pinned, snapshot()];
    });
    assert.deepEqual(states, [
      [['true', 'true', 'true', 'false', 'false'], '恢复自动'],
      [['true', 'true', 'false', 'false', 'false'], '✓ 已选此组'],
    ]);
  });

  // Drive a real canvas, advancing only the callbacks pending at each sampled frame.
  function animationClock({ version, expected }) {
    if (expected) sessionStorage.setItem('penguinUpdate', expected);
    responses['/api/status'] = () => ({ version, distro: 'missing' });
    responses['/api/update'] = () => ({ available: true, latest: { sha: 'next' } });
    const timers = new Map();
    let now = 0, nextId = 0;
    performance.now = () => now;
    window.setTimeout = (fn, delay) => {
      timers.set(++nextId, { fn, at: now + delay });
      return nextId;
    };
    window.clearTimeout = id => timers.delete(id);
    window.advance = ms => {
      now += ms;
      for (const [id, { fn, at }] of [...timers]) if (at <= now && timers.delete(id)) fn();
    };
    window.IntersectionObserver = class {
      constructor(fn) { window.visible = value => fn([{ isIntersecting: value }]); }
      observe() { visible(true); }
    };
    const motion = new EventTarget();
    motion.matches = false;
    window.matchMedia = () => motion;
    window.reduce = value => {
      motion.matches = value;
      motion.dispatchEvent(new Event('change'));
    };
    const fill = CanvasRenderingContext2D.prototype.fillRect;
    CanvasRenderingContext2D.prototype.fillRect = function(x, y, w, h) {
      if (!this.fillStyle || x < 0 || y < 0 || x + w > this.canvas.width || y + h > this.canvas.height)
        throw new Error('Out of bounds canvas draw');
      fill.call(this, x, y, w, h);
    };
  }

  async function penguinFixture(t, version = 'old', expected) {
    const { evaluate } = await openPage(t, await fixture(t), animationClock, { version, expected });
    const pixels = async () => new Map(await evaluate(() => {
      const canvas = $('penguin'), { width, height } = canvas;
      const { data } = canvas.getContext('2d').getImageData(0, 0, width, height);
      const result = [];
      for (let i = 0; i < width * height; i++) {
        if (!data[4 * i + 3]) continue;
        const rgb = data.subarray(4 * i, 4 * i + 3);
        const color = Array.from(rgb, n => n.toString(16).padStart(2, '0')).join('').toUpperCase();
        result.push([i % width + ',' + Math.floor(i / width), '#' + color]);
      }
      return result;
    }));
    return {
      evaluate, pixels, move: () => evaluate(() => $('penguin').dataset.move),
      job: (job, direct = false) => evaluate((j, d) => showJob(j, d), job, direct),
      advance: ms => evaluate(ms => advance(ms), ms),
      visible: value => evaluate(v => visible(v), value),
      reduced: value => evaluate(v => reduce(v), value),
      expected: () => evaluate(() => sessionStorage.getItem('penguinUpdate')),
    };
  }

  pageTest('the penguin at rest matches logo.svg including the outline, even during jobs with motion reduced', async t => {
    const f = await penguinFixture(t), wanted = new Map();
    for (const [, ...v] of logo.matchAll(/<rect x="(\d+)" y="(\d+)" width="(\d+)" height="(\d+)" fill="(#\w+)"/g)) {
      const [x, y, w, h] = v.slice(0, 4).map(n => n / 8);
      for (let i = 0; i < w; i++) for (let j = 0; j < h; j++) wanted.set(`${8 + x + i},${11 + y + j}`, v[4]);
    }
    assert.ok(wanted.size);
    assert.deepEqual(await f.pixels(), wanted);
    await f.advance(800);
    assert.notDeepEqual(await f.pixels(), wanted);
    await f.reduced(true);
    await f.job({ title: '安装', running: true, steps: [] });
    await f.advance(800);
    assert.deepEqual(await f.pixels(), wanted);
    await f.reduced(false);
    assert.equal(await f.move(), 'type');
  });

  pageTest('the penguin greets once, looks around, dozes after a minute and wakes on input', async t => {
    const f = await penguinFixture(t);
    await f.job(null);
    assert.equal(await f.move(), 'wave');
    await f.advance(32 * 40);
    const wink = await f.pixels();
    assert.equal(wink.get('17,23'), '#1F1E1D', 'left eye stays open during the wink');
    assert.equal(wink.get('27,23'), '#D97757');
    assert.equal(wink.get('27,24'), '#1F1E1D');
    assert.equal(wink.get('27,17'), '#FAF9F5');
    await f.advance(48 * 40);
    assert.equal(await f.move(), 'idle');
    await f.advance(15 * 40);
    const look = await f.pixels();
    assert.equal(look.get('17,23'), '#1F1E1D', 'the lower eyes turn left');
    assert.equal(look.get('19,23'), '#D97757');
    assert.equal(look.get('18,17'), '#FAF9F5', 'the white dots stay in place');
    assert.equal(look.get('25,19'), '#F2B84B', 'the beak stays in place');
    await f.advance(14 * 40);
    const blink = await f.pixels();
    assert.equal(blink.get('18,23'), '#D97757', 'the lower eyes blink');
    assert.equal(blink.get('17,25'), '#1F1E1D');
    assert.equal(blink.get('18,17'), '#FAF9F5');
    await f.advance(60000);
    assert.equal(await f.move(), 'sleep');
    await f.job(null);
    assert.equal(await f.move(), 'sleep', 'polling is not input');
    await f.evaluate(() => { document.dispatchEvent(new KeyboardEvent('keydown')); });
    assert.equal(await f.move(), 'idle');
    await f.visible(false);
    const snapshot = await f.pixels();
    await f.advance(2000);
    assert.deepEqual(await f.pixels(), snapshot);
  });

  pageTest('jobs interrupt the greeting and only a new successful install or update triggers a jump', async t => {
    const f = await penguinFixture(t);
    const run = title => f.job({ title, running: true, steps: [] });
    const done = (title, ok, direct) => f.job({ title, running: false, ok, steps: [] }, direct);
    await done('安装', true);
    assert.equal(await f.move(), 'wave', 'previous result on page load');
    await run('更新应用和系统补丁');
    assert.equal(await f.move(), 'type');
    await done('更新应用和系统补丁', true);
    await f.advance(880);
    assert.equal(await f.move(), 'jump');
    assert.ok((await f.pixels()).has('20,1'), 'top of the jump');
    await done('更新应用和系统补丁', true);
    await f.advance(2320);
    assert.equal(await f.move(), 'idle');
    await run('安装');
    await done('安装', false);
    assert.equal(await f.move(), 'idle');
    for (const title of ['恢复网络', '卸载', '立即断网']) {
      await run(title); assert.equal(await f.move(), 'walk');
      await done(title, true); assert.equal(await f.move(), 'idle');
    }
    await run('更新订阅');
    assert.equal(await f.move(), 'idle');
    await done('更新订阅', true);
    await done('更新', true, true);
    assert.equal(await f.move(), 'jump', 'completed before the first poll');
  });

  pageTest('a greeting pauses off screen and a jump queued in the background gets its full duration', async t => {
    const f = await penguinFixture(t);
    await f.advance(600);
    const greeting = await f.pixels();
    await f.visible(false);
    await f.advance(5000);
    await f.visible(true);
    assert.equal(await f.move(), 'wave');
    assert.deepEqual(await f.pixels(), greeting);
    await f.visible(false);
    await f.advance(1000);
    await f.job({ title: '安装', ok: true, steps: [] }, true);
    await f.advance(8000);
    await f.visible(true);
    await f.advance(880);
    assert.equal(await f.move(), 'jump');
    assert.ok((await f.pixels()).has('20,1'));
    await f.advance(2320);
    assert.equal(await f.move(), 'idle');
  });

  pageTest('a fast program update types before the first poll and celebrates only on the new version', async t => {
    const f = await penguinFixture(t);
    await f.advance(4000);
    await f.evaluate(() => {
      responses['/api/update-project'] = () => new Promise(resolve => { window.finish = resolve; });
      $('newsGo').click();
    });
    assert.equal(await f.move(), 'type');
    await f.evaluate(() => poll());
    assert.equal(await f.move(), 'type', 'an older status response must not interrupt typing');
    await f.evaluate(() => finish({ title: '更新程序', ok: true, steps: [] }));
    assert.equal(await f.move(), 'idle');
    const expected = await f.expected();
    assert.equal(expected, 'next');
    const other = await penguinFixture(t, 'other', expected);
    assert.equal(await other.move(), 'wave');
    const next = await penguinFixture(t, 'next', expected);
    assert.equal(await next.move(), 'jump');
    await next.advance(3200);
    await next.evaluate(() => poll());
    assert.equal(await next.move(), 'idle');
    const reopened = await penguinFixture(t, 'next', await next.expected());
    assert.equal(await reopened.move(), 'wave');
    await reopened.evaluate(async () => {
      responses['/api/update-project'] = () => ({ title: '更新程序', ok: false, steps: [{ state: 'failed' }] });
      await $('newsGo').onclick();
    });
    assert.equal(await reopened.expected(), null);
    assert.equal(await reopened.move(), 'idle');
  });
};
