-- NovaOS lib: shell - интерпретатор командной строки для терминала
local shell = {
  env = { PWD = "/home", HOME = "/home", PATH = "/cmd", NICK = "nova" },
  history = {},
  hIndex = 0,
}

local U = nil
function shell.init()
  U = NV.utf8
  local data = NV.vfs.readAll("/etc/nova/nova.cfg")
  if data then
    local ok, t = pcall(NV.ser.load, data)
    if ok and type(t) == "table" and t.hostname then
      shell.env.NICK = t.hostname
    end
  end
  local v = NV.vfs.readAll("/etc/nova/version")
  if v then shell.env.NV_VERSION = (v:gsub("%s+", "")) end
end

function shell.expand(p)
  if not p then return shell.env.PWD end
  p = p:gsub("^~", shell.env.HOME)
  p = p:gsub("%$(%w+)", function(var) return shell.env[var] or "" end)
  return p
end

function shell.abspath(p)
  p = shell.expand(p)
  if not p:match("^/") then
    p = shell.env.PWD .. "/" .. p
  end
  -- нормализация . и ..
  local parts = {}
  for seg in p:gmatch("[^/]+") do
    if seg == "." then
      -- skip
    elseif seg == ".." then
      if #parts > 0 then table.remove(parts) end
    else
      parts[#parts + 1] = seg
    end
  end
  return "/" .. table.concat(parts, "/")
end

function shell.commands()
  local cmds = {}
  for name in pairs(NV.vfs.list("/cmd") or {}) do
    cmds[#cmds + 1] = name
  end
  table.sort(cmds)
  return cmds
end

-- Запуск команды; io = {print=fn(text,color), readLine=...}
-- Возвращает код: 0 ок, 1 ошибка
function shell.exec(line, io)
  local toks = {}
  for tok in (line .. " "):gmatch("(%S+)%s*") do
    toks[#toks + 1] = tok
  end
  if #toks == 0 then return 0 end
  local name = toks[1]
  local args = {}
  for i = 2, #toks do args[#args + 1] = toks[i] end
  local path = "/cmd/" .. name .. ".lua"
  if not NV.vfs.exists(path) then
    io.print(NV.loc.t("sh.notfound", name), NV.theme.err)
    return 1
  end
  local chunk, err = NV.loadModule(path)
  if not chunk then
    io.print(NV.loc.t("sh.loadfail", tostring(err)), NV.theme.err)
    return 1
  end
  local ok, cmd = pcall(chunk)
  if not ok or type(cmd) ~= "function" then
    io.print(NV.loc.t("sh.badcmd", name), NV.theme.err)
    return 1
  end
  local ok2, res = pcall(cmd, shell, args, io)
  if not ok2 then
    io.print(NV.loc.t("sh.cmderror", name, tostring(res):gsub("\n", " ")), NV.theme.err)
    return 1
  end
  return tonumber(res) or 0
end

-- Таб-дополнение: команды или пути
function shell.complete(fragment)
  local out = {}
  if not fragment:find("/", 1, false) then
    for _, c in ipairs(shell.commands()) do
      if c:sub(1, #fragment) == fragment then out[#out + 1] = c end
    end
  else
    local dirPart = fragment:match("^(.*/)[^/]*$") or ""
    local filePart = fragment:match("[^/]*$")
    local dir = shell.abspath(dirPart)
    local list = NV.vfs.list(dir)
    for name, isDir in pairs(list or {}) do
      if name:sub(1, #filePart) == filePart then
        out[#out + 1] = dirPart .. name .. (isDir and "/" or "")
      end
    end
    table.sort(out)
  end
  return out
end

function shell.pushHistory(line)
  if #line == 0 then return end
  for i, h in ipairs(shell.history) do
    if h == line then table.remove(shell.history, i) break end
  end
  shell.history[#shell.history + 1] = line
  if #shell.history > 50 then table.remove(shell.history, 1) end
  shell.hIndex = #shell.history + 1
end

function shell.historyNav(dir)
  if #shell.history == 0 then return nil end
  shell.hIndex = shell.hIndex + dir
  if shell.hIndex < 1 then shell.hIndex = 1 end
  if shell.hIndex > #shell.history then shell.hIndex = #shell.history + 1 end
  if shell.hIndex > #shell.history then return "" end
  return shell.history[shell.hIndex]
end

return shell
