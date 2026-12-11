-- Git status plugin.
--
-- Statuses come from an asynchronous `git status --porcelain -z` per
-- repository. Untracked and ignored directories are reported as a single
-- entry and apply to everything below them. A status refresh is requested on
-- BufWritePost, FocusGained, ShellCmdPost, TermLeave, filesystem changes in
-- the tree and changes inside the repository's git directory (index, HEAD...).
-- The status icon is the area "git_status" of the label; node._git_status holds
-- the status of the node (false without status).

local util = require("filetreeasy.util")
local uv   = vim.uv or vim.loop

local M = {}

M.default_colors = {
  git_staged        = { fg = "#9ece6a" },
  git_modified      = { fg = "#e0af68" },
  git_untracked     = { fg = "#7dcfff" },
  git_ignored       = { fg = "#565f89" },
  git_conflict      = { fg = "#f7768e" },
  git_conflict_name = { fg = "#f7768e", underline = true },
  git_deleted       = { fg = "#f7768e" },
  git_renamed       = { fg = "#bb9af7" },
}

local ICONS = {
  staged = "●", modified = "✚", deleted = "✖", renamed = "➜",
  untracked = "?", ignored = "◌", conflict = "═",
}

-- ── repository discovery (module-level cache, filesystem only) ────────────────

local _root_cache = {}  -- dir -> git_root | false

