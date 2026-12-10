-- NovaOS lib: data - карта данных (компонент "data", уровень 2+).
-- ОБЯЗАТЕЛЬНЫЙ компонент ОС: sha256-проверка целостности системных
-- файлов при каждой загрузке + deflate-сжатие холодных кэшей (swap,
-- снимки карты радара). Реальный API карты данных OC/GTNH:
--   data.deflate(str) -> str | nil, err   (лимит вызовов 4/с)
--   data.inflate(str) -> str | nil, err
--   data.sha256(str)  -> бинарный дайджест (20...32 байта)
--   data.getLimit()   -> макс. размер данных за вызов
local data = {
  dev = nil,   -- proxy компонента
  addr = nil,  -- адрес компонента
  tier = 0,    -- возможности: битовая маска (1=base64/crc, 2=hash, 4=deflate, 8=crypto)
  ok = false,
}

-- ---------- Поиск и опрос возможностей ----------
-- Проверяем методы pcall'ом: у карты уровня 1 нет deflate/sha256,
-- у уровня 2/3 - есть. ВАЖНО: доступ к отсутствующему атрибуту
-- proxy может бросить ошибку сам по себе - поэтому сначала достаём
-- метод через замыкание, и только потом вызываем.
local function probe(obj, name)
  -- доступ только через точку (obj.name): индексация obj[name] на
  -- Python-объекте proxy недоступна в некоторых окружениях
  local get = {
    encode64 = function() return obj.encode64 end,
    sha256 = function() return obj.sha256 end,
    deflate = function() return obj.deflate end,
    aes128 = function() return obj.aes128 end,
  }
  local g = get[name]
  if not g then return false end
  local ok, fn = pcall(g)
  if not ok or fn == nil then return false end
  -- методы proxy: function у настоящих OC, userdata у привязок lupa
  local t = type(fn)
  return t == "function" or t == "userdata"
end

function data.init()
  data.dev, data.addr, data.tier, data.ok = nil, nil, 0, false
  for a in component.list("data") do
    local okp, p = pcall(function() return component.proxy(a) end)
    -- принимаем ТОЛЬКО прокси, у которого реально есть sha256 и deflate:
    -- карта уровня 1 (только хеши/base64) для нужд ОС не годится, а
    -- мусорный объект от рассинхрона окружения отбраковывается здесь же
    if okp and p and probe(p, "sha256") and probe(p, "deflate") then
      data.dev, data.addr = p, a
      if probe(p, "encode64") then data.tier = data.tier + 1 end
      data.tier = data.tier + 2 -- sha256 подтверждён выше
      data.tier = data.tier + 4 -- deflate подтверждён выше
      if probe(p, "aes128") then data.tier = data.tier + 8 end
      data.ok = data.tier >= 6
      return data.ok
    end
  end
  return false
end

function data.has(hash) return (data.tier % 8) >= 2 or false end
function data.hasDeflate() return (data.tier % 16) >= 4 or false end

-- ---------- Сжатие (для swap и кэшей) ----------
-- Возвращает (сжатая строка) или (nil, причина). Карта данных справляется
-- с повторяющимися таблицами конфигов/кэшей в 3-6 раз лучше, чем диск.
function data.deflate(s)
  if not data.dev then return nil, "no data card" end
  local ok, r = pcall(function() return data.dev.deflate(tostring(s)) end)
  if ok and type(r) == "string" then return r end
  return nil, tostring(r)
end

function data.inflate(s)
  if not data.dev then return nil, "no data card" end
  local ok, r = pcall(function() return data.dev.inflate(tostring(s)) end)
  if ok and type(r) == "string" then return r end
  return nil, tostring(r)
end

-- ---------- Хеши ----------
local HEX = { "0", "1", "2", "3", "4", "5", "6", "7",
  "8", "9", "a", "b", "c", "d", "e", "f" }

function data.sha256hex(s)
  if not data.dev then return nil, "no data card" end
  local ok, r = pcall(function() return data.dev.sha256(tostring(s)) end)
  if not ok or type(r) ~= "string" then return nil, tostring(r) end
  local out = {}
  for i = 1, #r do
    local b = r:byte(i)
    out[i] = HEX[math.floor(b / 16) + 1] .. HEX[(b % 16) + 1]
  end
  return table.concat(out)
end

-- ---------- Целостность системных файлов ----------
-- Сверяет sha256 указанных файлов со списком /etc/nova/hash.txt
-- (генерируется mkpkg.py при сборке). Возвращает таблицу результатов.
-- Файл hash.txt: построчно "путь|sha256hex".
function data.verifyIntegrity(paths)
  local res = { ok = true, checked = 0, bad = {}, skipped = {} }
  if not data.dev then
    res.ok = false
    res.err = "no data card"
    return res
  end
  local text = NV.vfs.readAll("/etc/nova/hash.txt")
  local hashes = {}
  if text then
    for line in text:gmatch("[^\r\n]+") do
      local p, h = line:match("^(.-)|([0-9a-f]+)$")
      if p and h then hashes[p] = h end
    end
  end
  for _, path in ipairs(paths) do
    local content = NV.vfs.readAll(path)
    if not content then
      res.skipped[#res.skipped + 1] = path
    else
      local hex, err = data.sha256hex(content)
      if not hex then
        res.ok = false
        res.bad[#res.bad + 1] = path .. " (hash: " .. tostring(err) .. ")"
      elseif hashes[path] and hashes[path] ~= hex then
        res.ok = false
        res.bad[#res.bad + 1] = path
      end
      res.checked = res.checked + 1
    end
  end
  if not text and #paths > 0 then
    -- эталона нет (первая загрузка/старая установка): запоминаем его
    local lines = {}
    for _, path in ipairs(paths) do
      local content = NV.vfs.readAll(path)
      if content then
        local hex = data.sha256hex(content)
        if hex then lines[#lines + 1] = path .. "|" .. hex end
      end
    end
    if #lines > 0 then
      NV.vfs.mkdir("/etc")
      NV.vfs.mkdir("/etc/nova")
      NV.vfs.writeAll("/etc/nova/hash.txt", table.concat(lines, "\n"))
    end
    res.baselined = #lines
  end
  return res
end

return data
