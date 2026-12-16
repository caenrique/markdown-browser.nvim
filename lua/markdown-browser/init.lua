local openers = require("markdown-browser.openers")
local resolve = require("markdown-browser.resolve")
local server = require("markdown-browser.server")
local badges = require("markdown-browser.badges")

local uv = vim.uv
local M = {}

---@class MarkdownBrowserConfig
M.config = {
  open = "system", -- "system" | "rex_split" | "rex_tab" | { "cmd", "{url}" } | function(url, ctx) return handle end
  follow = true, -- show the current Markdown buffer; false keeps the page on its document
  resolve = nil, -- function(links, ctx, done); nil = the default resolver
  filetypes = { "markdown" },
  debounce_ms = 50,
  theme = "auto", -- "auto" | "light" | "dark"
  max_width = 900, -- Markdown content width in CSS pixels, excluding padding
  toc = { min_width = 1000, max_width = 160 }, -- CSS pixels
  host = "127.0.0.1",
  port = 0, -- 0 = OS-assigned
}

---@type table? running state: server, buf, follow, handle, opened_at, root, root_real, allow, resolver, timers
local S

local function now_ms() return uv.hrtime() / 1e6 end

local function warn(msg, level) vim.notify("markdown-browser: " .. msg, level or vim.log.levels.WARN) end

---@param opts? table
function M.setup(opts)
  local config = vim.tbl_deep_extend("force", M.config, opts or {})
  openers.build(config.open) -- fail now, not on the first :MarkdownBrowser
  for key, width in pairs({ max_width = config.max_width, ["toc.max_width"] = config.toc.max_width }) do
    assert(type(width) == "number" and width > 0 and width < math.huge,
      "markdown-browser: `" .. key .. "` must be a positive, finite number of pixels")
  end
  M.config = config
end

-- ---- documents ------------------------------------------------------------------------------

local function root_of(path)
  if path == "" then return uv.cwd() end
  return vim.fs.root(path, ".git") or vim.fs.dirname(path)
end

