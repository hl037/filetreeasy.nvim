-- Directory watchers.
--
-- A Watcher owns a set of fs_event handles indexed by an arbitrary key (a node
-- table, a string...). Events are debounced per key: the callback runs once in
-- the main loop, `delay` ms after the last event of a burst.
local uv = vim.uv or vim.loop

local M = {}

local Watcher = {}
Watcher.__index = Watcher

function M.new(delay)
  return setmetatable({ _entries = {}, delay = delay or 100 }, Watcher)
end

local function close(handle)
  if handle and not handle:is_closing() then handle:close() end
end

local function close_entry(entry)
  close(entry.timer)
  close(entry.handle)
end

-- Watch path under key, replacing any previous watch for that key.
-- cb(path) runs in the main loop.
function Watcher:watch(key, path, cb)
  self:unwatch(key)
  local handle = uv.new_fs_event()
  if not handle then return end
  local entry = { handle = handle, path = path }

  local function fire()
    if self._entries[key] == entry then cb(path) end
  end

  local ok = handle:start(path, {}, function()
    if self._entries[key] ~= entry then return end
    if not entry.timer then entry.timer = uv.new_timer() end
    if not entry.timer then return end
    entry.timer:stop()
    entry.timer:start(self.delay, 0, function() vim.schedule(fire) end)
  end)
  if not ok then
    close(handle)
    return
  end
  self._entries[key] = entry
end

function Watcher:unwatch(key)
  local entry = self._entries[key]
  if entry then
    self._entries[key] = nil
    close_entry(entry)
  end
end

function Watcher:unwatch_all()
  for _, entry in pairs(self._entries) do close_entry(entry) end
  self._entries = {}
end

function Watcher:is_watched(key)
  return self._entries[key] ~= nil
end

-- ── module-level watcher keyed by path ────────────────────────────────────────

local _default

local function default()
  if not _default then _default = M.new() end
  return _default
end

-- Watch path; cb(path) runs in the main loop.
function M.watch(path, cb)
  if default():is_watched(path) then return end
  default():watch(path, path, cb)
end

function M.unwatch(path)
  default():unwatch(path)
end

function M.unwatch_all()
  default():unwatch_all()
end

return M
