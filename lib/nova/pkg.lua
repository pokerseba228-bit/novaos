-- NovaOS lib: pkg - формат пакета NPK для дискетных обновлений
-- Структура: "NPK1" + файлы: [u8 nameLen][name][u32 size LE][u32 adler32 LE][data]
-- Многодисковая поставка: каждый диск = отдельный NPK с полными файлами.
local pkg = {}

-- adler32: арифметика без битовых операций (портируемо на 5.2/5.3/LuaJ)
function pkg.adler32(data)
  local a, b = 1, 0
  local n = #data
  local i = 1
  while i <= n do
    local chunkEnd = math.min(i + 2048, n + 1)
    for j = i, chunkEnd - 1 do
      a = a + data:byte(j)
      if a >= 65521 then a = a - 65521 end
      b = b + a
      if b >= 65521 then b = b - 65521 end
    end
    i = chunkEnd
  end
  return b * 65536 + a
end

local function u32le(v)
  return string.char(
    v % 256,
    math.floor(v / 256) % 256,
    math.floor(v / 65536) % 256,
    math.floor(v / 16777216) % 256)
end

local function readU32le(s, pos)
  local b1, b2, b3, b4 = s:byte(pos, pos + 3)
  return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

-- Собрать пакет из списка {path=, data=} (используется mkpkg-сборкой вне OC,
-- но оставляем для самопроверки на OC)
function pkg.build(files)
  local parts = { "NPK1" }
  for _, f in ipairs(files) do
    parts[#parts + 1] = string.char(#f.path)
    parts[#parts + 1] = f.path
    parts[#parts + 1] = u32le(#f.data)
    parts[#parts + 1] = u32le(pkg.adler32(f.data))
    parts[#parts + 1] = f.data
  end
  return table.concat(parts)
end

-- Разбор пакета; возвращает таблицу {path = {data=, size=, adler=}} или nil, err
function pkg.parse(data)
  if not data or data:sub(1, 4) ~= "NPK1" then
    return nil, "bad NPK signature"
  end
  local pos = 5
  local out = {}
  while pos <= #data do
    local nameLen = data:byte(pos)
    if not nameLen or nameLen == 0 then return nil, "bad name length at " .. pos end
    pos = pos + 1
    local name = data:sub(pos, pos + nameLen - 1)
    pos = pos + nameLen
    if pos + 8 > #data + 1 then return nil, "truncated header for " .. name end
    local size = readU32le(data, pos)
    local adler = readU32le(data, pos + 4)
    pos = pos + 8
    if size > 0 then
      if pos + size - 1 > #data then return nil, "truncated data for " .. name end
      local blob = data:sub(pos, pos + size - 1)
      pos = pos + size
      out[name] = { data = blob, size = size, adler = adler }
    else
      out[name] = { data = "", size = 0, adler = adler }
    end
  end
  return out
end

-- Чтение пакета с дискеты (полностью в память)
function pkg.readFrom(fsysPath)
  local data, err = NV.vfs.readAll(fsysPath)
  if not data then return nil, err end
  return pkg.parse(data)
end

-- Проверка целостности всех файлов
function pkg.verify(entries)
  local bad = {}
  for path, f in pairs(entries) do
    if pkg.adler32(f.data) ~= f.adler then
      bad[#bad + 1] = path
    end
  end
  if #bad > 0 then return false, bad end
  return true
end

return pkg
