local M = {}

local function views() return require("filetreeasy.views") end

-- ── setup ─────────────────────────────────────────────────────────────────────

function M.setup(opts)
  if not require("treeasy").tree.set_children then
    vim.notify("[filetreeasy] treeasy.nvim is too old (tree.set_children missing): update it",
      vim.log.levels.ERROR)
  end

  require("filetreeasy.config").setup(opts)
  require("filetreeasy.autocmds").setup()

  vim.api.nvim_create_user_command("FileTreeOpen",   function() M.open()   end, {})
  vim.api.nvim_create_user_command("FileTreeClose",  function() M.close()  end, {})
  vim.api.nvim_create_user_command("FileTreeToggle", function() M.toggle() end, {})
  vim.api.nvim_create_user_command("FileTreeFocus",  function() M.focus()  end, {})
  vim.api.nvim_create_user_command("FileTreeReveal", function() M.reveal() end, {})

  vim.api.nvim_create_user_command("FileTreeSetRoot", function(a)
    M.set_root(a.args ~= "" and a.args or nil)
  end, { nargs = "?", complete = "dir" })

  vim.api.nvim_create_user_command("FileTreeRootAdd", function(a)
    M.roots().add(a.args ~= "" and a.args or vim.fn.getcwd())
    M.reload()
  end, { nargs = "?", complete = "dir" })

  vim.api.nvim_create_user_command("FileTreeRootRemove", function(a)
    M.roots().remove(a.args ~= "" and a.args or vim.fn.getcwd())
    M.reload()
  end, { nargs = "?", complete = "dir" })
end

-- ── open / close / toggle / focus ────────────────────────────────────────────

-- opts: optional per-call overrides merged on top of global config.
-- When a tree is already open, it gets the focus.
function M.open(opts)
  local roots = require("filetreeasy.roots")
  if #roots.get() == 0 then roots.add(vim.fn.getcwd()) end

  local existing = views().first()
  if existing then
    vim.api.nvim_set_current_win(existing.window)
    return
  end

  local builder  = require("filetreeasy.tree_builder")
  local fte      = require("filetreeasy.config").make_fte(opts)
  local prev_win = vim.api.nvim_get_current_win()
  local tree     = builder.build(roots.entries(), fte)
  local view     = builder.open_window(tree, fte)
  builder.expand_roots(tree, view)

  if vim.api.nvim_win_is_valid(prev_win) then
    vim.api.nvim_set_current_win(prev_win)
  end
end

-- Release everything owned by view: watchers, plugin state, registry entry.
-- Runs when the view buffer is wiped out; safe to call several times.
function M.teardown(view)
  local fte = view._filetreeasy
  if not fte or fte.torn_down then return end
  fte.torn_down = true
  fte.watcher:unwatch_all()
  for _, p in ipairs(fte.plugins) do
    if p.teardown then pcall(p.teardown, view) end
  end
  views().unregister(view)
  local treeasy = require("treeasy")
  if treeasy.detach_view then treeasy.detach_view(view) end
end

function M.close()
  views().each(function(view)
    pcall(vim.api.nvim_win_close, view.window, false)
    if not vim.api.nvim_win_is_valid(view.window) then M.teardown(view) end
  end)
end

function M.toggle(opts)
  if views().first() then M.close() else M.open(opts) end
end

function M.focus()
  local view = views().first()
  if view then
    vim.api.nvim_set_current_win(view.window)
  else
    M.open()
  end
end

function M.reveal(path)
  path = path or vim.api.nvim_buf_get_name(0)
  if path == "" then return end
  local view = views().first()
  if not view then
    M.open()
    view = views().first()
  end
  if view then require("filetreeasy.navigation").reveal(path, view) end
end

-- ── roots ─────────────────────────────────────────────────────────────────────

function M.roots()
  return require("filetreeasy.roots")
end

-- First main root, or nil.
function M.main_root()
  return require("filetreeasy.roots").main()
end

-- Replace every root (main and alt) with path (default: cwd) and update the
-- open trees.
function M.set_root(path)
  require("filetreeasy.roots").set({ path or vim.fn.getcwd() })
  M.reload()
end

-- Snapshot key relocating paths below base: "@" .. relative path.
local function relocated_key(base)
  local util = require("filetreeasy.util")
  return function(node)
    local p = node.path
    if not p then return nil end
    if util.is_under(p, base) then return "@" .. p:sub(#base + 1) end
    return p
  end
end

-- Replace every root equal to or below old by the matching path below new,
-- keeping its kind (main/alt) and position, and update the open trees.
-- A root that would duplicate an existing one is dropped.
-- opts.keep_state (default true): open directories and cursor position below
-- old are carried over below new.
-- Returns the number of replaced roots.
function M.replace_root(old, new, opts)
  local util  = require("filetreeasy.util")
  local roots = require("filetreeasy.roots")
  old, new = util.norm(old), util.norm(new)
  if old == new then return 0 end

  local entries, seen, count = {}, {}, 0
  for _, e in ipairs(roots.entries()) do
    if util.is_under(e.path, old) then
      e.path = new .. e.path:sub(#old + 1)
      count  = count + 1
    end
    if not seen[e.path] then
      seen[e.path] = true
      entries[#entries + 1] = e
    end
  end
  if count == 0 then return 0 end

  local keep  = not opts or opts.keep_state ~= false
  local snaps = {}
  if keep then
    views().each(function(view)
      snaps[view] = view:snapshot({ key = relocated_key(old) })
    end)
  end

  roots.set_entries(entries)
  M.reload()

  if keep then
    views().each(function(view)
      if snaps[view] then view:restore(snaps[view], { key = relocated_key(new) }) end
    end)
  end
  return count
end

-- Register fn for a global event ("dir_open" | "dir_collapse", called with
-- (node, view)). Returns a function that removes the listener.
function M.on(event, fn)
  return require("filetreeasy.events").on(event, fn)
end

-- Call fn(view) on every open tree view.
function M.each_view(fn)
  views().each(fn)
end

-- Loaded nodes of view (including ghosts) whose path is exactly path.
function M.find_nodes(view, path)
  return require("filetreeasy.node_factory").find_nodes(view, require("filetreeasy.util").norm(path))
end

-- Update every open tree to match the root registry.
function M.reload()
  local entries = require("filetreeasy.roots").entries()
  views().each(function(view) M.reload_view(view, entries) end)
end

-- Update a single view to match entries (default: the root registry).
-- entries: list of { path, alt } tables, or list of paths with deletable_set
-- ({ [path] = true }) marking the alt roots.
function M.reload_view(view, entries, deletable_set)
  local builder = require("filetreeasy.tree_builder")
  entries = builder.normalize_entries(
    entries or require("filetreeasy.roots").entries(), deletable_set)
  builder.sync_roots(view, entries)
  for _, fn in ipairs(view._filetreeasy.hooks.root_change) do fn() end
end

-- Add an alt root to a single view.
function M.add_alt_root(view, root_path)
  local builder = require("filetreeasy.tree_builder")
  local nf      = require("filetreeasy.node_factory")
  local util    = require("filetreeasy.util")
  root_path = util.norm(root_path)

  for _, rg in ipairs(builder.get_root_nodes(view)) do
    if rg.path == root_path then return end
  end

  local ghost = view._filetreeasy.tree.root
  local node  = nf.make_alt_root_node(root_path, ghost, #ghost.children + 1, view._filetreeasy)
  require("treeasy").tree.insert_node(node)
  view:set_open(node, true)
end

return M
