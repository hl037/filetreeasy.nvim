-- Registry of active filetreeasy views (each has view._filetreeasy).
local M = {}
local _list = {}

local function is_alive(view)
  return view.window ~= nil
    and vim.api.nvim_win_is_valid(view.window)
    and vim.api.nvim_buf_is_valid(view.buffer)
    and vim.api.nvim_win_get_buf(view.window) == view.buffer
end

function M.register(view)
  _list[#_list + 1] = view
end

function M.unregister(view)
  for i = #_list, 1, -1 do
    if _list[i] == view then table.remove(_list, i) end
  end
end

-- Call fn(view) on every live view. Dead views are dropped from the registry.
-- fn may register or unregister views.
function M.each(fn)
  local snapshot = {}
  for i, v in ipairs(_list) do snapshot[i] = v end
  for _, v in ipairs(snapshot) do
    if is_alive(v) then fn(v) end
  end
  for i = #_list, 1, -1 do
    if not is_alive(_list[i]) then table.remove(_list, i) end
  end
end

-- First live view, or nil.
function M.first()
  local found
  M.each(function(v) found = found or v end)
  return found
end

return M
