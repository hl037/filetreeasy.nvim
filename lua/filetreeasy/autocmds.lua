-- autocmds.lua — all core autocommands for filetreeasy.
--
-- BufEnter                       track current buffer, reveal it, collapse alts
-- WinLeave                       track the last edit window
-- buffer/window list changes     refresh current/visible/modified markers
-- BufDelete, BufWipeout          remove alt roots left without listed buffers
--                                (auto_close_empty_roots)
--
-- Every handler only records what changed and schedules the work once per
-- main loop iteration.

local util    = require("filetreeasy.util")
local bufinfo = require("filetreeasy.bufinfo")

local M = {}

local function views() return require("filetreeasy.views") end

local function is_edit_win(win)
  if not vim.api.nvim_win_is_valid(win) then return false end
  if vim.api.nvim_win_get_config(win).relative ~= "" then return false end
  local buf = vim.api.nvim_win_get_buf(win)
  if not vim.api.nvim_buf_is_valid(buf) then return false end
  local bt = vim.bo[buf].buftype
  return bt == "" or bt == "acwrite"
end

local function collapse_other_alts(cur_path, view)
  local builder = require("filetreeasy.tree_builder")
  for _, rg in ipairs(builder.get_root_nodes(view)) do
    if rg.is_alt and not rg.pinned and not util.is_under(cur_path, rg.path) then
      view:set_open(rg, false)
    end
  end
end

-- ── markers ───────────────────────────────────────────────────────────────────

local markers_pending = false

local function schedule_markers()
  bufinfo.invalidate()
  if markers_pending then return end
  markers_pending = true
  vim.schedule(function()
    markers_pending = false
    local nf = require("filetreeasy.node_factory")
    views().each(function(view) nf.refresh_markers(view) end)
  end)
end

-- ── reveal ────────────────────────────────────────────────────────────────────

local reveal_buf = nil

local function schedule_reveal(buf)
  local pending = reveal_buf ~= nil
  reveal_buf = buf
  if pending then return end
  vim.schedule(function()
    local b = reveal_buf
    reveal_buf = nil
    if not b or not vim.api.nvim_buf_is_valid(b) then return end
    local path = vim.api.nvim_buf_get_name(b)
    if path == "" or util.is_url(path) then return end
    path = util.norm(path)
    views().each(function(view)
      local fte = view._filetreeasy
      if fte.buffer_sync then
        require("filetreeasy.navigation").reveal(path, view)
      end
      if fte.collapse_alt_on_switch then
        collapse_other_alts(path, view)
      end
    end)
  end)
end

-- ── empty alt roots ───────────────────────────────────────────────────────────

local function has_listed_buffer_under(root)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buf].buflisted then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" and util.is_under(name, root) then return true end
    end
  end
  return false
end

local close_pending = false

local function schedule_empty_root_check()
  if close_pending then return end
  close_pending = true
  vim.schedule(function()
    close_pending = false
    local enabled = false
    views().each(function(view)
      if view._filetreeasy.auto_close_empty_roots then enabled = true end
    end)
    if not enabled then return end

    local roots   = require("filetreeasy.roots")
    local changed = false
    for _, entry in ipairs(roots.entries()) do
      if entry.alt and not entry.pinned and not has_listed_buffer_under(entry.path) then
        roots.remove(entry.path)
        changed = true
      end
    end
    if changed then require("filetreeasy").reload() end
  end)
end

-- ── setup ─────────────────────────────────────────────────────────────────────

function M.setup()
  local aug = vim.api.nvim_create_augroup("filetreeasy_sync", { clear = true })

  vim.api.nvim_create_autocmd("BufEnter", {
    group    = aug,
    callback = function(args)
      if not is_edit_win(vim.api.nvim_get_current_win()) then return end
      views().each(function(view) view._filetreeasy.current_buf = args.buf end)
      schedule_markers()
      schedule_reveal(args.buf)
    end,
  })

  vim.api.nvim_create_autocmd("WinLeave", {
    group    = aug,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if not is_edit_win(win) then return end
      views().each(function(view)
        if win ~= view.window then view._filetreeasy.last_win = win end
      end)
    end,
  })

  vim.api.nvim_create_autocmd({
    "BufAdd", "BufFilePost", "BufWinEnter", "BufWinLeave", "WinClosed", "WinNew",
    "BufModifiedSet", "BufWritePost",
  }, {
    group    = aug,
    callback = schedule_markers,
  })

  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group    = aug,
    callback = function()
      schedule_markers()
      schedule_empty_root_check()
    end,
  })
end

return M
