local treeasy = require("treeasy")
local tree_m  = treeasy.tree
local node_m  = treeasy.node
local util    = require("filetreeasy.util")
local bufinfo = require("filetreeasy.bufinfo")

local uv = vim.uv or vim.loop

local M = {}

-- ── devicons (module-level cache, shared across all views) ───────────────────

local _devicons            = nil
local _icon_hls_registered = {}

local function get_devicons()
  if _devicons ~= nil then return _devicons end
  local ok, d = pcall(require, "nvim-web-devicons")
  _devicons = ok and d or false
  return _devicons
end

local function file_icon(node, fte)
  if fte.devicons then
    local d = get_devicons()
    if d then
      local icon, hl = d.get_icon(node.name, nil, { default = true })
      if icon and hl then
        if not _icon_hls_registered[hl] then
          local def = vim.api.nvim_get_hl(0, { name = hl, link = false })
          if def and next(def) then
            local colors = vim.deepcopy(treeasy.get_colors("filetreeasy") or {})
            colors[hl] = def
            treeasy.set_colors("filetreeasy", colors)
          end
          _icon_hls_registered[hl] = true
        end
        return "<c:" .. hl .. ">" .. icon .. "</c> "
      end
    end
  end
  local fi = fte.icons.file
  return (fi and fi ~= "") and (fi .. " ") or ""
end

-- ── node index (path -> set of nodes, per view) ──────────────────────────────

local function index_add(fte, node)
  if not fte then return end
  local set = fte.nodes[node.path]
  if not set then
    set = {}
    fte.nodes[node.path] = set
  end
  set[node] = true
end

local function index_remove(fte, node)
  if not node.path then return end
  local set = fte.nodes[node.path]
  if not set then return end
  set[node] = nil
  if next(set) == nil then fte.nodes[node.path] = nil end
end

-- Register a node that does not come from make_node (root sections).
function M.index_node(node, fte)
  index_add(fte, node)
end

