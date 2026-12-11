local treeasy = require("treeasy")
local tree_m  = treeasy.tree
local node_m  = treeasy.node
local util    = require("filetreeasy.util")

local M = {}
local CLASS = "filetreeasy"

local _class_ready = false

local CORE_COLORS = {
  dir            = { fg = "#7aa2f7" },
  symlink        = { italic = true },
  current        = { fg = "#ffffff", bold = true },
  visible        = { fg = "#c0caf5" },
  modified       = { fg = "#e0af68" },
  ft_header      = { fg = "#565f89", bold = true },
  ft_root_path   = { fg = "#7aa2f7", bold = true },
  ft_root_delete = { fg = "#f7768e", bold = true },
  ft_path_mode   = { fg = "#7dcfff" },
  cut            = { fg = "#565f89", strikethrough = true },
}

local function setup_class(plugins)
  if _class_ready then return end
  _class_ready = true

  if not treeasy.get_keymap(CLASS) then
    treeasy.set_keymap(CLASS, {
      toggle_collapse = { "<CR>" },
      click           = { "<LeftRelease>" },
      open_rec        = { "<S-CR>" },
      menu            = { "m" },
    })
  end

  -- Default colors fill the names missing from the colors already set.
  local current = treeasy.get_colors(CLASS)
  local colors  = vim.deepcopy(CORE_COLORS)
  for _, p in ipairs(plugins) do
    if p.default_colors then
      for name, def in pairs(p.default_colors) do colors[name] = def end
    end
  end
  local missing = current == nil
  for name, def in pairs(current or {}) do colors[name] = def end
  for name in pairs(colors) do
    if current and current[name] == nil then missing = true end
  end
  if missing then treeasy.set_colors(CLASS, colors) end

  if not treeasy.get_symbols(CLASS) then
    treeasy.set_symbols(CLASS, {
      mid = "  ", last = "  ", vert = "  ", space = "  ",
    })
  end
end

-- ── root header ───────────────────────────────────────────────────────────────

local function root_header_text(node)
  return { "", "<c:ft_root_path>" .. node._root_ghost.path .. "</c>" }
end

local function make_root_header(root_ghost, parent, index)
  local n = node_m.new({ parent = parent, index = index })
  n._root_ghost    = root_ghost
  n.open_text      = root_header_text
  n.collapsed_text = root_header_text
  return n
end

-- ── root section ──────────────────────────────────────────────────────────────
--
-- Main root structure:
--   fte_ghost  (ghost, is_root_ghost, path)
--     root_header
--     fs_ghost   (ghost, path — children loaded by expand_root)
--
-- Alt root: a single collapsible node (see node_factory.make_alt_root_node).

-- Key of a root section among the children of the tree root.
local function section_key(path, is_alt)
  return (is_alt and "alt:" or "main:") .. path
end

local function make_main_section(root_path, parent, index, fte)
  root_path = util.norm(root_path)

  local fte_ghost = node_m.new({ parent = parent, index = index })
  fte_ghost.key           = section_key(root_path, false)
  fte_ghost.ghost         = true
  fte_ghost.is_root_ghost = true
  fte_ghost.path          = root_path
  fte_ghost.deletable     = false
  fte_ghost.children      = {}

  fte_ghost.children[1] = make_root_header(fte_ghost, fte_ghost, 1)

  local fs_ghost = node_m.new({ parent = fte_ghost, index = 2 })
  fs_ghost.ghost    = true
  fs_ghost.path     = root_path
  fs_ghost.name     = vim.fn.fnamemodify(root_path, ":t")
  fs_ghost.filename = fs_ghost.name
  fs_ghost.is_dir   = true
  fs_ghost.children = nil
  fte_ghost.children[2] = fs_ghost
  require("filetreeasy.node_factory").index_node(fs_ghost, fte)

  return fte_ghost
end

-- Build the node of a root registry entry ({ path, alt }).
function M.make_section(entry, parent, index, fte)
  if entry.alt then
    return require("filetreeasy.node_factory").make_alt_root_node(
      entry.path, parent, index, fte, entry.pinned)
  end
  return make_main_section(entry.path, parent, index, fte)
end

-- Root registry entries from entries ({ path, alt } tables) or from a list of
-- paths, in which case paths listed in deletable_set ({ [path] = true }) are
-- alt roots.
function M.normalize_entries(list, deletable_set)
  local out = {}
  for i, item in ipairs(list or {}) do
    if type(item) == "string" then
      local path = util.norm(item)
      local alt  = deletable_set ~= nil
        and (deletable_set[item] == true or deletable_set[path] == true)
      out[i] = { path = path, alt = alt }
    else
      out[i] = { path = util.norm(item.path), alt = item.alt == true, pinned = item.pinned == true }
    end
  end
  return out
