-- The plugin as a whole: real server, real autocmds, a function opener standing in for the browser.
local T = require("helpers")
local mb = require("markdown-browser")
local openers = require("markdown-browser.openers")
local eq = T.eq
local default_open = mb.config.open

local function path(srv, p) return "/" .. srv.token .. "/" .. p end

local function task(srv, doc, line, source, checked)
  return T.request(srv, "POST", path(srv, "api/task"), { body = vim.json.encode({
    path = doc.path, revision = doc.revision, line = line, source = source, checked = checked,
  }) })
end

---Run `fn(env)` with a fresh plugin, a temp project (with .git) and an opener that records its calls.
local function plugin(opts, fn)
  mb.stop()
  mb.config.resolve, mb.config.follow = nil, true
  local env = { opened = {}, dir = T.tmpdir() }
  vim.fn.mkdir(env.dir .. "/.git", "p")
  T.write(env.dir .. "/a.md", "# A\n\nfirst\n")
  T.write(env.dir .. "/b.md", "# B\n")
  T.write(env.dir .. "/sub/c.md", "# C\n")
  mb.setup(vim.tbl_extend("force", {
    debounce_ms = 10,
    open = function(url, ctx)
      env.opened[#env.opened + 1] = { url = url, ctx = ctx }
      return env.handle
    end,
  }, opts or {}))
  local real_grace = openers.grace_ms
  local ok, err = xpcall(fn, debug.traceback, env)
  openers.grace_ms = real_grace
  mb.stop()
  vim.cmd("silent! %bwipeout!")
  assert(ok, err)
end

local function docs(s)
  return vim.tbl_filter(function(e) return e.event == "doc" end, s.events)
end

T.test("open: starts the server, publishes the buffer, opens the page once", function()
  plugin(nil, function(env)
    vim.cmd.edit(env.dir .. "/sub/c.md")
    vim.cmd("MarkdownBrowser")
    local st = mb._state()
    eq(#env.opened, 1)
    eq(env.opened[1].url, mb.url())
    eq(env.opened[1].ctx, { buf = vim.api.nvim_get_current_buf(), path = env.dir .. "/sub/c.md" })
    local token = env.opened[1].url:match("^http://markdown%-preview%.localhost:%d+/(%x+)/c$")
    assert(token and #token == 32, env.opened[1].url)
    local s = T.stream(st.server)
    T.wait(function() return s.last("doc") ~= nil end)
    local doc = s.last("doc")
    eq({ doc.path, doc.text, doc.root, doc.title_hint }, { env.dir .. "/sub/c.md", "# C\n", env.dir, "c" })
    eq(s.last("follow"), { on = true })
    vim.cmd("MarkdownBrowser")
    eq(#env.opened, 1, "the second preview reuses the page")
    s.close()
  end)
end)

T.test("open: command switches opener even when a page is connected and keeps the configured default", function()
  local real_open, real_system, real_block = vim.ui.open, vim.system, vim.env.REX_BLOCK
  local opened, commands = {}, {}
  vim.env.REX_BLOCK = "block:editor"
  vim.ui.open = function(url) opened[#opened + 1] = url end
  vim.system = function(args)
    commands[#commands + 1] = args
    return { wait = function() return { code = 0, stdout = '{"block_ids":["block:preview"]}' } end }
  end
  local ok, err = pcall(plugin, { open = default_open }, function(env)
    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser")
    local first = mb._state().server
    eq(opened, { first.url .. "a" })
    local s = T.stream(first)
    T.wait(function() return s.last("doc") ~= nil end)
    vim.cmd("MarkdownBrowser follow off")

    vim.cmd("MarkdownBrowser open rex_tab")
    local second = mb._state().server
    assert(second.url ~= first.url)
    T.wait(function() return s.closed and s.last("close") ~= nil end)
    eq(commands[1][2], "window")
    eq(commands[1][#commands[1]], second.url .. "a")
    eq(mb._state().follow, false)

    vim.cmd("MarkdownBrowser open rex_tab")
    eq(mb._state().server.url, second.url)
    eq(commands[2], { "rex", "focus", "block:preview" })
    vim.cmd("MarkdownBrowser")
    eq(commands[3], { "rex", "block", "close", "block:preview" })
    eq(opened, { first.url .. "a", mb._state().server.url .. "a" })
  end)
  vim.ui.open, vim.system, vim.env.REX_BLOCK = real_open, real_system, real_block
  assert(ok, err)
end)

T.test("theme: saved mode survives a preview restart and invalid modes are rejected", function()
  local old_state, old_theme = vim.env.XDG_STATE_HOME, mb.config.theme
  vim.env.XDG_STATE_HOME = T.tmpdir()
  local ok, err = pcall(plugin, { theme = "light" }, function(env)
    vim.cmd.edit(env.dir .. "/a.md")
    local function expect_theme(srv, mode)
      assert(T.request(srv, "GET", path(srv, "")).body:find('data-theme="' .. mode .. '"', 1, true))
    end
    mb.open()
    local srv = mb._state().server
    expect_theme(srv, "light")
    eq(T.request(srv, "POST", path(srv, "api/theme"), { body = '{"theme":"dark"}' }).status, 200)
    eq(T.request(srv, "POST", path(srv, "api/theme"), { body = '{"theme":"sepia"}' }).status, 400)
    expect_theme(srv, "dark")
    mb.stop()
    mb.open()
    expect_theme(mb._state().server, "dark")
  end)
  vim.env.XDG_STATE_HOME, mb.config.theme = old_state, old_theme
  assert(ok, err)
end)

T.test("open: an unnamed buffer is previewed from the working directory", function()
  plugin(nil, function(env)
    vim.cmd.enew()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "# scratch", "text" })
    vim.cmd("MarkdownBrowser")
    local s = T.stream(mb._state().server)
    T.wait(function() return s.last("doc") ~= nil end)
    local doc = s.last("doc")
    eq({ doc.path, doc.text, doc.root, doc.title_hint }, { "", "# scratch\ntext\n", vim.uv.cwd(), "untitled" })
    eq(env.opened[1].ctx.path, nil)
    eq(env.opened[1].url, mb._state().server.url .. "untitled")
    s.close()
  end)
end)

T.test("reuse: connected page, grace period, alive() true or false", function()
  plugin(nil, function(env)
    openers.grace_ms = 0
    local log = {}
    env.handle = {
      alive = function() return env.alive end,
      focus = function() log[#log + 1] = "focus" end,
      close = function() log[#log + 1] = "close" end,
    }
    vim.cmd.edit(env.dir .. "/a.md")
    env.alive = false
    vim.cmd("MarkdownBrowser")
    eq(#env.opened, 1)
    vim.cmd("MarkdownBrowser")
    eq(#env.opened, 2, "nothing connected, not alive: opened again")
    eq(log, { "close" }, "the dead handle is closed before it is replaced")

    env.alive, log = true, {}
    vim.cmd("MarkdownBrowser")
    eq(#env.opened, 2, "alive: reused")
    eq(log, { "focus" })

    env.alive, log = false, {}
    local s = T.stream(mb._state().server)
    T.wait(function() return mb._state().server:clients() == 1 end)
    vim.cmd("MarkdownBrowser")
    eq(#env.opened, 2, "a page on the event stream: reused without asking")
    eq(log, { "focus" })
    s.close()
    T.wait(function() return mb._state().server:clients() == 0 end)

    openers.grace_ms = 60000
    vim.cmd("MarkdownBrowser")
    eq(#env.opened, 2, "opened a moment ago: the page has not connected yet")
    openers.grace_ms = 0
    vim.cmd("MarkdownBrowser")
    eq(#env.opened, 3)
  end)
end)

T.test("stop: closes the handle, tells the pages, frees the port", function()
  plugin(nil, function(env)
    local closed = 0
    env.handle = { close = function() closed = closed + 1 end }
    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser")
    local srv = mb._state().server
    local s = T.stream(srv)
    T.wait(function() return srv:clients() == 1 end)
    vim.cmd("MarkdownBrowser stop")
    eq(closed, 1)
    eq(mb._state(), nil)
    T.wait(function() return s.last("close") ~= nil end, 2000, "the page was not told to close")
    T.wait(function() return s.closed end, 2000)
    eq(#vim.api.nvim_get_autocmds({ group = "MarkdownBrowser" }), 0)
    local refused
    local tcp = vim.uv.new_tcp()
    tcp:connect("127.0.0.1", srv.port, function(err)
      refused = err or false
      tcp:close()
    end)
    T.wait(function() return refused ~= nil end)
    assert(refused, "still listening after stop")
    mb.stop() -- harmless twice
  end)
end)

T.test("follow: BufEnter changes the page only while following", function()
  plugin(nil, function(env)
    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser")
    local s = T.stream(mb._state().server)
    T.wait(function() return #docs(s) == 1 end)

    vim.cmd.edit(env.dir .. "/b.md")
    T.wait(function() return s.last("doc").path == env.dir .. "/b.md" end, 2000, "follow on: the page follows the buffer")

    vim.cmd("MarkdownBrowser follow off")
    T.wait(function() return s.last("follow").on == false end)
    local n = #docs(s)
    vim.cmd.edit(env.dir .. "/a.md")
    vim.wait(100)
    eq(#docs(s), n, "follow off: BufEnter leaves the page alone")

    -- the shown buffer is still b: its edits go out, edits of another buffer do not
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "# changed in a" })
    vim.cmd("doautocmd TextChanged")
    vim.wait(100)
    eq(#docs(s), n, "an edit of a buffer that is not shown")
    vim.cmd.edit(env.dir .. "/b.md")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "# B, edited" })
    vim.cmd("doautocmd TextChanged")
    T.wait(function() return s.last("doc").text == "# B, edited\n" end, 2000, "follow off: the shown buffer still updates")
    eq(s.last("doc").path, env.dir .. "/b.md")

    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser follow on")
    T.wait(function() return s.last("follow").on and s.last("doc").path == env.dir .. "/a.md" end, 2000,
      "turning follow on shows the current buffer")
    vim.cmd("MarkdownBrowser follow toggle")
    T.wait(function() return s.last("follow").on == false end)
    vim.cmd("MarkdownBrowser follow")
    T.wait(function() return s.last("follow").on == true end)
    s.close()
  end)
end)

T.test("follow: the toggle on the page, and a buffer that is not Markdown", function()
  plugin(nil, function(env)
    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser")
    local srv = mb._state().server
    local s = T.stream(srv)
    eq(T.request(srv, "POST", path(srv, "api/follow"), { body = '{"on":false}' }).status, 200)
    T.wait(function() return s.last("follow") and s.last("follow").on == false end)
    local n = #docs(s)
    T.write(env.dir .. "/notes.txt", "plain")
    vim.cmd.edit(env.dir .. "/notes.txt")
    eq(T.request(srv, "POST", path(srv, "api/follow"), { body = '{"on":true}' }).status, 200)
    T.wait(function() return s.last("follow").on == true end)
    T.wait(function() return #docs(s) > n end)
    eq(s.last("doc").path, env.dir .. "/a.md", "the page goes back to the last Markdown buffer")
    s.close()
  end)
end)

T.test("follow: set before the server runs", function()
  plugin(nil, function(env)
    mb.follow(false)
    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser")
    local s = T.stream(mb._state().server)
    T.wait(function() return s.last("follow") ~= nil end)
    eq(s.last("follow"), { on = false })
    s.close()
  end)
end)

T.test("cursor: moves are published, at most a few per burst", function()
  plugin(nil, function(env)
    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser")
    local s = T.stream(mb._state().server)
    T.wait(function() return s.last("cursor") ~= nil end)
    local before = #vim.tbl_filter(function(e) return e.event == "cursor" end, s.events)
    for line = 1, 3 do
      vim.api.nvim_win_set_cursor(0, { line, 0 })
      vim.cmd("doautocmd CursorMoved")
    end
    T.wait(function() return s.last("cursor").line == 3 end, 2000, "the last position never arrived")
    local after = #vim.tbl_filter(function(e) return e.event == "cursor" end, s.events)
    assert(after - before <= 2, ("%d cursor events for one burst"):format(after - before))
    s.close()
  end)
end)

T.test("resolve: the default resolver, and a user resolver whose paths become readable", function()
  plugin(nil, function(env)
    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser")
    local srv = mb._state().server
    local body = vim.json.encode({ from = env.dir .. "/a.md", links = { { dest = "b" }, { dest = "nope" }, { dest = "sub/c", anchor = "x" } } })
    local r = T.request(srv, "POST", path(srv, "api/resolve"), { body = body })
    eq(r.status, 200)
    eq(vim.json.decode(r.body), { { path = env.dir .. "/b.md" }, { missing = true }, { path = env.dir .. "/sub/c.md" } })

    local outside = T.tmpdir() .. "/secret.md"
    T.write(outside, "SECRET")
    local asked = {}
    mb.config.resolve = function(links, ctx, done)
      asked[#asked + 1] = { links = links, ctx = ctx }
      done({ { path = outside, title = "The secret" } })
    end
    mb.stop()
    vim.cmd("MarkdownBrowser")
    srv = mb._state().server
    local file = path(srv, "api/file?path=" .. T.encode(outside))
    eq(T.request(srv, "GET", file).status, 403, "unknown paths stay private")
    local forged = vim.json.encode({ from = outside, links = { { dest = "Secret" } } })
    eq(T.request(srv, "POST", path(srv, "api/resolve"), { body = forged }).status, 403)
    eq(#asked, 0, "an unknown source cannot reach the resolver")
    r = T.request(srv, "POST", path(srv, "api/resolve"), { body = vim.json.encode({ from = env.dir .. "/a.md", links = { { dest = "Secret", anchor = "h" } } }) })
    eq(vim.json.decode(r.body), { { path = outside, title = "The secret" } })
    eq(asked[1].links, { { dest = "Secret" } }, "only the browser handles heading fragments")
    eq(asked[1].ctx, { from = env.dir .. "/a.md", root = env.dir })
    eq(T.request(srv, "GET", file).body, "SECRET", "a path the resolver returned may be read")
  end)
end)

T.test("resolve: a save in the root clears the cache and tells the pages", function()
  plugin(nil, function(env)
    local calls = 0
    mb.config.resolve = function(links, _, done)
      calls = calls + 1
      done(vim.tbl_map(function() return { missing = true } end, links))
    end
    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser")
    local srv = mb._state().server
    local s = T.stream(srv)
    local body = vim.json.encode({ from = env.dir .. "/a.md", links = { { dest = "x" } } })
    T.request(srv, "POST", path(srv, "api/resolve"), { body = body })
    T.request(srv, "POST", path(srv, "api/resolve"), { body = body })
    eq(calls, 1)
    vim.cmd("silent write")
    T.wait(function() return s.last("forget") ~= nil end, 2000, "no forget event after a save")
    T.request(srv, "POST", path(srv, "api/resolve"), { body = body })
    eq(calls, 2)
    s.close()
  end)
end)

T.test("files: the unsaved buffer is served, the root follows the shown document", function()
  plugin(nil, function(env)
    local srv
    vim.cmd.edit(env.dir .. "/a.md")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "# unsaved" })
    vim.cmd("MarkdownBrowser")
    srv = mb._state().server
    local function file(p) return T.request(srv, "GET", path(srv, "api/file?path=" .. T.encode(p))) end
    eq(file(env.dir .. "/a.md").body, "# unsaved\n")
    eq(file(env.dir .. "/b.md").body, "# B\n", "not loaded: from disk")
    eq(T.request(srv, "GET", path(srv, "files/a.md")).body, "# A\n\nfirst\n", "/files is the disk")
    eq(T.request(srv, "GET", path(srv, "files/..%2f")).status ~= 200, true)
  end)
end)

T.test("task: moving identical tasks invalidates a stale line", function()
  plugin(nil, function(env)
    vim.cmd.edit(env.dir .. "/a.md")
    local item = "- [ ] Same item"
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { item, item })
    mb.open()
    local srv = mb._state().server
    local s = T.stream(srv)
    T.wait(function() return s.last("doc") ~= nil end)
    local original = s.last("doc")
    vim.api.nvim_buf_set_lines(0, 0, 1, false, {})
    eq(task(srv, original, 1, item, true).status, 409)
    eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { item })
    s.close()
  end)
end)

T.test("task: switching between unnamed buffers rejects the old snapshot", function()
  plugin(nil, function()
    local item = "- [ ] Same item"
    vim.cmd.enew()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { item })
    mb.open()
    local srv = mb._state().server
    local s = T.stream(srv)
    T.wait(function() return s.last("doc") ~= nil end)
    local original = s.last("doc")
    vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { item })
    mb.open()
    eq(task(srv, original, 1, item, true).status, 409)
    eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { item })
    s.close()
  end)
end)

T.test("task: linked CRLF file needs its latest revision and is never written", function()
  plugin(nil, function(env)
    vim.cmd.edit(env.dir .. "/a.md")
    local linked, item = env.dir .. "/b.md", "- [ ] Task"
    T.write(linked, "# B\r\n\r\n" .. item .. "\r\n")
    local current = vim.api.nvim_get_current_buf()
    mb.open()
    local srv = mb._state().server
    local function snapshot()
      local r = T.request(srv, "GET", path(srv, "api/file?path=" .. T.encode(linked)))
      return { path = linked, revision = assert(r.head:match("X%-Markdown%-Revision: ([^\r\n]+)")) }
    end
    local older = snapshot()
    local disk = "# B changed\r\n\r\n" .. item .. "\r\n"
    T.write(linked, disk)
    eq(task(srv, older, 3, item, true).status, 409)
    local doc = snapshot()
    local first = task(srv, doc, 3, item, true)
    eq(first.status, 200)
    first = vim.json.decode(first.body)
    eq(first.text, "# B changed\n\n- [x] Task\n")
    doc.revision = first.revision
    local second = task(srv, doc, 3, "- [x] Task", false)
    eq(second.status, 200)
    eq(vim.json.decode(second.body).text, "# B changed\n\n- [ ] Task\n")
    eq(vim.api.nvim_get_current_buf(), current)
    local f = assert(io.open(linked, "rb"))
    local bytes = f:read("*a")
    f:close()
    eq(bytes, disk)
  end)
end)

T.test("page: the config reaches the page, escaped", function()
  local ok, err = pcall(mb.setup, { toc = { max_width = 0 } })
  assert(not ok and err:find("toc.max_width", 1, true))
  plugin({ max_width = 760, toc = { min_width = 777, max_width = 220 } }, function(env)
    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser")
    local srv = mb._state().server
    local page = T.request(srv, "GET", path(srv, "")).body
    assert(page:find("&quot;maxWidth&quot;:760", 1, true), page:sub(1, 300))
    assert(page:find("&quot;tocMinWidth&quot;:777", 1, true), page:sub(1, 300))
    assert(page:find("&quot;tocMaxWidth&quot;:220", 1, true), page:sub(1, 300))
    assert(not page:find("__CONFIG__", 1, true))
    mb.setup({ max_width = 900, toc = { min_width = 1000, max_width = 160 } })
  end)
end)

T.test("actions: copy, open, edit run in Neovim", function()
  plugin(nil, function(env)
    local copied, opened_url
    vim.g.clipboard = {
      name = "test",
      copy = { ["+"] = function(lines) copied = table.concat(lines, "\n") end, ["*"] = function() end },
      paste = { ["+"] = function() return { {}, "v" } end, ["*"] = function() return { {}, "v" } end },
    }
    local real_open = vim.ui.open
    vim.ui.open = function(url) opened_url = url end
    vim.cmd.edit(env.dir .. "/a.md")
    vim.cmd("MarkdownBrowser")
    local srv = mb._state().server
    local ok, err = pcall(function()
      eq(T.request(srv, "POST", path(srv, "api/copy"), { body = vim.json.encode({ text = "line1\nline2" }) }).status, 200)
      T.wait(function() return copied ~= nil end, 2000, "the register was not set")
      eq(copied, "line1\nline2")
      eq(T.request(srv, "POST", path(srv, "api/open"), { body = '{"url":"https://example.com/x"}' }).status, 200)
      T.wait(function() return opened_url ~= nil end)
      eq(opened_url, "https://example.com/x")
      eq(T.request(srv, "POST", path(srv, "api/edit"), { body = vim.json.encode({ path = env.dir .. "/sub/c.md" }) }).status, 200)
      T.wait(function() return vim.api.nvim_buf_get_name(0) == env.dir .. "/sub/c.md" end, 2000, "the file was not opened")
      eq(T.request(srv, "POST", path(srv, "api/edit"), { body = vim.json.encode({ path = "/etc/hosts" }) }).status, 403)
    end)
    vim.ui.open = real_open
    vim.g.clipboard = nil
    assert(ok, err)
  end)
end)

T.test("setup: a bad opener is refused at once", function()
  assert(not pcall(mb.setup, { open = "firefox" }))
  assert(not pcall(mb.setup, { open = { "firefox" } }))
end)

T.test("command: completion and bad arguments", function()
  eq(vim.fn.getcompletion("MarkdownBrowser ", "cmdline"), { "follow", "open", "stop", "url" })
  eq(vim.fn.getcompletion("MarkdownBrowser s", "cmdline"), { "stop" })
  eq(vim.fn.getcompletion("MarkdownBrowser follow ", "cmdline"), { "on", "off", "toggle" })
  eq(vim.fn.getcompletion("MarkdownBrowser follow o", "cmdline"), { "on", "off" })
  eq(vim.fn.getcompletion("MarkdownBrowser open ", "cmdline"), { "rex_split", "rex_tab", "system" })
  eq(vim.fn.getcompletion("MarkdownBrowser open rex_s", "cmdline"), { "rex_split" })
  local real, msgs = vim.notify, {}
  vim.notify = function(msg) msgs[#msgs + 1] = msg end
  vim.cmd("MarkdownBrowser bogus")
  vim.cmd("MarkdownBrowser follow sideways")
  vim.cmd("MarkdownBrowser open")
  vim.cmd("MarkdownBrowser open bogus")
  vim.cmd("MarkdownBrowser open system extra")
  vim.notify = real
  eq(#msgs, 5)
  eq(mb._state(), nil, "a bad command must not start anything")
end)
