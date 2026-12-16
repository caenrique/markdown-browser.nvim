if vim.g.loaded_markdown_browser then return end
vim.g.loaded_markdown_browser = 1

local FOLLOW = { on = true, off = false } -- anything else toggles

vim.api.nvim_create_user_command("MarkdownBrowser", function(o)
  local mb = require("markdown-browser")
  local cmd, arg = o.fargs[1], o.fargs[2]
  if cmd == nil then
    mb.open()
  elseif cmd == "stop" then
    mb.stop()
  elseif cmd == "url" then
    mb.url()
  elseif cmd == "follow" and (arg == nil or arg == "toggle" or FOLLOW[arg] ~= nil) then
    mb.follow(FOLLOW[arg])
  else
    vim.notify("MarkdownBrowser: expected stop, url, follow on|off|toggle or nothing", vim.log.levels.ERROR)
  end
end, {
  nargs = "*",
  desc = "Preview the current Markdown buffer in a browser",
  complete = function(lead, line)
    local words = vim.split(vim.trim(line:sub(1, #line - #lead)), "%s+")
    local choices = #words == 1 and { "follow", "stop", "url" } or words[2] == "follow" and { "on", "off", "toggle" } or {}
    return vim.tbl_filter(function(c) return vim.startswith(c, lead) end, choices)
  end,
})
