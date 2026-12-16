-- How the page gets shown. An opener is `open(url, ctx) -> handle?`; a handle may have
-- `alive(): boolean`, `focus()` and `close()`, all optional.
local M = {}

M.grace_ms = 5000 -- a page just opened has not connected yet

local function warn(msg) vim.notify("markdown-browser: " .. msg, vim.log.levels.WARN) end

---Command line for a template: a list gets `{url}` replaced in every item, a string runs in the shell.
---@param template string|string[]
---@return string[]
function M.expand(template, url)
  if type(template) == "table" then
    return vim.tbl_map(function(item) return (item:gsub("{url}", function() return url end)) end, template)
  end
  local line = template:gsub("{url}", function() return vim.fn.shellescape(url) end)
  return { vim.o.shell, vim.o.shellcmdflag, line }
end

local function has_url(template)
  if type(template) == "string" then return template:find("{url}", 1, true) ~= nil end
  for _, item in ipairs(template) do
    if type(item) == "string" and item:find("{url}", 1, true) then return true end
  end
  return false
end

local function system_open(url)
  local _, err = vim.ui.open(url)
  if err then warn("vim.ui.open failed: " .. err) end
  return nil -- the opener process ends at once, so there is nothing to track
end

local function template_open(template, url)
  local ok, proc = pcall(vim.system, M.expand(template, url), { detach = false })
  if not ok then
    warn("could not run the opener: " .. tostring(proc))
    return nil
  end
  return {
    alive = function() return not proc:is_closing() end,
    close = function()
      if not proc:is_closing() then proc:kill(15) end
    end,
  }
end

local function rex(args)
  return vim.system(vim.list_extend({ "rex" }, args), { text = true }):wait(10000)
end

local function rex_handle(id)
  return {
    alive = function()
      local r = rex({ "block", "ls", "--json" })
      local ok, data = pcall(vim.json.decode, r.stdout or "")
      if r.code ~= 0 or not ok or type(data) ~= "table" then return false end
      for _, b in ipairs(data.blocks or {}) do
        if b.block_id == id then return true end
      end
      return false
    end,
    focus = function() rex({ "focus", id }) end,
    close = function() rex({ "block", "close", id }) end,
  }
end

-- Outside Rex there is no pane to make: fall back to the system browser, loudly.
local function rex_open(head, url)
  if not vim.env.REX_BLOCK then
    warn("REX_BLOCK is not set (not inside Rex); opening the system browser instead")
    return system_open(url)
  end
  local args = vim.list_extend(head(), { "--json", "--", "terminal-browser", "open", url })
  local r = rex(args)
  local ok, data = pcall(vim.json.decode, r.stdout or "")
  local id = ok and type(data) == "table" and type(data.block_ids) == "table" and data.block_ids[1]
  if r.code ~= 0 or not id then
    warn("rex could not open the page: " .. vim.trim(r.stderr or r.stdout or ""))
    return nil
  end
  return rex_handle(id)
end

local PRESETS = {
  rex_split = function(url)
    return rex_open(function()
      return { "split", "-b", vim.env.REX_BLOCK, "--split=right", "--focus=false", "--label", "markdown-browser" }
    end, url)
  end,
  rex_tab = function(url)
    return rex_open(function()
      return { "window", "new", "markdown-browser", "--focus=false" }
    end, url)
  end,
  system = system_open,
}

M.presets = vim.tbl_keys(PRESETS)
table.sort(M.presets)

---@param spec string|string[]|function  the `open` option
---@return fun(url: string, ctx: { buf: integer, path?: string }): table?
function M.build(spec)
  if type(spec) == "function" then return spec end
  if type(spec) == "string" and PRESETS[spec] then return PRESETS[spec] end
  if (type(spec) == "string" or type(spec) == "table") and has_url(spec) then
    return function(url) return template_open(spec, url) end
  end
  error("markdown-browser: `open` must be rex_split, rex_tab, system, a command with {url} or a function; got "
    .. vim.inspect(spec), 0)
end

---Reuse the page that is already there? Cheapest evidence first: `alive` may run a command.
---@param handle? table
---@param connected boolean  a page is on the event stream
---@param since_ms? number   time since the last open, nil when there was none
function M.reusable(handle, connected, since_ms)
  if connected then return true end
  if since_ms and since_ms < M.grace_ms then return true end
  if not (handle and type(handle.alive) == "function") then return false end
  local ok, alive = pcall(handle.alive)
  return ok and alive == true
end

return M
