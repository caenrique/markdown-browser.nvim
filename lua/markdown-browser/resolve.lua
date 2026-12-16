-- Wikilink resolution around a user function: one call per batch of unknown destinations, never
-- two for the same destination at once, answers cached per document directory, a timeout.
local uv = vim.uv

local M = {}

local function candidates(dest, dir, root)
  local list, seen = {}, {}
  local function add(p)
    p = vim.fs.normalize(p, { expand_env = false })
    if not seen[p] then
      seen[p] = true
      list[#list + 1] = p
    end
  end
  add(dir .. "/" .. dest .. ".md")
  add(root .. "/" .. dest .. ".md")
  if dest:match("%.md$") then
    add(dir .. "/" .. dest)
    add(root .. "/" .. dest)
  end
  return list
end

local function first_file(list, i, root, cb)
  local candidate = list[i]
  if not candidate then return cb(nil) end
  local function next_file() first_file(list, i + 1, root, cb) end
  uv.fs_realpath(candidate, function(err, real)
    if err or real:sub(1, #root) ~= root then return next_file() end
    uv.fs_stat(real, function(stat_err, st)
      if not stat_err and st.type == "file" then return cb(real) end
      next_file()
    end)
  end)
end

---The resolver used when the user gives none: files named after the destination.
function M.default(links, ctx, done)
  local dir = ctx.from and vim.fs.dirname(ctx.from) or ctx.root
  local root = (uv.fs_realpath(ctx.root) or ctx.root):gsub("/$", "") .. "/"
  local results, left = {}, #links
  if left == 0 then return done(results) end
  for i, link in ipairs(links) do
    first_file(candidates(link.dest, dir, ctx.root), 1, root, function(path)
      results[i] = path and { path = path } or { missing = true }
      left = left - 1
      if left == 0 then done(results) end
    end)
  end
end

-- `{ error = string }` lets an adapter fail one link, which then stays pending with the text as its tooltip.
local function valid(r)
  return type(r) == "table"
    and (type(r.path) == "string" or r.missing == true or type(r.candidates) == "table" or type(r.error) == "string")
end

local Resolver = {}
Resolver.__index = Resolver

---@param opts? { resolver?: function, timeout_ms?: integer, ttl_ms?: integer, now?: fun(): number }
function M.new(opts)
  opts = opts or {}
  return setmetatable({
    resolver = opts.resolver or M.default,
    timeout_ms = opts.timeout_ms or 2000,
    ttl_ms = opts.ttl_ms or 5000, -- how long `missing` and error answers stand
    now = opts.now or function() return uv.hrtime() / 1e6 end,
    cache = {}, -- root -> key -> { r, at }
    gen = {}, -- root -> number, bumped by clear() so late answers are not cached
    inflight = {}, -- key -> { waiters = fun(r)[] }
  }, Resolver)
end

function Resolver:lookup(root, key)
  local e = (self.cache[root] or {})[key]
  if not e then return nil end
  if e.r.path or e.r.candidates or self.now() - e.at < self.ttl_ms then return e.r end
  self.cache[root][key] = nil
end

---Forget the answers of one root (a file there was saved), or all of them.
function Resolver:clear(root)
  if root then
    self.cache[root] = nil
    self.gen[root] = (self.gen[root] or 0) + 1
  else
    self.cache = {}
    for r in pairs(self.gen) do self.gen[r] = self.gen[r] + 1 end
  end
end

function Resolver:store(root, gen, b, r)
  if (self.gen[root] or 0) == gen then
    self.cache[root] = self.cache[root] or {}
    self.cache[root][b.key] = { r = r, at = self.now() }
  end
  self.inflight[b.key] = nil
  for _, wake in ipairs(b.waiters) do wake(r) end
end

function Resolver:run(ctx, batch)
  local gen, finished = self.gen[ctx.root] or 0, false
  local timer = uv.new_timer()
  local function finish(results, err)
    if finished then return end
    finished = true
    timer:stop()
    timer:close()
    for i, b in ipairs(batch) do
      local r = results and results[i]
      if not valid(r) then r = { error = err or "the resolver gave no valid answer for this link" } end
      self:store(ctx.root, gen, b, r)
    end
  end
  timer:start(self.timeout_ms, 0, function()
    finish(nil, ("the resolver took more than %d ms"):format(self.timeout_ms))
  end)
  local links = vim.tbl_map(function(b) return b.link end, batch)
  local ok, err = pcall(self.resolver, links, ctx, function(results)
    finish(type(results) == "table" and results or nil, "the resolver answered with " .. type(results))
  end)
  if not ok then finish(nil, tostring(err)) end
end

---Answer `links` in order. `ctx` is `{ from?, root }`; `cb(results)` is called once.
---An answer is a resolver result, or `{ error = string }` for a resolver that failed or timed out.
function Resolver:ask(ctx, links, cb)
  local dir = ctx.from and vim.fs.dirname(ctx.from) or ctx.root
  local results, left, batch = {}, #links, {}
  if left == 0 then return cb(results) end
  local function settle(i, r)
    results[i] = r
    left = left - 1
    if left == 0 then cb(results) end
  end
  for i, link in ipairs(links) do
    local key = ctx.root .. "\0" .. dir .. "\0" .. link.dest
    local hit = self:lookup(ctx.root, key)
    if hit then
      settle(i, hit)
    else
      local flight = self.inflight[key]
      if not flight then
        flight = { key = key, link = link, waiters = {} }
        self.inflight[key] = flight
        batch[#batch + 1] = flight
      end
      flight.waiters[#flight.waiters + 1] = function(r) settle(i, r) end
    end
  end
  if #batch > 0 then self:run(ctx, batch) end
end

return M
