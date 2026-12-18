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

Open a Markdown buffer and run `:MarkdownBrowser`. See `:help markdown-browser` or the
[Neovim help file](doc/markdown-browser.txt) for commands, settings, and custom wikilink resolvers.

The preview supports Vim-style navigation: `j`/`k`, `Ctrl-d`/`Ctrl-u`, `gg`/`G`,
`]]`/`[[`, and `/` to find text (`n`/`N` to repeat).

## Tests

Run `nvim --headless -u NONE -l tests/run.lua` locally. The [CI workflow](.github/workflows/tests.yml) also runs
browser tests in Chromium and checks Vim navigation in Firefox.

## License

The plugin's original code is [MIT-licensed](LICENSE). Vendored assets retain their own terms; see the
[third-party licenses](assets/vendor/THIRD_PARTY_LICENSES.txt) and [ELK source notice](assets/vendor/ELK-SOURCE.md).
