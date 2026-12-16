local M = {}

local function gh_json(root, args, cb)
  local ok = pcall(vim.system, args, { cwd = root, text = true, timeout = 5000 }, vim.schedule_wrap(function(result)
    if result.code ~= 0 then return cb(nil) end
    local decoded, value = pcall(vim.json.decode, result.stdout)
    cb(decoded and type(value) == "table" and value or nil)
  end))
  if not ok then cb(nil) end
end

function M.lookup(root, request, cb)
  local repo, host, slug, workflow = request.url:match(
    "^(https://([%w.%-]+)/([%w_.%-]+/[%w_.%-]+))/actions/workflows/([%w_.%-]+)/badge%.svg$"
  )
  if not repo or not workflow:match("%.ya?ml$") then return cb(nil) end

  -- Authenticate only against the checkout's repository, never a host or repo chosen by Markdown.
  gh_json(root, { "gh", "repo", "view", "--json", "url,defaultBranchRef" }, function(view)
    if not view or view.url ~= repo then return cb(nil) end
    local function runs(branch)
      local args = { "gh", "api", "--hostname", host, "--method", "GET",
        "repos/" .. slug .. "/actions/workflows/" .. workflow .. "/runs", "-f", "per_page=1" }
      if branch then vim.list_extend(args, { "-f", "branch=" .. branch }) end
      if request.event then vim.list_extend(args, { "-f", "event=" .. request.event }) end
      gh_json(root, args, function(result)
        if not result or type(result.workflow_runs) ~= "table" then return cb(nil) end
        local run = result.workflow_runs[1]
        if not run and branch and not request.branch then return runs(nil) end
        if not run then return cb("no_runs") end
        cb(type(run.conclusion) == "string" and run.conclusion ~= "" and run.conclusion or run.status)
      end)
    end
    local default = type(view.defaultBranchRef) == "table" and view.defaultBranchRef.name or nil
    runs(request.branch or default)
  end)
end

return M
