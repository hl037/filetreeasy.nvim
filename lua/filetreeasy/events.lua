-- Global event listeners.
--
-- Events:
--   dir_open      fn(node, view)  a directory node (or alt root) is opened
--   dir_collapse  fn(node, view)  a directory node (or alt root) is collapsed
local M = {}

local _listeners = {}

-- Register fn for event. Returns a function that removes the listener.
function M.on(event, fn)
  local list = _listeners[event]
  if not list then
    list = {}
    _listeners[event] = list
  end
  list[#list + 1] = fn
  return function()
    for i = #list, 1, -1 do
      if list[i] == fn then table.remove(list, i) end
    end
  end
end

function M.emit(event, ...)
  local list = _listeners[event]
  if not list then return end
  for _, fn in ipairs({ unpack(list) }) do
    local ok, err = pcall(fn, ...)
    if not ok then
      vim.notify("[filetreeasy] " .. event .. " listener: " .. tostring(err), vim.log.levels.ERROR)
    end
  end
end

return M
