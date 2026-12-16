// Markdown to HTML for the page: markdown-it plus the rules the previewer needs. Pure text in, strings
// out; whatever needs the DOM, the document path or the resolver happens in page.js afterwards.
(() => {
  const md = window.markdownit({ html: true, linkify: true }).use(window.markdownitFootnote);
  const esc = md.utils.escapeHtml;

  // GitHub-style slug, shared by heading ids and [[note#heading]] anchors.
  const slugify = (s) =>
    s.toLowerCase().trim().replace(/[^\p{L}\p{N}\s_-]/gu, '').replace(/\s/g, '-');

  // Heading ids and the h2/h3 outline.
  md.core.ruler.push('heading_ids', (state) => {
    const used = new Map();
    const t = state.tokens;
    for (let i = 0; i < t.length; i++) {
      if (t[i].type !== 'heading_open') continue;
      const label = t[i + 1].children
        .filter((c) => ['text', 'code_inline', 'wikilink'].includes(c.type))
        .map((c) => c.content)
        .join('');
      let slug = slugify(label);
      const n = used.get(slug) || 0;
      used.set(slug, n + 1);
      if (n) slug = `${slug}-${n}`;
      t[i].attrSet('id', slug);
      const level = Number(t[i].tag.slice(1));
      if (level === 2 || level === 3) state.env.outline.push({ level, slug, label });
      if (level === 1 && state.env.h1 === undefined) state.env.h1 = label;
    }
  });

  // GitHub alerts: a blockquote whose first line is [!NOTE], [!TIP], [!IMPORTANT], [!WARNING] or [!CAUTION].
  const ALERT = /^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*$/i;
  md.core.ruler.push('callouts', (state) => {
    const t = state.tokens;
    for (let i = 0; i + 2 < t.length; i++) {
      if (t[i].type !== 'blockquote_open' || t[i + 1].type !== 'paragraph_open' || t[i + 2].type !== 'inline') continue;
      const kids = t[i + 2].children;
      const m = kids[0]?.type === 'text' && ALERT.exec(kids[0].content);
      if (!m) continue;
      const kind = m[1].toLowerCase();
      t[i].attrJoin('class', `callout callout-${kind}`);
      kids.shift();
      if (kids[0]?.type === 'softbreak') kids.shift();
      if (!kids.length) t.splice(i + 1, 3); // the paragraph held nothing but the marker
      const title = new state.Token('html_block', '', 0);
      title.content = `<p class="callout-title">${kind[0].toUpperCase()}${kind.slice(1)}</p>\n`;
      t.splice(i + 1, 0, title);
    }
  });

  // "- [ ] item" / "- [x] item" (any list marker) become disabled checkboxes.
  md.core.ruler.push('task_lists', (state) => {
    const t = state.tokens;
    for (let i = 0; i + 2 < t.length; i++) {
      if (t[i].type !== 'list_item_open' || t[i + 2].type !== 'inline') continue;
      const first = t[i + 2].children[0];
      const m = first?.type === 'text' && /^\[([ xX])\]\s+/.exec(first.content);
      if (!m) continue;
      first.content = first.content.slice(m[0].length);
      const box = new state.Token('html_inline', '', 0);
      box.content = `<input type="checkbox" disabled${m[1] === ' ' ? '' : ' checked'}> `;
      t[i + 2].children.unshift(box);
      t[i].attrJoin('class', 'task');
    }
  });

  // data-line (1-based buffer line) on block tokens, so the page can follow the editor cursor.
  const LINE_TOKENS = new Set(['paragraph_open', 'heading_open', 'list_item_open', 'table_open',
    'fence', 'code_block', 'blockquote_open']);
  md.core.ruler.push('data_lines', (state) => {
    for (const tok of state.tokens) {
      if (tok.map && LINE_TOKENS.has(tok.type)) tok.attrSet('data-line', String(tok.map[0] + 1));
    }
  });

  // [[dest]], [[dest|alias]], [[dest#heading]]; the resolver decides how the link ends up looking.
  md.inline.ruler.before('link', 'wikilink', (state, silent) => {
    const s = state.src;
    const pos = state.pos;
    if (s.charCodeAt(pos) !== 0x5b || s.charCodeAt(pos + 1) !== 0x5b) return false;
    const end = s.indexOf(']]', pos + 2);
    if (end < 0) return false;
    const inner = s.slice(pos + 2, end);
    if (!inner || /[\n\[\]]/.test(inner)) return false;
    if (!silent) {
      const [target, alias] = inner.split('|').map((x) => x.trim());
      const hashAt = target.indexOf('#');
      const tok = state.push('wikilink', '', 0);
      tok.content = alias || target;
      tok.meta = {
        dest: hashAt < 0 ? target : target.slice(0, hashAt).trim(),
        anchor: hashAt < 0 ? '' : target.slice(hashAt + 1).trim(),
      };
    }
    state.pos = end + 2;
    return true;
  });

  md.renderer.rules.wikilink = (tokens, idx, _o, env) => {
    const tok = tokens[idx];
    const { dest, anchor } = tok.meta;
    const hash = slugify(anchor);
    const label = esc(tok.content);
    if (!dest) return `<a class="wikilink" href="#${esc(hash)}">${label}</a>`;
    if (!env.wikilinks.some((l) => l.dest === dest)) env.wikilinks.push({ dest, ...(anchor && { anchor }) });
    return `<a class="wikilink pending" href="#${esc(hash)}" data-dest="${esc(dest)}" data-hash="${esc(hash)}"${anchor ? ` data-anchor="${esc(anchor)}"` : ''}>${label}</a>`;
  };

  // Diagrams are drawn by the page (mermaid in an iframe); here they are only marked.
  const fence = md.renderer.rules.fence;
  md.renderer.rules.fence = (tokens, idx, o, env, self) => {
    const tok = tokens[idx];
    if (tok.info.trim().split(/\s+/)[0] !== 'mermaid') return fence(tokens, idx, o, env, self);
    return `<figure class="diagram"${self.renderAttrs(tok)} data-mermaid="${esc(tok.content)}"`
      + ` title="Click to toggle fit-to-width"><div class="diagram-scroll"></div></figure>\n`;
  };
  md.renderer.rules.table_open = (tokens, idx, o, env, self) =>
    `<div class="table-scroll"${self.renderAttrs(tokens[idx])}><table>\n`;
  md.renderer.rules.table_close = () => '</table></div>\n';

  const DATE = /^\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2})?(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)?$/;
  function metaValue(v) {
    if (Array.isArray(v)) return v.map((x) => `<span class="tag">${esc(String(x))}</span>`).join(' ');
    if (v instanceof Date) v = v.toISOString();
    if (typeof v === 'string' && DATE.test(v)) return `<time datetime="${esc(v)}">${esc(v.slice(0, 10))}</time>`;
    if (v && typeof v === 'object') return `<code>${esc(JSON.stringify(v))}</code>`;
    return esc(String(v));
  }

  // Front matter is replaced by as many blank lines, so token line numbers stay buffer lines.
  const FRONT = /^---\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/;

  /**
   * @returns {{title: string, html: string, nav: string, outline: object[], wikilinks: {dest: string, anchor?: string}[]}}
   */
  function render(text, { titleHint = 'untitled' } = {}) {
    let meta = {};
    const fm = FRONT.exec(text);
    if (fm) {
      try {
        const v = window.jsyaml.load(fm[1]);
        if (v && typeof v === 'object' && !Array.isArray(v)) meta = v;
      } catch (e) {
        meta = { 'front matter error': e.message.split('\n')[0] };
      }
      text = '\n'.repeat(fm[0].split('\n').length - 1) + text.slice(fm[0].length);
    }
    const env = { outline: [], wikilinks: [] };
    let html = md.render(text, env);

    const title = String(meta.title || env.h1 || titleHint);
    const rows = Object.entries(meta)
      .filter(([k]) => k !== 'title')
      .map(([k, v]) => `<dt>${esc(k)}</dt><dd>${metaValue(v)}</dd>`)
      .join('');
    const card = rows ? `<dl class="frontmatter" data-line="1">${rows}</dl>` : '';
    if (/<\/h1>/.test(html)) html = html.replace(/<\/h1>/, `</h1>\n${card}`);
    else html = `<h1 data-line="1">${esc(title)}</h1>\n${card}${html}`;

    const nav = '<ul>' + env.outline
      .map((h) => `<li class="l${h.level}"><a href="#${esc(h.slug)}">${esc(h.label)}</a></li>`)
      .join('') + '</ul>';
    return { title, html, nav, outline: env.outline, wikilinks: env.wikilinks };
  }

  window.mdrender = { render, slugify };
})();
