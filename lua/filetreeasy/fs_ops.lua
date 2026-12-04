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

-- ── path input (full path editable in cmdline) ───────────────────────────────

local function input_path(prompt, default, cb)
  vim.ui.input({ prompt = prompt, default = default or "", completion = "file" }, cb)
end

local function confirm(prompt, cb)
  vim.ui.input({ prompt = prompt .. " [y/N]: " }, function(a)
    cb(a and a:lower() == "y")
  end)
end

-- ── operations ───────────────────────────────────────────────────────────────

local function do_add(node, view)
  local base = node_dir(node)
  input_path("Add (/ = dir): ", base .. "/", function(full)
    if not full or full == "" or full == base .. "/" then return end
    local is_dir = full:sub(-1) == "/"
    full = util.norm(full)
    if exists(full) then
      err("Already exists: " .. full)
      return
    end
    if is_dir then
      mkdir_p(full)
      info("Created dir: " .. full)
    else
      mkdir_p(util.parent(full))
      if vim.fn.writefile({}, full) ~= 0 then
        err("Cannot create: " .. full)
      end
    end
    refresh(view, base, util.parent(full))
  end)
end

local function do_move(node, view)
  input_path("Move to: ", node.path, function(dest)
    if not dest or dest == "" then return end
    if not dest:find("/") then dest = util.join(util.parent(node.path), dest) end
    dest = util.norm(dest)
    if dest == node.path then return end
    if exists(dest) then
      err("Already exists: " .. dest)
      return
    end
    mkdir_p(util.parent(dest))
    if vim.fn.rename(node.path, dest) == 0 then
      rename_buffers(node.path, dest)
      info("Moved to: " .. dest)
    else
      err("Move failed")
    end
    refresh(view, util.parent(node.path), util.parent(dest))
  end)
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

local function do_copy(node, view)
  input_path("Copy to: ", node_dir(node) .. "/", function(dest)
    if not dest or dest == "" then return end
    dest = util.norm(dest)
    mkdir_p(util.parent(dest))
    local out = vim.fn.system({ "cp", "-r", node.path, dest })
    if vim.v.shell_error ~= 0 then err("Copy failed: " .. out)
    else info("Copied to: " .. dest) end
    refresh(view, util.parent(dest), dest)
  end)
end

local function do_link_to(node, view)
  input_path("Link at: ", node_dir(node) .. "/", function(dest)
    if not dest or dest == "" then return end
    dest = util.norm(dest)
    mkdir_p(util.parent(dest))
    local out = vim.fn.system({ "ln", "-s", node.path, dest })
    if vim.v.shell_error ~= 0 then err("Link failed: " .. out)
    else info("Link: " .. dest .. " → " .. node.path) end
    refresh(view, util.parent(dest), dest)
  end)
end

local function do_link_from(node, view)
  local base = node_dir(node)
  input_path("Link target: ", nil, function(target)
    if not target or target == "" then return end
    target = util.norm(target)
    local link = util.join(base, vim.fn.fnamemodify(target, ":t"))
    local out = vim.fn.system({ "ln", "-s", target, link })
    if vim.v.shell_error ~= 0 then err("Link failed: " .. out)
    else info("Link: " .. link .. " → " .. target) end
    refresh(view, base)
  end)
end

-- ── popup menu ────────────────────────────────────────────────────────────────

local MENU = {
  { key = "a", label = "add",       fn = do_add       },
  { key = "m", label = "move",      fn = do_move      },
  { key = "d", label = "delete",    fn = do_delete    },
  { key = "c", label = "copy",      fn = do_copy      },
  { key = "t", label = "link to",   fn = do_link_to   },
  { key = "f", label = "link from", fn = do_link_from },
}

local NS = vim.api.nvim_create_namespace("filetreeasy_fs_menu")

function M.open_menu(node, view)
  local width = vim.fn.strdisplaywidth
  local lines = { " " .. (node.name or node.path) .. " " }
  local max_w = width(lines[1])
  for _, item in ipairs(MENU) do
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

  for _, item in ipairs(MENU) do
    local fn = item.fn
    vim.keymap.set("n", item.key, function()
      close()
      fn(node, view)
    end, { buffer = buf, nowait = true })
  end

  vim.keymap.set("n", "q",      close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<Esc>",  close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<C-c>",  close, { buffer = buf, nowait = true })
end

return M
