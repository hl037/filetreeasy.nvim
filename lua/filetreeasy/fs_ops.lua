local util    = require("filetreeasy.util")
local bufinfo = require("filetreeasy.bufinfo")

local uv = vim.uv or vim.loop

local M = {}

local function err(msg)  vim.notify("[filetreeasy] " .. msg, vim.log.levels.ERROR) end
local function info(msg) vim.notify("[filetreeasy] " .. msg, vim.log.levels.INFO)  end
local function warn(msg) vim.notify("[filetreeasy] " .. msg, vim.log.levels.WARN)  end

local function mkdir_p(path) vim.fn.mkdir(path, "p") end

local function exists(path) return uv.fs_lstat(path) ~= nil end

local function node_dir(node)
  return node.is_dir and node.path or util.parent(node.path)
end

-- Reload every displayed node of view whose path is dir.
local function refresh_dir_path(dir, view)
  local nf = require("filetreeasy.node_factory")
  for _, n in ipairs(nf.find_nodes(view, dir)) do
    if n.is_dir and n.children ~= nil and (n.ghost or view.open[n]) then
      nf.refresh_dir(n, view)
    end
  end
end

local function refresh(view, ...)
  for _, dir in ipairs({ ... }) do refresh_dir_path(dir, view) end
end

-- Rename the buffers of src (file) or under src (directory) to dest.
-- Unmodified buffers are reloaded so that :w works without "!".
local function rename_buffers(src, dest)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    if name ~= "" and util.is_under(name, src) then
      local new_name = dest .. name:sub(#src + 1)
      if pcall(vim.api.nvim_buf_set_name, buf, new_name) then
        local stale = bufinfo.find(name)
        if stale and stale ~= buf and not vim.bo[stale].buflisted
        and not vim.api.nvim_buf_is_loaded(stale) then
          pcall(vim.api.nvim_buf_delete, stale, { force = true })
        end
        if vim.api.nvim_buf_is_loaded(buf) then
          if vim.bo[buf].modified then
            warn(new_name .. " has unsaved changes: save it with :w!")
          else
            vim.api.nvim_buf_call(buf, function() vim.cmd("silent! edit") end)
          end
        end
      end
    end
  end
  bufinfo.invalidate()
end

-- ── operations ───────────────────────────────────────────────────────────────

local function confirm(prompt, cb)
  vim.ui.input({ prompt = prompt .. " [y/N]: " }, function(a)
    cb(a and a:lower() == "y")
  end)
end

-- Delete dest before it is overwritten. Buffers below dest that are hidden
-- and unmodified are wiped; a modified buffer below dest prevents the
-- deletion. Returns true, or false and a message.
local function clear_dest(dest)
  local wipe = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    if name ~= "" and util.is_under(name, dest) then
      if vim.bo[buf].modified then return false, "Unsaved changes in " .. name end
      if vim.fn.bufwinid(buf) == -1 then wipe[#wipe + 1] = buf end
    end
  end
  for _, buf in ipairs(wipe) do pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
  if vim.fn.delete(dest, "rf") ~= 0 then return false, "Cannot delete: " .. dest end
  bufinfo.invalidate()
  return true
end

-- Check dest before src is moved or copied to it, and delete it when
-- overwrite is true. Returns true, or false and a message.
local function prepare_dest(src, dest, overwrite)
  if util.is_under(dest, src) then return false, "Destination inside the source: " .. dest end
  if exists(dest) then
    if not overwrite then return false, "Already exists: " .. dest end
    if util.is_under(src, dest) then return false, "Source inside the destination: " .. src end
    local ok, msg = clear_dest(dest)
    if not ok then return false, msg end
  end
  mkdir_p(util.parent(dest))
  return true
end

-- Move src to dest (absolute paths), creating the parent directories of dest
-- and renaming the buffers below src. An existing dest is replaced when
-- overwrite is true. Returns true, or false and a message.
function M.move_path(src, dest, overwrite)
  local ok, msg = prepare_dest(src, dest, overwrite)
  if not ok then return false, msg end
  if vim.fn.rename(src, dest) ~= 0 then return false, "Move failed: " .. src end
  rename_buffers(src, dest)
  return true
end

-- Copy src to dest (absolute paths, directories recursively), creating the
-- parent directories of dest. An existing dest is replaced when overwrite is
-- true. Returns true, or false and a message.
function M.copy_path(src, dest, overwrite)
  local ok, msg = prepare_dest(src, dest, overwrite)
  if not ok then return false, msg end
  local out = vim.fn.system({ "cp", "-r", "--", src, dest })
  if vim.v.shell_error ~= 0 then return false, "Copy failed: " .. out end
  return true
end

-- Create a symbolic link at link pointing to target (absolute paths), creating
-- the parent directories of link. The link holds target relative to its
-- directory when relative is true. An existing link path is replaced when
-- overwrite is true. Returns true, or false and a message.
function M.link_path(target, link, overwrite, relative)
  if link == target then return false, "Same link and target: " .. link end
  if exists(link) then
    if not overwrite then return false, "Already exists: " .. link end
    if util.is_under(target, link) then return false, "Link contains the target: " .. target end
    local ok, msg = clear_dest(link)
    if not ok then return false, msg end
  end
  mkdir_p(util.parent(link))
  local value = relative and util.relpath(target, util.parent(link)) or target
  local out = vim.fn.system({ "ln", "-s", "--", value, link })
  if vim.v.shell_error ~= 0 then return false, "Link failed: " .. out end
  return true
end

-- Create the empty file or the directory (is_dir) path, with its parent
-- directories. Returns true, or false and a message.
function M.create_path(path, is_dir)
  if exists(path) then return false, "Already exists: " .. path end
  if is_dir then
    mkdir_p(path)
  else
    mkdir_p(util.parent(path))
    if vim.fn.writefile({}, path) ~= 0 then return false, "Cannot create: " .. path end
  end
  return true
end

-- Reload the displayed directories dirs in every view.
function M.refresh_all(dirs)
  require("filetreeasy.views").each(function(view)
    refresh(view, unpack(dirs))
  end)
end

local function clipboard() return require("filetreeasy.clipboard") end
local function popup()     return require("filetreeasy.path_popup") end

local function do_add(node)
  popup().add(node_dir(node))
end

local function do_move(node)
  popup().transfer({ node.path }, { node.path }, "move")
end

local function do_delete(node, view)
  confirm("Delete " .. node.path .. "?", function(yes)
    if not yes then return end
    if vim.fn.delete(node.path, node.is_dir and "rf" or "") == 0 then
      info("Deleted: " .. node.path)
    else
      err("Failed to delete: " .. node.path)
    end
    refresh(view, util.parent(node.path))
  end)
end

local function do_copy(node)
  popup().transfer({ node.path }, { node.path }, "copy")
end

local function do_link_to(node)
  local link = util.join(node_dir(node), vim.fn.fnamemodify(node.path, ":t"))
  popup().transfer({ node.path }, { link }, "link")
end

local function do_link_from(node)
  popup().link_from(node_dir(node))
end

local function do_yank(node, _, reg)         clipboard().store({ node.path }, false, reg) end
local function do_cut(node, _, reg)          clipboard().store({ node.path }, true, reg) end
local function do_yank_content(node, _, reg) clipboard().store(clipboard().dir_content(node.path), false, reg) end
local function do_cut_content(node, _, reg)  clipboard().store(clipboard().dir_content(node.path), true, reg) end

-- ── popup menu ────────────────────────────────────────────────────────────────

-- dir_only: shown for directories only.
local MENU = {
  { key = "a", label = "add",          fn = do_add          },
  { key = "m", label = "move",         fn = do_move         },
  { key = "d", label = "delete",       fn = do_delete       },
  { key = "c", label = "copy",         fn = do_copy         },
  { key = "t", label = "link to",      fn = do_link_to      },
  { key = "f", label = "link from",    fn = do_link_from    },
  { key = "y", label = "yank",         fn = do_yank         },
  { key = "x", label = "cut",          fn = do_cut          },
  { key = "Y", label = "yank content", fn = do_yank_content, dir_only = true },
  { key = "X", label = "cut content",  fn = do_cut_content,  dir_only = true },
}

local NS = vim.api.nvim_create_namespace("filetreeasy_fs_menu")

-- The yank and cut items write to the register given before the menu key
-- ("am).
function M.open_menu(node, view)
  local reg   = vim.v.register
  local items = vim.tbl_filter(function(item)
    return not item.dir_only or node.is_dir
  end, MENU)
  local width = vim.fn.strdisplaywidth
  local lines = { " " .. (node.name or node.path) .. " " }
  local max_w = width(lines[1])
  for _, item in ipairs(items) do
    local line = "  [" .. item.key .. "] " .. item.label .. "  "
    lines[#lines + 1] = line
    max_w = math.max(max_w, width(line))
  end
  for i, l in ipairs(lines) do
    lines[i] = l .. string.rep(" ", max_w - width(l))
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden  = "wipe"

  local win_w = max_w + 2
  local win_h = #lines
  local popup = vim.api.nvim_open_win(buf, true, {
    relative  = "editor",
    row       = math.floor((vim.o.lines   - win_h) / 2),
    col       = math.floor((vim.o.columns - win_w) / 2),
    width     = win_w,
    height    = win_h,
    style     = "minimal",
    border    = "rounded",
    title     = " fs ops ",
    title_pos = "center",
  })

  vim.api.nvim_buf_set_extmark(buf, NS, 0, 0, {
    end_row = 0, end_col = #lines[1], hl_group = "Title",
  })

  local function close()
    if vim.api.nvim_win_is_valid(popup) then
      vim.api.nvim_win_close(popup, true)
    end
  end

  vim.api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = close })

  for _, item in ipairs(items) do
    local fn = item.fn
    vim.keymap.set("n", item.key, function()
      close()
      fn(node, view, reg)
    end, { buffer = buf, nowait = true })
  end

  vim.keymap.set("n", "q",      close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<Esc>",  close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<C-c>",  close, { buffer = buf, nowait = true })
end

return M
