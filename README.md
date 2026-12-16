# markdown-browser.nvim

[![Tests](https://github.com/caenrique/markdown-browser.nvim/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/caenrique/markdown-browser.nvim/actions/workflows/tests.yml)

Preview any Markdown buffer in a browser, live, with wikilinks resolved by a function you give it.

- Updates from the **unsaved buffer** while you type and scrolls to your cursor.
- Opens where you want: a Rex split or tab, the system browser, a command, or a Lua function.
- Compact metadata, responsive outline, highlighted code with language labels and copy buttons, Mermaid diagrams
  with an expand overlay (zoom, pan), GitHub callouts, footnotes, tables, task lists, light and dark themes.
- Follows links: anchors, relative Markdown files (Back and Forward work), local files, external URLs.
- `[[wikilinks]]` resolve through `resolve = function(links, ctx, done)`; the default looks for `<dest>.md`.
- Nothing to install besides the plugin: the server runs inside Neovim (`vim.uv`), the page renders in the browser
  with vendored markdown-it, Highlight.js and Mermaid. No CDN, no Node, no build step.

Requires Neovim 0.10 or later and a browser. The default opens the system browser. The optional
Rex openers need Rex and `terminal-browser`.

## Install

```lua
-- lazy.nvim
{
  "caenrique/markdown-browser.nvim",
  cmd = "MarkdownBrowser",
  opts = {}, -- see Setup
}
```

Any plugin manager works: the plugin is `lua/`, `plugin/` and `assets/` (about 6 MB, mostly mermaid).

## Quick start

```vim
:MarkdownBrowser            " start the server, show this buffer, open the page
:MarkdownBrowser open rex_tab " open this preview in a Rex tab instead
:MarkdownBrowser follow off " keep the page on this document while you switch buffers
:MarkdownBrowser stop       " close the page, stop the server
```

## Setup

`setup()` is optional; these are the defaults.

```lua
require("markdown-browser").setup({
  open = "system",     -- "system" | "rex_split" | "rex_tab" | { "cmd", "{url}" } | "cmd {url}" | function(url, ctx) return handle end
  follow = true,       -- show the current Markdown buffer; false keeps the page on its document
  resolve = nil,       -- function(links, ctx, done); nil = the default resolver
  filetypes = { "markdown" },
  debounce_ms = 50,    -- wait this long after the last edit before re-rendering
  theme = "auto",      -- "auto" (follow the browser) | "light" | "dark"
  max_width = 900,     -- maximum Markdown content width in CSS px, excluding padding
  toc = { min_width = 1000, max_width = 160 }, -- CSS px: auto-open threshold and outline width cap
  host = "127.0.0.1",
  port = 0,            -- 0 = OS-assigned
})
```

## Commands

| Command | Lua | Does |
|---|---|---|
| `:MarkdownBrowser` | `require("markdown-browser").open()` | Preview the current buffer using the configured opener. |
| `:MarkdownBrowser open system\|rex_split\|rex_tab` | `.open("rex_tab")` | Choose an opener for this call without changing setup. |
| `:MarkdownBrowser stop` | `.stop()` | Close the opener's handle, tell every page to close, stop the server. Also runs on `VimLeavePre`. |
| `:MarkdownBrowser follow on\|off\|toggle` | `.follow(bool?)` | Set follow mode; no argument toggles. Before the server runs it sets the starting value. |
| `:MarkdownBrowser url` | `.url()` | Print the editor document's preview URL (it contains a random token). |

The preview opens at `http://markdown-preview.localhost:PORT/TOKEN/note-taking`. The last segment is a
slug made from the displayed file's name and updates when you follow a link or change buffers.

### Follow mode

- **On**: entering a Markdown buffer (`filetypes`) shows it. Turning follow on shows the current buffer.
- **Off**: the page stays on its document. Edits to *that* document's buffer still update it live.
- The page header has a **Follow** toggle that shows the state and flips it.
- Clicking a link in the page shows the target; the **next** `BufEnter` (with follow on) or the next edit of the
  shown buffer takes the page back to the editor's document. Back and Forward walk the links.

## Openers

`open` decides how the page is shown:

| Value | Does |
|---|---|
| `"rex_split"` | `rex split -b $REX_BLOCK --split=right --focus=false --label markdown-browser --json -- terminal-browser open URL` |
| `"rex_tab"` | `rex window new markdown-browser --focus=false --json -- terminal-browser open URL` |
| `"system"` | `vim.ui.open(url)` |
| `{ "cmd", "{url}" }` or `"cmd {url}"` | A command run with `vim.system`. A list gets `{url}` replaced in every item; a string runs through `'shell'` with the URL quoted. |
| `function(url, ctx)` | Anything else. `ctx = { buf = BUFNR, path = PATH? }`. |

Without `REX_BLOCK` (not inside Rex) the Rex presets warn and fall back to `system`.
Changing the opener stops the existing preview before opening the new one. Repeating the same opener
reuses its preview when available. A plain `:MarkdownBrowser` always chooses the configured opener.
The plugin can close a Rex preview it opened, but an ordinary browser tab may stay open with “Preview stopped”.

### Handles

An opener function returns a **handle** or `nil`. Every field is optional:

| Field | Used for |
|---|---|
| `alive(): boolean` | Is the page still showing? Asked when nothing else says so (see the reuse rule). |
| `focus()` | Called when `:MarkdownBrowser` reuses the page. |
| `close()` | Called on `:MarkdownBrowser stop`, on `VimLeavePre`, and before the handle is replaced. |

Built in: `rex_split` and `rex_tab` return `alive` = `rex block ls --json` lists the pane, `focus` = `rex focus PANE`,
`close` = `rex block close PANE`. A template keeps its `vim.system` object: `alive` = the process is still
running, `close` = `SIGTERM` if it is, no `focus`. `system` has no handle.

### The reuse rule

On every `:MarkdownBrowser`, the page is **reused** (the document is published, `focus` is called when present) if
any of these holds, checked in this order; otherwise `open` runs again and replaces the handle:

1. a page is connected to the event stream, or
2. the last open was less than 5 s ago (the page has not connected yet), or
3. `handle.alive()` returns true.

On stop, every connected page receives a `close` event; it shows "Preview stopped" and tries `window.close()`.

## The page

- **Header**: the leading `#` heading serves as the title when it agrees with the front matter title (or none is set).
  The title row scrolls with the document, with the edit, theme, and outline buttons on its right.
  An up-arrow button appears at the bottom right after scrolling and returns to the top.
  **Open in Neovim** edits the file currently in the preview
  and focuses the originating pane in Rex. Buttons show tooltips on hover or keyboard focus. The theme button cycles
  Dark, Light, and Auto; `theme` sets the default before a choice is saved. To change buffer following, use `:MarkdownBrowser follow`.
- **Outline**: lists h2 and h3 headings, not the document title. Semibold h2 entries have more contrast than the smaller h3 entries.
  Extra space above each h2 groups its subheadings, with all labels aligned to the same left edge.
  The outline scrolls independently without showing a scrollbar; reaching its edge doesn't scroll the document.
  An h2 gets a padded, subtle background when it or one of its h3s is current. Only the current section is underlined.
  The outline keeps the highlighted h2 in view, pinning it at the top while reading a group too tall to fit.
  In landscape panes it is a left sidebar aligned with the document title. The document shifts or narrows only if the open sidebar needs the space.
  The sidebar opens by default if the pane is at least `toc.min_width` px wide and has room beside the centered document.
  In portrait panes the outline button opens a left-side popup below the visible title without resizing the document.
  Visibility is remembered separately for landscape and portrait when you reopen the preview.
  Set `toc.max_width` to change the outline's 160 px cap. It can still shrink to fit the pane.
  `max_width` controls the separate 900 px cap for the Markdown body.
- **README style** follows [GitHub Markdown](https://github.com/sindresorhus/github-markdown-css):
  typography, heading and list spacing, tables, code surfaces, and alert icons and colors.
- **Code blocks** show the fence language and highlight supported languages offline. Untagged or unsupported
  blocks stay plain. The GitHub copy icon copies the original code via `navigator.clipboard`, falling back to
  Neovim's `+` register through the server.
- **Mermaid** diagrams are drawn at natural size in an isolated iframe to preserve label spacing, then scaled
  down to fit the preview width. **Expand** opens the zoomable overlay: wheel or pinch zooms around the pointer,
  drag pans, `+` `-` `0` (fit) and the buttons work, and `Esc` closes. Invalid diagrams show Mermaid's error.
- **Front matter**: `title` names the page; a calendar date (`created_at`) and tag pills share one muted line above the body.
  The button at the right end of the line opens a table of all fields.
- GitHub-flavoured Markdown: emoji shortcodes such as `:smile:`, tables, task lists, strikethrough, autolinks, footnotes, GitHub-style heading ids,
  and alerts: `> [!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`.
- **Task lists**: click or press Space on a checkbox to check or uncheck it in the document's Neovim buffer.
  Linked documents are loaded into a buffer without changing the current window. Save in Neovim to write the change to disk.
  A click from an older snapshot is rejected instead of editing a task that moved.
- **Links**: Markdown headings show a link icon on hover or keyboard focus. Clicking it adds `#anchor` to the URL
  and scrolls to the heading. Relative Markdown links (also in raw HTML) open in the page; other local files open
  in a new browser tab and images show inline; `http`, `https` and `mailto` go to `vim.ui.open`.
  `/path` is relative to the root, as on GitHub. Links outside the root are marked.
  Background edits to the same Neovim buffer don't interrupt a linked preview. Switching buffers in follow mode
  or opening `:MarkdownBrowser` again returns to the editor's document.
- **Actions badges**: clicking a badge opens its workflow in GitHub unless the Markdown already links it elsewhere.
  If a badge image fails to load, the preview can render its status via `gh` for the checked-out GitHub repository.
  Sign in with `gh auth login --hostname HOST` for private repos. Reopen the preview to refresh badge statuses.
- **Themes**: `auto` follows `prefers-color-scheme`; mermaid follows the theme.
- If the connection drops the header says "Reconnecting..." and the page gets the current document again on
  reconnect.

The **root** of a document is its git root (`.git` found upwards), else its directory; an unnamed buffer uses
the working directory.

## Wikilinks and the resolver

`[[dest]]`, `[[dest|alias]]` and `[[dest#heading]]` are drawn **pending** until the resolver answers; rendering never
waits. Resolved links open the target in the page (with the heading as anchor), `missing` ones are marked, and
**ambiguous** ones open a small list of candidates.

```lua
---@param links { dest: string }[]                   -- "Note taking", "projects/x/t04", "../a"
---@param ctx { from?: string, root: string }        -- absolute path of the document (nil if unnamed), its root
---@param done fun(results: table[])                 -- same order as links; call once, from any context
resolve = function(links, ctx, done)
  done(vim.tbl_map(function(link)
    -- one of:
    return { path = "/abs/file.md", title = "Optional title" }  -- resolved
    -- return { missing = true }
    -- return { candidates = { { path = "/abs/a.md", title = "A" }, { path = "/abs/b.md" } } }
    -- return { error = "why" }   -- fails this one link: it stays pending, the text is its tooltip
  end, links))
end
```

The browser handles heading fragments; the resolver only finds the destination file. The plugin batches unresolved
destinations and caches an answer by root, source file, and destination until a `BufWritePost` under that root
(the page is told to ask again). Missing and error answers expire after 5 s. A resolver that errors or
takes more than 2 s leaves its links pending with the error in a tooltip. Paths a resolver returns may be opened
from the page even outside the root.

**Default resolver** (`resolve = nil`): `<dir>/<dest>.md`, then `<root>/<dest>.md`, then (when `dest` already ends
in `.md`) `<dir>/<dest>` and `<root>/<dest>`. It ignores matches outside the root, including symlinks.

### Example: the notes CLI

`notes resolve --json -- REF...` takes several references per call (one reference prints the note object; two or
more print an array in argument order, each element the note object or `{"ref", "error": {"code", "message",
"details"?: {"candidates"}}}`).

```lua
local function to_result(item)
  local err = item.error
  if not err then return { path = item.path, title = item.title } end
  if err.code == "not_found" then return { missing = true } end
  if err.code == "ambiguous" then return { candidates = (err.details or {}).candidates or {} } end
  return { error = err.message or err.code }
end

require("markdown-browser").setup({
  resolve = function(links, ctx, done)
    local refs = vim.tbl_map(function(l) return l.dest end, links)
    vim.system(vim.list_extend({ "notes", "resolve", "--json", "--" }, refs), { text = true }, function(res)
      local ok, decoded = pcall(vim.json.decode, res.stdout or "")
      if not ok then -- a single failed reference exits non-zero with the error object on stderr
        ok, decoded = pcall(vim.json.decode, (res.stderr or ""):match("[^\n]+$") or "")
      end
      if not ok or type(decoded) ~= "table" then
        local err = "notes resolve failed: " .. vim.trim(res.stderr or "")
        return done(vim.tbl_map(function() return { error = err } end, refs))
      end
      if #refs == 1 then decoded = { decoded } end
      done(vim.tbl_map(to_result, decoded))
    end)
  end,
})
```

## Security

- The server only listens on `127.0.0.1`, on an OS-assigned port by default. Every path starts with a random
  128-bit token, which is not sent as a referrer. A wrong token or `Host` header is a plain 404.
- `/files/REL` and `api/file` serve only files whose **real path** (after symlinks) is under the shown document's
  root or was returned by a resolver; `api/file` serves Markdown only, from the loaded buffer when there is one.
  HTML, JS and CSS are served as plain text, SVG with a sandboxing policy.
- Notes may contain formatting HTML. The preview removes embeds, forms, scripts and document metadata.
  Content Security Policy blocks inline scripts and handlers. Only the plugin creates the Mermaid frame.
- `api/open` passes only `http(s)` and `mailto` URLs to `vim.ui.open`.

## HTTP reference

Every path starts with `/TOKEN/`.

| Method and path | Does |
|---|---|
| `GET /` or `GET /SLUG` | the page (the slug is display-only) |
| `GET /assets/*` | vendored JS and CSS, from memory |
| `GET /api/events` | event stream: `doc {id, revision, path, text, root, title_hint}`, `cursor {line}`, `follow {on}`, `activate {}` (show the editor document), `forget {}` (resolver answers are stale), `close {}` (the preview stopped); a new stream first gets the current `follow`, `doc` and `cursor` |
| `GET /api/file?path=ABS` | Markdown text, from its buffer when loaded, with an `X-Markdown-Revision` snapshot header |
| `POST /api/resolve` | `{from, links}` → results in the resolver contract's shape |
| `POST /api/follow` | `{on}` |
| `POST /api/theme` | `{theme}` (`dark`, `light`, or `auto`) → save the preview theme |
| `POST /api/outline` | `{layout, open}` (`landscape` or `portrait`, boolean) → save outline visibility |
| `POST /api/badge` | `{url, branch?, event?}` → workflow status for a badge in the checked-out GitHub repository |
| `POST /api/copy` | `{text}` → Neovim's `+` register |
| `POST /api/task` | `{path, revision, line, source, checked}` → verify the snapshot and source line, edit the marker in Neovim, and return `{ok, revision, text}`; stale snapshots return 409 |
| `POST /api/open` | `{url}` → `vim.ui.open` |
| `POST /api/edit` | `{path}` → `:edit` in the current window |
| `GET /files/REL` | a file under the root, after a real-path check |

## Development

Tests are headless Neovim, one command, no dependencies:

```sh
nvim --headless -u NONE -l tests/run.lua          # all of them
nvim --headless -u NONE -l tests/run.lua resolve  # those whose name contains "resolve"
```

They cover request parsing (partial reads, bodies), token and Host rejection, real-path escapes, resolver
batching, dedupe, cache expiry and timeout, opener expansion, the Rex presets and their fallback, handles, the
reuse rule, and the plugin wired to a real server and event stream.

The browser regressions use real Neovim and Chromium to exercise navigation races, checkbox edits, and outline scrolling.
Playwright is only a development dependency; it isn't needed to run the plugin:

```sh
pw=$(mktemp -d)
npm install --prefix "$pw" playwright
"$pw/node_modules/.bin/playwright" install chromium --only-shell
NODE_PATH="$pw/node_modules" node --test tests/browser_spec.cjs
```

Vendored assets live in `assets/vendor/` with name, version and sha256 in `assets/vendor/VERSIONS`. To change a
version, edit the pins in `scripts/vendor.sh` and run it (needs `npm`); it downloads the tarballs, copies the
minified files and rewrites `VERSIONS`.

```
lua/markdown-browser/init.lua      setup, state, commands' implementation, autocmds, follow mode
lua/markdown-browser/server.lua    HTTP/1.1 + event stream on vim.uv, routes, assets from memory
lua/markdown-browser/openers.lua   presets, template, function; handles; the reuse rule
lua/markdown-browser/resolve.lua   default resolver, batching, cache, timeout
plugin/markdown-browser.lua        :MarkdownBrowser
assets/                            page.html page.js render.js page.css, vendor/
scripts/vendor.sh                  refresh assets/vendor
tests/                             headless tests
```

## Not included

KaTeX math, general editing from the page beyond task checkboxes, and non-Markdown documents.
