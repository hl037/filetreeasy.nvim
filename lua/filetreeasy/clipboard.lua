-- Yank / cut / paste of files through vim registers.
--
-- Yank and cut write the paths (absolute, or relative to the cwd in relative
-- path mode) of the selected nodes to the register
-- given before the command ("ayy, "+y in visual mode...). Cut also records the
-- paths as pending: they are drawn with the `cut` color until the cut is
-- cancelled or pasted. Paste reads the paths of the register and opens a popup
-- (path_popup) listing the destination paths in the directory under the
-- cursor. The files are moved when the register holds exactly the pending cut
-- paths, copied otherwise.

local util   = require("filetreeasy.util")
local fs_ops = require("filetreeasy.fs_ops")

local M = {}

local function err(msg) vim.notify("[filetreeasy] " .. msg, vim.log.levels.ERROR) end

-- Pending cut: ordered list of paths and set of the same paths.
local cut = { list = {}, set = {} }

function M.is_cut(path)
  return cut.set[path] == true
end

-- Re-render the nodes of paths in every view.
local function update_paths(paths)
  local tree_m = require("treeasy").tree
  local nf     = require("filetreeasy.node_factory")
  require("filetreeasy.views").each(function(view)
    for _, p in ipairs(paths) do
      for _, n in ipairs(nf.find_nodes(view, p)) do
        if not n.ghost then tree_m.update_node(n) end
      end
    end
  end)
end

local function set_cut(paths)
  local old = cut.list
  cut = { list = paths, set = {} }
  for _, p in ipairs(paths) do cut.set[p] = true end
  update_paths(old)
  update_paths(paths)
end

function M.cancel_cut()
  if #cut.list > 0 then set_cut({}) end
end

-- ── path mode ─────────────────────────────────────────────────────────────────

-- Paths written by yank and link targets: "absolute" or "relative".
local path_mode

function M.path_mode()
  if not path_mode then
    local config = require("filetreeasy.config")
    path_mode = (config.global or config.defaults).path_mode or "absolute"
  end
  return path_mode
end

function M.toggle_path_mode()
  path_mode = M.path_mode() == "absolute" and "relative" or "absolute"
  require("filetreeasy.tree_builder").update_headers()
end

-- ── selection ─────────────────────────────────────────────────────────────────

-- Absolute paths of the nodes displayed on lines first..last of view,
-- without the paths lying below another selected directory.
local function paths_in_lines(view, first, last)
  local nodes = {}
  for l = first, last do
    local e = view._line_map[l]
    local n = e and e.node
    if n and n.path and not n.ghost then
      nodes[#nodes + 1] = n
    end
  end
  local paths, seen = {}, {}
  for _, n in ipairs(nodes) do
    if not seen[n.path] then
      seen[n.path] = true
      paths[#paths + 1] = n.path
    end
  end
  local out = {}
  for _, p in ipairs(paths) do
    local nested = false
    for _, q in ipairs(paths) do
      if q ~= p and util.is_under(p, q) then nested = true; break end
    end
    if not nested then out[#out + 1] = p end
  end
  return out
end

-- Lines of the current command: the visual selection in visual mode,
-- otherwise [count] lines from the cursor.
local function command_lines(visual)
  if visual then
    local a, b = vim.fn.line("v"), vim.fn.line(".")
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
    return math.min(a, b), math.max(a, b)
  end
  local l = vim.fn.line(".")
  return l, math.min(l + vim.v.count1 - 1, vim.fn.line("$"))
end

-- Write paths to register reg (default: the register given before the
-- command), relative to the cwd in relative path mode, and, when is_cut is
-- true, make them the pending cut.
function M.store(paths, is_cut, reg)
  if #paths == 0 then return end
  local written = paths
  if M.path_mode() == "relative" then
    written = vim.tbl_map(function(p) return vim.fn.fnamemodify(p, ":.") end, paths)
  end
  vim.fn.setreg(reg or vim.v.register, written, "l")
  if is_cut then set_cut(paths) end
end

local function store(view, visual, is_cut)
  local reg = vim.v.register
  M.store(paths_in_lines(view, command_lines(visual)), is_cut, reg)
end

-- Absolute paths of the entries of directory dir, sorted by name.
function M.dir_content(dir)
  local paths = {}
  for name in vim.fs.dir(dir) do paths[#paths + 1] = util.join(dir, name) end
  table.sort(paths)
  return paths
end

-- ── paste ─────────────────────────────────────────────────────────────────────

local function target_dir(view)
  local e = view._line_map[vim.fn.line(".")]
  local n = e and e.node
  if not n then return nil end
  if n._root_ghost then return n._root_ghost.path end
  if not n.path then return nil end
  return n.is_dir and n.path or util.parent(n.path)
end

-- Absolute paths of the paths stored in register reg (relative ones are taken
-- from the cwd), or nil and a message.
local function register_paths(reg)
  local lines = vim.fn.getreg(reg, 1, true)
  local paths = {}
  for _, l in ipairs(lines) do
    l = vim.trim(l)
    if l ~= "" then
      local path = util.norm(vim.fs.normalize(l))
      if not (vim.uv or vim.loop).fs_lstat(path) then
        return nil, "Register " .. reg .. " does not hold existing paths: " .. l
      end
      paths[#paths + 1] = path
    end
  end
  if #paths == 0 then return nil, "Register " .. reg .. " is empty" end
  return paths
end

local function same_list(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

local function paste(view)
  local reg = vim.v.register
  local paths, msg = register_paths(reg)
  if not paths then err(msg); return end
  local dir = target_dir(view)
  if not dir then return end
  local dests = {}
  for i, src in ipairs(paths) do
    dests[i] = util.join(dir, vim.fn.fnamemodify(src, ":t"))
  end
  local move = #cut.list > 0 and same_list(paths, cut.list)
  require("filetreeasy.path_popup").transfer(paths, dests, move and "move" or "copy")
end

-- ── keymaps ───────────────────────────────────────────────────────────────────

local function as_list(v)
  if v == nil or v == false then return {} end
  return type(v) == "table" and v or { v }
end

-- Bind the clipboard keys of fte.clipboard_keys in the buffer of view.
function M.attach(view)
  local keys = view._filetreeasy.clipboard_keys or {}
  local actions = {
    yank   = { n = function() store(view, false, false) end, x = function() store(view, true, false) end },
    cut    = { n = function() store(view, false, true)  end, x = function() store(view, true, true)  end },
    paste  = { n = function() paste(view) end },
    cancel = { n = M.cancel_cut },
  }
  for action, modes in pairs(actions) do
    for mode, fn in pairs(modes) do
      for _, lhs in ipairs(as_list((keys[action] or {})[mode])) do
        vim.keymap.set(mode, lhs, fn, {
          buffer = view.buffer, nowait = true, silent = true,
          desc = "filetreeasy: " .. action,
        })
      end
    end
  end
end

return M
