local T = require("helpers")
local resolve = require("markdown-browser.resolve")
local eq = T.eq

local ROOT = "/vault"
local ctx = { from = ROOT .. "/notes/a.md", root = ROOT }

---A resolver that records its calls and answers when told to (or at once with `auto`).
local function recorder(auto)
  local r = { calls = {}, pending = {} }
  r.fn = function(links, c, done)
    r.calls[#r.calls + 1] = { dests = vim.tbl_map(function(l) return l.dest end, links), ctx = c }
    if auto then
      done(vim.tbl_map(function(l) return auto(l) end, links))
    else
      r.pending[#r.pending + 1] = { links = links, done = done }
    end
  end
  return r
end

local function ask(res, c, dests)
  local out = { n = 0 }
  res:ask(c, vim.tbl_map(function(d) return { dest = d } end, dests), function(results)
    out.results, out.n = results, out.n + 1
  end)
  return out
end

local found = function(l) return { path = "/vault/" .. l.dest .. ".md" } end

T.test("resolve: one call per batch, answers in order", function()
  local rec = recorder(found)
  local out = ask(resolve.new({ resolver = rec.fn }), ctx, { "b", "a", "c" })
  eq(#rec.calls, 1)
  eq(rec.calls[1].dests, { "b", "a", "c" })
  eq(rec.calls[1].ctx, ctx)
  eq(out.n, 1)
  eq(out.results, { { path = "/vault/b.md" }, { path = "/vault/a.md" }, { path = "/vault/c.md" } })
end)

T.test("resolve: a destination is never in flight twice", function()
  local rec = recorder()
  local res = resolve.new({ resolver = rec.fn })
  local first = ask(res, ctx, { "a", "a", "b" })
  eq(rec.calls[1].dests, { "a", "b" }, "a repeated destination is asked once")
  local second = ask(res, ctx, { "a", "c" })
  eq(#rec.calls, 2)
  eq(rec.calls[2].dests, { "c" }, "a is already in flight")
  rec.pending[2].done({ { path = "/vault/c.md" } })
  eq(second.n, 0, "the second ask still waits for a")
  rec.pending[1].done({ { path = "/vault/a.md" }, { path = "/vault/b.md" } })
  eq(first.results, { { path = "/vault/a.md" }, { path = "/vault/a.md" }, { path = "/vault/b.md" } })
  eq(second.results, { { path = "/vault/a.md" }, { path = "/vault/c.md" } })
  eq({ first.n, second.n }, { 1, 1 })
end)

T.test("resolve: answers are cached per document directory", function()
  local rec = recorder(found)
  local res = resolve.new({ resolver = rec.fn })
  ask(res, ctx, { "a" })
  ask(res, { from = ROOT .. "/notes/other.md", root = ROOT }, { "a" })
  eq(#rec.calls, 1, "same directory, same destination")
  ask(res, { from = ROOT .. "/elsewhere/x.md", root = ROOT }, { "a" })
  eq(#rec.calls, 2, "another directory asks again")
  ask(res, { root = ROOT }, { "a" })
  eq(#rec.calls, 3, "an unnamed buffer resolves from the root")
  ask(res, { root = ROOT }, { "a" })
  eq(#rec.calls, 3)
end)

T.test("resolve: missing answers expire after the ttl, found ones do not", function()
  local clock = 0
  local rec = recorder(function(l) return l.dest == "gone" and { missing = true } or found(l) end)
  local res = resolve.new({ resolver = rec.fn, ttl_ms = 5000, now = function() return clock end })
  ask(res, ctx, { "gone", "here" })
  clock = 4999
  ask(res, ctx, { "gone", "here" })
  eq(#rec.calls, 1, "still fresh at 4999 ms")
  clock = 5000
  local out = ask(res, ctx, { "gone", "here" })
  eq(#rec.calls, 2)
  eq(rec.calls[2].dests, { "gone" }, "only the expired destination is asked again")
  eq(out.results, { { missing = true }, { path = "/vault/here.md" } })
  clock = 1e9
  ask(res, ctx, { "here" })
  eq(#rec.calls, 2, "a resolved link stays cached until a save")
end)

T.test("resolve: clear() forgets one root", function()
  local rec = recorder(found)
  local res = resolve.new({ resolver = rec.fn })
  local other = { from = "/other/x.md", root = "/other" }
  ask(res, ctx, { "a" })
  ask(res, other, { "a" })
  res:clear(ROOT)
  ask(res, ctx, { "a" })
  ask(res, other, { "a" })
  eq(#rec.calls, 3, "only the saved root asks again")
  res:clear()
  ask(res, other, { "a" })
  eq(#rec.calls, 4)
end)

T.test("resolve: a slow resolver times out, shows its error, and is heard from no more", function()
  local rec = recorder()
  local res = resolve.new({ resolver = rec.fn, timeout_ms = 30 })
  local out = ask(res, ctx, { "a", "b" })
  T.wait(function() return out.n == 1 end, 1000, "no answer after the timeout")
  assert(out.results[1].error:find("more than 30 ms", 1, true), vim.inspect(out.results))
  eq(out.results[1], out.results[2])
  rec.pending[1].done({ { path = "/vault/a.md" }, { path = "/vault/b.md" } }) -- too late
  eq(out.n, 1, "a late answer does not call back again")
  ask(res, ctx, { "a" })
  eq(#rec.calls, 1, "the failure is remembered for the ttl instead of asked again at once")
end)

T.test("resolve: a resolver that throws, or answers badly, leaves errors", function()
  local res = resolve.new({ resolver = function() error("boom") end })
  local out = ask(res, ctx, { "a" })
  eq(out.n, 1)
  assert(out.results[1].error:find("boom"), vim.inspect(out.results))

  res = resolve.new({ resolver = function(_, _, done) done({ { path = "/x.md" } }) end })
  out = ask(res, ctx, { "a", "b" })
  eq(out.results[1], { path = "/x.md" })
  assert(out.results[2].error, "a missing entry is an error, not a crash")

  res = resolve.new({ resolver = function(_, _, done) done({ "nonsense" }) end })
  assert(ask(res, ctx, { "a" }).results[1].error)

  res = resolve.new({ resolver = function(_, _, done) done(nil) end })
  assert(ask(res, ctx, { "a" }).results[1].error)
end)

T.test("resolve: done may come from a libuv callback, and only counts once", function()
  local res = resolve.new({
    resolver = function(links, _, done)
      local timer = vim.uv.new_timer()
      timer:start(5, 0, function()
        timer:close()
        done(vim.tbl_map(found, links))
        done({})
      end)
    end,
  })
  local out = ask(res, ctx, { "a" })
  T.wait(function() return out.n >= 1 end)
  vim.wait(30)
  eq(out.n, 1)
  eq(out.results, { { path = "/vault/a.md" } })
end)

T.test("resolve: an answer that arrives after clear() is not cached", function()
  local rec = recorder()
  local res = resolve.new({ resolver = rec.fn })
  local out = ask(res, ctx, { "a" })
  res:clear(ROOT)
  rec.pending[1].done({ { path = "/vault/a.md" } })
  eq(out.n, 1, "the waiting page still gets its answer")
  ask(res, ctx, { "a" })
  eq(#rec.calls, 2)
end)

T.test("resolve: no links is answered at once", function()
  local out = ask(resolve.new({ resolver = recorder().fn }), ctx, {})
  eq(out.results, {})
end)

T.test("default resolver: beside the document, then from the root", function()
  local root = T.tmpdir()
  for _, f in ipairs({ "top.md", "notes/sib.md", "notes/same.md", "same.md", "x/y.md", "notes/sub.md.md" }) do
    T.write(root .. "/" .. f, "# " .. f)
  end
  local from = root .. "/notes/doc.md"
  local function one(dest, c)
    local got
    resolve.default({ { dest = dest } }, c or { from = from, root = root }, function(r) got = r end)
    T.wait(function() return got ~= nil end)
    return got[1]
  end
  eq(one("sib"), { path = root .. "/notes/sib.md" })
  eq(one("top"), { path = root .. "/top.md" }, "falls back to the root")
  eq(one("same"), { path = root .. "/notes/same.md" }, "beside the document wins")
  eq(one("x/y"), { path = root .. "/x/y.md" })
  eq(one("../top"), { path = root .. "/top.md" })
  eq(one("top.md"), { path = root .. "/top.md" }, "a destination that already ends in .md")
  eq(one("nope"), { missing = true })
  eq(one("top", { root = root }), { path = root .. "/top.md" }, "an unnamed buffer")
  eq(one("dir"), { missing = true }, "a directory is not a note")
  vim.fn.mkdir(root .. "/dir.md", "p")
  eq(one("dir"), { missing = true })
  local outside = T.tmpdir()
  T.write(outside .. "/secret.md", "# outside")
  vim.uv.fs_symlink(outside .. "/secret.md", root .. "/notes/secret.md")
  eq(one("secret"), { missing = true }, "a symlink cannot broaden the preview root")
end)

T.test("resolve: an adapter can fail a single link with { error = text }", function()
  local res = resolve.new({
    resolver = function(_, _, done) done({ { path = "/vault/a.md" }, { error = "notes: exit 2" } }) end,
  })
  eq(ask(res, ctx, { "a", "b" }).results, { { path = "/vault/a.md" }, { error = "notes: exit 2" } })
end)