local function path_of(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  return name:match("^%w[%w+.-]*://") and "" or name
end

local function title_hint(path)
  return path ~= "" and vim.fn.fnamemodify(path, ":t:r") or "untitled"
end

local function preview_url(path)
  local slug = title_hint(path):gsub("[^a-zA-Z0-9]+", "-"):lower():gsub("^%-", ""):gsub("%-$", "")
  return S.server.url .. (slug ~= "" and slug or "untitled")
end

local function buffer_text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n") .. "\n"
end

local function buffer_revision(buf)
  return ("buf:%d:%d"):format(buf, vim.api.nvim_buf_get_changedtick(buf))
end

local function doc_of(buf)
  local path = path_of(buf)
  return {
    id = buf,
    revision = buffer_revision(buf),
    path = path,
    text = buffer_text(buf),
    root = root_of(path),
    title_hint = title_hint(path),
  }
end

local function is_followed(buf)
  return vim.api.nvim_buf_is_valid(buf) and vim.tbl_contains(M.config.filetypes, vim.bo[buf].filetype)
end

local function publish_doc(buf)
  if not (S and vim.api.nvim_buf_is_valid(buf)) then return end
  local doc = doc_of(buf)
  S.buf, S.path, S.root = buf, doc.path, doc.root
  S.root_real = uv.fs_realpath(doc.root) or doc.root
  S.server:publish("doc", doc)
  return doc
end

local function publish_cursor()
  if S and S.buf and vim.api.nvim_get_current_buf() == S.buf then
    S.server:publish("cursor", { line = vim.api.nvim_win_get_cursor(0)[1] })
  end
end

-- ---- what the page may ask of Neovim -------------------------------------------------------------

local function inside(root, p) return p == root or p:sub(1, #root + 1) == root .. "/" end

local function allowed(s, real)
  return s ~= nil and (s.allow[real] or (s.root_real ~= nil and inside(s.root_real, real))) or false
end

local function allow(s, path)
  local real = type(path) == "string" and uv.fs_realpath(path)
  if real then s.allow[real] = true end
end

local function loaded_buffer(real)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_is_loaded(buf) and path_of(buf) or ""
    if name ~= "" and uv.fs_realpath(name) == real then return buf end
  end
end

local function task_buffer(s, path, revision)
  if path == s.path then return s.buf end
  if path == "" then return nil, 409 end
  local lower = path:lower()
  if path:sub(1, 1) ~= "/" or not (lower:match("%.md$") or lower:match("%.markdown$")) then return nil, 403 end
  local real = uv.fs_realpath(path)
  if not real or not allowed(s, real) then return nil, 403 end
  local buf = loaded_buffer(real)
  if buf then return buf end
  if revision ~= server.file_revision(uv.fs_stat(real)) then return nil, 409 end
  buf = vim.fn.bufadd(real)
  -- FileType can fire with this buffer temporarily current during bufload().
  s.loading_task = true
  local loaded = pcall(vim.fn.bufload, buf)
  s.loading_task = nil
  if not loaded or not vim.api.nvim_buf_is_loaded(buf) then return nil, 403 end
  if vim.bo[buf].modified or revision ~= server.file_revision(uv.fs_stat(real)) then return nil, 409 end
  return buf, nil, true
end

local function task_column(line)
  local prefix = line:match("^([ \t>]*[-+*][ \t]+%[)[ xX]%][ \t]+")
    or line:match("^([ \t>]*%d+[.)][ \t]+%[)[ xX]%][ \t]+")
    or line:match("^([ \t>]+%[)[ xX]%][ \t]+")
  return prefix and #prefix
end

local theme_modes = { light = true, dark = true, auto = true }
local function theme_path() return vim.fn.stdpath("state") .. "/markdown-browser-theme" end
local function outline_path() return vim.fn.stdpath("state") .. "/markdown-browser-outline" end

local function write_preference(path, value)
  local ok, result = pcall(function()
    vim.fn.mkdir(vim.fn.stdpath("state"), "p")
    return vim.fn.writefile({ value }, path)
  end)
  return ok and result == 0
end

local function preferred_theme()
  local ok, lines = pcall(vim.fn.readfile, theme_path(), "", 1)
  if ok and theme_modes[lines[1]] then return lines[1] end
  return theme_modes[M.config.theme] and M.config.theme or "auto"
end

local function preferred_outline()
  local ok, lines = pcall(vim.fn.readfile, outline_path(), "", 1)
  local decoded, value = pcall(vim.json.decode, ok and lines[1] or "{}")
  local outline = vim.empty_dict()
  if decoded and type(value) == "table" then
    if type(value.landscape) == "boolean" then outline.landscape = value.landscape end
    if type(value.portrait) == "boolean" then outline.portrait = value.portrait end
  end
  return outline
end

local function html_escape(s) return (s:gsub("[&<>\"']", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&#39;" })) end

local function render_page(template, theme, outline)
  local config = vim.json.encode({
    maxWidth = M.config.max_width,
    tocMinWidth = M.config.toc.min_width,
    tocMaxWidth = M.config.toc.max_width,
    outline = outline or preferred_outline(),
  })
  return (template:gsub("__THEME__", theme):gsub("__CONFIG__", function() return html_escape(config) end))
end

local function new_app(template)
  return {
    page = function() return S and S.page or "" end,
    root = function() return S and S.root_real end,
    allowed = function(real) return allowed(S, real) end,
    buffer_text = function(real, cb)
      vim.schedule(function()
        local buf = loaded_buffer(real)
        if buf then cb(buffer_text(buf), buffer_revision(buf)) else cb(nil) end
      end)
    end,
    resolve = function(from, links, cb)
      local s = S
      vim.schedule(function()
        if not s or S ~= s then return end
        local root = s.root
        if from ~= s.path then
          local real = from:sub(1, 1) == "/" and uv.fs_realpath(from)
          if not real or not allowed(s, real) then return cb(nil) end
          from, root = real, root_of(real)
        end
        local ctx = { from = from ~= "" and from or nil, root = root }
        s.resolver:ask(ctx, links, function(results)
          if S ~= s then return end
          for _, r in ipairs(results) do
            allow(s, r.path)
            for _, c in ipairs(r.candidates or {}) do allow(s, c.path) end
          end
          cb(results)
        end)
      end)
    end,
    follow = function(on) vim.schedule(function() M.follow(on) end) end,
    theme = function(mode, cb)
      if not theme_modes[mode] then return false end
      local s = S
      vim.schedule(function()
        if S ~= s then return end
        local saved = write_preference(theme_path(), mode)
        if saved then s.page = render_page(template, mode) end
        cb(saved)
      end)
      return true
    end,
    outline = function(layout, open, cb)
      if layout ~= "landscape" and layout ~= "portrait" then return false end
      local s = S
      vim.schedule(function()
        if S ~= s then return end
        local outline = preferred_outline()
        outline[layout] = open
        local saved = write_preference(outline_path(), vim.json.encode(outline))
        if saved then s.page = render_page(template, preferred_theme(), outline) end
        cb(saved)
      end)
      return true
    end,
    badge = function(request, cb)
      local s = S
      local root = s and s.root_real
      if not root then return cb(nil) end
      vim.schedule(function()
        if S ~= s then return end
        if s.root_real ~= root then return cb(nil) end
        badges.lookup(root, request, function(status)
          if S == s then cb(s.root_real == root and status or nil) end
        end)
      end)
    end,
    task = function(request, cb)
      local s = S
      vim.schedule(function()
        if not s or S ~= s then return end
        local stale = "task changed in Neovim; refresh the preview"
        local buf, status, from_disk = task_buffer(s, request.path, request.revision)
        if status == 409 then return cb(409, stale) end
        if S ~= s then return end -- loading a file runs autocmds
        if not buf or not vim.api.nvim_buf_is_loaded(buf)
          or vim.bo[buf].buftype ~= "" or not vim.bo[buf].modifiable or vim.bo[buf].readonly then
          return cb(403, "document is not editable")
        end
        if not from_disk and request.revision ~= buffer_revision(buf) then return cb(409, stale) end
        local row = request.line - 1
        local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
        local col = line == request.source and task_column(line)
        if not col then return cb(409, stale) end
        local mark = line:sub(col + 1, col + 1)
        if (mark ~= " ") ~= request.checked then
          local replacement = request.checked and "x" or " "
          if not pcall(vim.api.nvim_buf_set_text, buf, row, col, row, col + 1, { replacement }) then
            return cb(403, "document is not editable")
          end
        end
        if buf == s.buf then
          local doc = publish_doc(buf)
          cb(200, doc.text, doc.revision)
        else
          vim.bo[buf].buflisted = true
          cb(200, buffer_text(buf), buffer_revision(buf))
        end
      end)
    end,
    copy = function(text)
      vim.schedule(function()
        if not pcall(vim.fn.setreg, "+", text) then
          vim.fn.setreg('"', text)
          warn("no clipboard provider; copied into the unnamed register instead")
        end
      end)
    end,
    open = function(url) vim.schedule(function() vim.ui.open(url) end) end,
    edit = function(real, cb)
      vim.schedule(function()
        local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(real))
        if ok then
          local block = vim.env.REX_BLOCK
          if block then pcall(vim.system, { "rex", "focus", block }, { timeout = 1000 }) end
        else
          warn(tostring(err), vim.log.levels.ERROR)
        end
        cb(ok)
      end)
    end,
  }
end

-- ---- server and autocmds -------------------------------------------------------------------------

local function plugin_dir()
  return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))))
