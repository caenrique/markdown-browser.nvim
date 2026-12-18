const assert = require('node:assert/strict');
const { execFile, spawn } = require('node:child_process');
const { once } = require('node:events');
const { mkdtemp, readFile, realpath, rm, writeFile } = require('node:fs/promises');
const { tmpdir } = require('node:os');
const { join } = require('node:path');
const { createInterface } = require('node:readline');
const { test } = require('node:test');
const { promisify } = require('node:util');
const { chromium, firefox } = require('playwright');

const exec = promisify(execFile);
const quote = JSON.stringify;

test('linked navigation honors the latest intent and task edits stay in Neovim', { timeout: 15_000 }, async (t) => {
  const dir = await realpath(await mkdtemp(join(tmpdir(), 'mb-')));
  const editor = join(dir, 'Editor Draft.md'), other = join(dir, 'Other Note.md');
  const fast = join(dir, 'fast.md'), slow = join(dir, 'slow.md');
  const links = '\n\n[Slow](slow.md) · [Fast](fast.md) · [[next#Choice|Wiki target]]\n';
  const fastText = '# Fast\n\n- [ ] Task\n\n[Slow](slow.md)\n\n## Choice\n';
  await Promise.all([
    writeFile(editor, '# Editor' + links), writeFile(other, '# Other' + links),
    writeFile(fast, fastText), writeFile(slow, '# Slow\n\n## Choice\n'),
  ]);
  const sock = join(dir, 'nvim.sock');
  const nvim = spawn('nvim', ['--headless', '-u', 'NONE', '-i', 'NONE', '--listen', sock,
    '--cmd', `lua vim.opt.rtp:prepend(${quote(join(__dirname, '..'))})`, '--cmd', 'filetype on',
    editor, '-c', `lua local mb = require('markdown-browser'); mb.setup({
      open = function(url) io.stdout:write(url .. '\\n'); io.stdout:flush() end,
      resolve = function(_, ctx, done) done({{path = ctx.from == ${quote(editor)} and ${quote(fast)} or ${quote(slow)}}}) end,
    }); mb.open()`.replaceAll('\n', ' ')], { cwd: dir, env: { ...process.env, XDG_STATE_HOME: join(dir, 'state') }, stdio: ['ignore', 'pipe', 'inherit'] });
  const exited = once(nvim, 'exit');
  let browser;
  t.after(async () => {
    try { await browser?.close(); } finally {
      await exec('nvim', ['--server', sock, '--remote-send', '<Cmd>qa!<CR>']).catch(() => nvim.kill());
      await exited;
      await rm(dir, { recursive: true, force: true });
    }
  });
  const lines = createInterface({ input: nvim.stdout });
  const [url] = await once(lines, 'line', { signal: AbortSignal.timeout(5000) });
  assert.match(url, /^http:\/\/markdown-preview\.localhost:\d+\/[a-f0-9]{32}\/editor-draft$/);
  const previewPath = new URL('.', url).pathname;
  browser = await chromium.launch();
  const page = await browser.newPage();
  page.setDefaultTimeout(4000);
  const link = (name) => page.getByRole('link', { name, exact: true });
  const heading = (name) => page.locator('.document-title h1').filter({ hasText: new RegExp(`^${name}$`) });
  const lua = async (expr) => (await exec('nvim', ['--server', sock, '--remote-expr', `luaeval(${quote(expr)})`])).stdout.trim();
  const isSlow = (u) => u.pathname.endsWith('/api/file') && u.searchParams.get('path') === slow;

  // Hold a real server response until a newer navigation has won; no timing-based sleeps.
  async function holdSlow() {
    const started = Promise.withResolvers();
    const resume = Promise.withResolvers();
    await page.route(isSlow, async (route) => {
      const response = await route.fetch();
      started.resolve();
      await resume.promise;
      await route.fulfill({ response });
    }, { times: 1 });
    await link('Slow').click();
    await started.promise;
    return async () => {
      const finished = page.waitForEvent('requestfinished', (r) => isSlow(new URL(r.url())));
      resume.resolve();
      await finished;
      await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    };
  }

  await page.goto(url);
  await heading('Editor').waitFor();
  assert.equal(await page.locator('#outline-btn').isVisible(), false);
  const finishFirst = await holdSlow();
  // The wikilink both resolves the current file's target and preserves its own fragment.
  await page.locator(`a.wikilink[data-path$="/fast.md"]`).click();
  await heading('Fast').waitFor();
  await finishFirst();
  assert.equal(new URL(page.url()).pathname, previewPath + 'fast');
  assert.equal(new URL(page.url()).searchParams.get('note'), fast);
  assert.equal(new URL(page.url()).hash, '#choice');
  assert.ok(await heading('Fast').isVisible());

  const revision = 'Editor changed';
  await lua(`vim.api.nvim_buf_set_lines(0, 0, 1, false, {${quote('# ' + revision)}})`);
  await lua(`vim.api.nvim_exec_autocmds('TextChanged', {buffer = 0})`);
  // A second stream sees the same document update without changing the app's state.
  await page.evaluate((title) => new Promise((resolve) => {
    const stream = new EventSource('api/events');
    stream.addEventListener('doc', (e) => {
      if (!JSON.parse(e.data).text.startsWith(`# ${title}\n`)) return;
      stream.close();
      resolve();
    });
  }), revision);
  assert.ok(await heading('Fast').isVisible());

  const checkbox = page.getByRole('checkbox');
  const edited = page.waitForResponse((r) => r.url().endsWith('/api/task'));
  await checkbox.check();
  assert.equal((await edited).status(), 200);
  await page.locator('input[data-task-line][checked]').waitFor();
  assert.equal(await lua(`vim.api.nvim_buf_get_lines(vim.fn.bufnr(${quote(fast)}), 2, 3, false)[1]`), '- [x] Task');
  assert.equal(await readFile(fast, 'utf8'), fastText);
  assert.equal(new URL(page.url()).searchParams.get('note'), fast, 'loading a task must not switch the editor view');

  const finishBack = await holdSlow();
  await page.goBack();
  assert.equal(page.url(), url, `Back did not restore the editor URL (title: ${await page.title()})`);
  await heading(revision).waitFor().catch(async (err) => {
    throw new Error(`Back restored the URL but showed ${await page.title()}`, { cause: err });
  });
  await finishBack();
  assert.equal(new URL(page.url()).search, '');
  assert.ok(await heading(revision).isVisible());

  const finishSwitch = await holdSlow();
  await lua(`vim.cmd.edit(${quote(other)})`);
  await heading('Other').waitFor();
  await finishSwitch();
  assert.ok(await heading('Other').isVisible());
  assert.equal(new URL(page.url()).pathname, previewPath + 'other-note');
  assert.equal(new URL(page.url()).search, '');
  // Same wikilink text and directory, different source file and target.
  await page.locator(`a.wikilink[data-path$="/slow.md"]`).click();
  await heading('Slow').waitFor();
  assert.equal(new URL(page.url()).hash, '#choice');
  await page.reload();
  await heading('Slow').waitFor();
  assert.equal(new URL(page.url()).pathname, previewPath + 'slow');
  assert.equal(new URL(page.url()).hash, '#choice');
  await lua(`require('markdown-browser').open()`);
  await heading('Other').waitFor();
  assert.equal(new URL(page.url()).pathname, previewPath + 'other-note');
});

