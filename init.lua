-- NovaOS init.lua - точка входа ядра (загружается BIOS'ом)
-- Устанавливает окружение NV, грузит библиотеки, драйверы, запускает WM.
local NV = {}
_G.NV = NV
NV.version = "1.5.0"

-- ---------- Загрузка библиотек (без vfs, через component) ----------
local function fsProxy(addr)
  local ok, p = pcall(component.proxy, addr)
  if ok then return p end
end

-- ВЫБОР СИСТЕМНОГО ДИСКА. Адрес загрузки - только подсказка: реальный
-- диск выбирается по наличию дерева NovaOS (/lib/nova/utf8.lua +
-- /etc/nova/version). Раньше брали getBootAddress без проверки - после
-- жёстких перезагрузок/переткания дисков init.lua мог открыть чужой
-- диск и упасть с "missing lib utf8" (синий экран).
local function isNovaDisk(p)
  if not p or not p.exists then return false end
  local ok1, a = pcall(p.exists, "/lib/nova/utf8.lua")
  local ok2, b = pcall(p.exists, "/etc/nova/version")
  return ok1 and a == true and ok2 and b == true
end

local bootAddr = nil
for a in component.list("eeprom") do
  local p = fsProxy(a)
  if p and p.getData then
    local ok, d = pcall(p.getData)
    -- в data может быть и URL netboot'а - годится только hex-адрес диска
    if ok and type(d) == "string" and d:match("^%x%x") then bootAddr = d end
  end
end
if not bootAddr then
  pcall(function() bootAddr = computer.getBootAddress() end)
end

local sys = bootAddr and fsProxy(bootAddr) or nil
if sys and not isNovaDisk(sys) then sys = nil end
if not sys then
  local best, bestCap
  for a in component.list("filesystem") do
    local p = fsProxy(a)
    if p and isNovaDisk(p) then
      local ok, cap = pcall(p.spaceTotal)
      cap = (ok and cap) or 0
      if not best or cap > bestCap then best, bestCap, bootAddr = p, cap, a end
    end
  end
  sys = best
end
if not sys and bootAddr then sys = fsProxy(bootAddr) end
if not sys then
  for a in component.list("filesystem") do
    local p = fsProxy(a)
    if p then sys = p; bootAddr = a; break end
  end
end
if not sys then error("NovaOS: no system disk found") end

local libCache = {}
function NV.loadLib(name)
  if libCache[name] then return libCache[name] end
  local h = sys.open("/lib/nova/" .. name .. ".lua")
  if not h then error("NovaOS: missing lib " .. name) end
  local parts = {}
  while true do
    local d = sys.read(h, 8192)
    if not d then break end
    parts[#parts + 1] = d
  end
  sys.close(h)
  local chunk = assert(load(table.concat(parts), "=lib/nova/" .. name .. ".lua", "t", _G))
  local mod = chunk()
  libCache[name] = mod
  return mod
end

function NV.loadModule(path)
  local h = sys.open(path)
  if not h then return nil, "not found" end
  local parts = {}
  while true do
    local d = sys.read(h, 8192)
    if not d then break end
    parts[#parts + 1] = d
  end
  sys.close(h)
  return load(table.concat(parts), "=" .. path, "t", _G)
end

local U = NV.loadLib("utf8")
NV.utf8 = U
NV.ser = NV.loadLib("ser")
NV.loc = NV.loadLib("loc")
NV.theme = NV.loadLib("theme")
NV.vfs = NV.loadLib("vfs")
NV.kern = NV.loadLib("kern")
NV.ev = NV.loadLib("ev")
NV.drv_gpu = NV.loadLib("drv_gpu")
NV.drv_gpu.setUtf8(U)
NV.drv_input = NV.loadLib("drv_input")
NV.drv_snd = NV.loadLib("drv_snd")
NV.drv_net = NV.loadLib("drv_net")
NV.wm = NV.loadLib("wm")
NV.ui = NV.loadLib("ui")
NV.pkg = NV.loadLib("pkg")
NV.tune = NV.loadLib("tune")
NV.updater = NV.loadLib("updater")
NV.shell = NV.loadLib("shell")
NV.data = NV.loadLib("data")
NV.swap = NV.loadLib("swap")

-- ---------- VFS и конфигурация ----------
NV.vfs.init(bootAddr)
local cfg = { lang = "ru", volume = 1.0, theme = "dark" }
do
  local data = NV.vfs.readAll("/etc/nova/nova.cfg")
  if data then
    local ok, t = pcall(NV.ser.load, data)
    if ok and type(t) == "table" then
      for k, v in pairs(t) do cfg[k] = v end
    end
  end
end
NV.cfg = cfg

-- локали
local ruChunk = NV.loadModule("/lib/nova/locale/ru.lua")
local enChunk = NV.loadModule("/lib/nova/locale/en.lua")
if enChunk then NV.loc.load("en", enChunk()) end
if ruChunk then NV.loc.load("ru", ruChunk()) end
NV.loc.set(cfg.lang or "ru")
NV.L = function(key, ...) return NV.loc.t(key, ...) end

-- тема оформления (dark/light) - до первого кадра WM
NV.theme.init(cfg)

-- ---------- Драйверы ----------
NV.drv_gpu.scan()
NV.drv_input.install()

-- ---------- КАРТА ДАННЫХ - обязательный компонент ОС ----------
-- Используется для: sha256-проверки целостности системных файлов при
-- каждой загрузке и deflate-сжатия зоны подкачки (см. lib/nova/data.lua,
-- lib/nova/swap.lua). Без карты данных загрузка приостанавливается до
-- её вставки (hotplug поддержан). Обход: "nodatacard" = true в nova.cfg.
local function bootLines(lines, warn)
  local d = NV.drv_gpu.main
  if not d then return end
  local ok, err = pcall(function()
    d.gpu.setBackground(0x101317)
    d.gpu.setForeground(0xd8dde3)
    d.gpu.fill(1, 1, d.w, d.h, " ")
    d.gpu.setForeground(warn and 0xe0b050 or 0x6fd070)
    d.gpu.set(2, 2, "NovaOS " .. NV.version .. " boot")
    d.gpu.setForeground(0xd8dde3)
    for i, ln in ipairs(lines) do
      d.gpu.set(2, 3 + i, tostring(ln):sub(1, d.w - 3))
    end
  end)
  return ok, err
end

if not NV.data.init() and not cfg.nodatacard then
  bootLines({ NV.loc.t("boot.nodata"), NV.loc.t("boot.nodata2") }, true)
  local have = false
  while not have do
    local sig = { computer.pullSignal(0.5) }
    if sig[1] == "component_added" and sig[3] == "data" then
      have = NV.data.init()
    elseif sig[1] == "key_down" then
      -- аварийный обход: клавиша при старте - продолжить без карты
      cfg.nodatacard = true
      have = true
    end
  end
  bootLines({ NV.loc.t("boot.dataok") })
end
NV.drv_snd.scan()
NV.drv_snd.setTotalVolume(cfg.volume or 1.0)
NV.drv_net.scan()
NV.drv_net.install()
NV.wm.init()
NV.ui.init()
NV.shell.init()
NV.updater.init()
NV.swap.init()
-- Сохранённое разрешение экрана (Настройки -> Дисплей): применяем до
-- первого кадра, чтобы рабочий стол сразу появился в выбранном размере.
if tonumber(NV.cfg.resW) and tonumber(NV.cfg.resH) then
  NV.drv_gpu.applyResolution(tonumber(NV.cfg.resW), tonumber(NV.cfg.resH))
end
-- Автопроверка актуальности сборки при запуске компьютера: фоновый
-- процесс, результат сразу виден в центре обновлений (NV.updater.lastCheck)
NV.updater.autoCheck()

-- ---------- ЦЕЛОСТНОСТЬ СИСТЕМНЫХ ФАЙЛОВ (карта данных) ----------
-- sha256 ядра против эталона /etc/nova/hash.txt (генерирует mkpkg.py).
-- Повреждённый диск/файлы после сбоя - видно сразу, до запуска WM.
if NV.data.dev and not cfg.nodatacard then
  local res = NV.data.verifyIntegrity({
    "init.lua", "lib/nova/kern.lua", "lib/nova/wm.lua",
    "lib/nova/drv_gpu.lua", "lib/nova/drv_input.lua",
    "lib/nova/data.lua",
  })
  if not res.ok then
    local badn = #res.bad
    bootLines({
      NV.loc.t("boot.hashwarn"),
      table.concat(res.bad, ", "):sub(1, 200),
      NV.loc.t("boot.hashlog"),
    }, true)
    pcall(function()
      NV.vfs.mkdir("/var")
      NV.vfs.mkdir("/var/log")
      local f = NV.vfs.open("/var/log/integrity.log", "a")
      if f then
        f:write(string.format("[%8.2f] FAIL %s\n", computer.uptime(),
          table.concat(res.bad, ", ")))
        f:close()
      end
    end)
    computer.beep(220, 0.3)
    computer.pullSignal(2.5) -- пауза, чтобы надпись успели прочитать
  else
    bootLines({ NV.loc.t("boot.integrity", res.checked) })
  end
end

-- Аппаратные события: монтирование и пересканирование
NV.ev.on("component_added", function(_, addr, ctype)
  if ctype == "filesystem" then
    NV.vfs.init(bootAddr)
    NV.wm.invalidate()
  elseif ctype == "screen" or ctype == "gpu" then
    NV.drv_gpu.rescan()
    NV.wm.invalidate()
  elseif ctype == "sound" then
    NV.drv_snd.scan()
  elseif ctype == "internet" or ctype == "linked_card" then
    NV.drv_net.scan()
  end
end)
NV.ev.on("component_removed", function(_, addr, ctype)
  if ctype == "filesystem" then
    NV.vfs.removeByAddr(addr)
    NV.wm.invalidate()
  elseif ctype == "screen" or ctype == "gpu" then
    NV.drv_gpu.rescan()
    NV.wm.invalidate()
  elseif ctype == "sound" then
    NV.drv_snd.scan()
  end
end)

-- ---------- Панель на втором мониторе ----------
if NV.drv_gpu.panel then
  local panelT = 0
  NV.kern.every(2, function()
    local p = NV.drv_gpu.panel
    if not p then return end
    local t = NV.theme
    NV.drv_gpu.panelFill(1, 1, p.w, p.h, " ", nil, t.desktop)
    NV.drv_gpu.panelText(2, 1, "NovaOS " .. NV.version .. " - system panel",
      t.titleAct, t.desktop)
    NV.drv_gpu.panelText(2, 3, NV.loc.t("panel.memory"), t.panelTx, t.desktop)
    local tm = computer.totalMemory()
    local fm = computer.freeMemory()
    NV.drv_gpu.panelText(2, 4, string.format("  %d / %d KB (%d%% free)",
      math.floor(fm / 1024), math.floor(tm / 1024), math.floor(fm * 100 / math.max(1, tm))),
      t.contentTx, t.desktop)
    NV.drv_gpu.panelText(2, 6, NV.loc.t("panel.disks"), t.panelTx, t.desktop)
    local y = 7
    for _, m in ipairs(NV.vfs.mounts) do
      local sp = NV.vfs.space(m.mount)
      if sp and y < p.h - 2 then
        NV.drv_gpu.panelText(2, y, string.format("  %-6s %5dK %s%s", m.mount,
          math.floor(sp.total / 1024), sp.label,
          sp.ro and " [ro]" or ""), t.contentTx, t.desktop)
        y = y + 1
      end
    end
    local wm2 = NV.wm
    NV.drv_gpu.panelText(2, p.h - 2, NV.loc.t("panel.procs",
      NV.kern.aliveCount(), wm2.clockStr), t.dimTx, t.desktop)
  end)
end

-- ---------- Автозапуск ----------
NV.drv_snd.sfx("boot")
local autoRun = NV.vfs.readAll("/etc/nova/autorun.cfg")
if autoRun then
  local ok, t = pcall(NV.ser.load, autoRun)
  if ok and type(t) == "table" then
    for _, name in ipairs(t) do
      NV.wm.launch(name)
    end
  end
end

-- ---------- Главный цикл ----------
local errCount = 0
local logH
local function klog(msg)
  pcall(function()
    local f = NV.vfs.open("/var/log/kernel.log", "a")
    if f then
      f:write(string.format("[%8.2f] %s\n", computer.uptime(), tostring(msg)))
      f:close()
    end
  end)
end
NV.klog = klog

-- частота кадров (Настройки -> Дисплей): период ожидания сигнала =
-- 1/fps. Меньше fps - меньше траты бюджета процессора, выше - плавнее.
local function pumpTimeout()
  local fps = tonumber(NV.cfg.fps) or 20
  if fps < 5 then fps = 5 end
  if fps > 60 then fps = 60 end
  return 1 / fps
end

while true do
  local ok, err = pcall(function()
    -- ГЛАВНОЕ ПРАВИЛО ГЛАДКОЙ ОТРИСОВКИ: пока предыдущий кадр не
    -- докоммичен на экран (pendingFlush), НОВЫЙ кадр не компонуем.
    -- Раньше compose() перезаписывал клеточный буфер в середине
    -- коммита: верх экрана показывал старый кадр, низ - новый,
    -- что выглядело как "разрыв" окна при перетаскивании. Пока кадр
    -- не слит, ожидание сигнала нулевое - сливаем без пауз.
    if NV.wm.pendingFlush then
      NV.ev.pump(0)
      NV.kern.fireTimers()
      NV.kern.step() -- приложения продолжают тикать, пока кадр сливается
      -- ввод (drag) ускоряет докоммит до одного прохода - иначе движение
      -- окна подлагивает, пока недобитый кадр сливается частями
      local uf = NV.wm.urgentFlush
      NV.wm.urgentFlush = false
      if NV.drv_gpu.screen.flush(NV.drv_gpu.main, uf and 100000 or 480) then
        NV.wm.pendingFlush = false
      end
      return
    end
    NV.ev.pump(pumpTimeout())
    NV.kern.fireTimers()
    NV.kern.step()
    -- Перерисовка ТОЛЬКО при изменениях: полный compose+flush каждые
    -- 50мс на настоящем T3 CPU съедал бюджет машины - интерфейс
    -- выглядел замёрзшим, ввод отвечал с задержкой в секунды.
    if NV.wm.needsFrame() then
      NV.wm.frameDirty = false
      local urgent = NV.wm.urgentFrame
      NV.wm.urgentFrame = false
      NV.wm.compose()
      -- КАДРЫ ВВОДА - ЦЕЛИКОМ: drag/touch/клавиатура сливаются за один
      -- проход без лимита вызовов GPU. Экран никогда не показывает
      -- половину старого и половину нового кадра ("разрыв"). Обычные
      -- кадры (радар, часы) - в лимите 240 вызовов.
      local maxCalls = urgent and 100000 or 240
      if not NV.drv_gpu.screen.flush(NV.drv_gpu.main, maxCalls) then
        NV.wm.pendingFlush = true
      end
    end
    errCount = 0
  end)
  if not ok then
    errCount = errCount + 1
    klog("loop error: " .. tostring(err))
    if errCount > 50 then
      -- паника: очистим экран и покажем ошибку
      pcall(function()
        local d = NV.drv_gpu.main
        if d then
          d.gpu.setBackground(0x401010)
          d.gpu.setForeground(0xffffff)
          d.gpu.fill(1, 1, d.w, d.h, " ")
          d.gpu.set(1, 1, "NovaOS kernel panic:")
          local i = 2
          for line in tostring(err):gmatch("[^\n]+") do
            if i < d.h - 1 then
              d.gpu.set(1, i, line:sub(1, d.w))
              i = i + 1
            end
          end
        end
      end)
      errCount = 0
    end
  end
end
