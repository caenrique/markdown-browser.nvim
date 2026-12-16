# markdown-browser.nvim

[![Tests](https://github.com/caenrique/markdown-browser.nvim/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/caenrique/markdown-browser.nvim/actions/workflows/tests.yml)

Live Markdown preview for Neovim. Renders unsaved buffers in a browser with GitHub-style Markdown, syntax
highlighting, an outline, and expandable Mermaid diagrams. Clicking a task checkbox edits the Neovim buffer;
save in Neovim to write the change to disk.

## Install

The plugin requires Neovim 0.10 or later. On Neovim 0.12 or later, add this to your config:

```lua
vim.pack.add({ "https://github.com/caenrique/markdown-browser.nvim" })
```

## Use

| Command | Action |
|---|---|
| `:MarkdownBrowser` | Preview the current buffer in your system browser. |
| `:MarkdownBrowser open system\|rex_split\|rex_tab` | Choose an opener for this preview. |
| `:MarkdownBrowser follow on\|off\|toggle` | Control whether the preview follows the current Markdown buffer. |
| `:MarkdownBrowser url` | Print the local preview URL. |
| `:MarkdownBrowser stop` | Stop the preview server. |

Rex openers require Rex and `terminal-browser`. The server listens only on loopback and stops when Neovim exits.

## Configure

Setup is optional. For example, to open previews in a Rex split by default:

```lua
require("markdown-browser").setup({ open = "rex_split" })
```

`open` also accepts a command with a `{url}` placeholder or a Lua function. Use `max_width` and `toc.max_width`
to change the preview and outline widths.

### Wikilinks

`[[page]]`, `[[page|label]]`, and `[[page#heading]]` look for Markdown files beside the source document and in
its project root. To use different lookup rules, pass `resolve = function(links, ctx, done) … end` to `setup()`.
Each link has a `dest`; `ctx` gives you `from` (the source path, if named) and `root`. Call `done(results)` once
with one result per link in order: `{ path = absolute_path }` for a match or `{ missing = true }` for no match.
The preview handles heading fragments after the file is resolved.

## Tests

Run `nvim --headless -u NONE -l tests/run.lua` locally. The [CI workflow](.github/workflows/tests.yml) also runs
the Chromium tests.
