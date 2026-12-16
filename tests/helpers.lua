-- A small test kit: registration, waiting on the event loop, a raw HTTP client that can send a
-- request in pieces, and an event-stream reader. No dependency beyond Neovim.
local uv = vim.uv

local T = { tests = {} }

function T.test(name, fn) T.tests[#T.tests + 1] = { name = name, fn = fn } end

function T.wait(cond, ms, msg)
  assert(vim.wait(ms or 3000, cond, 2), msg or "timed out waiting")
end

function T.eq(got, want, msg)
  if not vim.deep_equal(got, want) then
    error(("%s\n  got:  %s\n  want: %s"):format(msg or "not equal", vim.inspect(got), vim.inspect(want)), 2)
  end
end

---Percent-encode a path for a query string, keeping the slashes.
function T.encode(s)
  return (s:gsub("[^%w%-._~/]", function(c) return ("%%%02X"):format(c:byte()) end))
end

function T.write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

---A fresh directory, as a real path (macOS temp dirs sit behind a symlink).
function T.tmpdir()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  return assert(uv.fs_realpath(dir))
end

---Send `data` in `step`-byte pieces, `gap` ms apart, and return the response once the server closes.
---@return { status: integer, head: string, body: string }
function T.raw(port, data, step, gap)
  local out, closed = {}, false
  local tcp = uv.new_tcp()
  tcp:connect("127.0.0.1", port, function(err)
    assert(not err, err)
    tcp:read_start(function(_, chunk)
      if chunk then
        out[#out + 1] = chunk
      else
        closed = true
        tcp:close()
      end
    end)
    local i, timer = 1, uv.new_timer()
    timer:start(0, gap or 0, function()
      if i > #data then
        timer:stop()
        timer:close()
        return
      end
      tcp:write(data:sub(i, i + (step or #data) - 1))
      i = i + (step or #data)
    end)
  end)
  T.wait(function() return closed end, 5000, "the server never closed the connection")
  local resp = table.concat(out)
  local head, body = resp:match("^(.-)\r\n\r\n(.*)$")
  return { status = tonumber(head:match("^HTTP/1.1 (%d+)")), head = head, body = body }
end

---@param srv table  a started server
---@param opts? { host?: string|false, body?: string, headers?: table<string, string>, step?: integer, gap?: integer }
function T.request(srv, method, path, opts)
  opts = opts or {}
  local lines = { ("%s %s HTTP/1.1"):format(method, path) }
  if opts.host ~= false then lines[#lines + 1] = "Host: " .. (opts.host or srv.host_header) end
  for k, v in pairs(opts.headers or {}) do lines[#lines + 1] = k .. ": " .. v end
  if opts.body then lines[#lines + 1] = "Content-Length: " .. #opts.body end
  local data = table.concat(lines, "\r\n") .. "\r\n\r\n" .. (opts.body or "")
  return T.raw(srv.port, data, opts.step, opts.gap)
end

---Open the event stream of `srv`; `s.events` fills with `{ event, data }` as frames arrive.
function T.stream(srv)
  local s = { raw = "", events = {} }
  local tcp = uv.new_tcp()
  tcp:connect("127.0.0.1", srv.port, function(err)
    assert(not err, err)
    tcp:write(("GET /%s/api/events HTTP/1.1\r\nHost: %s\r\n\r\n"):format(srv.token, srv.host_header))
    tcp:read_start(function(_, chunk)
      if not chunk then
        s.closed = true
        return
      end
      s.raw = s.raw .. chunk
      local body = s.raw:match("\r\n\r\n(.*)$") or ""
      s.events = {}
      for ev, data in body:gmatch("event: ([^\n]+)\ndata: ([^\n]*)\n\n") do
        s.events[#s.events + 1] = { event = ev, data = vim.json.decode(data) }
      end
    end)
  end)
  function s.close()
    if not tcp:is_closing() then tcp:close() end
  end
  function s.names()
    return vim.tbl_map(function(e) return e.event end, s.events)
  end
  function s.last(name)
    for i = #s.events, 1, -1 do
      if s.events[i].event == name then return s.events[i].data end
    end
  end
  return s
end

---A server on a temp root with a stub app; `app` overrides the stub's functions.
function T.start_server(app, assets)
  local server = require("markdown-browser.server")
  local root = T.tmpdir()
  local ctx = { root = root, allow = {}, calls = {} }
  local stub = {
    page = function() return "<!doctype html><p>page</p>" end,
    root = function() return ctx.root end,
    allowed = function(real)
      return ctx.allow[real] or real == ctx.root or real:sub(1, #ctx.root + 1) == ctx.root .. "/"
    end,
    buffer_text = function(_, cb) cb(nil) end,
    resolve = function(_, links, cb) cb(vim.tbl_map(function() return { missing = true } end, links)) end,
    follow = function(on) ctx.calls.follow = on end,
    theme = function() return false end,
    copy = function(text) ctx.calls.copy = text end,
    open = function(url) ctx.calls.open = url end,
    edit = function(real, cb) ctx.calls.edit = real; cb(true) end,
  }
  local srv, err = server.start({
    host = "127.0.0.1", port = 0, token = "tok",
    assets = assets or { ["page.js"] = { type = "text/javascript", body = "// js" } },
    app = vim.tbl_extend("force", stub, app or {}),
  })
  assert(srv, err)
  return srv, ctx
end

return T
