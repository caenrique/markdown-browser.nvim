local T = require("helpers")
local openers = require("markdown-browser.openers")
local eq = T.eq

local URL = "http://127.0.0.1:5000/tok/"

---Run `fn` with the world around the openers faked, then put it back.
---@param fn fun(w: { cmds: string[][], opened: string[], notes: string[], system: fun(handler) })
local function faked(env, fn)
  local real = { system = vim.system, open = vim.ui.open, notify = vim.notify, rex = vim.env.REX_BLOCK }
  local w = { cmds = {}, opened = {}, notes = {} }
  vim.env.REX_BLOCK = env.REX_BLOCK
  vim.ui.open = function(url) w.opened[#w.opened + 1] = url end
  vim.notify = function(msg) w.notes[#w.notes + 1] = msg end
  function w.system(handler)
    vim.system = function(cmd)
      w.cmds[#w.cmds + 1] = cmd
      local out = handler(cmd)
      return { wait = function() return out end }
    end
  end
  local ok, err = pcall(fn, w)
  vim.system, vim.ui.open, vim.notify, vim.env.REX_BLOCK = real.system, real.open, real.notify, real.rex
  assert(ok, err)
end

T.test("template: {url} is expanded in a list, in every item", function()
  eq(openers.expand({ "firefox", "--new-tab", "{url}" }, URL), { "firefox", "--new-tab", URL })
  eq(openers.expand({ "open", "-a", "App", "--args={url}" }, "http://h/%41/"), { "open", "-a", "App", "--args=http://h/%41/" })
  eq(openers.expand({ "x", "{url}{url}" }, "u"), { "x", "uu" })
end)

T.test("template: a string runs through the shell with the url quoted", function()
  local cmd = openers.expand("browser {url} --private", "http://h/?a=1&b=2")
  eq(cmd, { vim.o.shell, vim.o.shellcmdflag, "browser 'http://h/?a=1&b=2' --private" })
end)

T.test("template: a command without {url} is refused when the option is built", function()
  assert(not pcall(openers.build, { "firefox" }))
  assert(not pcall(openers.build, "firefox"))
  assert(not pcall(openers.build, "rex_pane"))
  assert(not pcall(openers.build, 5))
  local fn = function() end
  eq(openers.build(fn), fn)
  for _, ok in ipairs({ "rex_split", "rex_tab", "system", "firefox {url}", { "firefox", "{url}" } }) do
    assert(type(openers.build(ok)) == "function")
  end
end)

T.test("template handle: running, then exited", function()
  local open = openers.build({ "sh", "-c", "exit 0", "{url}" })
  local gone = open(URL)
  T.wait(function() return not gone.alive() end, 3000, "an exited process still counts as alive")
  eq(gone.focus, nil)
  gone.close() -- must not fail on an exited process

  local run = openers.build({ "sh", "-c", "sleep 30", "{url}" })(URL)
  eq(run.alive(), true)
  eq(run.focus, nil, "a template has no way to focus")
  run.close()
  T.wait(function() return not run.alive() end, 3000, "close did not stop the process")
end)

T.test("system: vim.ui.open and no handle", function()
  faked({}, function(w)
    eq(openers.build("system")(URL), nil)
    eq(w.opened, { URL })
  end)
end)

T.test("rex_split: the command, the handle and what it runs", function()
  faked({ REX_BLOCK = "block:me" }, function(w)
    local blocks = '{"blocks":[{"block_id":"block:me"},{"block_id":"block:pane"}]}'
    w.system(function(cmd)
      if cmd[2] == "split" then return { code = 0, stdout = '{"block_ids":["block:pane"]}' } end
      if cmd[2] == "block" and cmd[3] == "ls" then return { code = 0, stdout = blocks } end
      return { code = 0, stdout = "" }
    end)
    local h = openers.build("rex_split")(URL, { buf = 1 })
    eq(w.cmds[1], { "rex", "split", "-b", "block:me", "--split=right", "--focus=false", "--label", "markdown-browser",
      "--json", "--", "terminal-browser", "open", URL })
    eq(h.alive(), true)
    eq(w.cmds[2], { "rex", "block", "ls", "--json" })
    h.focus()
    eq(w.cmds[3], { "rex", "focus", "block:pane" })
    h.close()
    eq(w.cmds[4], { "rex", "block", "close", "block:pane" })

    blocks = '{"blocks":[{"block_id":"block:me"}]}'
    eq(h.alive(), false, "the pane is gone from rex block ls")
    w.system(function() return { code = 1, stdout = "", stderr = "no server" } end)
    eq(h.alive(), false, "a failing rex is not a live pane")
  end)
end)

T.test("rex_tab: the command and the handle", function()
  faked({ REX_BLOCK = "block:me" }, function(w)
    w.system(function() return { code = 0, stdout = '{"window_id":"window:w","block_ids":["block:tab"]}' } end)
    local h = openers.build("rex_tab")(URL, { buf = 1 })
    eq(w.cmds[1], { "rex", "window", "new", "markdown-browser", "--focus=false", "--json", "--", "terminal-browser", "open", URL })
    h.close()
    eq(w.cmds[2], { "rex", "block", "close", "block:tab" })
  end)
end)

T.test("rex presets: outside Rex they warn and use the system browser", function()
  for _, preset in ipairs({ "rex_split", "rex_tab" }) do
    faked({ REX_BLOCK = nil }, function(w)
      w.system(function() error("rex must not run outside Rex") end)
      eq(openers.build(preset)(URL, { buf = 1 }), nil)
      eq(w.opened, { URL }, preset)
      eq(#w.notes, 1)
      assert(w.notes[1]:find("REX_BLOCK", 1, true), w.notes[1])
      eq(#w.cmds, 0)
    end)
  end
end)

T.test("rex presets: a failing rex warns and gives no handle", function()
  faked({ REX_BLOCK = "block:me" }, function(w)
    w.system(function() return { code = 1, stdout = "", stderr = "boom" } end)
    eq(openers.build("rex_split")(URL, { buf = 1 }), nil)
    eq(#w.notes, 1)
    assert(w.notes[1]:find("boom", 1, true), w.notes[1])
    w.system(function() return { code = 0, stdout = "not json" } end)
    eq(openers.build("rex_tab")(URL, { buf = 1 }), nil)
  end)
end)

T.test("reuse rule: a connected page, the grace period, then alive()", function()
  local function alive(v) return { alive = function() return v end } end
  local never = { alive = function() error("alive() must not run when the answer is already known") end }

  eq(openers.reusable(nil, true, nil), true, "a page on the event stream")
  eq(openers.reusable(never, true, 60000), true, "the stream is enough; alive is not asked")
  eq(openers.reusable(never, false, 4999), true, "opened less than 5 s ago")
  eq(openers.reusable(nil, false, 4999), true)
  eq(openers.reusable(nil, false, nil), false, "nothing opened, nothing connected")
  eq(openers.reusable(nil, false, 5000), false, "no handle to ask")
  eq(openers.reusable({}, false, 5000), false, "a handle without alive")
  eq(openers.reusable(alive(true), false, 5000), true)
  eq(openers.reusable(alive(false), false, 5000), false)
  eq(openers.reusable(alive(nil), false, nil), false)
  eq(openers.reusable(alive(true), false, nil), true, "alive with no recorded open")
end)
