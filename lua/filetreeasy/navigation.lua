local util = require("filetreeasy.util")

local M = {}

local function find_best_rg(path, view)
  local builder = require("filetreeasy.tree_builder")
  local best, blen = nil, -1
  for _, rg in ipairs(builder.get_root_nodes(view)) do
    local r = rg.path or ""
    if util.is_under(path, r) and #r > blen then best, blen = rg, #r end
  end
  return best
end

local function find_child(dir, name)
  for _, child in ipairs(dir.children or {}) do
    if child.filename == name then return child end
  end
  return nil
end

-- Walk path components through the tree starting from fs_ghost. Each
-- intermediate directory is opened (which loads it). A component missing from
-- an already loaded directory triggers one reload of that directory.
local function walk_to(fs_ghost, parts, view)
  local nf = require("filetreeasy.node_factory")

  if not fs_ghost.children then nf.activate(fs_ghost, view) end

  local dir = fs_ghost
  local node
  for i, part in ipairs(parts) do
    node = find_child(dir, part)
    if not node then
      nf.refresh_dir(dir, view)
      node = find_child(dir, part)
    end
    if not node then return nil end
    if i < #parts then
      if not node.is_dir then return nil end
      view:set_open(node, true)
      if not node.children then return nil end
      dir = node
    end
  end
  return node
end

function M.reveal(path, view)
  if not view or util.is_url(path) then return end

  local roots   = require("filetreeasy.roots")
  local ft      = require("filetreeasy")
  local builder = require("filetreeasy.tree_builder")

  path = util.norm(path)

  -- 1. File under one of the displayed roots.
  local rg = find_best_rg(path, view)

  -- 2. File under a registered root that is not displayed: show it.
  if not rg then
    local global_root = roots.find_best(path)
    if global_root then
      ft.add_alt_root(view, global_root)
      rg = find_best_rg(path, view)
    end
  end

  -- 3. Not found anywhere: add the parent directory as a new alt root.
  if not rg then
    local parent = util.parent(path)
    if vim.fn.isdirectory(parent) == 0 then return end
    roots.add(parent, { alt = true })
    ft.add_alt_root(view, parent)
    rg = find_best_rg(path, view)
    if not rg then return end
  end

  local fs_ghost = builder.get_fs_ghost(rg)
  if not fs_ghost then return end

  local rel = rg.path == "/" and path:sub(2) or path:sub(#rg.path + 2)
  if rel == "" then
    if not fs_ghost.ghost and not view:is_node_visible(fs_ghost) then
      view:goto_node(fs_ghost)
    end
    return
  end

  if rg.is_alt and not view.open[rg] then view:set_open(rg, true) end

  local target = walk_to(fs_ghost, vim.split(rel, "/", { plain = true }), view)
  if target and not view:is_node_visible(target) then
    view:goto_node(target)
  end
end

return M
