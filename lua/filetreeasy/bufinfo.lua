-- Buffer lookups by exact path.
--
-- index() builds a { path -> bufnr } map and the set of buffers shown in a
-- window. The result is reused until invalidate() is called or until the next
-- main loop iteration, so a full render costs one pass over buffers and
-- windows instead of one per node.
local M = {}

local api = vim.api
local _index

local function build()
  local by_path, visible = {}, {}
  for _, win in ipairs(api.nvim_list_wins()) do
    visible[api.nvim_win_get_buf(win)] = true
  end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    if name ~= "" then by_path[name] = buf end
  end
  return { by_path = by_path, visible = visible }
end

function M.invalidate()
  _index = nil
end

function M.index()
  if not _index then
    _index = build()
    vim.schedule(M.invalidate)
  end
  return _index
end

-- Buffer whose name is exactly path, or nil. Uses the cached index.
function M.bufnr(path)
  return M.index().by_path[path]
end

-- Buffer whose name is exactly path, or nil. Always scans the buffer list.
function M.find(path)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_get_name(buf) == path then return buf end
  end
  return nil
end

-- { bufnr, current, visible, modified } for path, or nil when no buffer has
-- that name.
function M.state(path, current_buf)
  local idx = M.index()
  local buf = idx.by_path[path]
  if not buf or not api.nvim_buf_is_valid(buf) then return nil end
  return {
    bufnr    = buf,
    current  = current_buf == buf,
    visible  = idx.visible[buf] == true,
    modified = vim.bo[buf].modified,
  }
end

return M
