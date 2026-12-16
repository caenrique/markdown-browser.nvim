-- nvim --headless -u NONE -l tests/run.lua [name-filter]
local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))
vim.opt.rtp:prepend(root)
vim.cmd("filetype on")
vim.cmd("runtime plugin/markdown-browser.lua") -- -u NONE does not load plugins
package.path = root .. "/tests/?.lua;" .. package.path

local T = require("helpers")
for _, file in ipairs(vim.fn.glob(root .. "/tests/*_spec.lua", false, true)) do dofile(file) end

local filter, failed, ran = arg[1], 0, 0
for _, t in ipairs(T.tests) do
  if not filter or t.name:find(filter, 1, true) then
    ran = ran + 1
    local ok, err = xpcall(t.fn, debug.traceback)
    io.stdout:write(("%s %s\n"):format(ok and "ok  " or "FAIL", t.name))
    if not ok then
      failed = failed + 1
      io.stdout:write("     " .. tostring(err):gsub("\n", "\n     ") .. "\n")
    end
  end
end
io.stdout:write(("\n%d tests, %d failed\n"):format(ran, failed))
os.exit(failed == 0 and 0 or 1)