end

local function read(path)
  local f = assert(io.open(path, "rb"))
  local data = f:read("*a")
  f:close()
  return data
end

local ASSET_TYPES = { js = "text/javascript; charset=utf-8", css = "text/css; charset=utf-8" }

local function load_assets()
  local dir, assets = plugin_dir() .. "/assets", {}
  for _, sub in ipairs({ "", "/vendor" }) do
    for name, kind in vim.fs.dir(dir .. sub) do
      local ext = name:match("%.(%w+)$")
      if kind == "file" and ASSET_TYPES[ext] then
        assets[name] = { type = ASSET_TYPES[ext], body = read(dir .. sub .. "/" .. name) }
      end
    end
  end
  return assets, read(dir .. "/page.html")
end

local function on_edit(ev)
  if not (S and ev.buf == S.buf) then return end
  S.change_timer:stop()
  S.change_timer:start(M.config.debounce_ms, 0, vim.schedule_wrap(function()
    if S then publish_doc(S.buf) end
  end))
end

local function on_cursor(ev)
  if not (S and ev.buf == S.buf) then return end
  if S.cursor_timer:is_active() then
    S.cursor_pending = true
    return
  end
  publish_cursor()
  S.cursor_timer:start(50, 0, vim.schedule_wrap(function()
    if S and S.cursor_pending then
      S.cursor_pending = false
      publish_cursor()
    end
  end))
