-- NovaOS lib: vfs - виртуальная файловая система поверх component.filesystem
-- Монты: / = системный диск, /tmp = tmpfs, /home = диск данных, /fd0.. = дискеты
local vfs = {
  mounts = {},  -- {mount="/", proxy=, addr=, label=, ro=bool}
  system = nil, -- адрес системного диска
}

local function normalize(p)
  if not p then return "/" end
  p = tostring(p)
  p = p:gsub("\\", "/")
  p = p:gsub("/+", "/")
  return p
end

function vfs.add(mount, proxy, addr)
  for i, m in ipairs(vfs.mounts) do
    if m.mount == mount then table.remove(vfs.mounts, i) end
  end
  local label = "disk"
  local ok, l = pcall(proxy.getLabel)
  if ok and l then label = l end
  local okro, ro = pcall(proxy.isReadOnly)
  vfs.mounts[#vfs.mounts + 1] = {
    mount = mount, proxy = proxy, addr = addr, label = label,
    ro = (okro and ro) or false,
  }
  table.sort(vfs.mounts, function(a, b)
    return #a.mount > #b.mount
  end)
end

function vfs.removeByAddr(addr)
  for i = #vfs.mounts, 1, -1 do
    if vfs.mounts[i].addr == addr then
      table.remove(vfs.mounts, i)
    end
  end
end

function vfs.find(mount)
  for _, m in ipairs(vfs.mounts) do
    if m.mount == mount then return m end
  end
end

