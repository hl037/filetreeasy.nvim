-- Yank / cut / paste of files through vim registers.
--
-- Yank and cut write the absolute paths of the selected nodes to the register
-- given before the command ("ayy, "+y in visual mode...). Cut also records the
-- paths as pending: they are drawn with the `cut` color until the cut is
-- cancelled or pasted. Paste reads the paths of the register and opens a popup
-- listing the destination paths in the directory under the cursor; the popup
-- is applied with :w (or [Save]) and discarded with :q, [Cancel] or by leaving
-- it. The files are moved when the register holds exactly the pending cut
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
-- command) and, when is_cut is true, make them the pending cut.
function M.store(paths, is_cut, reg)
  if #paths == 0 then return end
  vim.fn.setreg(reg or vim.v.register, paths, "l")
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

-- Absolute paths stored in register reg, or nil and a message.
local function register_paths(reg)
  local lines = vim.fn.getreg(reg, 1, true)
  local paths = {}
  for _, l in ipairs(lines) do
    l = vim.trim(l)
    if l ~= "" then
      if l:sub(1, 1) ~= "/" or not (vim.uv or vim.loop).fs_lstat(l) then
        return nil, "Register " .. reg .. " does not hold existing absolute paths: " .. l
      end
      paths[#paths + 1] = util.norm(l)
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

-- Open popups, buffer → popup state.
local popups = {}

local NS = vim.api.nvim_create_namespace("filetreeasy_paste")

local function close_popup(buf)
  local p = popups[buf]
  if not p then return end
  popups[buf] = nil
  if vim.api.nvim_win_is_valid(p.win) then
    vim.bo[buf].modified = false
    if vim.api.nvim_get_current_win() == p.win then vim.cmd("stopinsert") end
    pcall(vim.api.nvim_win_close, p.win, true)
  end
end

-- Apply the destinations of popup buffer buf. Returns false when the popup
-- content is invalid (the popup then stays open).
local function apply_popup(buf)
  local p = popups[buf]
  if not p then return true end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  while #lines > 0 and vim.trim(lines[#lines]) == "" do lines[#lines] = nil end
  if #lines ~= #p.sources then
    err(("Expected %d lines (one per source, empty to skip), got %d"):format(#p.sources, #lines))
    return false
  end

  local ops, errors, dests = {}, {}, {}
  for i, src in ipairs(p.sources) do
    local line = vim.trim(lines[i])
    if line ~= "" then
      local dest = util.norm(vim.fn.expand(line))
      if dest == src then
        if not p.move then errors[#errors + 1] = "Same source and destination: " .. src end
      elseif dests[dest] then
        errors[#errors + 1] = "Duplicate destination: " .. dest
      elseif (vim.uv or vim.loop).fs_lstat(dest) then
        errors[#errors + 1] = "Already exists: " .. dest
      elseif util.is_under(dest, src) then
        errors[#errors + 1] = "Destination inside the source: " .. dest
      else
        dests[dest] = true
        ops[#ops + 1] = { src = src, dest = dest }
      end
    end
  end
  for _, e in ipairs(errors) do err(e) end
  if #errors > 0 then return false end

  local dirs, failed = {}, 0
  for _, op in ipairs(ops) do
    local ok, msg
    if p.move then ok, msg = fs_ops.move_path(op.src, op.dest)
    else           ok, msg = fs_ops.copy_path(op.src, op.dest) end
    if not ok then
      failed = failed + 1
      err(msg)
    end
    dirs[#dirs + 1] = util.parent(op.src)
    dirs[#dirs + 1] = util.parent(op.dest)
  end
  if p.move then M.cancel_cut() end
  fs_ops.refresh_all(dirs)
  vim.notify(("[filetreeasy] %s %d/%d"):format(p.move and "Moved" or "Copied",
    #ops - failed, #ops), vim.log.levels.INFO)
  return true
end

function _G.FiletreeasyPasteSave(buf)
  if apply_popup(buf) then close_popup(buf) end
end

function _G.FiletreeasyPasteCancel(buf)
  close_popup(buf)
end

local function open_popup(sources, dir, move)
  local dests = {}
  for i, src in ipairs(sources) do
    dests[i] = util.join(dir, vim.fn.fnamemodify(src, ":t"))
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype   = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_name(buf, "filetreeasy://paste/" .. buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, dests)
  vim.bo[buf].modified = false
  for i, src in ipairs(sources) do
    vim.api.nvim_buf_set_extmark(buf, NS, i - 1, 0, {
      virt_text = { { "  ← " .. src, "Comment" } }, virt_text_pos = "eol",
    })
  end

  local width = 40
  for i, d in ipairs(dests) do
    width = math.max(width, vim.fn.strdisplaywidth(d) + vim.fn.strdisplaywidth(sources[i]) + 6)
  end
  width = math.min(width, vim.o.columns - 4)
  -- One row for the winbar.
  local height = math.min(#dests, math.max(1, vim.o.lines - 7)) + 1

  local win = vim.api.nvim_open_win(buf, true, {
    relative  = "editor",
    row       = math.floor((vim.o.lines - height) / 2) - 1,
    col       = math.floor((vim.o.columns - width) / 2),
    width     = width,
    height    = height,
    border    = "rounded",
    title     = move and " Move " or " Copy ",
    title_pos = "center",
    footer    = " <CR> / :w apply · :q cancel ",
    footer_pos = "center",
  })
  local winbar = ("%%#DiagnosticOk#%%%d@v:lua.FiletreeasyPasteSave@ [Save] %%X"
    .. "%%#DiagnosticError#%%%d@v:lua.FiletreeasyPasteCancel@ [Cancel] %%X%%*"):format(buf, buf)
  vim.api.nvim_set_option_value("winbar", winbar, { scope = "local", win = win })
  vim.api.nvim_set_option_value("wrap", false, { scope = "local", win = win })

  popups[buf] = { win = win, sources = sources, move = move }

  vim.keymap.set({ "n", "i" }, "<CR>", function() _G.FiletreeasyPasteSave(buf) end,
    { buffer = buf, desc = "filetreeasy: apply paste" })

  local last = vim.api.nvim_buf_line_count(buf)
  vim.api.nvim_win_set_cursor(win, { last, #vim.api.nvim_buf_get_lines(buf, last - 1, last, false)[1] })
  vim.cmd("startinsert!")

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      if apply_popup(buf) then
        vim.bo[buf].modified = false
        vim.schedule(function() close_popup(buf) end)
      end
    end,
  })
  vim.api.nvim_create_autocmd("QuitPre", {
    buffer = buf,
    callback = function() vim.bo[buf].modified = false; popups[buf] = nil end,
  })
  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = buf,
    callback = function() vim.schedule(function() close_popup(buf) end) end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    callback = function() popups[buf] = nil end,
  })
end

local function paste(view)
  local reg = vim.v.register
  local paths, msg = register_paths(reg)
  if not paths then err(msg); return end
  local dir = target_dir(view)
  if not dir then return end
  open_popup(paths, dir, #cut.list > 0 and same_list(paths, cut.list))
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
