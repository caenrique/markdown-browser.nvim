-- HTTP/1.1 and Server-Sent Events on vim.uv. Callbacks here run in libuv's fast context, so
-- nothing in this file calls the Neovim API: whatever needs it lives behind `app`, which
-- schedules itself. Every response closes its connection, which keeps the parser to one
-- request per socket; only the event stream stays open.
local uv = vim.uv

local M = {}

local MAX_HEAD, MAX_BODY, MAX_FILE = 64 * 1024, 16 * 1024 * 1024, 256 * 1024 * 1024

local STATUS = {
  [200] = "OK", [400] = "Bad Request", [403] = "Forbidden", [404] = "Not Found",
  [405] = "Method Not Allowed", [409] = "Conflict", [413] = "Payload Too Large", [431] = "Request Header Fields Too Large",
  [500] = "Internal Server Error", [501] = "Not Implemented",
}

local TYPES = { html = "text/html; charset=utf-8", json = "application/json" }

-- What /files may say a file is. Anything that could run in the page's origin (html, js, css) is
-- plain text, and `nosniff` keeps the browser from guessing otherwise.
local FILE_TYPES = {
  png = "image/png", jpg = "image/jpeg", jpeg = "image/jpeg", gif = "image/gif", webp = "image/webp",
  svg = "image/svg+xml", ico = "image/x-icon", pdf = "application/pdf", mp4 = "video/mp4",
  webm = "video/webm", mp3 = "audio/mpeg", wav = "audio/wav",
}

-- Notes are untrusted HTML: the page may run only its own scripts; the diagram iframe is
-- same-origin and loads nothing but the vendored mermaid.
local PAGE_CSP = "default-src 'self'; img-src 'self' data: https: http:; style-src 'self' 'unsafe-inline';"
  .. " object-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
-- A served SVG opened on its own must not run its scripts in the page's origin.
local SANDBOX_CSP = "sandbox; default-src 'none'; style-src 'unsafe-inline'; img-src data:"