end

local function on_enter(ev)
  if S and S.follow and not S.loading_task and ev.buf == vim.api.nvim_get_current_buf() and is_followed(ev.buf) then
    publish_doc(ev.buf)
    publish_cursor()
  end
end

local function on_write(ev)
  if not S then return end
  local path = path_of(ev.buf)
  S.resolver:clear(root_of(path))
  S.server:publish("forget", {})
end

local function start(spec)
  if S and S.open_spec == spec then return true end
  local opener = openers.build(spec)
  local follow = M.config.follow
  if S then
    follow = S.follow
    M.stop() -- the old page must not count as a client of the new opener
  end
  local token = ""
  for _, b in ipairs({ uv.random(16):byte(1, 16) }) do token = token .. ("%02x"):format(b) end
  local assets, template = load_assets()
  S = {
    follow = follow, allow = {}, assets = assets, page = render_page(template, preferred_theme()),
    resolver = resolve.new({ resolver = M.config.resolve }),
    open_spec = spec, opener = opener,
    change_timer = uv.new_timer(), cursor_timer = uv.new_timer(),
  }
  local srv, err = server.start({
    host = M.config.host, port = M.config.port, token = token, assets = assets, app = new_app(template),
  })
  if not srv then
    S.change_timer:close()
    S.cursor_timer:close()
    S = nil
    warn("could not start the server: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  S.server = srv
  local group = vim.api.nvim_create_augroup("MarkdownBrowser", { clear = true })
  local function on(events, cb)
    vim.api.nvim_create_autocmd(events, { group = group, callback = cb })
  end
  on({ "TextChanged", "TextChangedI" }, on_edit)
  on({ "CursorMoved", "CursorMovedI" }, on_cursor)
  on({ "BufEnter", "FileType" }, on_enter)
  on("BufWritePost", on_write)
  on("VimLeavePre", function() M.stop() end)
  srv:publish("follow", { on = S.follow })
  return true
end

local function ensure_page(buf)
  local connected = S.server:clients() > 0
  local since = S.opened_at and now_ms() - S.opened_at or nil
  if openers.reusable(S.handle, connected, since) then
    if S.handle and S.handle.focus then pcall(S.handle.focus) end
    return
  end
  if S.handle and S.handle.close then pcall(S.handle.close) end
  S.handle, S.opened_at = nil, nil
  local path = path_of(buf)
  local ok, handle = pcall(S.opener, preview_url(path), { buf = buf, path = path ~= "" and path or nil })
  if not ok then return warn("the opener failed: " .. tostring(handle), vim.log.levels.ERROR) end
  S.opened_at = now_ms()
  S.handle = type(handle) == "table" and handle or nil
end

-- ---- commands ------------------------------------------------------------------------------------

---Show the current buffer, opening a new page if the chosen opener has no live preview.
---@param spec? string|string[]|function  Override the configured opener for this call.
function M.open(spec)
  if not start(spec or M.config.open) then return end
  local buf = vim.api.nvim_get_current_buf()
  publish_doc(buf)
  S.server:publish("activate", {})
  publish_cursor()
  ensure_page(buf)
end

---Close what the opener made and stop the server; pages are told to close too.
function M.stop()
  if not S then return end
  local s = S
  S = nil
  vim.api.nvim_clear_autocmds({ group = "MarkdownBrowser" })
  s.change_timer:close()
  s.cursor_timer:close()
  s.server:publish("close", {})
  if s.handle and s.handle.close then pcall(s.handle.close) end
  s.server:close()
end

---@param on? boolean  nil toggles
function M.follow(on)
  if not S then
    if on == nil then on = not M.config.follow end
    M.config.follow = on
    return
  end
  if on == nil then on = not S.follow end
  S.follow = on
  S.server:publish("follow", { on = on })
  if on then
    local buf = vim.api.nvim_get_current_buf()
    publish_doc(is_followed(buf) and buf or S.buf or buf)
    S.server:publish("activate", {})
    publish_cursor()
  end
end

---Print the page URL and return it; nil while the server is not running.
function M.url()
  local url = S and preview_url(S.path)
  print(url or "markdown-browser: not running")
  return url
end

---For tests and debugging: the running state.
function M._state() return S end

return M
