-- NovaOS bootstrap.lua - netboot-установка с чистой машины (или из любого OS)
-- Использование: bootstrap.lua [base_url]   (или BIOS netboot: NB_URL)
-- base_url по умолчанию задаётся ниже; publish.py подставит адрес автоматически.
-- Скрипт работает в двух средах: в "сыром" окружении машины (netboot из BIOS,
-- там component/computer - глобальные) и внутри OpenOS (там библиотеки
-- подключаются через require). Шим ниже делает второе пригодным для нас.
if not component then
  local okc, c = pcall(require, "component")
  if okc then component = c end
end
if not computer then
  local okp, p = pcall(require, "computer")
  if okp then computer = p end
end
if not component or not computer then
  error("bootstrap: component/computer недоступны ни как глобальные, ни через require")
end
-- Событийная система OpenOS. Внутри OpenOS компьютер.pullSignal до клавиатуры
-- не доходит: сигналы раздаёт планировщик OpenOS, и ввод надо брать через
-- event.pull. ВАЖНО: OpenOS переименовывает сырые сигналы машины
-- ("keyDown" -> "key_down"), поэтому имя события НЕ фильтруем вовсе -
-- берём любое событие и проверяем оба варианта сами (иначе ввод навсегда
-- зависает на вопросе Install? и выглядит как "клавиатура не работает").
-- В машинном окружении require нет - остаётся pullSignal (имена сырые).
local EVENT
if type(require) == "function" then
  local okE, e = pcall(require, "event")
  if okE then EVENT = e end
end
local BASE_URL = "PASTE_BASE_URL_HERE" -- например https://raw.githubusercontent.com/USER/novaos/main
local ARGS = { ... }
if ARGS[1] and ARGS[1] ~= "" then BASE_URL = ARGS[1] end
if BASE_URL == "PASTE_BASE_URL_HERE" then
  -- попытка получить URL из EEPROM данных (BIOS может сохранить NB_URL в data,
  -- если первый аргумент BIOS начинается с http)
  for a in component.list("eeprom") do
    local p = component.proxy(a)
    local d = p.getData and p.getData() or ""
    if d:match("^http") then BASE_URL = d end
  end
end
if not BASE_URL:match("^http") then
  error("bootstrap: no base URL. Usage: bootstrap.lua <base_url>")
end
BASE_URL = BASE_URL:gsub("/$", "")

local function ci(addr, m, ...)
  local ok, a = pcall(component.invoke, addr, m, ...)
  if ok then return a end
  return nil, a
end

local gpuAddr = component.list("gpu")()
local screenAddr = component.list("screen")()
if gpuAddr and screenAddr then
  ci(gpuAddr, "bind", screenAddr)
  pcall(ci, gpuAddr, "setResolution", 80, 25)
  ci(gpuAddr, "setBackground", 0x101317)
  ci(gpuAddr, "setForeground", 0xd8dde3)
  ci(gpuAddr, "fill", 1, 1, 80, 25, " ")
end
local gy = 1
local function say(s, fg)
  if gpuAddr then
    if fg then ci(gpuAddr, "setForeground", fg) end
    ci(gpuAddr, "set", 1, gy, tostring(s):sub(1, 78))
    if fg then ci(gpuAddr, "setForeground", 0xd8dde3) end
  else
    print(s)
  end
  gy = gy + 1
  if gy > 24 then gy = 24 end
end

say("NovaOS netboot bootstrap 1.0.1", 0xe8a13c)
say("Base: " .. BASE_URL)

local inetAddr = component.list("internet")()
if not inetAddr then
  say("ERROR: internet card required for netboot", 0xd95543)
  return
end
local inet = component.proxy(inetAddr)

local function fetch(path)
  local h, why = inet.request(BASE_URL .. "/" .. path)
  if not h then return nil, tostring(why or "request failed") end
  local ok, err = pcall(h.finishConnect)
  if not ok then
    pcall(h.close)
    return nil, tostring(err)
  end
  local buf = {}
  while true do
    local d = h.read(8192)
    if not d then break end
    if #d > 0 then buf[#buf + 1] = d end
  end
  pcall(h.close)
  return table.concat(buf)
end

local manifest, err = fetch("manifest.txt")
if not manifest then
  say("ERROR: manifest: " .. tostring(err), 0xd95543)
  return
