-- NovaOS lib: swap - зона подкачки на жёстком диске (LRU).
-- Файлы подкачки /var/swap/<ключ>.swp: холодные данные (снимки карты
-- радара, история геосканов, старые логи) сериализуются, при наличии
-- карты данных - ещё и сжимаются deflate'ом, и выгружаются на диск.
-- Горячие данные остаются в ОЗУ, освобождая её для активных задач.
--
-- ВАЖНО (честно о терминологии): страничный swap на уровне Lua-кучи
-- в OpenComputers невозможен (нет доступа к аллокатору VM) - это
-- LRU-кэш на диске: вызывающий код сам решает, какие таблицы
-- "остыли" и могут уехать на HDD.
local swap = {
  dir = "/var/swap",
  index = {},  -- [ключ] = {t = время последнего доступа, size = байт, packed = bool}
  hits = 0, misses = 0, puts = 0, evicts = 0,
}

local function fname(key)
  return swap.dir .. "/" .. tostring(key):gsub("[^%w%-_%.]", "_") .. ".swp"
end

function swap.init()
  NV.vfs.mkdir("/var")
  NV.vfs.mkdir(swap.dir)
  -- восстанавливаем индекс по фактическим файлам (переживает перезагрузку)
  swap.index = {}
  local list = NV.vfs.list(swap.dir)
  if list then
    for _, name in ipairs(list) do
      local key = name:match("^(.-)%.swp$")
      if key then
        local path = swap.dir .. "/" .. name
        swap.index[key] = { t = 0, size = NV.vfs.size(path) or 0 }
      end
    end
  end
end

-- Положить таблицу/строку в подкачку (из ОЗУ на диск)
function swap.put(key, val)
  NV.vfs.mkdir(swap.dir)
  local raw
  if type(val) == "string" then raw = val
  else raw = NV.ser.save(val) end
  local packed = false
  -- сжатие картой данных: на диске в 3-6 раз меньше, при чтении
  -- inflate возвращает исходную строку
  if NV.data and NV.data.hasDeflate() then
    local packedData, err = NV.data.deflate(raw)
    if packedData and #packedData < #raw then
      raw = packedData
      packed = true
    elseif not packedData and err and err:find("limit", 1, true) then
      -- данные больше getLimit карты данных: режем на части? Нет -
      -- такие таблицы остаются в ОЗУ (слишком большие для подкачки)
      return false, "too big for data card"
    end
  end
  local ok, err = pcall(NV.vfs.writeAll, fname(key), raw)
  if not ok then return false, tostring(err) end
  swap.index[key] = {
    t = computer.uptime(),
    size = #raw,
    packed = packed,
  }
  swap.puts = swap.puts + 1
  return true
end

-- Забрать данные (диск -> ОЗУ); touch обновляет LRU-время
function swap.get(key)
  local meta = swap.index[key]
  if not meta then
    swap.misses = swap.misses + 1
    return nil, "not in swap"
  end
  local raw = NV.vfs.readAll(fname(key))
  if not raw then
    swap.index[key] = nil
    swap.misses = swap.misses + 1
    return nil, "swap file lost"
  end
  meta.t = computer.uptime()
  swap.hits = swap.hits + 1
  if meta.packed and NV.data and NV.data.dev then
    local unpacked = NV.data.inflate(raw)
    if not unpacked then
      return nil, "inflate failed"
    end
    raw = unpacked
  end
  return raw
end

-- Как put, но сразу десериализует таблицу
function swap.getTable(key)
  local raw, err = swap.get(key)
  if not raw then return nil, err end
  local ok, t = pcall(NV.ser.load, raw)
  if ok and type(t) == "table" then return t end
  return nil, "bad swap data"
end

function swap.evict(key)
  if swap.index[key] then
    pcall(NV.vfs.remove, fname(key))
    swap.index[key] = nil
    swap.evicts = swap.evicts + 1
    return true
  end
  return false
end

function swap.evictAll()
  for key in pairs(swap.index) do
    pcall(NV.vfs.remove, fname(key))
  end
  swap.index = {}
end

-- Давление памяти: сколько ОЗУ свободно (КБ) и сколько ключей остыло.
-- Вызывающий код: if swap.ramPressure(2000) then ... выгрузи своё ...
function swap.ramPressure(thresholdKB)
  local freeKB = math.floor(computer.freeMemory() / 1024)
  if thresholdKB and freeKB >= thresholdKB then return false, freeKB end
  return true, freeKB
end

-- Самый старый ключ (кандидат на выгрузку), кроме except
function swap.coldest(except)
  local best, bestT
  for key, meta in pairs(swap.index) do
    if key ~= except and (not bestT or meta.t < bestT) then
      best, bestT = key, meta.t
    end
  end
  return best
end

function swap.stats()
  local n, size = 0, 0
  for _, meta in pairs(swap.index) do
    n = n + 1
    size = size + (meta.size or 0)
  end
  return {
    items = n, bytes = size,
    hits = swap.hits, misses = swap.misses,
    puts = swap.puts, evicts = swap.evicts,
  }
end

return swap
