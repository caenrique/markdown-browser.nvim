local T = require("helpers")
local server = require("markdown-browser.server")
local eq = T.eq

T.test("parse: waits for the head and for the whole body", function()
  local req = "POST /t/api/copy?x=a%20b&y HTTP/1.1\r\nHost: h\r\nContent-Length: 5\r\n\r\nhello"
  for i = 1, #req - 1 do
    local r, err = server.parse(req:sub(1, i))
    assert(r == nil and err == nil, "parsed too early at byte " .. i)
  end
  local r = server.parse(req .. "EXTRA")
  eq(r.method, "POST")
  eq(r.path, "/t/api/copy")
  eq(r.query, { x = "a b", y = "" })
  eq(r.headers.host, "h")
  eq(r.body, "hello", "bytes past Content-Length are not part of the body")
end)

T.test("parse: rejects what can never become a request", function()
  eq(select(2, server.parse("nonsense\r\n\r\n")), { status = 400 })
  eq(select(2, server.parse("GET / HTTP/1.1\r\nContent-Length: x\r\n\r\n")), { status = 400 })
  eq(select(2, server.parse("POST / HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n")), { status = 413 })
  eq(select(2, server.parse("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n")), { status = 501 })
  eq(select(2, server.parse("GET / HTTP/1.1\r\nX: " .. ("a"):rep(70000))), { status = 431 })
end)

T.test("parse: decodes percent escapes", function()
  eq(server.decode("a%2Fb%20c%zz"), "a/b c%zz")
end)

T.test("http: a request sent in tiny pieces is answered", function()
  local srv, ctx = T.start_server()
  local page = T.request(srv, "GET", "/tok/", { step = 3, gap = 1 })
  eq(page.status, 200)
  eq(page.body, "<!doctype html><p>page</p>")
  local body = vim.json.encode({ text = "héllo wörld" })
  local copy = T.request(srv, "POST", "/tok/api/copy", { body = body, step = 5, gap = 1 })
  eq(copy.status, 200)
  eq(ctx.calls.copy, "héllo wörld", "the body is cut at bytes, not characters")
  srv:close()
end)

