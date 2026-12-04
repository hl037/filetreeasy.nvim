-- Global root registry.
--
-- Each entry is { path = string, alt = boolean, pinned = boolean }. Main roots
-- (alt = false) are shown as a header followed by their content. Alt roots are
-- collapsible and can be closed with their [X] button; they are added when a
-- file outside every displayed root is revealed. Pinned alt roots are neither
-- collapsed by collapse_alt_on_switch nor removed by auto_close_empty_roots.
local util = require("filetreeasy.util")

local M = {}
local _roots = {}

function M.add(path, opts)
  path = util.norm(path)
  for _, r in ipairs(_roots) do
    if r.path == path then return end
  end
  table.insert(_roots, {
    path   = path,
    alt    = (opts and opts.alt) or false,
    pinned = (opts and opts.pinned) or false,
  })
end

function M.remove(path)
  path = util.norm(path)
  for i, r in ipairs(_roots) do
    if r.path == path then table.remove(_roots, i); return end
  end
end

-- Replace the whole registry with the given main roots.
function M.set(paths)
  _roots = {}
  for _, p in ipairs(paths) do M.add(p) end
end

-- Replace the whole registry with entries ({ path, alt } tables).
function M.set_entries(entries)
  _roots = {}
  for _, e in ipairs(entries) do M.add(e.path, { alt = e.alt, pinned = e.pinned }) end
end

-- List of root paths.
function M.get()
  local out = {}
  for i, r in ipairs(_roots) do out[i] = r.path end
  return out
end

-- Copy of the registry entries.
function M.entries()
  return vim.deepcopy(_roots)
end

function M.is_alt(path)
  path = util.norm(path)
  for _, r in ipairs(_roots) do
    if r.path == path then return r.alt end
  end
  return false
end

-- First main root, or nil.
function M.main()
  for _, r in ipairs(_roots) do
    if not r.alt then return r.path end
  end
  return nil
end

-- Deepest root that is an ancestor of (or equal to) path.
function M.find_best(path)
  path = util.norm(path)
  local best, blen = nil, -1
  for _, r in ipairs(_roots) do
    if util.is_under(path, r.path) and #r.path > blen then
      best, blen = r.path, #r.path
    end
  end
  return best
end

return M