local function git_root_of(dir)
  local cached = _root_cache[dir]
  if cached ~= nil then return cached end
  local visited = {}
  local cur, root = dir, false
  while true do
    if _root_cache[cur] ~= nil then root = _root_cache[cur]; break end
    visited[#visited + 1] = cur
    if uv.fs_stat(util.join(cur, ".git")) then root = cur; break end
    local up = util.parent(cur)
    if up == cur then break end
    cur = up
  end
  for _, d in ipairs(visited) do _root_cache[d] = root end
  return root
end

-- Git directory of a work tree (".git" or the target of a ".git" file).
local function git_dir_of(root)
  local dotgit = util.join(root, ".git")
  local st = uv.fs_stat(dotgit)
  if not st then return nil end
  if st.type == "directory" then return dotgit end
  local f = io.open(dotgit, "r")
  if not f then return nil end
  local line = f:read("*l") or ""
  f:close()
  local gd = line:match("^gitdir:%s*(.-)%s*$")
  if not gd or gd == "" then return nil end
  if gd:sub(1, 1) ~= "/" then gd = util.join(root, gd) end
  return util.norm(gd)
end

-- ── status parsing ────────────────────────────────────────────────────────────

local function xy_to_status(x, y)
  if (x=="D" and y=="D") or (x=="A" and y=="A") or x=="U" or y=="U" then return "conflict" end
  if x=="?" and y=="?" then return "untracked" end
  if x=="!" and y=="!" then return "ignored"   end
  if y=="D"            then return "deleted"   end
  if y=="M" or y=="T"  then return "modified"  end
  if x=="R"            then return "renamed"   end
  if x~=" " and x~="?" then return "staged"    end
end

-- Parse `git status --porcelain -z` output into { files = {}, dirs = {} },
-- both keyed by absolute path.
local function parse_status(root, out)
  local result = { files = {}, dirs = {} }
  local tokens = vim.split(out, "\0", { plain = true })
  local i = 1
  while i <= #tokens do
    local tok = tokens[i]
    i = i + 1
    if #tok > 3 then
      local x, y, path = tok:sub(1, 1), tok:sub(2, 2), tok:sub(4)
      if x == "R" or x == "C" then i = i + 1 end
      local status = xy_to_status(x, y)
      if status then
        if path:sub(-1) == "/" then
          result.dirs[util.join(root, path:sub(1, -2))] = status
        else
          result.files[util.join(root, path)] = status
        end
      end
    end
  end
  return result
end

local function lookup(st, root, path)
  local s = st.files[path]
  if s then return s end
  local p = path
  while #p > #root do
    s = st.dirs[p]
    if s then return s end
    local up = util.parent(p)
    if up == p then break end
    p = up
  end
  return nil
end

-- ── per-view state ────────────────────────────────────────────────────────────

local function gs(view)
  return view._filetreeasy.git
end

-- Re-evaluate the status of every loaded node under root and update the
-- nodes whose status changed.
local function apply(view, root)
  local g      = gs(view)
  local st     = g.repos[root] and g.repos[root].status
  if not st then return end
  local tree_m = require("treeasy").tree
  for path, set in pairs(view._filetreeasy.nodes) do
    if util.is_under(path, root) then
      local status = lookup(st, root, path) or false
      for node in pairs(set) do
        if not node.ghost and not node.is_root_ghost and node._git_status ~= status then
          node._git_status = status
          tree_m.update_node(node)
        end
      end
    end
  end
end

local function watch_git_dir(view, root)
  local gd = git_dir_of(root)
  if not gd then return end
  view._filetreeasy.watcher:watch("git:" .. root, gd, function()
    M.request(view, root)
  end)
end

-- Run `git status` for root unless a run is in progress, in which case one
-- more run is queued.
function M.request(view, root)
  local g = gs(view)
  if not g or g.closed then return end
  local repo = g.repos[root]
  if not repo then
    repo = {}
    g.repos[root] = repo
    watch_git_dir(view, root)
  end
  if repo.running then
    repo.pending = true
    return
  end
  repo.running = true
  local ok = pcall(vim.system, {
    "git", "--no-optional-locks", "-C", root,
    "status", "--porcelain", "-z", "--untracked-files=normal", "--ignored",
  }, { text = true }, function(res)
    vim.schedule(function()
      repo.running = false
      if g.closed then return end
      if res.code == 0 then
        repo.status = parse_status(root, res.stdout or "")
      else
        repo.status = { files = {}, dirs = {} }
      end
      apply(view, root)
      if repo.pending then
        repo.pending = false
        M.request(view, root)
      end
    end)
  end)
  if not ok then repo.running = false end
end

local function request_all(view)
  for root in pairs(gs(view).repos) do M.request(view, root) end
end

local function status_of(node, view)
  local root = git_root_of(node.is_dir and node.path or util.parent(node.path))
  if not root then return false end
  local repo = gs(view).repos[root]
  if not repo or not repo.status then
    M.request(view, root)
    return nil
  end
  return lookup(repo.status, root, node.path) or false
end

-- ── init / teardown ───────────────────────────────────────────────────────────

function M.init(view)
  local fte = view._filetreeasy

  fte.git = { repos = {}, closed = false }

  table.insert(fte.label_fns, function(node, label, v)
    local status = node._git_status
    if status == nil and v then
      status = status_of(node, v)
      node._git_status = status
    end
    if not status then return label end
    local icon_tag = "<a:git_status><c:git_" .. status .. ">" .. (ICONS[status] or "·") .. "</c></a> "
    if status == "conflict" then
      label = "<c:git_conflict_name>" .. label .. "</c>"
    end
    return icon_tag .. label
  end)

  local aug = vim.api.nvim_create_augroup("filetreeasy_git_" .. view.buffer, { clear = true })
  fte.git.aug = aug

  vim.api.nvim_create_autocmd("BufWritePost", {
    group    = aug,
    callback = function(args)
      local name = vim.api.nvim_buf_get_name(args.buf)
      if name == "" or util.is_url(name) then return end
      local root = git_root_of(util.parent(name))
      if root then M.request(view, root) end
    end,
  })
  vim.api.nvim_create_autocmd({ "FocusGained", "ShellCmdPost", "TermLeave" }, {
    group    = aug,
    callback = function()
      _root_cache = {}
      request_all(view)
    end,
  })

  table.insert(fte.hooks.fs_change, function(dir_path)
    local root = git_root_of(dir_path)
    if root then M.request(view, root) end
  end)
  table.insert(fte.hooks.root_change, function()
    _root_cache = {}
    request_all(view)
  end)
end

function M.teardown(view)
  local g = gs(view)
  if not g then return end
  g.closed = true
  if g.aug then pcall(vim.api.nvim_del_augroup_by_id, g.aug) end
  for root in pairs(g.repos) do
    view._filetreeasy.watcher:unwatch("git:" .. root)
  end
end

return M