T.test("http: headers, assets from memory and the content security policy", function()
  local srv = T.start_server(nil, { ["a.js"] = { type = "text/javascript", body = ("x"):rep(1000) } })
  local page = T.request(srv, "GET", "/tok/reading-notes")
  eq(page.status, 200)
  local csp = page.head:match("Content%-Security%-Policy: ([^\r]*)")
  assert(csp:find("default-src 'self'", 1, true) and not csp:find("script-src", 1, true), csp)
  assert(not csp:find("unsafe%-inline[^;]*script") and not csp:find("unsafe-eval", 1, true), csp)
  local asset = T.request(srv, "GET", "/tok/assets/a.js")
  eq(asset.status, 200)
  eq(#asset.body, 1000)
  assert(asset.head:find("Content-Type: text/javascript", 1, true))
  eq(T.request(srv, "GET", "/tok/assets/missing.js").status, 404)
  assert(#srv.stats > 0 and srv.stats[1].ms >= 0, "request times are recorded")
  srv:close()
end)

T.test("http: a wrong token or Host is a 404 and nothing runs", function()
  local srv, ctx = T.start_server()
  eq(T.request(srv, "GET", "/tok/").status, 200)
  for _, path in ipairs({ "/", "/tok", "/wrong/reading-notes", "/tok2/", "/TOK/", "/tok/../", "/tok%2f", "/tok/reading-notes/" }) do
    eq(T.request(srv, "GET", path).status, 404, path)
  end
  for _, host in ipairs({ "localhost:" .. srv.port, "127.0.0.1:" .. srv.port, "markdown-preview.localhost:1", "evil.example:80" }) do
    eq(T.request(srv, "GET", "/tok/", { host = host }).status, 404, host)
    eq(T.request(srv, "POST", "/tok/api/copy", { host = host, body = '{"text":"x"}' }).status, 404, host)
  end
  eq(T.request(srv, "GET", "/tok/", { host = false }).status, 404, "no Host header")
  eq(T.request(srv, "POST", "/wrong/api/copy", { body = '{"text":"x"}' }).status, 404)
  eq(ctx.calls.copy, nil, "a refused request must not reach the app")
  srv:close()
end)

T.test("http: method and body checks", function()
  local srv, ctx = T.start_server()
  eq(T.request(srv, "DELETE", "/tok/").status, 405)
  eq(T.request(srv, "GET", "/tok/api/copy").status, 404)
  eq(T.request(srv, "POST", "/tok/api/copy", { body = "not json" }).status, 400)
  eq(T.request(srv, "POST", "/tok/api/copy", { body = '{"text":5}' }).status, 400)
  eq(T.request(srv, "POST", "/tok/api/follow", { body = '{"on":"yes"}' }).status, 400)
  eq(T.request(srv, "POST", "/tok/api/follow", { body = '{"on":false}' }).status, 200)
  eq(ctx.calls.follow, false)
  for _, url in ipairs({ "file:///etc/passwd", "javascript:alert(1)", "/etc/passwd", "ftp://x" }) do
    eq(T.request(srv, "POST", "/tok/api/open", { body = vim.json.encode({ url = url }) }).status, 400, url)
  end
  eq(ctx.calls.open, nil)
  for _, url in ipairs({ "https://example.com/a?b=c", "http://127.0.0.1:1/", "mailto:a@b.c" }) do
    eq(T.request(srv, "POST", "/tok/api/open", { body = vim.json.encode({ url = url }) }).status, 200, url)
    eq(ctx.calls.open, url)
  end
  -- Refused on the head alone, so the client has nothing left to send when the server closes.
  eq(T.request(srv, "POST", "/tok/api/copy", { headers = { ["Content-Length"] = tostring(17 * 1024 * 1024) } }).status, 413)
  srv:close()
end)

T.test("files: nothing outside the root is served, however it is spelled", function()
  local srv, ctx = T.start_server()
  local outside = ctx.root .. "-outside"
  T.write(outside .. "/secret.md", "SECRET")
  T.write(ctx.root .. "/a.md", "# a")
  T.write(ctx.root .. "/sub/x.txt", "text")
  vim.uv.fs_symlink(outside .. "/secret.md", ctx.root .. "/link.md")
  local name = vim.fs.basename(ctx.root)

  eq(T.request(srv, "GET", "/tok/files/a.md").body, "# a")
  eq(T.request(srv, "GET", "/tok/files/sub/x.txt").body, "text")
  eq(T.request(srv, "GET", "/tok/files/nope.png").status, 404)
  eq(T.request(srv, "GET", "/tok/files/a%00.md").status, 404)
  for _, rel in ipairs({
    "..%2f" .. name .. "-outside%2fsecret.md", "../" .. name .. "-outside/secret.md", "%2e%2e/" .. name .. "-outside/secret.md",
    "sub/..%2f..%2f" .. name .. "-outside%2fsecret.md", "link.md", "..%2f..%2f..%2f..%2f..%2fetc%2fpasswd", "%2fetc%2fpasswd",
  }) do
    local r = T.request(srv, "GET", "/tok/files/" .. rel)
    assert(r.status == 403 or r.status == 404, rel .. " answered " .. r.status)
    assert(not r.body:find("SECRET") and not r.body:find("root:"), rel .. " leaked")
  end

  local function file(path) return T.request(srv, "GET", "/tok/api/file?path=" .. T.encode(path)) end
  eq(file(ctx.root .. "/a.md").body, "# a")
  eq(file(outside .. "/secret.md").status, 403)
  eq(file(ctx.root .. "/link.md").status, 403)
  eq(file(ctx.root .. "/sub/x.txt").status, 400, "Markdown only")
  eq(file("relative.md").status, 400)
  eq(file(ctx.root .. "/missing.md").status, 404)
  ctx.allow[assert(vim.uv.fs_realpath(outside .. "/secret.md"))] = true
  eq(file(outside .. "/secret.md").body, "SECRET", "a path a resolver returned may be read")
  eq(T.request(srv, "POST", "/tok/api/edit", { body = vim.json.encode({ path = outside .. "/secret.md" }) }).status, 200)
  eq(ctx.calls.edit, assert(vim.uv.fs_realpath(outside .. "/secret.md")))
  ctx.allow = {}
  ctx.calls.edit = nil
  eq(T.request(srv, "POST", "/tok/api/edit", { body = vim.json.encode({ path = outside .. "/secret.md" }) }).status, 403)
  eq(ctx.calls.edit, nil)
  srv:close()
end)

T.test("files: the loaded buffer wins over the disk, svg is sandboxed, html is text", function()
  local srv, ctx = T.start_server({ buffer_text = function(_, cb) cb("unsaved text", "buf:2:5") end })
  T.write(ctx.root .. "/a.md", "on disk")
  T.write(ctx.root .. "/p.svg", "<svg/>")
  T.write(ctx.root .. "/p.html", "<script>1</script>")
  local doc = T.request(srv, "GET", "/tok/api/file?path=" .. T.encode(ctx.root .. "/a.md"))
  eq(doc.body, "unsaved text")
  assert(doc.head:find("X-Markdown-Revision: buf:2:5", 1, true))
  local svg = T.request(srv, "GET", "/tok/files/p.svg")
  assert(svg.head:find("Content-Type: image/svg+xml", 1, true) and svg.head:find("Content%-Security%-Policy: sandbox"))
  assert(T.request(srv, "GET", "/tok/files/p.html").head:find("Content-Type: text/plain", 1, true))
  srv:close()
end)

T.test("events: a new stream gets the current state, and only that", function()
  local srv = T.start_server()
  srv:publish("follow", { on = true })
  srv:publish("doc", { path = "/a.md", text = "one" })
  srv:publish("doc", { path = "/a.md", text = "two" })
  srv:publish("cursor", { line = 7 })
  srv:publish("forget", {})
  local s = T.stream(srv)
  T.wait(function() return #s.events >= 3 end)
  eq(s.names(), { "follow", "doc", "cursor" })
  eq(s.last("doc").text, "two", "reconnecting resends the current document")
  eq(srv:clients(), 1)
  srv:publish("doc", { path = "/b.md", text = "three" })
  T.wait(function() return s.last("doc").text == "three" end)
  s.close()
  T.wait(function() return srv:clients() == 0 end, 2000, "a closed stream is forgotten")
  srv:close()
end)

T.test("server: close frees the port and drops connections", function()
  local srv = T.start_server()
  local s = T.stream(srv)
  T.wait(function() return srv:clients() == 1 end)
  local port = srv.port
  srv:close()
  T.wait(function() return s.closed end, 2000, "the stream stays open after close")
  local refused
  local tcp = vim.uv.new_tcp()
  tcp:connect("127.0.0.1", port, function(err)
    refused = err or false
    tcp:close()
  end)
  T.wait(function() return refused ~= nil end)
  assert(refused, "the port still accepts connections")
end)