end
local ver = manifest:match("#NOVAOS%s+(%S+)") or "?"
local fileList = {}
local lineMap = {}
for line in manifest:gmatch("([^\r\n]+)") do
  local p, sz, ad = line:match("^([^|#][^|]*)|(%d+)|(%d+)$")
  if p then
    fileList[#fileList + 1] = p
    lineMap[p] = { sz, ad }
  end
end
say("Remote version " .. ver .. ", files: " .. #fileList)

-- целевой диск
local disks = {}
for addr, t in component.list("filesystem") do
  local cap = ci(addr, "spaceTotal") or 0
  if cap > 1024 * 1024 then disks[#disks + 1] = addr end
end
table.sort(disks, function(a, b)
  return (ci(a, "spaceTotal") or 0) > (ci(b, "spaceTotal") or 0)
end)
local target = disks[1]
if not target then
  say("ERROR: no HDD found", 0xd95543)
  return
end
local fs = component.proxy(target)
say("Target: " .. target:sub(1, 8) .. ".. (" ..
  math.floor((fs.spaceTotal() or 0) / 1024) .. " KB)")
gy = gy + 1
say("Install NovaOS to this disk? [y/N]")
local line = {}
while true do
  local sig, _, ch, code
  if EVENT then
    -- внутри OpenOS: имя события не фильтруем - OpenOS переименовывает
    -- "keyDown" в "key_down"; проверяем оба варианта (и Ctrl+C)
    repeat
      sig, _, ch, code = EVENT.pull(5)
    until sig == "keyDown" or sig == "key_down" or sig == "interrupted"
  else
    sig, _, ch, code = computer.pullSignal()
  end
  if sig == "interrupted" then
    say("Cancelled (Ctrl+C).", 0xd95543)
    return
  end
  if sig == "keyDown" or sig == "key_down" then
    if ch and ch >= 32 and ch < 127 then
      line[#line + 1] = string.char(ch)
      -- эхо ввода: на отдельной строке под вопросом (row gy), чтобы
      -- не затирать текст вопроса; #line после добавления = позиция символа
      if gpuAddr then ci(gpuAddr, "set", #line, gy, string.char(ch)) end
    elseif ch == 1085 or code == 21 then
      -- клавиша Y на русской раскладке: символ 'н' (1085) или код клавиши 21
      line[#line + 1] = "y"
      if gpuAddr then ci(gpuAddr, "set", #line, gy, "y") end
    elseif code == 28 or code == 156 then
      break
    end
  end
end
local ans = table.concat(line):lower()
if ans ~= "y" and ans ~= "yes" and ans ~= "да" then
  say("Cancelled.")
  return
end
gy = gy + 1

-- очистка. ВАЖНО: proxy.list у настоящего OC возвращает ТАБЛИЦУ имён
-- (каталоги - со слешем "/"), а НЕ итератор-функцию. Итерация по таблице
-- в generic-for ("for name in names") падает с "attempt to call a table
-- value". Основной вариант - таблица (ipairs), функцию тоже принимаем.
if (fs.spaceUsed() or 0) > 0 then
  local function wipe(dir)
    local names = fs.list(dir)
    local items = {}
    if type(names) == "table" then
      for _, n in ipairs(names) do items[#items + 1] = n end
    elseif type(names) == "function" then
      for n in names do items[#items + 1] = n end
    end
    for _, name in ipairs(items) do
      local full = dir .. name
      if name:sub(-1) == "/" then wipe(full) end
      fs.remove(full)
    end
  end
  wipe("/")
end

-- загрузка и запись
local function mkdirs(path)
  local parts = {}
  for seg in path:gmatch("[^/]+") do parts[#parts + 1] = seg end
  local cur = ""
  for i, seg in ipairs(parts) do
    if i < #parts then
      cur = cur .. "/" .. seg
      fs.makeDirectory(cur)
    end
  end
end
-- ВАЖНО: у файлового прокси OC есть лимит на размер одной записи write().
-- Крупный файл одним fs.write() терялся (файл обрезан/пуст) - потом ОС
-- не грузилась с "missing lib utf8". Пишем кусками по 2048 и проверяем
-- размер результата.
local function writeFile(path, data)
  mkdirs(path)
  local h = fs.open(path, "wb")
  if not h then return false, "open failed: " .. path end
  local sent = 0
  while sent < #data do
    local n = math.min(2048, #data - sent)
    -- граница куска валидна, только если СЛЕДУЮЩИЙ байт - начало
    -- символа UTF-8 (ASCII или lead-байт), иначе символ разрезан
    while n > 1 do
      local nb = data:byte(sent + n + 1)
      if not nb or nb < 0x80 or nb >= 0xC0 then break end
      n = n - 1
    end
    local ok, werr = fs.write(h, data:sub(sent + 1, sent + n))
    if not ok then
      fs.close(h)
      return false, "write failed " .. path .. ": " .. tostring(werr)
    end
    sent = sent + n
  end
  fs.close(h)
  local sz = tonumber(fs.size(path)) or 0
  if sz ~= #data then
    return false, "size mismatch " .. path .. ": " .. sz .. "/" .. #data
  end
  return true
end
local count = 0
for i, p in ipairs(fileList) do
  local data, ferr = fetch(p)
  if not data then
    say("ERROR: " .. p .. ": " .. tostring(ferr), 0xd95543)
    return
  end
  local ok2, werr = writeFile(p, data)
  if not ok2 then
    say("ERROR: " .. tostring(werr), 0xd95543)
    return
  end
  count = count + 1
  if count % 15 == 0 then
    say(string.format("%d/%d files...", count, #fileList))
  end
end
say("Written " .. count .. " files (verified)")

-- конфиги
local function sstr(s) return "s" .. #s .. ":" .. s end
local function wf(path, data)
  local ok, err = writeFile(path, data)
  if not ok then error("bootstrap: " .. tostring(err)) end
end
wf("/etc/nova/update.cfg",
  "t2:" .. sstr("url") .. sstr(BASE_URL) .. sstr("channel") .. sstr("stable"))
wf("/etc/nova/nova.cfg",
  "t5:" .. sstr("lang") .. sstr("ru") ..
  sstr("volume") .. "n1.0;" ..
  sstr("hostname") .. sstr("nova") ..
  sstr("sound") .. "b1;" ..
  sstr("theme") .. sstr("industrial"))
wf("/etc/nova/version", ver)
local apps = {
  { "terminal", "T" }, { "editor", "E" }, { "fman", "F" }, { "nets", "N" },
  { "monitor", "M" }, { "radar", "R" }, { "music", "M" }, { "setup", "S" },
  { "updates", "U" },
}
local parts = { "t" .. #apps .. ":" }
for i, a in ipairs(apps) do
  parts[#parts + 1] = "n" .. i .. ";" ..
    "t3:" .. sstr("name") .. sstr(a[1]) ..
    sstr("icon") .. sstr(a[2]) ..
    sstr("key") .. sstr("app." .. a[1])
end
wf("/etc/nova/apps.cfg", table.concat(parts))
wf("/etc/nova/autorun.cfg", "t1:n1;" .. sstr("terminal"))

-- локальный манифест
local function adler32(data)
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
local mparts = { "#NOVAOS " .. ver }
local mskip = {
  ["/etc/nova/manifest.txt"] = true, ["/etc/nova/nova.cfg"] = true,
  ["/etc/nova/autorun.cfg"] = true,
}
for i2, p2 in ipairs(fileList) do
  if not mskip["/" .. p2] then
    -- размеры/адлеры берём из удалённого манифеста
    local sz, ad
    if lineMap[p2] then sz, ad = lineMap[p2][1], lineMap[p2][2] end
    if sz then
      mparts[#mparts + 1] = p2 .. "|" .. sz .. "|" .. ad
    end
  end
end
wf("/etc/nova/manifest.txt", table.concat(mparts))

-- BIOS
local ee
for a in component.list("eeprom") do ee = component.proxy(a) end
if ee then
  local bios, berr = fetch("bios/novabios.lua")
  if bios and #bios <= 4096 then
    pcall(ee.set, bios)
    say("NovaBIOS flashed")
  else
    say("BIOS flash skipped: " .. tostring(berr or (#bios or 0)), 0xd95543)
  end
  pcall(ee.setData, target)
  say("Boot address: " .. target:sub(1, 8) .. "..")
end

say("", 0x6fae4a)
say("NovaOS installed!", 0x6fae4a)
say("Rebooting in 3 seconds...")
computer.shutdown(true)