-- Возвращает {proxy=, rel="/path/внутри/диска"} или nil
function vfs.resolve(p)
  p = normalize(p)
  for _, m in ipairs(vfs.mounts) do
    local mp = m.mount
    if mp == "/" or p == mp or p:sub(1, #mp) == mp and (p:sub(#mp + 1, #mp + 1) == "/") then
      local rel = (mp == "/") and p or p:sub(#mp + 1)
      if rel == "" or rel == "/" then rel = "/" end
      return m, rel
    end
  end
  return nil
end

function vfs.mountOf(p)
  local m = vfs.resolve(p)
  return m and m.mount or nil
end

local function rp(m, rel)
  if rel == "/" or rel == "" then return "/" end
  return "/" .. rel:gsub("^/", "")
end

function vfs.list(p)
  local m, rel = vfs.resolve(p)
  if not m then return nil, "no such mount: " .. tostring(p) end
  -- proxy.list у настоящего OC возвращает ТАБЛИЦУ имён (каталоги - с "/"),
  -- а НЕ итератор. Поддерживаем оба варианта: таблица - основной путь,
  -- функция - на случай прокси-обёрток, возвращающих итератор.
  local ok, res = pcall(m.proxy.list, rp(m, rel))
  if not ok or not res then return {}, nil end
  local out = {}
  local names = {}
  if type(res) == "table" then
    for _, n in ipairs(res) do names[#names + 1] = n end
  elseif type(res) == "function" then
    for n in res do names[#names + 1] = n end
  end
  for _, name in ipairs(names) do
    if name:sub(-1) == "/" then
      out[name:sub(1, -2)] = true
    else
      out[name] = false
    end
  end
  return out
end

function vfs.exists(p)
  local m, rel = vfs.resolve(p)
  if not m then return false end
  local ok, r = pcall(m.proxy.exists, rp(m, rel))
  return ok and r or false
end

function vfs.isDir(p)
  local m, rel = vfs.resolve(p)
  if not m then return false end
  if rel == "/" then return true end
  local ok, r = pcall(m.proxy.isDirectory, rp(m, rel))
  return ok and r or false
end

function vfs.size(p)
  local m, rel = vfs.resolve(p)
  if not m then return 0 end
  local ok, r = pcall(m.proxy.size, rp(m, rel))
  return (ok and r) or 0
end

function vfs.mkdir(p)
  local m, rel = vfs.resolve(p)
  if not m then return false, "no mount" end
  if rel == "/" then return true end
  local ok, r = pcall(m.proxy.makeDirectory, rp(m, rel))
  return ok and r or false, r
end

function vfs.remove(p)
  local m, rel = vfs.resolve(p)
  if not m then return false, "no mount" end
  if rel == "/" then return false, "cannot remove mount root" end
  local ok, r = pcall(m.proxy.remove, rp(m, rel))
  return ok and r or false, r
end

function vfs.rename(old, new)
  local m1, rel1 = vfs.resolve(old)
  local m2, rel2 = vfs.resolve(new)
  if not m1 or not m2 then return false, "no mount" end
  if m1 ~= m2 then
    -- перенос между устройствами: копирование
    local ok, err = vfs.copy(old, new)
    if ok then vfs.remove(old) end
    return ok, err
  end
  local ok, r = pcall(m1.proxy.rename, rp(m1, rel1), rp(m2, rel2))
  return ok and r or false, r
end

-- Объект-хэндл
local handleMt = {}
function handleMt:read(n)
  local ok, d = pcall(self.proxy.read, self.h, n or 1024)
  if ok then return d end
  return nil, d
end
function handleMt:write(s)
  local ok, r = pcall(self.proxy.write, self.h, s)
  if ok then return r end
  return nil, r
end
function handleMt:seek(from, offset)
  local ok, r = pcall(self.proxy.seek, self.h, from or "cur", offset or 0)
  if ok then return r end
  return nil, r
end
function handleMt:close()
  if self.h then pcall(self.proxy.close, self.h) end
  self.h = nil
end
handleMt.__index = handleMt

function vfs.open(p, mode)
  local m, rel = vfs.resolve(p)
  if not m then return nil, "no mount for " .. tostring(p) end
  local md = mode or "r"
  local ok, h = pcall(m.proxy.open, rp(m, rel), md)
  if not ok or not h then
    return nil, (not ok) and h or "cannot open " .. tostring(p)
  end
  return setmetatable({ proxy = m.proxy, h = h, path = p }, handleMt), nil
end

function vfs.readAll(p)
  local h, err = vfs.open(p, "rb")
  if not h then return nil, err end
  local parts = {}
  while true do
    local d = h:read(8192)
    if not d then break end
    parts[#parts + 1] = d
  end
  h:close()
  return table.concat(parts)
end

function vfs.readLines(p)
  local data, err = vfs.readAll(p)
  if not data then return nil, err end
  local lines = {}
  for line in (data .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    lines[#lines + 1] = line
  end
  return lines
end

function vfs.writeAll(p, data)
  local h, err = vfs.open(p, "wb")
  if not h then return nil, err end
  -- Пишем кусками по 2048: у файлового прокси OC есть лимит на размер
  -- одной записи write(), крупный файл одним вызовом терялся/ошибался.
  local sent, CH, ok, werr = 0, 2048, true, nil
  while sent < #data do
    local n = math.min(CH, #data - sent)
    -- граница валидна, если следующий байт - начало символа UTF-8
    while n > 1 do
      local nb = data:byte(sent + n + 1)
      if not nb or nb < 0x80 or nb >= 0xC0 then break end
      n = n - 1
    end
    ok, werr = h:write(data:sub(sent + 1, sent + n))
    if not ok then break end
    sent = sent + n
  end
  h:close()
  if ok then return true end
  return nil, werr
end

-- Рекурсивное копирование (в пределах VFS)
function vfs.copy(src, dst)
  if vfs.isDir(src) then
    vfs.mkdir(dst)
    local list = vfs.list(src)
    for name, isDir in pairs(list or {}) do
      local ok, err = vfs.copy(src .. "/" .. name, dst .. "/" .. name)
      if not ok then return nil, err end
    end
    return true
  end
  local data, err = vfs.readAll(src)
  if not data then return nil, err end
  return vfs.writeAll(dst, data)
end

function vfs.space(p)
  local m = vfs.resolve(p)
  if not m then return nil end
  local ok, used = pcall(m.proxy.spaceUsed)
  local ok2, total = pcall(m.proxy.spaceTotal)
  return { used = (ok and used) or 0, total = (ok2 and total) or 0,
    label = m.label, mount = m.mount, ro = m.ro }
end

function vfs.init(systemAddr)
  vfs.system = systemAddr
  vfs.mounts = {}
  local sysproxy = component.proxy(systemAddr)
  vfs.add("/", sysproxy, systemAddr)
  -- tmpfs
  for addr in component.list("tmpfilesystem") do
    vfs.add("/tmp", component.proxy(addr), addr)
    break
  end
  -- второй диск -> /home, дискеты (<=1МБ) -> /fd0../fd9, остальные -> /media/*
  local fdn = 0
  local median = 0
  for addr, t in component.list("filesystem") do
    if addr ~= systemAddr then
      local p = component.proxy(addr)
      local okc, cap = pcall(p.spaceTotal)
      local small = okc and cap and cap <= 1024 * 1024
      if small then
        vfs.add("/fd" .. fdn, p, addr)
        fdn = fdn + 1
      elseif not vfs.find("/home") then
        vfs.add("/home", p, addr)
      else
        vfs.add("/media/d" .. median, p, addr)
        median = median + 1
      end
    end
  end
end

return vfs