-- All loaded nodes (including ghosts) whose path is exactly path.
function M.find_nodes(view, path)
  local out = {}
  for node in pairs(view._filetreeasy.nodes[path] or {}) do
    out[#out + 1] = node
  end
  return out
end

-- Stop watching and unindex node, without its descendants.
function M.drop_node(node, view)
  local fte = view._filetreeasy
  fte.watcher:unwatch(node)
  index_remove(fte, node)
end

-- Stop watching and unindex node and all its loaded descendants.
function M.drop_subtree(node, view)
  M.drop_node(node, view)
  if node.children then
    for _, child in ipairs(node.children) do M.drop_subtree(child, view) end
  end
end

-- ── buffer markers ────────────────────────────────────────────────────────────

local function marker_sig(path, fte)
  local st = bufinfo.state(path, fte.current_buf)
  if not st then return "" end
  return (st.current and "c" or (st.visible and "v" or ""))
    .. (st.modified and "m" or "")
end

-- Update the nodes whose current/visible/modified state changed since the
-- previous call.
function M.refresh_markers(view)
  local fte  = view._filetreeasy
  local old  = fte.marks or {}
  local new  = {}
  for path in pairs(bufinfo.index().by_path) do
    if fte.nodes[path] then
      local sig = marker_sig(path, fte)
      if sig ~= "" then new[path] = sig end
    end
  end
  local function update(path)
    for node in pairs(fte.nodes[path] or {}) do
      if not node.ghost then tree_m.update_node(node) end
    end
  end
  for path, sig in pairs(new) do
    if old[path] ~= sig then update(path) end
  end
  for path in pairs(old) do
    if not new[path] then update(path) end
  end
  fte.marks = new
end

-- ── label pipeline ────────────────────────────────────────────────────────────

local function build_label(node, fte, view)
  local label = node.name
  for _, fn in ipairs(fte.label_fns) do
    label = fn(node, label, view)
  end
  return label
end

-- ── text generation ───────────────────────────────────────────────────────────

local function make_text(node, view, is_open)
  local fte    = view._filetreeasy
  local prefix = node.is_dir
    and (is_open and fte.icons.dir_open or fte.icons.dir_closed)
    or  file_icon(node, fte)

  local label  = build_label(node, fte, view)
  local suffix = ""
  if require("filetreeasy.clipboard").is_cut(node.path) then
    label = "<c:cut>" .. label .. "</c>"
  end

  if node.is_link then
    label  = "<c:symlink>" .. label .. "</c>"
    suffix = " <c:symlink>-> " .. (node.link_target or "?") .. "</c>"
  elseif node.is_dir then
    label = "<c:dir>" .. label .. "</c>"
  else
    local st = bufinfo.state(node.path, fte.current_buf)
    if st then
      if st.current then
        label = "<c:current>" .. label .. "</c>"
      elseif st.visible then
        label = "<c:visible>" .. label .. "</c>"
      end
      if st.modified then
        suffix = suffix .. " <c:modified>" .. fte.icons.modified .. "</c>"
      end
    end
  end

  return { prefix .. label .. suffix }
end

-- ── directory scanning ────────────────────────────────────────────────────────

-- Sorted entries of dir (directories first), or nil when dir is unreadable.
local function scan(dir)
  local fd = uv.fs_scandir(dir)
  if not fd then return nil end
  local dirs, files = {}, {}
  while true do
    local name, typ = uv.fs_scandir_next(fd)
    if not name then break end
    local p = util.join(dir, name)
    if not typ or typ == "unknown" then
      local st = uv.fs_lstat(p)
      typ = st and st.type or "file"
    end
    local e = { name = name, path = p, is_link = typ == "link", is_dir = typ == "directory" }
    if e.is_link then
      e.link_target = uv.fs_readlink(p)
      local rs = uv.fs_stat(p)
      e.is_dir = rs ~= nil and rs.type == "directory"
      e.ino    = rs and rs.ino
    elseif e.is_dir then
      local st = uv.fs_stat(p)
      e.ino = st and st.ino
    end
    table.insert(e.is_dir and dirs or files, e)
  end
  local function by_name(a, b) return a.name < b.name end
  table.sort(dirs, by_name)
  table.sort(files, by_name)
  for _, f in ipairs(files) do dirs[#dirs + 1] = f end
  return dirs
end

-- ── plugin handler dispatch ───────────────────────────────────────────────────

local function run_plugin_handlers(event, node, view, ctx)
  local handlers = view._filetreeasy.plugin_handlers[event]
  if not handlers then return false end
  for _, fn in ipairs(handlers) do
    if fn(node, view, ctx) then return true end
  end
  return false
end

-- ── directory lifecycle ───────────────────────────────────────────────────────
--
-- A directory is "active" while its content is displayed (open, or ghost):
-- its children are loaded and it is watched. Collapsing a directory
-- deactivates it and its loaded descendants; opening it again refreshes it
-- and every descendant that is still marked open in the view.

local function on_dir_event(node, view)
  local cascade = M.refresh_dir(node, view)
  for _, child in ipairs(cascade) do
    if view.open[child] then M.activate(child, view) end
  end
  for _, fn in ipairs(view._filetreeasy.hooks.fs_change) do fn(node.path) end
end

local make_node

-- Child key: an entry whose name or kind (directory, link) changes is a new
-- node.
local function entry_key(e)
  return (e.is_dir and "d" or "f") .. (e.is_link and "l" or "-") .. e.name
end

-- Reload the children of node from disk with tree.reconcile. Existing child
-- nodes are kept when their name and kind are unchanged, so their open state
-- and loaded subtree survive. Starts watching node.
-- Returns the reused child directories whose inode changed (directory
-- removed and recreated): their content must be reloaded by the caller.
function M.refresh_dir(node, view)
  local fte     = view._filetreeasy
  local entries = scan(node.path) or {}

  -- children set to nil by external code: the previous children are compared
  -- (and dropped when absent) as if they were still there.
  if node.children == nil and node._loaded_children then
    node.children = node._loaded_children
  end

  local cascade = {}
  tree_m.reconcile(node, entries, {
    key    = entry_key,
    create = function(e, parent) return make_node(parent, e, 1, fte) end,
    update = function(child, e)
      if child.is_dir and child.ino ~= e.ino then
        child.ino = e.ino
        if child.children then cascade[#cascade + 1] = child end
      end
      if child.link_target ~= e.link_target then
        child.link_target = e.link_target
        return true
      end
      return false
    end,
    delete = function(child) M.drop_node(child, view) end,
  })
  node._loaded_children = node.children

  fte.watcher:watch(node, node.path, function() on_dir_event(node, view) end)
  return cascade
end

-- Refresh node and every loaded descendant marked open in the view.
function M.activate(node, view)
  M.refresh_dir(node, view)
  for _, child in ipairs(node.children or {}) do
    if child.is_dir and child.children and view.open[child] then
      M.activate(child, view)
    end
  end
end

-- Stop watching node and its loaded descendants (children stay loaded).
function M.deactivate(node, view)
  view._filetreeasy.watcher:unwatch(node)
  for _, child in ipairs(node.children or {}) do
    if child.is_dir and child.children then M.deactivate(child, view) end
  end
end

-- Alias of refresh_dir.
M.load_children = M.refresh_dir

-- ── shared handlers (one function per type, no closures) ─────────────────────

local function h_dir_open(node, view, ctx)
  run_plugin_handlers("open", node, view, ctx)
  M.activate(node, view)
  require("filetreeasy.events").emit("dir_open", node, view)
end

local function h_dir_collapse(node, view, ctx)
  run_plugin_handlers("collapse", node, view, ctx)
  M.deactivate(node, view)
  require("filetreeasy.events").emit("dir_collapse", node, view)
end

local function h_dir_enter(node, view, ctx)
  run_plugin_handlers("enter", node, view, ctx)
  view:_handle_event("toggle_collapse", node, ctx)
end

local function h_dir_click(node, view, ctx)
  if run_plugin_handlers("click", node, view, ctx) then return end
  view:_handle_event("toggle_collapse", node, ctx)
end

local function h_file_enter(node, view, ctx)
  if ctx.label_pos.col_index < 0 then return end
  if run_plugin_handlers("enter", node, view, ctx) then return end
  M.open_file(node, view)
end

local function h_file_click(node, view, ctx)
  if ctx.label_pos.col_index < 0 then return end
  if run_plugin_handlers("click", node, view, ctx) then return end
  M.open_file(node, view)
end

local function h_menu(node, view)
  require("filetreeasy.fs_ops").open_menu(node, view)
end

-- Close all buffers under an alt root, with save confirmation, then remove root.
local function close_alt_root(node, view)
  local bufs_to_close = {}
  local modified = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      local path = vim.api.nvim_buf_get_name(buf)
      if path ~= "" and util.is_under(path, node.path) then
        table.insert(bufs_to_close, buf)
        if vim.bo[buf].modified then table.insert(modified, buf) end
      end
    end
  end

  local function do_close()
    for _, buf in ipairs(bufs_to_close) do
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    require("filetreeasy.roots").remove(node.path)
    require("filetreeasy").reload()
  end

  if #modified == 0 then
    do_close()
  else
    local names = table.concat(vim.tbl_map(function(b)
      return vim.fn.fnamemodify(vim.api.nvim_buf_get_name(b), ":t")
    end, modified), ", ")
    vim.ui.input({
      prompt = #modified .. " unsaved file(s): " .. names .. ". Close anyway? [y/N]: "
    }, function(ans)
      if ans and ans:lower() == "y" then do_close() end
    end)
  end
end

-- ── alt root handlers ─────────────────────────────────────────────────────────

local function h_alt_click(node, view, ctx)
  if ctx.label_pos.col_index < 0 then return end
  for _, area in ipairs(ctx.areas or {}) do
    if area == "delete_root" then
      close_alt_root(node, view)
      return true
    end
  end
  if run_plugin_handlers("click", node, view, ctx) then return end
  view:_handle_event("toggle_collapse", node, ctx)
end

local function alt_root_text(node)
  local path_tag = "<c:ft_root_path>" .. node.path .. "</c>"
  return { "", "<c:ft_root_delete><a:delete_root>[X]</a></c> " .. path_tag }
end

-- ── public: make alt root node ────────────────────────────────────────────────

function M.make_alt_root_node(root_path, parent, index, fte, pinned)
  root_path = util.norm(root_path)
  local n = node_m.new({ parent = parent, index = index })
  n.path          = root_path
  n.name          = vim.fn.fnamemodify(root_path, ":t")
  n.filename      = n.name
  n.is_dir        = true
  n.is_root_ghost = true
  n.is_alt        = true
  n.deletable     = true
  n.pinned        = pinned or false
  n.key           = "alt:" .. root_path  -- section key, see tree_builder.sync_roots
  n.children      = nil  -- loaded when opened
  n.open_text      = alt_root_text
  n.collapsed_text = alt_root_text
  n.handler["open"]     = h_dir_open
  n.handler["collapse"] = h_dir_collapse
  n.handler["enter"]    = h_dir_enter
  n.handler["click"]    = h_alt_click
  n.handler["menu"]     = h_menu
  index_add(fte, n)
  return n
end

-- ── shared text wrappers ──────────────────────────────────────────────────────
-- open_text / collapsed_text receive (node, view) per treeasy API.

local function dir_open_text(node, view)      return make_text(node, view, true)  end
local function dir_collapsed_text(node, view) return make_text(node, view, false) end
local function file_text(node, view)          return make_text(node, view, false) end

-- ── node constructor ──────────────────────────────────────────────────────────

make_node = function(parent, e, index, fte)
  local n = node_m.new({ parent = parent, index = index })
  n.path        = e.path
  n.name        = e.name
  n.filename    = e.name
  n.is_dir      = e.is_dir
  n.is_link     = e.is_link
  n.link_target = e.link_target
  n.ino         = e.ino

  if e.is_dir then
    n.children       = nil
    n.open_text      = dir_open_text
    n.collapsed_text = dir_collapsed_text
    n.handler["open"]     = h_dir_open
    n.handler["collapse"] = h_dir_collapse
    n.handler["enter"]    = h_dir_enter
    n.handler["click"]    = h_dir_click
  else
    n.open_text      = file_text
    n.collapsed_text = file_text
    n.handler["enter"] = h_file_enter
    n.handler["click"] = h_file_click
  end
  n.handler["menu"] = h_menu

  index_add(fte, n)
  return n
end

-- ── public API ────────────────────────────────────────────────────────────────

-- Call fn(node) on every loaded file/dir node (ghosts excluded).
-- Return true from fn to stop early.
function M.walk_loaded(view, fn)
  for _, set in pairs(view._filetreeasy.nodes) do
    for node in pairs(set) do
      if not node.ghost and fn(node) then return end
    end
  end
end

-- A loaded non-ghost node matching path exactly, or nil.
function M.find_loaded_node(view, path)
  for node in pairs(view._filetreeasy.nodes[path] or {}) do
    if not node.ghost then return node end
  end
  return nil
end

function M.clear_loaded()
  _icon_hls_registered = {}
end

function M.open_file(node, view)
  -- If the file is already visible in a window, just focus it.
  local bufnr = bufinfo.find(node.path)
  if bufnr then
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if win ~= view.window and vim.api.nvim_win_get_buf(win) == bufnr then
        vim.api.nvim_set_current_win(win)
        return
      end
    end
  end
  -- Use last known edit window, fallback to get_edit_win.
  local fte = view._filetreeasy
  local win = fte.last_win
  if not win or not vim.api.nvim_win_is_valid(win) or win == view.window then
    win = M.get_edit_win(view)
  end
  if win then
    vim.api.nvim_set_current_win(win)
    vim.cmd("edit " .. vim.fn.fnameescape(node.path))
  else
    vim.cmd("vsplit " .. vim.fn.fnameescape(node.path))
  end
end

function M.get_edit_win(view)
  local tree_win = view and view.window
  local cur = vim.api.nvim_get_current_win()
  if cur ~= tree_win then
    local bt = vim.bo[vim.api.nvim_win_get_buf(cur)].buftype
    if bt == "" or bt == "acwrite" then return cur end
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if win ~= tree_win and vim.api.nvim_win_get_config(win).relative == "" then
      local bt = vim.bo[vim.api.nvim_win_get_buf(win)].buftype
      if bt == "" or bt == "acwrite" then return win end
    end
  end
  return nil
end

return M