end

local function header_text()
  local mode = require("filetreeasy.clipboard").path_mode() == "relative" and "[rel]" or "[abs]"
  return { "<c:ft_header>FileTreeasy.nvim</c> <a:path_mode><c:ft_path_mode>" .. mode .. "</c></a>" }
end

local function toggle_path_mode() require("filetreeasy.clipboard").toggle_path_mode() end

-- First child of the tree root. Its [abs] / [rel] button (click, or <CR> on
-- the line) toggles the path mode.
local function make_plugin_header(parent)
  local n = node_m.new({ parent = parent, index = 1 })
  n.key            = "header"
  n.open_text      = header_text
  n.collapsed_text = header_text
  n.handler["open"]     = toggle_path_mode
  n.handler["collapse"] = toggle_path_mode
  n.handler["click"]    = function(_, _, ctx)
    for _, area in ipairs(ctx.areas or {}) do
      if area == "path_mode" then toggle_path_mode(); return end
    end
  end
  return n
end

-- Re-render the header of every view.
function M.update_headers()
  require("filetreeasy.views").each(function(view)
    local root   = view._filetreeasy.tree and view._filetreeasy.tree.root
    local header = root and root.children and root.children[1]
    if header and header.key == "header" then tree_m.update_node(header) end
  end)
end

-- ── public API ────────────────────────────────────────────────────────────────

function M.build(entries, fte, deletable_set)
  entries = M.normalize_entries(entries, deletable_set)
  setup_class(fte.plugins)
  require("filetreeasy.node_factory").clear_loaded()

  local ghost = node_m.new()
  ghost.ghost    = true
  ghost.children = {}

  ghost.children[1] = make_plugin_header(ghost)

  for i, entry in ipairs(entries) do
    ghost.children[i + 1] = M.make_section(entry, ghost, i + 1, fte)
  end

  local t = tree_m.new({ class = CLASS, root = ghost })
  fte.tree = t
  return t
end

-- Make the root sections of view match entries with tree.reconcile. Sections
-- whose path and kind are unchanged are kept as is (open state, loaded
-- content, watchers).
function M.sync_roots(view, entries)
  entries     = M.normalize_entries(entries)
  local nf    = require("filetreeasy.node_factory")
  local fte   = view._filetreeasy

  local specs = { { header = true } }
  for _, entry in ipairs(entries) do specs[#specs + 1] = entry end

  local added = {}
  tree_m.reconcile(fte.tree.root, specs, {
    key = function(spec)
      if spec.header then return "header" end
      return section_key(spec.path, spec.alt)
    end,
    create = function(spec, parent)
      if spec.header then return make_plugin_header(parent) end
      local node = M.make_section(spec, parent, 1, fte)
      added[#added + 1] = node
      return node
    end,
    delete = function(node) nf.drop_node(node, view) end,
  })
  for _, rg in ipairs(added) do M.expand_root(rg, view) end
end

-- Reset the devicons highlight cache and stop every watch of fte.
function M.clear_tree(fte)
  require("filetreeasy.node_factory").clear_loaded()
  if fte and fte.watcher then fte.watcher:unwatch_all() end
end

function M.get_root_nodes(view)
  local ghost = view._filetreeasy.tree and view._filetreeasy.tree.root
  if not ghost or not ghost.children then return {} end
  local result = {}
  for _, child in ipairs(ghost.children) do
    if child.is_root_ghost then result[#result + 1] = child end
  end
  return result
end

-- For main roots: fs_ghost is children[2] of the fte_ghost.
-- For alt roots: the node itself holds children directly.
function M.get_fs_ghost(rg)
  if rg.is_alt then return rg end
  return rg.children and rg.children[2]
end

function M.open_window(tree, fte)
  local cmd = fte.side == "right" and "botright" or "topleft"
  vim.cmd(cmd .. " " .. fte.width .. "vsplit")
  local win  = vim.api.nvim_get_current_win()
  local view = treeasy.attach_tree(win, tree)
  view._filetreeasy = fte
  require("filetreeasy.views").register(view)
  require("filetreeasy.clipboard").attach(view)
  for _, p in ipairs(fte.plugins) do
    if p.init then p.init(view) end
  end
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer   = view.buffer,
    once     = true,
    callback = function() require("filetreeasy").teardown(view) end,
  })
  return view
end

-- Load and open one root section.
function M.expand_root(rg, view)
  if rg.is_alt then
    view:set_open(rg, true)
  else
    local fs = M.get_fs_ghost(rg)
    if fs then require("filetreeasy.node_factory").activate(fs, view) end
  end
end

function M.expand_roots(_, view)
  for _, rg in ipairs(M.get_root_nodes(view)) do M.expand_root(rg, view) end
end

return M