test('outline keeps the current group heading visible and scrolls independently', { timeout: 15_000 }, async (t) => {
  const dir = await realpath(await mkdtemp(join(tmpdir(), 'mb-outline-')));
  const path = join(dir, 'outline.md');
  const headings = ['# Reading notes', '### Orphan subheading', '## Compact', '### Compact child', '## Tall',
    ...Array.from({ length: 28 }, (_, i) => `### Child ${i + 1}`), '## Standalone'];
  await writeFile(path, headings.join(`\n\n${'Paragraph.\n\n'.repeat(18)}`) + `\n\n${'Paragraph.\n\n'.repeat(18)}`);
  const nvim = spawn('nvim', ['--headless', '-u', 'NONE', '-i', 'NONE',
    '--cmd', `lua vim.opt.rtp:prepend(${quote(join(__dirname, '..'))})`, '--cmd', 'filetype on',
    path, '-c', `lua local mb = require('markdown-browser'); mb.setup({
      open = function(url) io.stdout:write(url .. '\\n'); io.stdout:flush() end
    }); mb.open()`.replaceAll('\n', ' ')], { cwd: dir, env: { ...process.env, XDG_STATE_HOME: join(dir, 'state') }, stdio: ['ignore', 'pipe', 'inherit'] });
  const exited = once(nvim, 'exit');
  let browser;
  t.after(async () => {
    try { await browser?.close(); } finally {
      nvim.kill();
      await exited;
      await rm(dir, { recursive: true, force: true });
    }
  });
  const [url] = await once(createInterface({ input: nvim.stdout }), 'line', { signal: AbortSignal.timeout(5000) });
  browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1460, height: 480 } });
  page.setDefaultTimeout(4000);
  const outline = page.getByRole('navigation', { name: 'Outline', includeHidden: true });
  const list = outline.locator('.outline-links');
  const main = page.locator('main');
  const toggle = page.locator('#outline-btn');
  const title = page.locator('.document-title h1');
  const top = page.getByRole('button', { name: 'Go to top', includeHidden: true });
  const link = (id) => list.locator(`a[href="#${id}"]`);
  const go = async (id) => {
    await page.locator(`main #${id}`).evaluate((el) => el.scrollIntoView());
    await list.locator(`a.current[href="#${id}"]`).waitFor();
  };
  const assertVisible = async (parent, child = parent, pinned = false) => {
    const view = await list.boundingBox();
    const h2 = await link(parent).boundingBox();
    const active = await link(child).boundingBox();
    assert.ok(h2.y >= view.y - 1, `${parent} is clipped at the top`);
    assert.ok(active.y + active.height <= view.y + view.height + 1, `${child} is clipped at the bottom`);
    if (child !== parent) assert.ok(active.y >= h2.y + h2.height - 1, `${child} is covered by ${parent}`);
    assert.equal(await link(parent).evaluate((a) => getComputedStyle(a).position), pinned ? 'sticky' : 'static');
    if (pinned) assert.ok(Math.abs(h2.y - view.y) <= 1, `${parent} is at y=${h2.y}, expected it pinned at y=${view.y}`);
  };
  const assertWheelContained = async () => {
    await list.evaluate((el) => { el.scrollTop = el.scrollHeight; });
    const scrollPositions = () => list.evaluate((el) => [window.scrollY, el.scrollTop]);
    const before = await scrollPositions();
    await list.hover();
    await page.mouse.wheel(0, 360);
    await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    assert.deepEqual(await scrollPositions(), before, 'continuing to scroll at the outline bottom should not move the document');
  };
  await page.goto(url);
  await link('compact').waitFor();
  assert.equal(await list.getByRole('link', { name: 'Reading notes', exact: true }).count(), 0);
  assert.equal(await top.isVisible(), false);
  const wideBody = await main.boundingBox();
  assert.equal((await outline.boundingBox()).x, 0);
  assert.ok(Math.abs(wideBody.x + wideBody.width / 2 - page.viewportSize().width / 2) <= 1);
  assert.ok((await toggle.boundingBox()).x > wideBody.x + wideBody.width / 2);
  await link('compact').evaluate((a) => {
    const list = a.closest('.outline-links');
    list.scrollTop += a.getBoundingClientRect().top - list.getBoundingClientRect().top + 8;
  });
  await go('compact-child');
  await assertVisible('compact', 'compact-child');
  await go('child-28');
  await assertVisible('tall', 'child-28', true);
  await go('standalone');
  await assertVisible('standalone');
  await assertWheelContained();
  await link('standalone').click();
  assert.equal(new URL(page.url()).hash, '#standalone');
  const scrolledTitle = await title.boundingBox();
  assert.ok(scrolledTitle.y + scrolledTitle.height < 0);
  await top.press('Enter');
  await top.waitFor({ state: 'hidden' });
  assert.equal(await page.evaluate(() => scrollY), 0);
  assert.equal(new URL(page.url()).hash, '');
  assert.equal(await title.evaluate((el) => el === document.activeElement), true);
  assert.equal(await list.locator('a.current').count(), 0);

  await page.setViewportSize({ width: 900, height: 480 });
  await outline.waitFor({ state: 'hidden' });
  await toggle.click();
  const side = await outline.boundingBox();
  assert.equal(side.x, 0);
  await page.waitForFunction((right) => document.querySelector('main').getBoundingClientRect().left >= right - 1, side.width);

  await page.setViewportSize({ width: 420, height: 520 });
  await outline.waitFor({ state: 'hidden' });
  const portraitBody = await main.boundingBox();
  await toggle.click();
  const popup = await outline.boundingBox();
  assert.deepEqual(popup, { x: 0, y: 0, ...page.viewportSize() });
  const close = outline.getByRole('button', { name: 'Close outline' });
  assert.equal(await close.evaluate((el) => el === document.activeElement), true);
  assert.equal(await page.getByRole('button', { name: 'Cycle theme' }).count(), 0);
  const labelCenter = await link('compact').evaluate((a) => {
    const text = document.createRange();
    text.selectNodeContents(a);
    const box = text.getBoundingClientRect();
    return box.left + box.width / 2;
  });
  assert.ok(Math.abs(labelCenter - popup.width / 2) <= 1, 'outline labels should be centered');
  assert.deepEqual(await main.boundingBox(), portraitBody);
  await page.keyboard.press('Escape');
  await outline.waitFor({ state: 'hidden' });
  assert.equal(await toggle.evaluate((el) => el === document.activeElement), true);
  await toggle.press('Enter');
  await go('child-28');
  await assertVisible('tall', 'child-28', true);
  const closeBox = await close.boundingBox();
  assert.ok(closeBox.y + closeBox.height <= (await list.boundingBox()).y);
  await assertWheelContained();
  await link('standalone').click();
  await outline.waitFor({ state: 'hidden' });
  assert.equal(new URL(page.url()).hash, '#standalone');
  assert.equal(await top.evaluate((el) => el === document.activeElement), true);
});

