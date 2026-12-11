local M = {}

M.defaults = {
  width    = 12,
  side     = "left",
  icons    = {
    dir_open   = "▾ ",
    dir_closed = "▸ ",
    file       = "",
    modified   = "●",
  },
  devicons      = false,
  auto_close_empty_roots  = false,  -- remove alt roots when all their buffers close
  collapse_alt_on_switch  = false,  -- collapse alt roots when switching to another root's buffer
  buffer_sync   = true,   -- auto-reveal current file in tree on BufEnter
  watch_delay   = 100,    -- debounce delay (ms) of directory watchers
  -- Paths written by yank and link targets: "absolute", or "relative" (yank:
  -- to the cwd, link: to the directory of the link). Toggled by the [abs] /
  -- [rel] button of the tree header.
  path_mode     = "absolute",
  -- Keys of the file clipboard, per mode ("n" normal, "x" visual): a key, a
  -- list of keys, or false.
  clipboard_keys = {
    yank   = { n = "yy", x = "y" },
    cut    = { n = "dd", x = "d" },
    paste  = { n = "p" },
    cancel = { n = { "<Esc>", "<C-c>" } },
  },
  plugins  = {
    require("filetreeasy.plugins.git"),
    require("filetreeasy.plugins.pick_win"),
  },
}

M.global = nil

-- Copy of opts without the plugins list (plugin modules are never copied).
local function without_plugins(opts)
  local out = {}
  for k, v in pairs(opts or {}) do
    if k ~= "plugins" then out[k] = v end
  end
  return out
end

local function merge(base, opts)
  local merged = vim.tbl_deep_extend("force",
    vim.deepcopy(without_plugins(base)), without_plugins(opts))
  merged.plugins = (opts and opts.plugins) or base.plugins
  return merged
end

function M.setup(opts)
  M.global = merge(M.defaults, opts)
end

-- Create a per-view filetreeasy config object.
-- Plugins populate the documented slots in their init(view).
--
-- Documented slots (plugins write here in init):
--   fte.label_fns        []   fn(node, label, view) -> label  (appended in order)
--   fte.plugin_handlers  {}   event -> list of fn(node, view, ctx) -> true|nil
--   fte.hooks.fs_change  []   fn(dir_path)
--   fte.hooks.root_change[]   fn()
--
-- Runtime state (managed by core, read by plugins):
--   fte.current_buf      nil  currently focused edit buffer
--   fte.last_win         nil  last edit window left (WinLeave)
--   fte.nodes            {}   path -> { [node] = true } for loaded nodes
--   fte.watcher          Watcher owning every fs watch of the view
--   fte.marks            {}   path -> current/visible/modified signature last rendered
function M.make_fte(overrides)
  local fte = merge(M.global or M.defaults, overrides)

  fte.label_fns       = {}
  fte.plugin_handlers = {}
  fte.hooks           = { fs_change = {}, root_change = {} }
  fte.current_buf     = nil
  fte.last_win        = nil
  fte.nodes           = {}
  fte.marks           = {}
  fte.watcher         = require("filetreeasy.watcher").new(fte.watch_delay)

  return fte
end

return M
