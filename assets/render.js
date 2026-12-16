// Markdown to HTML for the page: markdown-it plus the rules the previewer needs. Pure text in, strings
// out; whatever needs the DOM, the document path or the resolver happens in page.js afterwards.
(() => {
  const md = window.markdownit({
    html: true,
    linkify: true,
    highlight: (text, lang) => {
      const language = lang.toLowerCase();
      return window.hljs?.getLanguage(language)
        ? window.hljs.highlight(text, { language, ignoreIllegals: true }).value
        : '';
    },
  }).use(window.markdownitFootnote).use(window.markdownitEmoji, { shortcuts: {} });
  const esc = md.utils.escapeHtml;

  // GitHub-style slug, shared by heading ids and [[note#heading]] anchors.
  const slugify = (s) =>
    s.toLowerCase().trim().replace(/[^\p{L}\p{N}\s_-]/gu, '').replace(/\s/g, '-');

  // Heading ids and the h2/h3 outline.
  md.core.ruler.push('heading_ids', (state) => {
    const used = new Set();
    const t = state.tokens;
    for (let i = 0; i < t.length; i++) {
      if (t[i].type !== 'heading_open') continue;
      const label = t[i + 1].children
        .filter((c) => ['text', 'code_inline', 'wikilink', 'emoji'].includes(c.type))
        .map((c) => c.content)
        .join('');
      const base = slugify(label) || 'section';
      let slug = base;
      for (let n = 1; used.has(slug); n++) slug = `${base}-${n}`;
      used.add(slug);
      t[i].attrSet('id', slug);
      t[i].meta = label;
      const level = Number(t[i].tag.slice(1));
      if (level === 2 || level === 3) state.env.outline.push({ level, slug, label });
      if (level === 1 && state.env.h1 === undefined) {
        state.env.h1 = label;
        if (i === 0 && label && (!state.env.title || state.env.title === label)) state.env.headingId = slug;
      }
    }
  });

  // Primer Octicons link glyph (assets/vendor/OCTICONS-LICENSE).
  const headingIcon = '<svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><path d="m7.775 3.275 1.25-1.25a3.5 3.5 0 1 1 4.95 4.95l-2.5 2.5a3.5 3.5 0 0 1-4.95 0 .751.751 0 0 1 .018-1.042.751.751 0 0 1 1.042-.018 1.998 1.998 0 0 0 2.83 0l2.5-2.5a2.002 2.002 0 0 0-2.83-2.83l-1.25 1.25a.751.751 0 0 1-1.042-.018.751.751 0 0 1-.018-1.042Zm-4.69 9.64a1.998 1.998 0 0 0 2.83 0l1.25-1.25a.751.751 0 0 1 1.042.018.751.751 0 0 1 .018 1.042l-1.25 1.25a3.5 3.5 0 1 1-4.95-4.95l2.5-2.5a3.5 3.5 0 0 1 4.95 0 .751.751 0 0 1-.018 1.042.751.751 0 0 1-1.042.018 1.998 1.998 0 0 0-2.83 0l-2.5 2.5a1.998 1.998 0 0 0 0 2.83Z"/></svg>';
  md.renderer.rules.heading_open = (tokens, idx, opts, _env, self) => {
    const heading = tokens[idx];
    return self.renderToken(tokens, idx, opts)
      + `<a class="heading-link" href="#${encodeURIComponent(heading.attrGet('id'))}"`
      + ` aria-label="Link to ${esc(heading.meta || 'heading')}">${headingIcon}</a>`;
  };

  // GitHub alerts: a blockquote whose first line is [!NOTE], [!TIP], [!IMPORTANT], [!WARNING] or [!CAUTION].
  const ALERT = /^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*$/i;
  // Primer Octicons 16px glyphs (assets/vendor/OCTICONS-LICENSE).
  const alertIcon = {
    note: 'M0 8a8 8 0 1 1 16 0A8 8 0 0 1 0 8Zm8-6.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13ZM6.5 7.75A.75.75 0 0 1 7.25 7h1a.75.75 0 0 1 .75.75v2.75h.25a.75.75 0 0 1 0 1.5h-2a.75.75 0 0 1 0-1.5h.25v-2h-.25a.75.75 0 0 1-.75-.75ZM8 6a1 1 0 1 1 0-2 1 1 0 0 1 0 2Z',
    tip: 'M8 1.5c-2.363 0-4 1.69-4 3.75 0 .984.424 1.625.984 2.304l.214.253c.223.264.47.556.673.848.284.411.537.896.621 1.49a.75.75 0 0 1-1.484.211c-.04-.282-.163-.547-.37-.847a8.456 8.456 0 0 0-.542-.68c-.084-.1-.173-.205-.268-.32C3.201 7.75 2.5 6.766 2.5 5.25 2.5 2.31 4.863 0 8 0s5.5 2.31 5.5 5.25c0 1.516-.701 2.5-1.328 3.259-.095.115-.184.22-.268.319-.207.245-.383.453-.541.681-.208.3-.33.565-.37.847a.751.751 0 0 1-1.485-.212c.084-.593.337-1.078.621-1.489.203-.292.45-.584.673-.848.075-.088.147-.173.213-.253.561-.679.985-1.32.985-2.304 0-2.06-1.637-3.75-4-3.75ZM5.75 12h4.5a.75.75 0 0 1 0 1.5h-4.5a.75.75 0 0 1 0-1.5ZM6 15.25a.75.75 0 0 1 .75-.75h2.5a.75.75 0 0 1 0 1.5h-2.5a.75.75 0 0 1-.75-.75Z',
    important: 'M0 1.75C0 .784.784 0 1.75 0h12.5C15.216 0 16 .784 16 1.75v9.5A1.75 1.75 0 0 1 14.25 13H8.06l-2.573 2.573A1.458 1.458 0 0 1 3 14.543V13H1.75A1.75 1.75 0 0 1 0 11.25Zm1.75-.25a.25.25 0 0 0-.25.25v9.5c0 .138.112.25.25.25h2a.75.75 0 0 1 .75.75v2.19l2.72-2.72a.749.749 0 0 1 .53-.22h6.5a.25.25 0 0 0 .25-.25v-9.5a.25.25 0 0 0-.25-.25Zm7 2.25v2.5a.75.75 0 0 1-1.5 0v-2.5a.75.75 0 0 1 1.5 0ZM9 9a1 1 0 1 1-2 0 1 1 0 0 1 2 0Z',
    warning: 'M6.457 1.047c.659-1.234 2.427-1.234 3.086 0l6.082 11.378A1.75 1.75 0 0 1 14.082 15H1.918a1.75 1.75 0 0 1-1.543-2.575Zm1.763.707a.25.25 0 0 0-.44 0L1.698 13.132a.25.25 0 0 0 .22.368h12.164a.25.25 0 0 0 .22-.368Zm.53 3.996v2.5a.75.75 0 0 1-1.5 0v-2.5a.75.75 0 0 1 1.5 0ZM9 11a1 1 0 1 1-2 0 1 1 0 0 1 2 0Z',
    caution: 'M4.47.22A.749.749 0 0 1 5 0h6c.199 0 .389.079.53.22l4.25 4.25c.141.14.22.331.22.53v6a.749.749 0 0 1-.22.53l-4.25 4.25A.749.749 0 0 1 11 16H5a.749.749 0 0 1-.53-.22L.22 11.53A.749.749 0 0 1 0 11V5c0-.199.079-.389.22-.53Zm.84 1.28L1.5 5.31v5.38l3.81 3.81h5.38l3.81-3.81V5.31L10.69 1.5ZM8 4a.75.75 0 0 1 .75.75v3.5a.75.75 0 0 1-1.5 0v-3.5A.75.75 0 0 1 8 4Zm0 8a1 1 0 1 1 0-2 1 1 0 0 1 0 2Z',
  };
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
      const icon = `<svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><path d="${alertIcon[kind]}"/></svg>`;
      title.content = `<p class="callout-title">${icon}${kind[0].toUpperCase()}${kind.slice(1)}</p>\n`;
      t.splice(i + 1, 0, title);
    }
  });

  // "- [ ] item" / "- [x] item" (any list marker) become source-mapped checkboxes.
  md.core.ruler.push('task_lists', (state) => {
    const t = state.tokens;
    for (let i = 0; i + 2 < t.length; i++) {
      if (t[i].type !== 'list_item_open' || t[i + 2].type !== 'inline') continue;
      const inline = t[i + 2];
      const first = inline.children[0];
      const m = first?.type === 'text' && /^\[([ xX])\]\s+/.exec(first.content);
      if (!m) continue;
      if (!inline.map || !/^\[[ xX]\]\s+/.test(inline.content)) continue;
      first.content = first.content.slice(m[0].length);
      const box = new state.Token('html_inline', '', 0);
      box.content = `<input type="checkbox" data-task-line="${inline.map[0] + 1}"`
        + ` aria-label="${esc(inline.content.slice(m[0].length).trim())}"${m[1] === ' ' ? '' : ' checked'}> `;
      inline.children.unshift(box);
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

  md.renderer.rules.wikilink = (tokens, idx) => {
    const tok = tokens[idx];
    const { dest, anchor } = tok.meta;
    const hash = slugify(anchor);
    const label = esc(tok.content);
    if (!dest) return `<a class="wikilink" href="#${esc(hash)}">${label}</a>`;
    return `<a class="wikilink pending" href="#${esc(hash)}" data-dest="${esc(dest)}" data-hash="${esc(hash)}">${label}</a>`;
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
  const nonempty = (v) => typeof v === 'string' && v.trim() !== '';
  const calendar = '<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" aria-hidden="true">'
    + '<rect x="2" y="3.5" width="12" height="11" rx="1.5"/><path d="M5 2v3M11 2v3M2 7h12"/></svg>';
  const metadataButton = '<button class="frontmatter-details" type="button" aria-haspopup="dialog" aria-controls="metadata-dialog" aria-label="View all front matter" data-tooltip>'
    + '<svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" aria-hidden="true">'
    + '<rect x="2" y="3" width="12" height="10" rx="1.5"/><path d="M2 7h12M6 3v10"/></svg></button>';

  function metadataTable(meta, source) {
    if (!source) return '';
    if (!meta) return `<p>Front matter is not a valid YAML mapping.</p><pre>${esc(source)}</pre>`;
    const rows = Object.entries(meta).map(([key, value]) => {
      const text = typeof value === 'string' && value !== '' ? value : window.jsyaml.dump(value).trimEnd();
      return `<tr><th scope="row">${esc(key)}</th><td>${esc(text)}</td></tr>`;
    }).join('');
    return rows ? '<table><thead><tr><th scope="col">Field</th><th scope="col">Value</th></tr></thead>'
      + `<tbody>${rows}</tbody></table>` : '<p>No fields.</p>';
  }

  // Front matter is replaced by as many blank lines, so token line numbers stay buffer lines.
  const FRONT = /^---\r?\n((?:[^\n]*\n)*?)---[ \t]*(?:\r?\n|$)/;

  /**
   * @returns {{title: string, html: string, nav: string, frontmatter: string}}
   */
  function render(text, { titleHint = 'untitled' } = {}) {
    let meta;
    const fm = FRONT.exec(text);
    const source = fm?.[1].trim();
    if (fm) {
      try {
        const v = window.jsyaml.load(fm[1]);
        if (v && Object.getPrototypeOf(v) === Object.prototype) meta = v;
      } catch { /* Leave unparseable front matter available in the dialog. */ }
      text = '\n'.repeat(fm[0].split('\n').length - 1) + text.slice(fm[0].length);
    }
    const env = { outline: [], title: String(meta?.title || '') };
    const html = md.render(text, env);

    const title = String(env.title || env.h1 || titleHint);
    const rawTags = Array.isArray(meta?.tags) ? meta.tags : [meta?.tags];
    const tags = rawTags.filter(nonempty).map((tag) => `<li>${esc(tag)}</li>`).join('');
    const created = meta?.created_at instanceof Date ? meta.created_at.toISOString() : meta?.created_at;
    const date = nonempty(created) && (DATE.test(created)
      ? `<time datetime="${esc(created)}">${esc(created.slice(0, 10))}</time>`
      : esc(created));
    const summary = (date ? `<span class="frontmatter-created" role="group" aria-label="Created" title="Created">${calendar}${date}</span>` : '')
      + (tags ? `<ul class="frontmatter-tags" role="list" aria-label="Tags">${tags}</ul>` : '');
    const line = source ? `<div class="frontmatter" data-line="1">${summary}${metadataButton}</div>` : '';

    let nav = `<ul><li class="l1"><a href="#document:top">${esc(title)}</a></li>`;
    const outlineLink = (h) => `<a href="#${esc(h.slug)}">${esc(h.label)}</a>`;
    const subheading = (h) => `<li class="l3">${outlineLink(h)}</li>`;
    for (let i = 0; i < env.outline.length;) {
      const h = env.outline[i++];
      if (h.level === 3) {
        nav += subheading(h);
        continue;
      }
      nav += `<li class="l2">${outlineLink(h)}`;
      if (env.outline[i]?.level === 3) {
        nav += '<ul>';
        while (env.outline[i]?.level === 3) nav += subheading(env.outline[i++]);
        nav += '</ul>';
      }
      nav += '</li>';
    }
    nav += '</ul>';
    return { title, headingId: env.headingId, html: line + html, nav, frontmatter: metadataTable(meta, source) };
  }

  window.mdrender = { render, slugify };
})();