async function checkVimKeys(t, browserType) {
  const dir = await realpath(await mkdtemp(join(tmpdir(), 'mb-keys-')));
  const path = join(dir, 'keys.md');
  const spacer = '\n\n' + 'Paragraph.\n\n'.repeat(18);
  await writeFile(path, ['# Navigation', '## First\n\nFind **needle** here.',
    '#### Second\n\nFIND `NEEDLE` there.', '## Last'].join(spacer) + spacer);
  const nvim = spawn('nvim', ['--headless', '-u', 'NONE', '-i', 'NONE',
    '--cmd', `lua vim.opt.rtp:prepend(${quote(join(__dirname, '..'))})`, '--cmd', 'filetype on',
    path, '-c', `lua local mb = require('markdown-browser'); mb.setup({
      open = function(url) io.stdout:write(url .. '\\n'); io.stdout:flush() end
    }); mb.open()`.replaceAll('\n', ' ')], { cwd: dir, env: { ...process.env, XDG_STATE_HOME: join(dir, 'state') }, stdio: ['ignore', 'pipe', 'inherit'] });
  const exited = once(nvim, 'exit');
  let browser;
  t.after(async () => {
    try { await browser?.close(); } finally {
      nvim.kill();
      await exited;
      await rm(dir, { recursive: true, force: true });
    }
  });
  const [url] = await once(createInterface({ input: nvim.stdout }), 'line', { signal: AbortSignal.timeout(5000) });
  browser = await browserType.launch();
  const page = await browser.newPage({ viewport: { width: 900, height: 480 } });
  page.setDefaultTimeout(4000);
  await page.goto(url);
  await page.getByRole('heading', { name: 'Last' }).waitFor();

  const press = async (...keys) => { for (const key of keys) await page.keyboard.press(key); };
  const y = () => page.evaluate(() => scrollY);
  const atHeading = async (id) => {
    const { y } = await page.locator(`#${id}`).boundingBox();
    assert.ok(Math.abs(y - 16) <= 1, `${id} is at y=${y}`);
  };
  const highlighted = (name) => page.evaluate((name) =>
    [...(CSS.highlights.get(name) || [])].map((range) => range.toString()), name);
  const matchVisible = async (text) => {
    const { y, height } = await page.getByText(text, { exact: true }).boundingBox();
    assert.ok(y >= 0 && y + height <= 480, `${text} is outside the viewport (y=${y})`);
    assert.deepEqual(await highlighted('preview-find-current'), [text.replace(/ (?:here|there)\.$/, '')]);
  };

  await press('j');
  assert.ok(await y() > 0);
  await press('k');
  assert.equal(await y(), 0);
  await press('Control+d');
  assert.equal(await y(), 240);
  await press('Control+u');
  assert.equal(await y(), 0);
  await press('G');
  const bottom = await y();
  const maxY = await page.evaluate(() => document.documentElement.scrollHeight - innerHeight);
  assert.ok(Math.abs(bottom - maxY) <= 1, `G stopped at y=${bottom}, expected the bottom at ${maxY}`);
  await press('g', 'x', 'g');
  assert.equal(await y(), bottom, 'unrelated keys must break a sequence');
  await press('g');
  assert.equal(await y(), 0);
  await press(']', ']');
  await atHeading('first');
  await press(']', ']');
  await atHeading('second');
  await press('[', '[');
  await atHeading('first');

  const search = page.getByRole('search', { name: 'Find in preview' });
  const find = search.getByRole('searchbox', { name: 'Find in preview' });
  const atCount = (text) => search.getByText(text, { exact: true }).waitFor();
  await press('g', 'g', '/');
  await find.waitFor();
  await page.keyboard.type('jjgg');
  assert.equal(await find.inputValue(), 'jjgg');
  assert.equal(await y(), 0);
  await atCount('0/0');
  await find.fill('find needle here.');
  await atCount('1/1');
  assert.deepEqual(await highlighted('preview-find'), ['Find needle here.']);
  await find.fill('find needle');
  await atCount('1/2');
  assert.deepEqual(await highlighted('preview-find'), ['Find needle', 'FIND NEEDLE']);
  await matchVisible('Find needle here.');
  await press('Enter');
  await find.waitFor({ state: 'hidden' });
  await atCount('1/2');
  await matchVisible('Find needle here.');
  await press('n');
  await atCount('2/2');
  await matchVisible('FIND NEEDLE there.');
  await press('n');
  await atCount('1/2');
  await matchVisible('Find needle here.');
  await press('N');
  await atCount('2/2');
  await matchVisible('FIND NEEDLE there.');
  await press('Escape', 'n', 'N');
  await search.waitFor({ state: 'hidden' });
  assert.deepEqual(await highlighted('preview-find'), []);
  assert.deepEqual(await highlighted('preview-find-current'), []);
  await press('/');
  await find.waitFor();
  assert.equal(await find.inputValue(), '');
  await press('Escape');
  await find.waitFor({ state: 'hidden' });
}

for (const browserType of [chromium, firefox]) {
  test(`Vim keys navigate the preview and find rendered text (${browserType.name()})`,
    { timeout: 15_000 }, (t) => checkVimKeys(t, browserType));
}