---@param s string
function M.decode(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

---@return table? req  complete request: method, path (raw), query (decoded), headers (lowercase), body
---@return table? err  `{ status = n }` when the bytes can never become a valid request
function M.parse(buf)
  local head_end = buf:find("\r\n\r\n", 1, true)
  if not head_end then
    if #buf > MAX_HEAD then return nil, { status = 431 } end
    return nil
  end
  if head_end > MAX_HEAD then return nil, { status = 431 } end
  local head = buf:sub(1, head_end - 1)
  local method, target = head:match("^(%u+) (%S+) HTTP/1%.[01]")
  if not method then return nil, { status = 400 } end
  local headers = {}
  for name, value in head:gmatch("\r\n([^:\r\n]+):[ \t]*([^\r\n]*)") do
    name = name:lower()
    if headers[name] == nil then headers[name] = value end
  end
  if headers["transfer-encoding"] then return nil, { status = 501 } end
  local len = 0
  if headers["content-length"] then
    len = headers["content-length"]:match("^%d+$") and tonumber(headers["content-length"])
    if not len then return nil, { status = 400 } end
    if len > MAX_BODY then return nil, { status = 413 } end
  end
  local body_start = head_end + 4
  if #buf - body_start + 1 < len then return nil end
  local path, qs = target:match("^([^?]*)%??(.*)$")
  local query = {}
  for k, v in qs:gmatch("([^&=]+)=?([^&]*)") do query[M.decode(k)] = M.decode(v) end
  return {
    method = method, path = path, query = query, headers = headers,
    body = buf:sub(body_start, body_start + len - 1),
  }
end

function M.file_revision(st)
  if not st or st.type ~= "file" then return nil end
  return ("file:%s:%s:%s:%s:%s:%s:%s"):format(
    st.dev, st.ino, st.size, st.mtime.sec, st.mtime.nsec, st.ctime.sec, st.ctime.nsec
  )
end

local function read_file(path, cb)
  uv.fs_open(path, "r", 438, function(err, fd)
    if err then return cb(err) end
    uv.fs_fstat(fd, function(serr, st)
      if serr or st.type ~= "file" or st.size > MAX_FILE then
        uv.fs_close(fd)
        return cb(serr or "not a servable file")
      end
      uv.fs_read(fd, st.size, 0, function(rerr, data)
        uv.fs_close(fd)
        cb(rerr, data, st)
      end)
    end)
  end)
end

local Server = {}
Server.__index = Server

---@class MarkdownBrowserApp
---@field page fun(): string
---@field root fun(): string?                        real path of the shown document's root
---@field allowed fun(real: string): boolean         under the root, or returned by a resolver
---@field buffer_text fun(real: string, cb: fun(text: string?, revision: string?))
---@field resolve fun(from: string, links: table[], cb: fun(results: table[]?))
---@field follow fun(on: boolean)
---@field theme fun(mode: string, cb: fun(ok: boolean)): boolean
---@field outline fun(layout: string, open: boolean, cb: fun(ok: boolean)): boolean
---@field badge fun(request: { url: string, branch: string?, event: string? }, cb: fun(status: string?))
---@field task fun(request: { path: string, line: integer, source: string, checked: boolean, revision: string }, cb: fun(status: integer, text: string?, revision: string?))
---@field copy fun(text: string)
---@field open fun(url: string)
---@field edit fun(real: string, cb: fun(ok: boolean))

---@param opts { host: string, port: integer, token: string, assets: table<string, { type: string, body: string }>, app: MarkdownBrowserApp }
---@return table? server
---@return string? err
function M.start(opts)
  if opts.host ~= "127.0.0.1" then return nil, "preview can only bind to 127.0.0.1" end
  local tcp = uv.new_tcp()
  local ok, err = tcp:bind(opts.host, opts.port)
  if not ok then
    tcp:close()
    return nil, err
  end
  local self = setmetatable({
    tcp = tcp, token = opts.token, assets = opts.assets, app = opts.app,
    conns = {}, streams = {}, last = {}, stats = {},
  }, Server)
  local lok, lerr = tcp:listen(128, function(aerr)
    if not aerr then self:accept() end
  end)
  if not lok then
    tcp:close()
    return nil, lerr
  end
  self.port = tcp:getsockname().port
  self.host_header = ("markdown-preview.localhost:%d"):format(self.port)
  self.url = ("http://%s/%s/"):format(self.host_header, opts.token)
  return self
end

function Server:accept()
  local client = uv.new_tcp()
  self.tcp:accept(client)
  self.conns[client] = true
  local buf = ""
  client:read_start(function(err, chunk)
    if err or not chunk then return self:drop(client) end
    buf = buf .. chunk
    local req, bad = M.parse(buf)
    if not req and not bad then return end
    client:read_stop()
    if bad then return self:reply(client, bad.status, STATUS[bad.status]) end
    local t0 = uv.hrtime()
    local ok, derr = pcall(self.dispatch, self, client, req)
    if not ok then self:reply(client, 500, tostring(derr)) end
    self:record(req.path:gsub("^/[^/]*/", ""), t0)
  end)
end

function Server:drop(client)
  self.conns[client], self.streams[client] = nil, nil
  if not client:is_closing() then client:close() end
end

function Server:record(what, t0)
  local s = self.stats
  s[#s + 1] = { what = what, ms = (uv.hrtime() - t0) / 1e6 }
  if #s > 500 then table.remove(s, 1) end
end

---@param headers? table<string, string>
function Server:reply(client, status, body, ctype, headers)
  if client:is_closing() then return end
  body = body or ""
  local h = {
    ("HTTP/1.1 %d %s"):format(status, STATUS[status] or "Status"),
    "Content-Type: " .. (ctype or "text/plain; charset=utf-8"),
    "Content-Length: " .. #body,
    "Connection: close",
    "Cache-Control: no-store",
    "X-Content-Type-Options: nosniff",
    "Referrer-Policy: no-referrer",
  }
  for k, v in pairs(headers or {}) do h[#h + 1] = k .. ": " .. v end
  -- Two buffers go out as one writev: a 5.7 MB asset is never copied into a joined string.
  client:write({ table.concat(h, "\r\n") .. "\r\n\r\n", body }, function()
    if client:is_closing() then return end
    client:shutdown(function() self:drop(client) end)
  end)
end

function Server:json(client, status, tbl)
  self:reply(client, status, vim.json.encode(tbl), TYPES.json)
end

-- A real path the shown document may serve, or nil and a status.
function Server:check(abs, cb)
  uv.fs_realpath(abs, function(err, real)
    if err then return cb(nil, 404) end
    if not self.app.allowed(real) then return cb(nil, 403) end
    cb(real)
  end)
end

function Server:serve(client, abs, ctype_of)
  self:check(abs, function(real, status)
    if not real then return self:reply(client, status, status == 403 and "outside the root" or "not found") end
    read_file(real, function(err, data)
      if err then return self:reply(client, 404, "not found") end
      local ext = real:match("%.(%w+)$")
      local ctype, extra = ctype_of(ext and ext:lower(), real)
      self:reply(client, 200, data, ctype, extra)
    end)
  end)
end

local function file_type(ext)
  local t = FILE_TYPES[ext] or "text/plain; charset=utf-8"
  return t, ext == "svg" and { ["Content-Security-Policy"] = SANDBOX_CSP } or nil
end

function Server:stream(client)
  self.streams[client] = true
  client:write("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\n"
    .. "Connection: keep-alive\r\n\r\nretry: 1000\n\n")
  for _, ev in ipairs({ "follow", "doc", "cursor" }) do
    if self.last[ev] then client:write(self.last[ev]) end
  end
  client:read_start(function(err, chunk)
    if err or not chunk then self:drop(client) end
  end)
end

local API = {}

function API.resolve(self, client, body)
  if type(body.from) ~= "string" or body.from:find("\0", 1, true) or type(body.links) ~= "table" or #body.links > 1000 then
    return false
  end
  for i, l in ipairs(body.links) do
    if type(l) ~= "table" or type(l.dest) ~= "string" or #l.dest > 2000 or l.dest:find("\0", 1, true) then return false end
    body.links[i] = { dest = l.dest }
  end
  self.app.resolve(body.from, body.links, function(results)
    if results then self:json(client, 200, results) else self:reply(client, 403, "unknown source document") end
  end)
  return true
end

function API.follow(self, client, body)
  if type(body.on) ~= "boolean" then return false end
  self.app.follow(body.on)
  self:json(client, 200, { ok = true })
  return true
end

function API.theme(self, client, body)
  if type(body.theme) ~= "string" then return false end
  return self.app.theme(body.theme, function(saved)
    if saved then self:json(client, 200, { ok = true })
    else self:reply(client, 500, "could not save theme") end
  end)
end

function API.outline(self, client, body)
  if type(body.layout) ~= "string" or type(body.open) ~= "boolean" then return false end
  return self.app.outline(body.layout, body.open, function(saved)
    if saved then self:json(client, 200, { ok = true })
    else self:reply(client, 500, "could not save outline preference") end
  end)
end

function API.badge(self, client, body)
  local function valid_filter(value)
    return value == nil or type(value) == "string" and #value <= 255 and not value:find("%c")
  end
  if type(body.url) ~= "string" or #body.url > 2048 or not valid_filter(body.branch) or not valid_filter(body.event) then
    return false
  end
  self.app.badge(body, function(status)
    if status then self:json(client, 200, { status = status })
    else self:reply(client, 404, "workflow status unavailable") end
  end)
  return true
end

function API.task(self, client, body)
  if type(body.path) ~= "string" or body.path:find("\0", 1, true)
    or type(body.line) ~= "number" or body.line < 1 or body.line > 2147483647 or body.line % 1 ~= 0
    or type(body.source) ~= "string" or type(body.checked) ~= "boolean"
    or type(body.revision) ~= "string" or #body.revision > 160 then return false end
  self.app.task(body, function(status, text, revision)
    if status == 200 then self:json(client, status, { ok = true, text = text, revision = revision })
    else self:reply(client, status, text) end
  end)
  return true
end

function API.copy(self, client, body)
  if type(body.text) ~= "string" then return false end
  self.app.copy(body.text)
  self:json(client, 200, { ok = true })
  return true
end

-- Only web and mail links leave through vim.ui.open; anything else could start a program.
function API.open(self, client, body)
  if type(body.url) ~= "string" or not body.url:match("^https?://") and not body.url:match("^mailto:") then
    return false
  end
  self.app.open(body.url)
  self:json(client, 200, { ok = true })
  return true
end

function API.edit(self, client, body)
  if type(body.path) ~= "string" or not body.path:match("^/") then return false end
  self:check(body.path, function(real, status)
    if not real then return self:reply(client, status, "not allowed") end
    self.app.edit(real, function(opened)
      if opened then self:json(client, 200, { ok = true })
      else self:reply(client, 500, "could not edit the file; check Neovim for details") end
    end)
  end)
  return true
end

function Server:dispatch(client, req)
  local prefix = "/" .. self.token .. "/"
  if req.headers.host ~= self.host_header or req.path:sub(1, #prefix) ~= prefix then
    return self:reply(client, 404, "not found")
  end
  local rest = req.path:sub(#prefix + 1)
  local api = rest:match("^api/(%w+)$")
  if req.method == "POST" and API[api or ""] then
    local ok, body = pcall(vim.json.decode, req.body)
    if not (ok and type(body) == "table" and API[api](self, client, body)) then
      self:reply(client, 400, "bad request")
    end
    return
  end
  if req.method ~= "GET" then return self:reply(client, 405, "method not allowed") end

  -- The slug is display-only; relative assets and API routes stay under /TOKEN/.
  if rest == "" or rest:match("^[a-z0-9][a-z0-9%-]*$") then
    return self:reply(client, 200, self.app.page(), TYPES.html, { ["Content-Security-Policy"] = PAGE_CSP })
  elseif rest:sub(1, 7) == "assets/" then
    local asset = self.assets[M.decode(rest:sub(8))]
    if not asset then return self:reply(client, 404, "not found") end
    return self:reply(client, 200, asset.body, asset.type, { ["Cache-Control"] = "private, max-age=3600" })
  elseif rest == "api/events" then
    return self:stream(client)
  elseif rest == "api/file" then
    local want = req.query.path
    if not (want and want:match("^/") and (want:lower():match("%.md$") or want:lower():match("%.markdown$"))) then
      return self:reply(client, 400, "need an absolute Markdown path")
    end
    -- The loaded buffer wins over the disk: it may hold unsaved text.
    return self:check(want, function(real, status)
      if not real then return self:reply(client, status, status == 403 and "outside the root" or "not found") end
      self.app.buffer_text(real, function(text, revision)
        if text then return self:reply(client, 200, text, nil, { ["X-Markdown-Revision"] = revision }) end
        read_file(real, function(err, data, st)
          if err then return self:reply(client, 404, "not found") end
          self:reply(client, 200, data, nil, { ["X-Markdown-Revision"] = M.file_revision(st) })
        end)
      end)
    end)
  elseif rest:sub(1, 6) == "files/" then
    local root = self.app.root()
    local rel = M.decode(rest:sub(7))
    if not root or rel:find("\0", 1, true) then return self:reply(client, 404, "not found") end
    return self:serve(client, root .. "/" .. rel, file_type)
  end
  self:reply(client, 404, "not found")
end

---@param event "doc"|"cursor"|"follow"|"activate"|"forget"|"close"
function Server:publish(event, data)
  local frame = ("event: %s\ndata: %s\n\n"):format(event, vim.json.encode(data))
  if event == "doc" or event == "cursor" or event == "follow" then self.last[event] = frame end
  for client in pairs(self.streams) do client:write(frame) end
end

function Server:clients()
  local n = 0
  for _ in pairs(self.streams) do n = n + 1 end
  return n
end

-- Drops every event stream, as a restarted connection would; the page reconnects by itself.
function Server:drop_streams()
  for client in pairs(self.streams) do self:drop(client) end
end

function Server:close()
  for client in pairs(self.conns) do
    if not client:is_closing() then client:close() end
  end
  self.conns, self.streams = {}, {}
  if not self.tcp:is_closing() then self.tcp:close() end
end

return M
