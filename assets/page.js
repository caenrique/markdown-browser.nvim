// The page: renders what Neovim sends, follows its cursor, resolves wikilinks, draws diagrams.
(() => {
  const $ = (id) => document.getElementById(id);
  const html = document.documentElement;
  const main = document.querySelector('main');
  const header = main.querySelector('.document-header');
  const content = main.querySelector('.document-content');
  const nav = $('outline');
  const outlineLinks = nav.querySelector('.outline-links');
  const titleEl = header.querySelector('.document-title');
  const statusEl = $('status');
  const outlineBtn = $('outline-btn');
  const outlineClose = $('outline-close');
  const topBtn = $('top-btn');
  const editBtn = $('edit-btn');
  const themeBtn = $('theme-btn');
  const metadataDialog = $('metadata-dialog');
  const metadataContent = $('metadata-content');
  const config = JSON.parse(html.dataset.config);
  const previewPath = new URL('.', location.href).pathname;
  html.style.setProperty('--content-width', `${config.maxWidth}px`);
  html.style.setProperty('--outline-max-width', `${config.tocMaxWidth}px`);
  const dark = matchMedia('(prefers-color-scheme: dark)');

  let editor = null; // the document Neovim last sent
  let shown = null; // the document on screen: the editor's, or one reached through a link
  let navigation = 0; // only the latest navigation can publish an async result
  let cursorLine = null;
  let stopped = false;

  // Primer Octicons 16px glyphs (assets/vendor/OCTICONS-LICENSE).
  const octicon = (paths) => `<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">${paths}</svg>`;
  const CODE_ICON = octicon('<path d="m11.28 3.22 4.25 4.25a.75.75 0 0 1 0 1.06l-4.25 4.25a.749.749 0 0 1-1.275-.326.749.749 0 0 1 .215-.734L13.94 8l-3.72-3.72a.749.749 0 0 1 .326-1.275.749.749 0 0 1 .734.215Zm-6.56 0a.751.751 0 0 1 1.042.018.751.751 0 0 1 .018 1.042L2.06 8l3.72 3.72a.749.749 0 0 1-.326 1.275.749.749 0 0 1-.734-.215L.47 8.53a.75.75 0 0 1 0-1.06Z"/>');
  const COPY_ICON = octicon('<path d="M0 6.75C0 5.784.784 5 1.75 5h1.5a.75.75 0 0 1 0 1.5h-1.5a.25.25 0 0 0-.25.25v7.5c0 .138.112.25.25.25h7.5a.25.25 0 0 0 .25-.25v-1.5a.75.75 0 0 1 1.5 0v1.5A1.75 1.75 0 0 1 9.25 16h-7.5A1.75 1.75 0 0 1 0 14.25Z"/><path d="M5 1.75C5 .784 5.784 0 6.75 0h7.5C15.216 0 16 .784 16 1.75v7.5A1.75 1.75 0 0 1 14.25 11h-7.5A1.75 1.75 0 0 1 5 9.25Zm1.75-.25a.25.25 0 0 0-.25.25v7.5c0 .138.112.25.25.25h7.5a.25.25 0 0 0 .25-.25v-7.5a.25.25 0 0 0-.25-.25Z"/>');
  const CHECK_ICON = octicon('<path d="M13.78 4.22a.75.75 0 0 1 0 1.06l-7.25 7.25a.75.75 0 0 1-1.06 0L2.22 9.28a.751.751 0 0 1 .018-1.042.751.751 0 0 1 1.042-.018L6 10.94l6.72-6.72a.75.75 0 0 1 1.06 0Z"/>');

  // Inspectable from outside (browser eval): diagram draws and per-update timings.
  window.__mermaidRenders = 0;
  window.__timings = [];

  const post = (path, body, keepalive = false) => fetch(path, {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body),
    keepalive,
  });

  // One top-layer tooltip works for sticky tools, clipped code blocks, and dialogs.
  const tooltip = $('button-tooltip');
  let tipAnchor;
  let tipClosing;
  const tipTarget = (el) => el.closest('button[data-tooltip]:not(:disabled)');

  function hideTooltip() {
    clearTimeout(tipClosing);
    tipAnchor = null;
    if (tooltip.matches(':popover-open')) tooltip.hidePopover();
  }

  function showTooltip(btn) {
    clearTimeout(tipClosing);
    const host = btn.closest('dialog') ?? document.body;
    if (tooltip.parentElement !== host) {
      hideTooltip();
      host.append(tooltip);
    }
    tipAnchor = btn;
    tooltip.textContent = btn.dataset.tooltip || btn.ariaLabel;
    if (!tooltip.matches(':popover-open')) tooltip.showPopover();
    const box = btn.getBoundingClientRect();
    const width = tooltip.offsetWidth;
    const height = tooltip.offsetHeight;
    const below = box.bottom + 5;
    const centered = box.left + (box.width - width) / 2;
    tooltip.style.left = `${Math.max(8, Math.min(centered, html.clientWidth - width - 8))}px`;
    tooltip.style.top = `${Math.max(8, below + height <= innerHeight - 8 ? below : box.top - height - 5)}px`;
  }

  document.addEventListener('pointerover', (e) => {
    if (e.pointerType === 'touch') return;
    const btn = tipTarget(e.target);
    if (btn && btn !== tipAnchor) showTooltip(btn);
    else if (btn || tooltip.contains(e.target)) clearTimeout(tipClosing);
  });
  document.addEventListener('pointerout', (e) => {
    if (!tipAnchor || !tipAnchor.contains(e.target) && !tooltip.contains(e.target)) return;
    if (tipAnchor.contains(e.relatedTarget) || tooltip.contains(e.relatedTarget) || tipAnchor.matches(':focus-visible')) return;
    tipClosing = setTimeout(hideTooltip, 150);
  });
  document.addEventListener('focusin', (e) => {
    const btn = tipTarget(e.target);
    if (btn?.matches(':focus-visible')) showTooltip(btn);
  });
  document.addEventListener('focusout', (e) => {
    if (e.target === tipAnchor && !tipAnchor.matches(':hover') && !tooltip.matches(':hover')) hideTooltip();
  });
  addEventListener('scroll', hideTooltip, { capture: true, passive: true });
  addEventListener('resize', hideTooltip);
  addEventListener('blur', hideTooltip);

  // ---- paths --------------------------------------------------------------------------------------

  const dirname = (p) => p.slice(0, p.lastIndexOf('/')) || '/';
  const under = (root, p) => p === root || p.startsWith(root.replace(/\/$/, '') + '/');
  const encodeRel = (rel) => rel.split('/').map(encodeURIComponent).join('/');
  function normalize(p) {
    const out = [];
    for (const seg of p.split('/')) {
      if (seg === '..') out.pop();
      else if (seg !== '' && seg !== '.') out.push(seg);
    }
    return '/' + out.join('/');
  }
  const docDir = (doc) => (doc.path ? dirname(doc.path) : doc.root);

  // ---- theme and diagrams -------------------------------------------------------------------------
  // mermaid runs in a sibling iframe that has none of the page CSS, so page styles cannot change its
  // text metrics; the SVG comes back as a string and is shown as an <img>.

  const isDark = () => html.dataset.theme === 'dark' || (html.dataset.theme === 'auto' && dark.matches);
  const mermaidTheme = () => (isDark() ? 'dark' : 'default');

  const done = new Map(); // theme + source -> {src, w, h} | {error}
  const inflight = new Map();
  let frame;
  let queue = Promise.resolve();

  const sandbox = () => (frame ??= new Promise((ok, fail) => {
    const f = document.createElement('iframe');
    f.style.cssText = 'position:absolute;left:-9999px;top:0;width:1600px;height:1200px;border:0;visibility:hidden';
    f.srcdoc = `<!doctype html><body><script src="${new URL('assets/mermaid.min.js', location.href)}"><\/script></body>`;
    const started = performance.now();
    f.onload = () => {
      window.__sandboxMs = performance.now() - started; // time to load mermaid.min.js in the iframe
      f.contentWindow.mermaid ? ok(f.contentWindow) : fail(new Error('mermaid did not load'));
    };
    document.body.append(f);
  }));

  const base64 = (s) => {
    const bytes = new TextEncoder().encode(s);
    let bin = '';
    for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
    return btoa(bin);
  };

  async function draw(theme, source) {
    const id = `m${++window.__mermaidRenders}`;
    let win;
    try {
      win = await sandbox();
      if (win.__theme !== theme) {
        const natural = { useMaxWidth: false };
        win.mermaid.initialize({
          startOnLoad: false, theme, suppressErrorRendering: true,
          flowchart: natural, sequence: natural, state: natural, class: natural, er: natural, gantt: natural,
        });
        win.__theme = theme;
      }
      const { svg } = await win.mermaid.render(id, source);
      const holder = win.document.createElement('div');
      holder.innerHTML = svg;
      const el = holder.querySelector('svg');
      // Natural size for every diagram type: the viewBox, not a 100% width.
      const { width: w, height: h } = el.viewBox.baseVal;
      el.setAttribute('width', w);
      el.setAttribute('height', h);
      el.style.removeProperty('max-width');
      const xml = new win.XMLSerializer().serializeToString(el); // <br> and friends need closing for <img>
      return { src: `data:image/svg+xml;base64,${base64(xml)}`, w, h };
    } catch (err) {
      return { error: String(err.message || err) };
    } finally {
      win?.document.getElementById(id)?.remove();
      win?.document.getElementById(`d${id}`)?.remove();
    }
  }

  function paint(fig, r) {
    const box = fig.querySelector('.diagram-scroll');
    if (r.error) {
      const pre = document.createElement('pre');
      pre.className = 'diagram-error';
      pre.textContent = `mermaid: ${r.error}`;
      box.replaceChildren(pre);
      return;
    }
    const img = new Image();
    img.alt = 'diagram';
    img.width = r.w;
    img.height = r.h;
    img.src = r.src;
    box.replaceChildren(img);
  }

  function drawFigures() {
    const theme = mermaidTheme();
    const waits = [];
    for (const fig of main.querySelectorAll('figure[data-mermaid]')) {
      const source = fig.dataset.mermaid;
      const key = `${theme}\0${source}`;
      if (done.has(key)) { paint(fig, done.get(key)); continue; }
      fig.querySelector('.diagram-scroll').innerHTML = '<span class="diagram-pending">rendering diagram...</span>';
      if (!inflight.has(key)) {
        inflight.set(key, (queue = queue.then(() => draw(theme, source))).then((r) => {
          done.set(key, r);
          inflight.delete(key);
          return r;
        }));
      }
      waits.push(inflight.get(key).then((r) => fig.isConnected && theme === mermaidTheme() && paint(fig, r)));
    }
    return Promise.all(waits);
  }
  dark.addEventListener('change', () => { if (html.dataset.theme === 'auto') drawFigures(); });

  // ---- diagram overlay: wheel or pinch zooms around the pointer, drag pans -----------------------------

  let overlay = null;

  function closeOverlay() {
    if (overlay?.contains(tipAnchor)) hideTooltip();
    overlay?.remove();
    overlay = null;
  }

  function expand(fig) {
    const r = done.get(`${mermaidTheme()}\0${fig.dataset.mermaid}`);
    if (!r || r.error) return;
    closeOverlay();
    hideTooltip();
    const ov = document.createElement('div');
    ov.className = 'overlay';
    ov.setAttribute('role', 'dialog');
    ov.setAttribute('aria-label', 'Diagram');
    ov.innerHTML = '<div class="overlay-tools">'
      + '<button type="button" data-act="out" aria-label="Zoom out" data-tooltip="Zoom out (-)">-</button>'
      + '<button type="button" data-act="in" aria-label="Zoom in" data-tooltip="Zoom in (+)">+</button>'
      + '<button type="button" data-act="fit" aria-label="Fit to the window" data-tooltip="Fit to the window (0)">Fit</button>'
      + '<button type="button" data-act="close" aria-label="Close diagram" data-tooltip="Close diagram (Esc)">Close</button></div>'
      + '<div class="overlay-stage"><img alt="diagram"></div>';
    const stage = ov.querySelector('.overlay-stage');
    const img = ov.querySelector('img');
    img.src = r.src;
    let scale = 1;
    let x = 0;
    let y = 0;
    // Sizing the <img> instead of scaling it keeps a vector diagram sharp at any zoom.
    const apply = () => {
      img.width = r.w * scale;
      img.height = r.h * scale;
      img.style.transform = `translate(${x}px, ${y}px)`;
    };
    const fit = () => {
      scale = Math.min((stage.clientWidth * 0.94) / r.w, (stage.clientHeight * 0.94) / r.h, 3);
      x = (stage.clientWidth - r.w * scale) / 2;
      y = (stage.clientHeight - r.h * scale) / 2;
      apply();
    };
    const zoomAt = (factor, cx, cy) => {
      const next = Math.min(Math.max(scale * factor, 0.05), 24);
      const k = next / scale;
      x = cx - (cx - x) * k;
      y = cy - (cy - y) * k;
      scale = next;
      apply();
    };
    const zoomCenter = (factor) => zoomAt(factor, stage.clientWidth / 2, stage.clientHeight / 2);

    stage.addEventListener('wheel', (e) => {
      e.preventDefault();
      const box = stage.getBoundingClientRect();
      zoomAt(Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.002)), e.clientX - box.left, e.clientY - box.top);
    }, { passive: false });
    let drag = null;
    stage.addEventListener('pointerdown', (e) => {
      drag = { px: e.clientX, py: e.clientY };
      stage.setPointerCapture(e.pointerId);
      stage.classList.add('dragging');
    });
    stage.addEventListener('pointermove', (e) => {
      if (!drag) return;
      x += e.clientX - drag.px;
      y += e.clientY - drag.py;
      drag = { px: e.clientX, py: e.clientY };
      apply();
    });
    const endDrag = () => { drag = null; stage.classList.remove('dragging'); };
    stage.addEventListener('pointerup', endDrag);
    stage.addEventListener('pointercancel', endDrag);
    ov.querySelector('.overlay-tools').addEventListener('click', (e) => {
      const act = e.target.closest('button')?.dataset.act;
      if (act === 'in') zoomCenter(1.25);
      else if (act === 'out') zoomCenter(0.8);
      else if (act === 'fit') fit();
      else if (act === 'close') closeOverlay();
    });
    ov.keys = (e) => {
      if (e.key === 'Escape') closeOverlay();
      else if (e.key === '+' || e.key === '=') zoomCenter(1.25);
      else if (e.key === '-') zoomCenter(0.8);
      else if (e.key === '0') fit();
      else return false;
      return true;
    };
    document.body.append(ov);
    overlay = ov;
    fit();
  }

  // ---- links: where an href goes, rewritten once per render ---------------------------------------------

  const SCHEME = /^[a-z][a-z0-9+.-]*:/i;

  // A relative href as an absolute path on disk, or null when it is not one (anchors, URLs).
  function localTarget(href, doc) {
    if (!href || href.startsWith('#') || href.startsWith('//') || SCHEME.test(href)) return null;
    const m = /^([^?#]*)([?#].*)?$/.exec(href);
    let rel;
    try { rel = decodeURIComponent(m[1]); } catch { return null; }
    if (!rel) return null;
    // A leading slash means the root of the project, as on GitHub.
    const abs = normalize(rel.startsWith('/') ? `${doc.root}/${rel}` : `${docDir(doc)}/${rel}`);
    return { abs, suffix: m[2] || '' };
  }

  const filesUrl = (doc, t) => `files/${encodeRel(t.abs.slice(doc.root.replace(/\/$/, '').length + 1))}${t.suffix}`;

  // shortcut: workflow statuses are cached for this preview page; reload for a fresh status.
  const badgeRequests = new Map();
  const workflowBadge = /^https:\/\/[\w.-]+\/[\w.-]+\/[\w.-]+\/actions\/workflows\/[\w.-]+\.ya?ml\/badge\.svg(?:[?#]|$)/;
  const xmlText = (s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

  function prepareWorkflowBadge(img, root) {
    const src = img.getAttribute('src');
    if (!workflowBadge.test(src)) return;
    let url;
    try { url = new URL(src); } catch { return; }
    const badgeUrl = url.origin + url.pathname;
    if (!img.closest('a')) {
      const link = img.ownerDocument.createElement('a');
      link.href = badgeUrl.slice(0, -'/badge.svg'.length);
      link.dataset.external = '1';
      img.replaceWith(link);
      link.append(img);
    }
    img.addEventListener('error', async () => {
      const key = `${root}\0${src}`;
      if (!badgeRequests.has(key)) {
        const branch = url.searchParams.get('branch') || undefined;
        const event = url.searchParams.get('event') || undefined;
        badgeRequests.set(key, post('api/badge', { url: badgeUrl, branch, event })
          .then(async (r) => r.ok ? (await r.json()).status : null).catch(() => null));
      }
      const status = await badgeRequests.get(key);
      if (!img.isConnected) return;
      if (typeof status !== 'string' || !/^[a-z_]{1,32}$/.test(status)) {
        img.title = 'Workflow status unavailable through GitHub CLI';
        return;
      }
      const colors = { success: '#238636', failure: '#cf222e', timed_out: '#cf222e', in_progress: '#9a6700', queued: '#9a6700' };
      const text = status === 'success' ? 'passing' : status === 'failure' ? 'failing' : status.replaceAll('_', ' ');
      const label = img.alt || 'workflow';
      const left = 7 * label.length + 12, right = 7 * text.length + 12;
      const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${left + right}" height="20">`
        + `<path fill="#555" d="M0 0h${left}v20H0z"/><path fill="${colors[status] || '#656d76'}" d="M${left} 0h${right}v20H${left}z"/>`
        + `<g fill="#fff" font-family="monospace" font-size="11" text-anchor="middle">`
        + `<text x="${left / 2}" y="14">${xmlText(label)}</text><text x="${left + right / 2}" y="14">${text}</text></g></svg>`;
      img.alt = img.title = `${label}: ${text}`;
      img.src = `data:image/svg+xml,${encodeURIComponent(svg)}`;
    }, { once: true });
  }

  // Markdown links and raw HTML get the same treatment, on the inert fragment before it is shown.
  function fixup(frag, doc) {
    for (const a of frag.querySelectorAll('a[href]')) {
      const href = a.getAttribute('href');
      if (/^(https?:|mailto:)/i.test(href)) { a.dataset.external = '1'; continue; }
      const t = localTarget(href, doc);
      if (!t) continue;
      if (!under(doc.root, t.abs)) {
        a.classList.add('missing');
        a.title = 'outside the previewed folder';
        a.setAttribute('href', '#');
      } else if (/\.(md|markdown)$/i.test(t.abs)) {
        const hash = t.suffix.startsWith('#') ? t.suffix.slice(1) : '';
        a.dataset.path = t.abs;
        a.dataset.hash = hash;
        a.setAttribute('href', `#${hash}`);
      } else {
        a.setAttribute('href', filesUrl(doc, t));
        a.target = '_blank';
        a.rel = 'noopener';
      }
    }
    for (const el of frag.querySelectorAll('img[src], video[src], audio[src], source[src]')) {
      const t = localTarget(el.getAttribute('src'), doc);
      if (t && under(doc.root, t.abs)) el.setAttribute('src', filesUrl(doc, t));
      else if (el.tagName === 'IMG') prepareWorkflowBadge(el, doc.root);
    }
    for (const code of frag.querySelectorAll('pre > code')) {
      const pre = code.parentNode;
      const wrap = document.createElement('div');
      wrap.className = 'code';
      pre.replaceWith(wrap);
      const bar = document.createElement('div');
      bar.className = 'code-bar';
      bar.innerHTML = `<span class="code-lang">${CODE_ICON}<span></span></span>`
        + `<button class="copy" type="button" aria-label="Copy code" data-tooltip>${COPY_ICON}</button>`;
      bar.querySelector('.code-lang span').textContent = code.className.match(/(?:^|\s)language-(\S+)/)?.[1] || 'Text';
      wrap.append(bar, pre);
    }
    for (const fig of frag.querySelectorAll('figure.diagram')) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'expand';
      btn.textContent = 'Expand';
      btn.ariaLabel = 'Open diagram full size';
      btn.dataset.tooltip = '';
      fig.append(btn);
    }
    return applyWikilinks(frag, doc);
  }

  // ---- wikilinks: pending until the resolver answers ------------------------------------------------------

  const resolved = new Map(); // root + source path + destination -> {r, at, stale}
  const asking = new Set();
  const keyOf = (doc, dest) => `${doc.root}\0${doc.path}\0${dest}`;
  const needsAsk = (e) => !e || e.stale || ((e.r.missing || e.r.error) && Date.now() - e.at > 5000);

  function styleWikilink(a, r) {
    a.classList.remove('pending', 'missing', 'ambiguous');
    a.removeAttribute('title');
    delete a.dataset.path;
    if (!r || r.error) {
      a.classList.add('pending');
      if (r) a.title = `the resolver failed: ${r.error}`;
    } else if (r.path) {
      a.dataset.path = r.path;
      a.title = r.title || r.path;
    } else if (r.missing) {
      a.classList.add('missing');
      a.title = 'no such note';
    } else {
      a.classList.add('ambiguous');
      a.title = `ambiguous: ${(r.candidates || []).map((c) => c.title || c.path).join(', ')}`;
    }
  }

  // Styles every wikilink in `scope` from what is known; returns the destinations still to ask.
  function applyWikilinks(scope, doc) {
    const ask = new Set();
    for (const a of scope.querySelectorAll('a.wikilink[data-dest]')) {
      const dest = a.dataset.dest;
      const k = keyOf(doc, dest);
      const e = resolved.get(k);
      styleWikilink(a, e?.r);
      if (needsAsk(e) && !asking.has(k)) ask.add(dest);
    }
    return [...ask].map((dest) => ({ dest }));
  }

  async function resolveLinks(doc, links) {
    if (!links.length) return;
    const keys = links.map((l) => keyOf(doc, l.dest));
    keys.forEach((k) => asking.add(k));
    try {
      const r = await post('api/resolve', { from: doc.path, links });
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      const results = await r.json();
      keys.forEach((k, i) => resolved.set(k, { r: results[i] || { error: 'no answer' }, at: Date.now() }));
    } catch (err) {
      keys.forEach((k) => resolved.set(k, { r: { error: String(err.message || err) }, at: Date.now() }));
    } finally {
      keys.forEach((k) => asking.delete(k));
    }
    if (shown) applyWikilinks(main, shown);
  }

  // ---- showing a document -------------------------------------------------------------------------------

  function updateSlug(doc) {
    const slug = doc.title_hint.replace(/[^a-zA-Z0-9]+/g, '-').toLowerCase().replace(/^-|-$/g, '') || 'untitled';
    const path = previewPath + slug;
    if (location.pathname !== path) history.replaceState(history.state, '', path + location.search + location.hash);
  }

  function show(doc, { keepScroll = false, hash = '', recvAt = Date.now() } = {}) {
    const t0 = performance.now();
    const y = scrollY;
    const taskLine = keepScroll && shown?.path === doc.path && document.activeElement?.dataset.taskLine;
    const r = mdrender.render(doc.text, { titleHint: doc.title_hint });
    const tpl = document.createElement('template'); // inert: images do not load before they are rewritten
    tpl.innerHTML = r.html;
    // Keep formatting HTML, but never let a note embed another document or change the preview page.
    for (const el of tpl.content.querySelectorAll('script, iframe, frame, object, embed, meta, base, link, style, form')) el.remove();
    const ask = fixup(tpl.content, doc);
    if (content.contains(tipAnchor) || titleEl.contains(tipAnchor)) hideTooltip();
    const heading = r.headingId
      ? tpl.content.getElementById(r.headingId)
      : document.createElement('h1');
    if (!r.headingId) heading.textContent = r.title;
    heading.tabIndex = -1;
    titleEl.replaceChildren(heading);
    content.replaceChildren(tpl.content);
    if (taskLine) content.querySelector(`input[data-task-line="${CSS.escape(taskLine)}"]`)?.focus({ preventScroll: true });
    outlineLinks.innerHTML = r.nav;
    outlineBtn.hidden = !r.nav;
    layout();
    shown = { ...doc, title: r.title };
    document.title = r.title;
    updateSlug(doc);
    editBtn.hidden = !doc.path;
    if (editBtn.hidden && tipAnchor === editBtn) hideTooltip();
    metadataContent.innerHTML = r.frontmatter;
    if (r.frontmatter) {
      main.querySelector('.frontmatter-details')?.addEventListener('click', () => {
        hideTooltip();
        metadataDialog.showModal();
      });
    } else if (metadataDialog.open) {
      metadataDialog.close();
    }
    if (hash) scrollToId(hash);
    else scrollTo(0, keepScroll ? y : 0);
    if (query) refreshFind();
    const timing = { path: doc.path, recvAt, domMs: performance.now() - t0 };
    window.__timings.push(timing);
    drawFigures().then(() => { timing.diagramsMs = performance.now() - t0; });
    resolveLinks(doc, ask);
    spy();
    requestAnimationFrame(() => { timing.paintAt = Date.now(); });
  }

  new ResizeObserver(spy).observe(header);

  function scrollToId(hash) {
    let id = hash;
    try { id = decodeURIComponent(hash); } catch { /* use it as written */ }
    const target = document.getElementById(id);
    if (target === main || titleEl.contains(target)) {
      scrollTo(0, 0);
    } else {
      target?.scrollIntoView();
    }
  }

  // The cursor line picks the last block that starts at or above it.
  function follow(line) {
    if (!shown || !editor || shown.fromLink || shown.path !== editor.path) return;
    let best;
    let bestLine = -1;
    for (const el of main.querySelectorAll('[data-line]')) {
      const n = Number(el.dataset.line);
      if (n <= line && n >= bestLine) { best = el; bestLine = n; }
    }
    const top = best && !header.contains(best) ? best.getBoundingClientRect().top + scrollY - innerHeight / 3 : 0;
    scrollTo({ top, behavior: 'instant' });
  }

  async function fetchDoc(path) {
    const r = await fetch(`api/file?path=${encodeURIComponent(path)}`);
    if (!r.ok) throw new Error(await r.text());
    return {
      path, text: await r.text(), root: editor?.root ?? shown.root, fromLink: true,
      revision: r.headers.get('X-Markdown-Revision'),
      title_hint: path.slice(path.lastIndexOf('/') + 1).replace(/\.[^.]*$/, ''),
    };
  }

  async function openFile(path, hash, link) {
    const intent = ++navigation;
    let doc;
    try {
      doc = await fetchDoc(path);
    } catch (err) {
      if (intent === navigation && link?.isConnected) {
        link.classList.add('missing');
        link.title = `cannot open: ${err.message}`;
      }
      return;
    }
    if (intent !== navigation) return;
    const url = new URL(location.href);
    url.searchParams.set('note', path);
    url.hash = hash;
    history.pushState(null, '', url);
    show(doc, { hash: url.hash.slice(1) });
  }

  async function restoreLocation() {
    const intent = ++navigation;
    if (!editor) return;
    const url = new URL(location.href);
    const path = url.searchParams.get('note');
    const hash = url.hash.slice(1);
    if (shown && (shown.fromLink ? shown.path : null) === path) {
      updateSlug(shown);
      if (hash) scrollToId(hash);
      else scrollTo(0, 0);
    } else if (path) {
      try {
        const doc = await fetchDoc(path);
        if (intent === navigation) show(doc, { hash });
      } catch (err) {
        if (intent !== navigation) return;
        if (!shown) {
          history.replaceState(null, '', url.pathname);
          show(editor);
        }
        statusEl.textContent = err.message;
      }
    } else {
      show(editor, { hash });
    }
  }
  addEventListener('popstate', restoreLocation);

  // ---- outline: a landscape sidebar or a portrait popup ------------------------------------------------------

  const layoutStyle = getComputedStyle(main.parentElement);
  const sidebarMinWidth = config.maxWidth
    + 2 * (config.tocMaxWidth + parseFloat(layoutStyle.getPropertyValue('--document-gutter')));
  const roomy = matchMedia(`(min-width: ${Math.max(config.tocMinWidth, sidebarMinWidth)}px)`);
  const portrait = matchMedia('(orientation: portrait)');
  const outlinePrefs = config.outline;
  const outlineSaveError = 'Could not save outline preference';
  let outlineSave = Promise.resolve();
  new ResizeObserver(([entry]) => {
    html.style.setProperty('--outline-width', `${entry.borderBoxSize[0].inlineSize}px`);
    spy();
  }).observe(nav, { box: 'border-box' });
  function setOutline(open) {
    const popup = open && portrait.matches;
    main.inert = topBtn.inert = popup;
    const focused = document.activeElement;
    if ((!open && nav.contains(focused)) || (!popup && focused === outlineClose)) {
      if (!outlineBtn.hidden && outlineBtn.getBoundingClientRect().bottom > 0) outlineBtn.focus({ preventScroll: true });
      else if (scrollY > 0) {
        topBtn.hidden = false;
        topBtn.focus({ preventScroll: true });
      }
    }
    nav.hidden = !open;
    outlineBtn.setAttribute('aria-expanded', String(open));
    if (popup && !nav.contains(document.activeElement)) outlineClose.focus({ preventScroll: true });
  }
  function changeOutline(open) {
    if (nav.hidden === !open) return;
    setOutline(open);
    const layout = portrait.matches ? 'portrait' : 'landscape';
    outlinePrefs[layout] = open;
    outlineSave = outlineSave.then(async () => {
      if (!(await post('api/outline', { layout, open }, true)).ok) throw new Error(outlineSaveError);
      if (statusEl.textContent === outlineSaveError) statusEl.textContent = '';
    }).catch(() => { statusEl.textContent = outlineSaveError; });
  }
  function layout() {
    html.classList.toggle('portrait', portrait.matches);
    setOutline(!outlineBtn.hidden && (portrait.matches ? outlinePrefs.portrait ?? false : outlinePrefs.landscape ?? roomy.matches));
  }
  roomy.addEventListener('change', layout);
  portrait.addEventListener('change', layout);
  layout();
  outlineBtn.addEventListener('click', () => changeOutline(nav.hidden));
  outlineClose.addEventListener('click', () => changeOutline(false));
  nav.addEventListener('wheel', (e) => {
    if (e.ctrlKey || !e.deltaY || Math.abs(e.deltaX) > Math.abs(e.deltaY)) return;
    const { scrollTop, scrollHeight, clientHeight } = outlineLinks;
    const atEdge = e.deltaY < 0 ? scrollTop <= 0 : scrollTop >= scrollHeight - clientHeight - 1;
    // Gecko can send a new wheel gesture straight to the page at the outline edge.
    if (atEdge || !outlineLinks.contains(e.target)) e.preventDefault();
  }, { passive: false });

  // The section being read is the last h2 or h3 near the top of the viewport.
  let spyQueued = false;
  function spy() {
    if (spyQueued) return;
    spyQueued = true;
    requestAnimationFrame(() => {
      spyQueued = false;
      topBtn.hidden = scrollY <= 0;
      if (nav.hidden) return;
      let cur;
      for (const h of main.querySelectorAll('h2[id], h3[id]')) {
        if (h.getBoundingClientRect().top > 32) break;
        cur = h;
      }
      nav.querySelector('.current')?.classList.remove('current');
      const a = cur && outlineLinks.querySelector(`a[href="#${CSS.escape(cur.id)}"]`);
      const pinned = outlineLinks.querySelector('.l2.sticky');
      if (!a) {
        pinned?.classList.remove('sticky');
        if (!cur) outlineLinks.scrollTop = 0;
        return;
      }
      a.classList.add('current');

      const view = outlineLinks.getBoundingClientRect();
      const group = a.closest('.l2');
      const groupBox = group?.getBoundingClientRect();
      const pin = groupBox && groupBox.height > view.height ? group : null;
      if (pinned !== pin) {
        pinned?.classList.remove('sticky');
        pin?.classList.add('sticky');
      }

      const ar = a.getBoundingClientRect();
      let start = ar.top, end = ar.bottom;
      if (group) {
        const heading = group.firstElementChild;
        const height = heading.getBoundingClientRect().height;
        start = pin && a !== heading ? ar.top - height : groupBox.top;
        if (a === heading) end = start + height;
      }
      // If the whole span cannot fit, keep its top (the heading) in view.
      const dy = Math.min(start - view.top, Math.max(0, end - view.bottom));
      if (dy) outlineLinks.scrollTop += dy;
    });
  }
  addEventListener('scroll', spy, { passive: true });
  topBtn.addEventListener('click', () => {
    ++navigation;
    if (location.hash) history.pushState(null, '', location.pathname + location.search);
    scrollTo(0, 0);
    titleEl.firstElementChild?.focus({ preventScroll: true });
  });

  // ---- keyboard navigation -----------------------------------------------------------------------------------

  const findPanel = $('preview-find');
  const findForm = findPanel.querySelector('form');
  const findInput = findForm.querySelector('input');
  const findStatus = findPanel.querySelector('[role="status"]');
  let query = '';
  let matches = [];
  let matchIndex = -1;
  let findFrom = 0;
  let lastSection;
  let prefix = '';

  function findRanges() {
    const pattern = new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&').replace(/\s+/g, '\\s+'), 'giu');
    const ranges = [];
    let text = '', nodes = [];
    function flush() {
      let start = 0, end = 0;
      for (const match of text.matchAll(pattern)) {
        const from = match.index, to = from + match[0].length;
        while (nodes[start].offset + nodes[start].node.length <= from) start++;
        end = Math.max(start, end);
        while (nodes[end].offset + nodes[end].node.length < to) end++;
        const range = new Range();
        range.setStart(nodes[start].node, from - nodes[start].offset);
        range.setEnd(nodes[end].node, to - nodes[end].offset);
        ranges.push(range);
      }
      text = '';
      nodes = [];
    }
    // Keep phrases split by inline formatting together, but don't join separate blocks.
    function visit(el) {
      if (el.matches('button, svg, .code-bar')) return;
      const { display, visibility } = getComputedStyle(el);
      if (display === 'none' || visibility !== 'visible') return;
      const boundary = el.localName === 'br' || (!display.startsWith('inline') && display !== 'contents');
      if (boundary) flush();
      const children = el.matches('details:not([open])') ? [el.querySelector(':scope > summary')] : el.childNodes;
      for (const child of children) {
        if (child?.nodeType === Node.ELEMENT_NODE) visit(child);
        else if (child?.nodeType === Node.TEXT_NODE && child.length) {
          nodes.push({ node: child, offset: text.length });
          text += child.data;
        }
      }
      if (boundary) flush();
    }
    visit(titleEl);
    visit(content);
    return ranges;
  }

  function showMatch(index, reveal) {
    matchIndex = index;
    findStatus.textContent = query ? `${index + 1}/${matches.length}` : '';
    const range = matches[index];
    if (CSS.highlights) {
      if (range) {
        const active = new Highlight(range);
        active.priority = 1;
        CSS.highlights.set('preview-find-current', active);
      } else {
        CSS.highlights.delete('preview-find-current');
      }
    }
    if (range && reveal) {
      const rect = range.getBoundingClientRect();
      lastSection = null;
      scrollBy(0, rect.top + rect.height / 2 - innerHeight / 2);
    }
  }

  function refreshFind(reveal = false) {
    matches = query ? findRanges() : [];
    if (CSS.highlights) {
      if (matches.length) {
        const all = new Highlight();
        for (const range of matches) all.add(range);
        CSS.highlights.set('preview-find', all);
      } else {
        CSS.highlights.delete('preview-find');
      }
    }
    const offset = reveal ? findFrom - scrollY : 0;
    const first = matches.findIndex((r) => r.getBoundingClientRect().bottom > offset);
    showMatch(matches.length ? Math.max(0, first) : -1, reveal);
  }

  function jumpMatch(direction) {
    if (matches.length) showMatch((matchIndex + direction + matches.length) % matches.length, true);
  }

  function closeFind() {
    findInput.blur();
    findForm.hidden = true;
    findPanel.hidden = !query;
  }

  findInput.addEventListener('input', () => {
    query = findInput.value.trim();
    refreshFind(true);
  });
  findForm.addEventListener('submit', (e) => {
    e.preventDefault();
    if (!query || matches.length) closeFind();
  });
  content.addEventListener('toggle', (e) => {
    if (query && e.target.matches('details')) refreshFind();
  }, true);

  function jumpSection(direction) {
    const headings = [...main.querySelectorAll('.document-title h1[id], .document-content :is(h1, h2, h3, h4, h5, h6)')]
      .filter((h) => h.getClientRects().length);
    // Near the bottom, multiple headings can be closer than one viewport.
    const current = lastSection?.y === scrollY ? headings.indexOf(lastSection.heading) : -1;
    const heading = current >= 0 ? headings[current + direction] : direction > 0
      ? headings.find((h) => h.getBoundingClientRect().top > 17)
      : headings.findLast((h) => h.getBoundingClientRect().top < 15);
    if (!heading) return;
    scrollBy(0, heading.getBoundingClientRect().top - 16);
    lastSection = { heading, y: scrollY };
  }

  function navigationKey(e) {
    if (['Control', 'Shift', 'Alt', 'Meta'].includes(e.key)) return;
    const first = prefix;
    prefix = '';
    if (e.defaultPrevented || e.isComposing || e.altKey || e.metaKey || main.inert || metadataDialog.open
      || e.target.isContentEditable || e.target.closest('input, textarea, select')) return;
    if (e.ctrlKey) {
      if (e.key !== 'd' && e.key !== 'u') return;
      scrollBy(0, (e.key === 'd' ? 1 : -1) * innerHeight / 2);
    } else {
      switch (e.key) {
        case 'j': scrollBy(0, 24); break;
        case 'k': scrollBy(0, -24); break;
        case 'G': lastSection = null; scrollTo(0, html.scrollHeight); break;
        case 'n': jumpMatch(1); break;
        case 'N': jumpMatch(-1); break;
        case '/':
          findPanel.hidden = findForm.hidden = false;
          findFrom = scrollY;
          findInput.value = query;
          findInput.focus({ preventScroll: true });
          findInput.select();
          break;
        case 'g':
        case '[':
        case ']':
          if (e.repeat) return;
          if (first !== e.key) prefix = e.key;
          else if (e.key === 'g') { lastSection = null; scrollTo(0, 0); }
          else jumpSection(e.key === ']' ? 1 : -1);
          break;
        default: return;
      }
    }
    e.preventDefault();
  }

  document.addEventListener('pointerdown', () => { prefix = ''; });

  // ---- clicks -------------------------------------------------------------------------------------------------

  let candidates = null;
  const closeCandidates = () => { candidates?.remove(); candidates = null; };

  function showCandidates(a) {
    const list = resolved.get(keyOf(shown, a.dataset.dest))?.r.candidates || [];
    const box = document.createElement('div');
    box.className = 'candidates';
    for (const c of list) {
      const item = document.createElement('a');
      item.href = '#';
      item.dataset.path = c.path;
      item.dataset.hash = a.dataset.hash || '';
      item.textContent = c.title || c.path;
      item.title = c.path;
      box.append(item);
    }
    const r = a.getBoundingClientRect();
    box.style.left = `${r.left + scrollX}px`;
    box.style.top = `${r.bottom + scrollY + 4}px`;
    document.body.append(box);
    candidates = box;
  }

  // The browser clipboard first; Neovim's register when the browser refuses (a terminal-drawn one may).
  async function copyText(text) {
    try {
      await navigator.clipboard.writeText(text);
      return 'clipboard';
    } catch { /* refused or unavailable */ }
    try {
      return (await post('api/copy', { text })).ok ? 'neovim' : null;
    } catch { return null; }
  }

  async function copyClick(btn) {
    const code = btn.closest('.code')?.querySelector('pre > code');
    if (!code) return;
    const via = await copyText(code.textContent);
    btn.dataset.via = via || '';
    btn.ariaLabel = via ? 'Copied' : 'Copy failed';
    if (via) btn.innerHTML = CHECK_ICON;
    if (tipAnchor === btn) showTooltip(btn);
    setTimeout(() => {
      btn.ariaLabel = 'Copy code';
      btn.innerHTML = COPY_ICON;
      delete btn.dataset.via;
      if (tipAnchor === btn) showTooltip(btn);
    }, 1500);
  }

  let taskBusy = false;
  content.addEventListener('change', async (e) => {
    const input = e.target;
    if (!input.matches('input[type="checkbox"][data-task-line]')) return;
    const doc = shown;
    const checked = input.checked;
    const line = Number(input.dataset.taskLine);
    if (taskBusy || !doc?.revision || !Number.isSafeInteger(line) || line < 1) {
      input.checked = !checked;
      return;
    }
    taskBusy = true;
    try {
      const source = doc.text.split(/\r\n?|\n/, line)[line - 1];
      const r = await post('api/task', { path: doc.path, revision: doc.revision, line, source, checked });
      if (!r.ok) {
        const message = await r.text();
        if (r.status === 409 && doc.fromLink && shown === doc) {
          const fresh = await fetchDoc(doc.path).catch(() => null);
          if (fresh && shown === doc) show(fresh, { keepScroll: true });
        }
        throw new Error(message);
      }
      const { text, revision } = await r.json();
      if (shown === doc && doc.fromLink) show({ ...doc, text, revision }, { keepScroll: true });
      if (statusEl.textContent.startsWith('Checkbox: ')) statusEl.textContent = '';
    } catch (err) {
      input.checked = !checked;
      if (input.isConnected || shown?.path === doc.path) statusEl.textContent = `Checkbox: ${err.message}`;
    } finally {
      taskBusy = false;
    }
  });

  document.addEventListener('click', (e) => {
    const t = e.target;
    const copyBtn = t.closest('button.copy');
    if (copyBtn) return void copyClick(copyBtn);
    const expandBtn = t.closest('button.expand');
    if (expandBtn) return void expand(expandBtn.closest('figure'));
    if (!t.closest('.candidates')) closeCandidates();
    const a = t.closest('a');
    if (!a) return;
    if (a.dataset.external) {
      e.preventDefault();
      post('api/open', { url: a.href });
    } else if (a.classList.contains('ambiguous')) {
      e.preventDefault();
      showCandidates(a);
    } else if (a.dataset.path) {
      e.preventDefault();
      closeCandidates();
      openFile(a.dataset.path, a.dataset.hash || '', a);
    } else if (a.dataset.dest) {
      e.preventDefault(); // a wikilink that is pending or missing goes nowhere
    } else if (a.getAttribute('href')?.startsWith('#')) {
      if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || a.target) return;
      e.preventDefault();
      ++navigation;
      if (a.hash) {
        if (a.hash !== location.hash) history.pushState(null, '', a.hash);
        scrollToId(a.hash.slice(1));
      }
      if (portrait.matches && nav.contains(a)) changeOutline(false);
    }
  });

  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') hideTooltip();
    if (overlay) {
      if (overlay.keys(e)) e.preventDefault();
    } else if (e.key === 'Escape') {
      prefix = '';
      if ((query || !findForm.hidden) && !metadataDialog.open && !main.inert) {
        query = '';
        refreshFind();
        closeFind();
        e.preventDefault();
        return;
      }
      closeCandidates();
      if (portrait.matches && !metadataDialog.open) changeOutline(false);
    } else {
      navigationKey(e);
    }
  });

  // ---- header -----------------------------------------------------------------------------------------------

  metadataDialog.addEventListener('close', () => {
    if (metadataDialog.contains(tipAnchor)) hideTooltip();
    main.querySelector('.frontmatter-details')?.focus();
  });
  editBtn.addEventListener('click', async () => {
    if (!shown?.path) return;
    try {
      const response = await post('api/edit', { path: shown.path });
      if (!response.ok) throw new Error(await response.text());
      if (statusEl.textContent.startsWith('Open in Neovim: ')) statusEl.textContent = '';
    } catch (err) {
      statusEl.textContent = `Open in Neovim: ${err.message}`;
    }
  });

  const nextTheme = { dark: 'light', light: 'auto', auto: 'dark' };
  function setTheme(theme) {
    html.dataset.theme = theme;
    themeBtn.ariaLabel = `Theme: ${theme}. Switch to ${nextTheme[theme]}`;
    if (tipAnchor === themeBtn) showTooltip(themeBtn);
  }
  setTheme(Object.hasOwn(nextTheme, html.dataset.theme) ? html.dataset.theme : 'auto');
  let themeSave = Promise.resolve();
  themeBtn.addEventListener('click', () => {
    const wasDark = isDark();
    const theme = nextTheme[html.dataset.theme];
    setTheme(theme);
    if (isDark() !== wasDark) drawFigures();
    // Send selections in click order so the final choice wins even on rapid clicks.
    themeSave = themeSave.then(async () => {
      if (!(await post('api/theme', { theme })).ok) throw new Error('Could not save theme');
      if (statusEl.textContent === 'Could not save theme') statusEl.textContent = '';
    }).catch(() => { statusEl.textContent = 'Could not save theme'; });
  });

  // ---- events from Neovim ---------------------------------------------------------------------------------------

  const events = new EventSource('api/events'); // reconnects by itself and gets the current document again
  events.onopen = () => { if (!stopped) statusEl.textContent = ''; html.classList.remove('offline'); };
  events.onerror = () => { if (!stopped) { statusEl.textContent = 'Reconnecting...'; html.classList.add('offline'); } };
  events.addEventListener('doc', (e) => {
    const recvAt = Date.now();
    const doc = JSON.parse(e.data);
    const firstDoc = !editor;
    const sameBuffer = !firstDoc && editor.id === doc.id && editor.path === doc.path;
    editor = doc;
    if (sameBuffer && (shown?.fromLink || location.search)) return;
    if (!sameBuffer) cursorLine = null;
    if (!firstDoc && !sameBuffer) {
      ++navigation;
      if (location.search || location.hash) history.replaceState(null, '', location.pathname);
    }
    try {
      if (firstDoc && location.search) void restoreLocation();
      else show(doc, { keepScroll: sameBuffer, hash: firstDoc ? location.hash.slice(1) : '', recvAt });
    } catch (err) {
      console.error(err);
      statusEl.textContent = `Cannot render this document: ${err.message}`;
    }
  });
  events.addEventListener('activate', () => {
    ++navigation;
    if (!location.search) return;
    history.replaceState(null, '', location.pathname);
    show(editor);
  });
  events.addEventListener('cursor', (e) => {
    // On a deep link, the initial cursor replay must not jump away from the heading.
    const initialAnchor = cursorLine === null && location.hash;
    cursorLine = JSON.parse(e.data).line;
    if (!initialAnchor) follow(cursorLine);
  });
  // The resolver's answers are stale (a file was saved): ask again, showing the old answers meanwhile.
  events.addEventListener('forget', () => {
    for (const e of resolved.values()) e.stale = true;
    if (shown) resolveLinks(shown, applyWikilinks(main, shown));
  });
  events.addEventListener('close', () => {
    stopped = true;
    ++navigation;
    events.close();
    statusEl.textContent = 'Preview stopped';
    html.classList.add('stopped');
    try { window.close(); } catch { /* only windows a script opened can close */ }
  });
})();
