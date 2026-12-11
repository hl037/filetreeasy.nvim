-- Popup editing one path per line before a file operation (move, copy, link,
-- add). The status of each line is drawn after it and updated while editing.
-- <CR>, :w or [Save] applies the lines, unless one is invalid; :q, [Cancel]
-- or leaving the popup discards them.
--
-- A mode describes an operation:
--   title  popup title
--   lines  initial lines
--   check  function(lines) → rows, one row per line (or more):
--          { note, warn, error, op }; op is nil for a line without operation
--   run    function(ops) → summary message, applies the ops of the rows

local util   = require("filetreeasy.util")
local fs_ops = require("filetreeasy.fs_ops")

local uv = vim.uv or vim.loop

local M = {}

local function err(msg) vim.notify("[filetreeasy] " .. msg, vim.log.levels.ERROR) end

local function exists(path) return uv.fs_lstat(path) ~= nil end

local function relative_mode()
  return require("filetreeasy.clipboard").path_mode() == "relative"
end

-- Target written in the link at link: target, relative to the directory of
-- link when relative is true.
local function link_value(target, link, relative)
  return relative and util.relpath(target, util.parent(link)) or target
end

-- Absolute path of a popup line. A relative path is taken from dir.
local function resolve(text, dir)
  text = vim.fs.normalize(text)
  if text:sub(1, 1) ~= "/" then text = util.join(dir, text) end
  return util.norm(text)
end

-- Open popups, buffer → { win, col, mode }.
local popups = {}

local NS = vim.api.nvim_create_namespace("filetreeasy_path_popup")

