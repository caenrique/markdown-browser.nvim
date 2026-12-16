if vim.g.loaded_markdown_browser then return end
vim.g.loaded_markdown_browser = 1

local FOLLOW = { on = true, off = false } -- anything else toggles
local OPENERS = require("markdown-browser.openers").presets

vim.api.nvim_create_user_command("MarkdownBrowser", function(o)
  local mb = require("markdown-browser")
  local cmd, arg = o.fargs[1], o.fargs[2]
  if cmd == nil then
    mb.open()
  elseif cmd == "open" and #o.fargs == 2 and vim.tbl_contains(OPENERS, arg) then
    mb.open(arg)
  elseif cmd == "stop" then
    mb.stop()
  elseif cmd == "url" then
    mb.url()
  elseif cmd == "follow" and (arg == nil or arg == "toggle" or FOLLOW[arg] ~= nil) then
    mb.follow(FOLLOW[arg])
  else
    vim.notify("MarkdownBrowser: expected open system|rex_split|rex_tab, follow on|off|toggle, stop, or url",
      vim.log.levels.ERROR)
  end
end, {
  nargs = "*",
  desc = "Preview the current Markdown buffer in a browser",
  complete = function(lead, line)
    local words = vim.split(vim.trim(line:sub(1, #line - #lead)), "%s+")
    local choices = {}
    if #words == 1 then
      choices = { "follow", "open", "stop", "url" }
    elseif #words == 2 and words[2] == "open" then
      choices = OPENERS
    elseif #words == 2 and words[2] == "follow" then
      choices = { "on", "off", "toggle" }
    end
    return vim.tbl_filter(function(c) return vim.startswith(c, lead) end, choices)
  end,
})
