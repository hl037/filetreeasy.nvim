-- Path helpers shared by all modules.
local M = {}

-- Absolute path without trailing slash ("/" stays "/").
function M.norm(path)
  local p = vim.fn.fnamemodify(path, ":p")
  if #p > 1 then p = p:gsub("/$", "") end
  return p
end

function M.join(dir, name)
  if dir == "/" then return "/" .. name end
  return dir .. "/" .. name
end

function M.parent(path)
  return vim.fn.fnamemodify(path, ":h")
end

-- True when path equals root or lies below it.
function M.is_under(path, root)
  if root == "/" then return path:sub(1, 1) == "/" end
  return path == root or path:sub(1, #root + 1) == root .. "/"
end

-- Path of path relative to the directory base (both absolute and
-- normalized).
function M.relpath(path, base)
  local p = vim.split(path, "/", { trimempty = true })
  local b = vim.split(base, "/", { trimempty = true })
  local i = 1
  while i <= #p and i <= #b and p[i] == b[i] do i = i + 1 end
  local parts = {}
  for _ = i, #b do parts[#parts + 1] = ".." end
  for j = i, #p do parts[#parts + 1] = p[j] end
  return #parts == 0 and "." or table.concat(parts, "/")
end

-- True for buffer names such as "fugitive://..." or "oil://...".
function M.is_url(name)
  return name:match("^%a[%w+.-]*://") ~= nil
end

return M