local function row_chunks(r)
  local chunks = {}
  if r.note then chunks[#chunks + 1] = { "  " .. r.note, "Comment" } end
  if r.error then
    chunks[#chunks + 1] = { "  ✗ " .. r.error, "DiagnosticError" }
  elseif r.warn then
    chunks[#chunks + 1] = { "  ⚠ " .. r.warn, "DiagnosticWarn" }
  end
  return chunks
end

-- Height of the popup window for n lines, plus one row for the winbar.
local function popup_height(n)
  return math.min(math.max(n, 1), math.max(1, vim.o.lines - 7)) + 1
end

-- Draw the status of each line of popup buffer buf and fit the window height
-- to the line count. Returns the rows of mode.check.
local function render(buf)
  local p = popups[buf]
  if not p then return {} end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local rows  = p.mode.check(lines)
  vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  local below = {}
  for i, r in ipairs(rows) do
    local chunks = row_chunks(r)
    if i <= #lines then
      if #chunks > 0 then
        vim.api.nvim_buf_set_extmark(buf, NS, i - 1, 0, { virt_text = chunks, virt_text_pos = "eol" })
      end
    else
      below[#below + 1] = chunks
    end
  end
  if #below > 0 then
    vim.api.nvim_buf_set_extmark(buf, NS, #lines - 1, 0, { virt_lines = below })
  end
  if vim.api.nvim_win_is_valid(p.win) then
    local height = popup_height(#lines + #below)
    if vim.api.nvim_win_get_height(p.win) ~= height then
      vim.api.nvim_win_set_config(p.win, {
        relative = "editor",
        row      = math.floor((vim.o.lines - height) / 2) - 1,
        col      = p.col,
        height   = height,
      })
    end
  end
  return rows
end

local function close(buf)
  local p = popups[buf]
  if not p then return end
  popups[buf] = nil
  if vim.api.nvim_win_is_valid(p.win) then
    vim.bo[buf].modified = false
    if vim.api.nvim_get_current_win() == p.win then vim.cmd("stopinsert") end
    pcall(vim.api.nvim_win_close, p.win, true)
  end
end

-- Apply the lines of popup buffer buf. Returns false when a line is invalid
-- (the popup then stays open).
local function apply(buf)
  local p = popups[buf]
  if not p then return true end
  local rows = render(buf)
  local ops, invalid = {}, 0
  for _, r in ipairs(rows) do
    if r.error then invalid = invalid + 1 end
    if r.op then ops[#ops + 1] = r.op end
  end
  if invalid > 0 then
    err(("%d invalid line(s)"):format(invalid))
    return false
  end
  vim.notify("[filetreeasy] " .. p.mode.run(ops), vim.log.levels.INFO)
  return true
end

function _G.FiletreeasyPathPopupSave(buf)
  if apply(buf) then close(buf) end
end

function _G.FiletreeasyPathPopupCancel(buf)
  close(buf)
end

-- Open a popup for mode (see the top of this file). Returns its buffer.
local function open(mode)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype   = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_name(buf, "filetreeasy://" .. mode.title:lower():gsub("%W+", "-"):gsub("-$", "") .. "/" .. buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, mode.lines)
  vim.bo[buf].modified = false

  local width = 60
  for i, r in ipairs(mode.check(mode.lines)) do
    local w = vim.fn.strdisplaywidth(mode.lines[i] or "")
    for _, c in ipairs(row_chunks(r)) do w = w + vim.fn.strdisplaywidth(c[1]) end
    width = math.max(width, w + 16)
  end
  width = math.min(width, vim.o.columns - 4)
  local height = popup_height(#mode.lines)
  local col    = math.floor((vim.o.columns - width) / 2)

  local win = vim.api.nvim_open_win(buf, true, {
    relative   = "editor",
    row        = math.floor((vim.o.lines - height) / 2) - 1,
    col        = col,
    width      = width,
    height     = height,
    border     = "rounded",
    title      = " " .. mode.title .. " ",
    title_pos  = "center",
    footer     = " <CR> / :w apply · :q cancel ",
    footer_pos = "center",
  })
  local winbar = ("%%#DiagnosticOk#%%%d@v:lua.FiletreeasyPathPopupSave@ [Save] %%X"
    .. "%%#DiagnosticError#%%%d@v:lua.FiletreeasyPathPopupCancel@ [Cancel] %%X%%*"):format(buf, buf)
  vim.api.nvim_set_option_value("winbar", winbar, { scope = "local", win = win })
  vim.api.nvim_set_option_value("wrap", false, { scope = "local", win = win })

  popups[buf] = { win = win, col = col, mode = mode }
  render(buf)

  vim.keymap.set({ "n", "i" }, "<CR>", function() _G.FiletreeasyPathPopupSave(buf) end,
    { buffer = buf, desc = "filetreeasy: apply" })

  local last = vim.api.nvim_buf_line_count(buf)
  vim.api.nvim_win_set_cursor(win, { last, #vim.api.nvim_buf_get_lines(buf, last - 1, last, false)[1] })
  vim.cmd("startinsert!")

  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    buffer = buf,
    callback = function() render(buf) end,
  })
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      if apply(buf) then
        vim.bo[buf].modified = false
        vim.schedule(function() close(buf) end)
      end
    end,
  })
  vim.api.nvim_create_autocmd("QuitPre", {
    buffer = buf,
    callback = function() vim.bo[buf].modified = false; popups[buf] = nil end,
  })
  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = buf,
    callback = function() vim.schedule(function() close(buf) end) end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    callback = function() popups[buf] = nil end,
  })
  return buf
end

M.open = open

-- ── modes ─────────────────────────────────────────────────────────────────────

local TRANSFER = {
  move = { title = "Move", done = "Moved",  fn = fs_ops.move_path },
  copy = { title = "Copy", done = "Copied", fn = fs_ops.copy_path },
  link = { title = "Link", done = "Linked", fn = fs_ops.link_path },
}

-- Move, copy or link (kind) the paths sources to the destination paths
-- dests, one line per source. For a link, the destination is the link and
-- the source its target. An empty line skips its source; a move to the
-- source itself is skipped. Links hold relative targets in relative path
-- mode (read when the popup opens).
function M.transfer(sources, dests, kind)
  local t        = TRANSFER[kind]
  local relative = kind == "link" and relative_mode()
  local function check(lines)
    local rows, seen = {}, {}
    for i = 1, math.max(#lines, #sources) do
      local src  = sources[i]
      local text = lines[i] and vim.trim(lines[i]) or ""
      local r    = { note = src and ((kind == "link" and "→ " or "← ") .. src) }
      rows[i] = r
      if not src then
        if text ~= "" then r.error = "No source for this line" end
      elseif not lines[i] then
        r.error = "Missing line"
      elseif text ~= "" then
        local dest = resolve(text, util.parent(src))
        if dest == src then
          if kind ~= "move" then r.error = "Same as the source" end
        elseif kind ~= "link" and util.is_under(dest, src) then
          r.error = "Inside the source"
        elseif util.is_under(src, dest) then
          r.error = "Contains the source"
        elseif seen[dest] then
          r.error = "Duplicate destination"
        else
          for j, other in ipairs(sources) do
            if j ~= i and (util.is_under(other, dest)
                or (kind ~= "link" and util.is_under(dest, other))) then
              r.error = "Overlaps the source " .. other
              break
            end
          end
          if not r.error then
            local overwrite = exists(dest)
            if overwrite then r.warn = "overwrites" end
            r.op = { src = src, dest = dest, overwrite = overwrite }
            if kind == "link" then r.note = "→ " .. link_value(src, dest, relative) end
            seen[dest] = true
          end
        end
      end
    end
    return rows
  end

  local function run(ops)
    local clipboard = require("filetreeasy.clipboard")
    local dirs, done, overwritten, was_cut = {}, 0, 0, false
    for _, op in ipairs(ops) do
      local ok, msg = t.fn(op.src, op.dest, op.overwrite, relative)
      if ok then
        done = done + 1
        if op.overwrite then overwritten = overwritten + 1 end
        if kind == "move" and clipboard.is_cut(op.src) then was_cut = true end
      else
        err(msg)
      end
      dirs[#dirs + 1] = util.parent(op.src)
      dirs[#dirs + 1] = util.parent(op.dest)
    end
    if was_cut then clipboard.cancel_cut() end
    if overwritten > 0 then vim.cmd("checktime") end
    fs_ops.refresh_all(dirs)
    local summary = ("%s %d/%d"):format(t.done, done, #ops)
    if overwritten > 0 then summary = summary .. (", %d overwritten"):format(overwritten) end
    return summary
  end

  local title = relative and t.title .. " (relative)" or t.title
  return open({ title = title, lines = dests, check = check, run = run })
end

-- Create files and directories (lines ending with "/"), one per line.
-- Relative paths are taken from dir.
function M.add(dir)
  local function check(lines)
    local rows, seen = {}, {}
    for i, line in ipairs(lines) do
      local text = vim.trim(line)
      local r = {}
      rows[i] = r
      if text ~= "" then
        local is_dir = text:sub(-1) == "/"
        local path   = resolve(text, dir)
        if is_dir and vim.fn.isdirectory(path) == 1 then
          r.note = "existing directory"
        elseif exists(path) then
          r.error = "Already exists"
        elseif seen[path] then
          r.error = "Duplicate"
        else
          r.note = is_dir and "new directory" or "new file"
          r.op   = { path = path, is_dir = is_dir }
          seen[path] = true
        end
      end
    end
    return rows
  end

  local function run(ops)
    local dirs, done = {}, 0
    for _, op in ipairs(ops) do
      local ok, msg = fs_ops.create_path(op.path, op.is_dir)
      if ok then done = done + 1 else err(msg) end
      dirs[#dirs + 1] = util.parent(op.path)
    end
    fs_ops.refresh_all(dirs)
    return ("Created %d/%d"):format(done, #ops)
  end

  return open({ title = "Add", lines = { dir .. "/" }, check = check, run = run })
end

-- Create in dir a symbolic link to each target path, one per line, named
-- after its target. Relative paths are taken from dir. Links hold relative
-- targets in relative path mode (read when the popup opens).
function M.link_from(dir)
  local relative = relative_mode()
  local function check(lines)
    local rows, seen = {}, {}
    for i, line in ipairs(lines) do
      local text = vim.trim(line)
      local r = {}
      rows[i] = r
      if text ~= "" then
        local target = resolve(text, dir)
        local link   = util.join(dir, vim.fn.fnamemodify(target, ":t"))
        r.note = "link " .. link .. " → " .. link_value(target, link, relative)
        if link == target then
          r.error = "Same as the link"
        elseif util.is_under(target, link) then
          r.error = "Link contains the target"
        elseif seen[link] then
          r.error = "Duplicate link"
        else
          local overwrite = exists(link)
          if overwrite then
            r.warn = "overwrites"
          elseif not exists(target) then
            r.warn = "missing target"
          end
          r.op = { src = target, dest = link, overwrite = overwrite }
          seen[link] = true
        end
      end
    end
    return rows
  end

  local function run(ops)
    local done, overwritten = 0, 0
    for _, op in ipairs(ops) do
      local ok, msg = fs_ops.link_path(op.src, op.dest, op.overwrite, relative)
      if ok then
        done = done + 1
        if op.overwrite then overwritten = overwritten + 1 end
      else
        err(msg)
      end
    end
    if overwritten > 0 then vim.cmd("checktime") end
    fs_ops.refresh_all({ dir })
    local summary = ("Linked %d/%d"):format(done, #ops)
    if overwritten > 0 then summary = summary .. (", %d overwritten"):format(overwritten) end
    return summary
  end

  local title = relative and "Link from (relative)" or "Link from"
  return open({ title = title, lines = { "" }, check = check, run = run })
end

return M
