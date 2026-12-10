-- NovaOS app: radar - радар Computronics: цветная карта (геоанализатор)
-- с отмеченными сущностями, белый список в правой колонке, ползунок
-- радиуса, вывод карты на голопроектор, сигнализация.
--
-- СИНХРОНИЗАЦИЯ С РЕАЛЬНЫМИ API (проверено по исходникам модов):
--  * Computronics TileRadar: getEntities([range]) - ЕДИНСТВЕННЫЙ полный
--    скан; каждый вызов = pause(0.5с) компьютера + энергия
--    5.0*range*1.75. getPlayers/getMobs - тоже по 0.5с. Метода
--    getEntitiesInDirection НЕ СУЩЕСТВУЕТ. Координаты x/y/z в ответе
--    есть только если на сервере onlyOutputDistance=false.
--  * OC Geolyzer (GTNH): scan(x, z, y, w, d, h), объём w*d*h <= 64,
--    |коорд| <= 32. Порядок данных: y (внешний) -> z -> x (внутренний),
--    воздух = ровно 0, блоки = твёрдость + шум. Пауз не даёт, ест
--    энергию за вызов.
--  * OC Hologram: 48x48x32 (x,z = 1..48, y = 1..32), tier2 - цвета
--    0..3 + палитра; fill(x, z, [minY,] maxY, value) - столбец одним
--    вызовом; setRaw(весь буфер строкой) с паузой 0.2с - не используем.
--
-- ПРОИЗВОДИТЕЛЬНОСТЬ (нагрузка уходит в ОЗУ):
--  * скан сущностей: ОДИН getEntities за скан (одна аппаратная пауза
--    0.5с вместо шести); getPlayers - только когда изменился состав
--    сущностей; скан откладывается, если пользователь работает мышью;
--  * карта: кэш в ОЗУ, рельеф - одна СТРОКА (4 полосы по 2 уровня
--    объёмом GW*1*2<=64) за тик, сглаживание шума бегущим средним;
--  * голограмма: двойной буфер КОЛОНОК в ОЗУ, на проектор уходят
--    fill'ы только изменившихся столбцов (единицы вызовов);
--  * снимок карты при закрытии уезжает в swap (HDD), при открытии
--    возвращается - карта доступна сразу после запуска.
local radar = {
  title = "Radar",
  name = "radar",
  icon = "R",
  w = 100, h = 32,
}

-- Цветовая шкала рельефа (твёрдость из геоанализатора -> цвет)
local RAMP = {
  { 0.70, 0x1b3d5c }, -- низины/вода: тёмно-синий
  { 1.00, 0x2a6bb0 }, -- голубой
  { 1.40, 0x2e7d32 }, -- трава: зелёный
  { 1.90, 0x4c9d3b }, -- светлая зелень
  { 2.60, 0x8a6d3b }, -- земля/дерево: коричневый
  { 3.60, 0x8d8d8d }, -- камень: серый
  { 9.90, 0xd8dde2 }, -- руда/обсидиан: светло-серый
}
local AIR_COL = 0x0d1116 -- пусто (небо): почти чёрный
-- Рельеф: вертикальный диапазон карты относительно геоанализатора.
-- Полосы по 2 уровня объёмом GW*1*2 (лимит OC - 64).
local BANDS = { 0, -2, -4, -6 } -- верхняя координата Y каждой полосы
local BAND_H = 2
local GEO_MIN, GEO_MAX, GEO_STEP = 8, 64, 8
local GEO_ROW_RATE = 0.30  -- одна строка (4 скана) за тик, с
local GEO_REFRESH = 4.0    -- полный проход карты, с
local SOLID = 0.3          -- порог твёрдости (шум гео ниже)

function radar.init(win)
  local U, T, UI = NV.utf8, NV.theme, NV.ui
  win.radarProxy, win.geo, win.holo = nil, nil, nil
  for a in component.list("radar") do win.radarProxy = component.proxy(a) end
  for a in component.list("geolyzer") do win.geo = component.proxy(a) end
  for a in component.list("hologram") do win.holo = component.proxy(a) end

  win.entities = {}
  win.entNames = {}
  win.entityPos = {}
  win.playerSet = {}   -- кэш классификации игроков (ОЗУ)
  win.namesKey = nil
  win.emptyStreak = 0
  win.range = 32
  win.alarmOn = false
  win.alarmActive = false
  win.flash = 0
  win.nextScan = 0
  win.nextGeo = 0
  win.nextGeoFill = 0
  win.nextFlash = 0
  win.lastMouse = 0
  win.geoQueue = {}
  win.mapRows = {}
  win.geoVals = {}   -- [zi][xi] = твёрдость поверхности (для цвета)
  win.geoH = {}      -- [zi][xi] = уровень поверхности 1..8 (для голо)
  win.geoAvg = {}    -- [zi][xi][L] = {avg, n} - бегущее среднее по уровню
  win.geoNote = nil
  win.holoOn = (win.holo ~= nil)
  win.dirOK = false
  win.entitiesMsg = nil
  if not win.radarProxy then
    win.entitiesMsg = NV.loc.t("radar.nodevice")
  end

  win.listEnt = UI.newList{}
  win.listWl = UI.newList{}
  win.whitelist = {}

  do
    local data = NV.vfs.readAll("/etc/nova/radar.cfg")
    if data then
      local ok, t = pcall(NV.ser.load, data)
      if ok and type(t) == "table" and type(t.whitelist) == "table" then
        win.whitelist = t.whitelist
      end
    end
  end

  local function saveCfg()
    NV.vfs.mkdir("/etc")
    NV.vfs.mkdir("/etc/nova")
    NV.vfs.writeAll("/etc/nova/radar.cfg",
      NV.ser.save({ whitelist = win.whitelist }))
  end

  -- ---------- раскладка (пересчитывается при изменении размера окна) ----
  local function layout(w)
    w.MAPX, w.MAPY = 1, 4
    w.MAPW = math.max(20, math.min(56, w.w - 26))
    w.MAPH = math.max(8, w.h - 6)
    -- 1 клетка карты = 2 пикселя; ширина сетки <= 32 (лимит гео |x|<=32)
    w.GW = math.max(8, math.min(32, math.floor(w.MAPW / 2)))
    w.GH = math.max(4, math.floor(w.MAPH / 2))
    w.RX = w.MAPW + 3
    w.RW = w.w - w.RX
    w.entHeadY = w.MAPY
    w.entListY = w.MAPY + 1
    w.entListH = math.max(3, math.floor((w.MAPH - 4) / 2))
    w.wlBtnY = w.entListY + w.entListH
    w.wlHeadY = w.wlBtnY + 2
    w.wlListY = w.wlHeadY + 1
    w.wlListH = math.max(2, w.MAPY + w.MAPH - w.wlListY)
    w.SLy, w.SLx0 = 2, 5
    w.SLx1 = w.SLx0 + 30
    w.mapRows = {}
    w.geoQueue = {}
    for zi = 0, w.GH - 1 do w.geoQueue[#w.geoQueue + 1] = zi end
    -- тулбар: кнопки из локализации, зоны считаем один раз
    local items = {
      { id = "scan",  label = NV.loc.t("radar.btnscan") },
      { id = "alarm", label = NV.loc.t(w.alarmOn and "radar.alarmon"
        or "radar.alarmoff") },
      { id = "holo",  label = NV.loc.t(w.holoOn and "radar.holoon"
        or "radar.holooff") },
    }
    local x = 2
    for _, it in ipairs(items) do
      it.x, it.w = x, U.len(it.label) + 2
      x = x + it.w + 1
    end
    w.tb = items
  end
  layout(win)

  -- ---------- сигнализация ----------
  local function sirenStop()
    win.alarmActive = false
    NV.drv_snd.stopAll()
    NV.drv_snd.setTotalVolume(NV.cfg.volume or 1)
  end

  local function sirenStart()
    if win.alarmActive then return end
    win.alarmActive = true
    win.sirenTimer = NV.kern.every(1.0, function()
      if win.alarmActive then
        NV.drv_snd.playSeq({
          { f = 640, w = "sawtooth", d = 400, v = 0.7 },
          { f = 880, w = "sawtooth", d = 400, v = 0.7 },
        }, { channel = 2, volume = 0.7 })
      end
    end)
    NV.drv_snd.playSeq({
      { f = 640, w = "sawtooth", d = 400, v = 0.7 },
      { f = 880, w = "sawtooth", d = 400, v = 0.7 },
    }, { channel = 2, volume = 0.7 })
  end

  -- ---------- белый список ----------
  local function isWhite(w, name)
    local nl = name:lower()
    for _, wl in ipairs(w.whitelist) do
      if nl:find(wl:lower(), 1, true) then return true end
    end
    return false
  end

  local function rebuildWlList(w)
    w.listWl.items = {}
    for _, nm in ipairs(w.whitelist) do
      w.listWl.items[#w.listWl.items + 1] = nm
    end
    if w.listWl.selected > #w.listWl.items then
      w.listWl.selected = math.max(1, #w.listWl.items)
    end
  end
  rebuildWlList(win)

  -- ---------- снимок карты в swap (HDD): переживает закрытие окна ------
  local function saveMapSnapshot(w)
    if not NV.swap or not w.geo then return end
    if not (w.geoVals and #w.geoVals > 0 and w.geoAvg and #w.geoAvg > 0) then
      return
    end
    pcall(NV.swap.put, "radarmap", {
      gw = w.GW, gh = w.GH,
      vals = w.geoVals, h = w.geoH, avg = w.geoAvg,
    })
  end

  local function loadMapSnapshot(w)
    if not NV.swap or not w.geo then return end
    local ok, snap = pcall(NV.swap.getTable, "radarmap")
    if ok and type(snap) == "table" and snap.gw == w.GW and snap.gh == w.GH
      and type(snap.vals) == "table" and type(snap.avg) == "table" then
      w.geoVals = snap.vals
      w.geoH = snap.h or {}
      w.geoAvg = snap.avg
      for zi = 0, w.GH - 1 do
        if w.geoAvg[zi] then buildRowSegs(w, zi) end
      end
      w.holoNeed = true
    end
  end

  -- ---------- карта: цвет рельефа и пиксельные строки ----------
  local function rampColor(v)
    v = tonumber(v) or 0
    if v < 0.20 then return AIR_COL end
    for _, r in ipairs(RAMP) do
      if v < r[1] then return r[2] end
    end
    return RAMP[#RAMP][2]
  end

  -- Строка рельефа -> пиксельные сегменты (2 пиксельные строки на клетку).
  -- Сегменты кэшируются: paint просто копирует их в canvas - на экране
  -- карта не пересчитывается.
  local buildRowSegs
  buildRowSegs = function(w, zi)
    local vals = w.geoVals[zi]
    if not vals then return end
    for k = 0, 1 do
      local py = 2 * zi + k
      if py < w.MAPH then
        local segs = {}
        local cx = 0
        while cx < w.GW do
          local col = rampColor(vals[cx + 1])
          local run = 1
          while cx + run < w.GW
            and rampColor(vals[cx + run + 1]) == col do
            run = run + 1
          end
          segs[#segs + 1] = { x = 2 * cx, n = 2 * run, c = col }
          cx = cx + run
        end
        w.mapRows[py] = segs
      end
    end
  end

  -- Обновление бегущего среднего уровня L (1..8, 1 = y=-6, 8 = y=+1)
  local function avgUpdate(w, zi, xi, L, v)
    local row = w.geoAvg[zi]
    if not row then row = {} w.geoAvg[zi] = row end
    local col = row[xi]
    if not col then col = {} row[xi] = col end
    local cell = col[L]
    if not cell then cell = { avg = v, n = 1 } col[L] = cell
    else
      local n = math.min(cell.n + 1, 8)
      cell.avg = cell.avg + (v - cell.avg) / n
      cell.n = n
    end
    return cell.avg
  end

  -- Скан ОДНОЙ строки рельефа: 4 полосы по 2 уровня (объём GW*1*2 <= 64).
  -- Вызывается из onTick не чаще GEO_ROW_RATE. Пауз геоанализатор не
  -- даёт - единственная цена: энергия за каждый вызов.
  local function scanGeoRow(w, zi)
    if not w.geo then return end
    local x0 = -(math.floor(w.GW / 2))
    local z = -(math.floor(w.GH / 2)) + zi
    local anyData = false
    for _, bandY in ipairs(BANDS) do
      local ok, res = pcall(w.geo.scan, x0, z, bandY, w.GW, 1, BAND_H)
      if ok and type(res) == "table" and #res >= w.GW * BAND_H then
        anyData = true
        -- порядок OC/GTNH: y внешний -> z -> x внутренний;
        -- для полосы h=2: индекс = xi + yi*GW + 1 (yi: 0=низ, 1=верх)
        for xi = 1, w.GW do
          for yi = BAND_H - 1, 0, -1 do
            local v = tonumber(res[xi + yi * w.GW + 1]) or 0
            local L = bandY + yi + 7 -- y=-6 -> 1 ... y=+1 -> 8
            if L >= 1 and L <= 8 then
              avgUpdate(w, zi, xi, L, v)
            end
          end
        end
      end
    end
    if not anyData then
      w.geoNote = NV.loc.t("radar.geoenergy")
      return
    end
    w.geoNote = nil
    -- поверхность: самый верхний уровень со средней твёрдостью > SOLID
    local rowAvg = w.geoAvg[zi]
    local vals, hh = {}, {}
    for xi = 1, w.GW do
      local col = rowAvg and rowAvg[xi]
      local topV, topL = nil, nil
      if col then
        for L = 8, 1, -1 do
          local cell = col[L]
          if cell and cell.avg > SOLID then topV, topL = cell.avg, L break end
        end
      end
      vals[xi] = topV or 0
      hh[xi] = topL
    end
    w.geoVals[zi] = vals
    w.geoH[zi] = hh
    buildRowSegs(w, zi)
    w.holoNeed = true
    w.dirty = true
  end

  -- ---------- сущности радара ----------
  -- Computronics: ОДИН полный скан getEntities(range). Пауза 0.5с -
  -- аппаратная, её нельзя убрать, но её теперь одна за скан.
  local function scanEntities(w)
    if not w.radarProxy then return end
    local ok, res = pcall(w.radarProxy.getEntities, w.range)
    if not ok or type(res) ~= "table" then
      w.entitiesMsg = NV.loc.t("radar.nopower")
      w.dirty = true
      return
    end
    local n = #res
    -- определение "нет питания": Computronics при нехватке энергии
    -- возвращает ПУСТОЙ список без паузы; после непустого скана
    -- подряд идущие пустые - признак просевшего питания
    if n == 0 then
      w.emptyStreak = w.emptyStreak + 1
      if w.emptyStreak >= 2 then
        w.entitiesMsg = NV.loc.t("radar.nopower")
        w.dirty = true
        return
      end
    else
      w.emptyStreak = 0
    end
    w.entitiesMsg = nil
    -- классификация игроков: отдельный вызов (0.5с) ТОЛЬКО когда
    -- изменился состав имён - между такими моментами работает кэш ОЗУ
    local names = {}
    for i, e in ipairs(res) do
      names[i] = tostring(type(e) == "table" and (e.name or "?") or e)
    end
    local key = table.concat(names, ",")
    if n > 0 and key ~= w.namesKey then
      local okP, pres = pcall(w.radarProxy.getPlayers, w.range)
      if okP and type(pres) == "table" then
        local ps = {}
        for _, e in ipairs(pres) do
          ps[tostring(type(e) == "table" and e.name or e)] = true
        end
        w.playerSet = ps
      end
      w.namesKey = key
    end
    -- позиции: настоящие координаты из ответа радара (если сервер
    -- отдаёт x/z), иначе раскладка по кругу (onlyOutputDistance=true)
    local list = {}
    local entityPos = {}
    local intruder = nil
    local hasXY = false
    for i, e in ipairs(res) do
      if type(e) == "table" and type(e.x) == "number"
        and type(e.z) == "number" then
        hasXY = true
        break
      end
    end
    w.dirOK = hasXY
    for i, e in ipairs(res) do
      local name = names[i]
      local dist = tonumber(type(e) == "table" and e.distance or nil) or 0
      local white = isWhite(w, name)
      local dx, dz
      if hasXY then
        dx, dz = tonumber(e.x) or 0, tonumber(e.z) or 0
      else
        local a = (i - 1) * 2 * math.pi / math.max(1, n)
        dx, dz = math.cos(a) * dist, math.sin(a) * dist
      end
      local kind = white and "wl"
        or (w.playerSet[name] and "player")
        or ((n > 0 and not w.playerSet[name]) and "mob" or "ent")
      entityPos[#entityPos + 1] = { dx = dx, dz = dz, white = white,
        kind = kind }
      list[#list + 1] = string.format("%-12.12s %5.1f m %s",
        name, dist, white and "[wl]" or "")
      if not white then intruder = name end
    end
    w.entities = res
    w.entityPos = entityPos
    w.listEnt.items = list
    w.entNames = names
    if w.listEnt.selected > #list then
      w.listEnt.selected = math.max(1, #list)
    end
    if w.alarmOn and intruder then
      if not w.alarmActive then sirenStart() end
      w.flash = 2
    elseif w.alarmActive then
      sirenStop()
    end
    w.holoNeed = true
    w.dirty = true
  end

  -- ---------- голопроектор ----------
  -- OC Hologram: 48x48x32 (x,z = 1..48, y = 1..32). tier2: значения
  -- 0..3 (палитра setPaletteColor), tier1: монохром 0/1.
  local HW, HH, HD = 48, 32, 48
  local function holoInit(w)
    if not w.holo then return end
    -- буфер отправленных КОЛОНОК в ОЗУ: [hx*64+hz] = {top, col}
    w.holoSent = {}
    local okD, depth = pcall(w.holo.maxDepth)
    w.holoColor = (okD and tonumber(depth) or 1) >= 2
    pcall(w.holo.setScale, 1)
    if w.holoColor then
      pcall(w.holo.setPaletteColor, 1, 0x37b24d) -- рельеф: зелёный
      pcall(w.holo.setPaletteColor, 2, 0xe03131) -- сущности: красный
      pcall(w.holo.setPaletteColor, 3, 0x74c0fc) -- белый список: голубой
    end
    w.holoCap = 96 -- столбцов fill'ов за один проход (лимит 128/вызовов)
  end
  holoInit(win)

  -- Отправка одного столбца: очистка старого + заливка нового
  local function holoColumn(w, hx, hz, top, col)
    if hx < 1 or hx > HW or hz < 1 or hz > HD then return false end
    local key = hx * 64 + hz
    local sent = w.holoSent[key]
    if sent and sent.top == top and sent.col == col then return false end
    if sent and sent.top > 0 then
      pcall(w.holo.fill, hx, hz, 1, math.min(HH - 1, sent.top), 0)
    end
    if top > 0 then
      local c = col or 1
      if not w.holoColor then c = 1 end -- монохромный проектор
      pcall(w.holo.fill, hx, hz, 1, math.min(HH - 1, top), c)
    end
    w.holoSent[key] = { top = top, col = col }
    return true
  end

  local function clearHolo(w)
    if not w.holo then return end
    for key, sent in pairs(w.holoSent or {}) do
      local hx = math.floor(key / 64)
      local hz = key % 64
      if sent.top > 0 then
        pcall(w.holo.fill, hx, hz, 1, math.min(HH - 1, sent.top), 0)
      end
    end
    w.holoSent = {}
  end

  -- Построение кадра голограммы из кэша рельефа + позиции сущностей.
  -- Дифф по столбцам: за проход не более holoCap fill-пар, остаток -
  -- в следующий тик (список хвоста хранится в ОЗУ).
  local function renderHolo(w)
    if not w.holo or not w.holoOn then return end
    local jobs = w.holoJobs
    if not jobs then
      jobs = {}
      -- рельеф: клетка (xi,zi) -> столбик высотой от уровня поверхности
      local sx = HW / w.GW
      local sz = HD / w.GH
      for zi = 0, w.GH - 1 do
        local hh = w.geoH[zi]
        if hh then
          for xi = 1, w.GW do
            local L = hh[xi]
            if L then
              local hx = math.floor((xi - 1) * sx) + 1
              local hz = math.floor(zi * sz) + 1
              local top = math.max(2, math.min(HH - 2, L * 3))
              jobs[#jobs + 1] = { hx, hz, top, 1 }
            end
          end
        end
      end
      -- сущности: столбы от земли до верха (красный, белый список -
      -- голубой); масштаб: радиус радара -> 20 вокселей от центра
      local scale = 20 / math.max(1, w.range)
      for _, ep in ipairs(w.entityPos) do
        local hx = math.floor(HW / 2 + ep.dx * scale + 0.5)
        local hz = math.floor(HD / 2 + ep.dz * scale + 0.5)
        if hx >= 1 and hx <= HW and hz >= 1 and hz <= HD then
          jobs[#jobs + 1] = { hx, hz, HH - 2, ep.white and 3 or 2 }
        end
      end
      w.holoJobs = jobs
    end
    local done = 0
    while #jobs > 0 and done < (w.holoCap or 96) do
      local j = table.remove(jobs, 1)
      if holoColumn(w, j[1], j[2], j[3], j[4]) then done = done + 1 end
    end
    if #jobs == 0 then w.holoJobs = nil end
  end

  -- маркер на экранной карте из смещения в блоках
  local function markerXY(w, dx, dz)
    local px = w.MAPX + w.GW + math.floor(dx * 2 + 0.5)
    local py = w.MAPY + w.GH + math.floor(dz * 2 + 0.5)
    if px < w.MAPX + 1 then px = w.MAPX + 1 end
    if px > w.MAPX + w.MAPW - 1 then px = w.MAPX + w.MAPW - 1 end
    if py < w.MAPY then py = w.MAPY end
    if py > w.MAPY + w.MAPH - 1 then py = w.MAPY + w.MAPH - 1 end
    return px, py
  end

  -- ---------- обработка мыши ----------
  win.onMouse = function(w, typ, x, y)
    w.lastMouse = computer.uptime()
    if typ ~= "touch" and typ ~= "drag" then return end
    -- 1) тулбар
    if y == 1 then
      for _, b in ipairs(w.tb) do
        if x >= b.x and x < b.x + b.w then
          NV.drv_snd.sfx("click")
          if b.id == "scan" then
            scanEntities(w)
            if w.geo then
              w.geoQueue = {}
              for zi = 0, w.GH - 1 do w.geoQueue[#w.geoQueue + 1] = zi end
            end
          elseif b.id == "alarm" then
            w.alarmOn = not w.alarmOn
            if not w.alarmOn then sirenStop() end
            layout(w)
          elseif b.id == "holo" then
            if not w.holo then
              w.entitiesMsg = NV.loc.t("radar.holonodev")
            else
              w.holoOn = not w.holoOn
              if not w.holoOn then clearHolo(w) else renderHolo(w) end
              layout(w)
            end
          end
          w.dirty = true
          return
        end
      end
      return
    end
    -- 2) ползунок радиуса: touch и drag двигают бегунок
    if y == w.SLy and x >= w.SLx0 and x <= w.SLx1 then
      local frac = (x - w.SLx0) / (w.SLx1 - w.SLx0)
      local r = GEO_MIN + math.floor(frac * (GEO_MAX - GEO_MIN) / GEO_STEP + 0.5)
        * GEO_STEP
      if r < GEO_MIN then r = GEO_MIN end
      if r > GEO_MAX then r = GEO_MAX end
      if r ~= w.range then
        w.range = r
        if w.geo then
          w.geoQueue = {}
          for zi = 0, w.GH - 1 do w.geoQueue[#w.geoQueue + 1] = zi end
        end
        NV.drv_snd.sfx("click")
        w.dirty = true
      end
      return
    end
    -- 3) списки правой колонки
    if x >= w.RX then
      if UI.listMouse(w.listEnt, typ, x, y, 0) then return end
      if UI.listMouse(w.listWl, typ, x, y, 0) then return end
      -- кнопки белого списка
      if typ == "touch" then
        local addW = U.len(NV.loc.t("radar.btnadd")) + 2
        if y == w.wlBtnY and x >= w.RX and x < w.RX + addW then
          local name = w.entNames[w.listEnt.selected]
          if name and not isWhite(w, name) then
            w.whitelist[#w.whitelist + 1] = name
            rebuildWlList(w)
            saveCfg()
            scanEntities(w)
            NV.drv_snd.sfx("ok")
          end
          w.dirty = true
          return
        end
        local rmW = U.len(NV.loc.t("radar.btnremove")) + 2
        if y == w.wlBtnY and x >= w.RX + addW + 1 and x < w.RX + addW + 1 + rmW then
          local idx = w.listWl.selected
          if w.whitelist[idx] then
            table.remove(w.whitelist, idx)
            rebuildWlList(w)
            saveCfg()
            scanEntities(w)
            NV.drv_snd.sfx("click")
          end
          w.dirty = true
          return
        end
      end
      return
    end
  end

  -- ---------- тик ----------
  win.onTick = function(w)
    local now = computer.uptime()
    -- скан сущностей: раз в cfg.radarScan секунд, ОДИН блокирующий
    -- вызов (аппаратная пауза 0.5с). Пока пользователь активно
    -- работает мышью, скан откладывается - перетаскивание без фризов.
    if w.radarProxy and now >= (w.nextScan or 0)
      and now - (w.lastMouse or 0) > 1.2 then
      local iv = tonumber(NV.cfg.radarScan) or 2
      if iv < 1 then iv = 1 end
      w.nextScan = now + iv
      scanEntities(w)
    end
    -- рельеф: одна СТРОКА за тик (4 скана полос, кэш карты в ОЗУ);
    -- очередь пополняется раз в GEO_REFRESH секунд - карта живая
    if w.geo and #w.geoQueue == 0 and now >= (w.nextGeoFill or 0) then
      w.nextGeoFill = now + GEO_REFRESH
      for zi = 0, w.GH - 1 do w.geoQueue[#w.geoQueue + 1] = zi end
    end
    if w.geo and #w.geoQueue > 0 and now >= (w.nextGeo or 0) then
      w.nextGeo = now + GEO_ROW_RATE
      scanGeoRow(w, table.remove(w.geoQueue, 1))
    end
    -- голограмма: дифф по столбцам после новых данных
    if w.holo and w.holoOn then
      if w.holoNeed or w.holoJobs then
        w.holoNeed = false
        renderHolo(w)
      end
    end
    -- мигание при тревоге: раз в 0.6 с, только тогда красим заново
    if w.flash > 0 and now >= (w.nextFlash or 0) then
      w.nextFlash = now + 0.6
      w.flash = w.flash - 1
      w.dirty = true
    end
  end

  win.onResize = function(w)
    layout(w)
    w.dirty = true
  end

  win.onClose = function(w)
    saveMapSnapshot(w)
    if w.alarmActive then sirenStop() end
    if w.holo and w.holoOn then clearHolo(w) end
    if w.sirenTimer then pcall(NV.kern.cancelTimer, w.sirenTimer) end
  end

  -- ---------- отрисовка ----------
  win.paint = function(w, cv)
    local T2, U2 = NV.theme, NV.utf8
    local alarmBg = (w.flash > 0 and w.alarmActive) and 0x5a1410 or T2.content
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, alarmBg)

    -- тулбар
    for _, b in ipairs(w.tb) do
      local fg, bg = T2.btnTx, T2.btn
      if b.id == "alarm" and w.alarmOn then
        fg, bg = T2.titleActT, w.alarmActive and 0xc03020 or T2.warn
      elseif b.id == "holo" and w.holoOn then
        fg, bg = T2.titleActT, T2.ok
      end
      cv:put(b.x, 1, " " .. b.label .. " ", fg, bg)
    end
    -- память в правом углу тулбара
    local ramStr = NV.loc.t("radar.ram",
      math.floor((computer.totalMemory() - computer.freeMemory()) / 1024))
    cv:put(w.w - U2.len(ramStr) - 1, 1, ramStr, T2.dimTx, T2.content)

    -- ползунок радиуса
    cv:put(2, w.SLy, "R:", T2.contentTx, alarmBg)
    for x = w.SLx0, w.SLx1 do
      local on = (x - w.SLx0) / (w.SLx1 - w.SLx0)
        <= (w.range - GEO_MIN) / (GEO_MAX - GEO_MIN)
      cv:put(x, w.SLy, "─", on and T2.accent or T2.dimTx, alarmBg)
    end
    local thumb = w.SLx0 + math.floor((w.range - GEO_MIN) / (GEO_MAX - GEO_MIN)
      * (w.SLx1 - w.SLx0) + 0.5)
    cv:put(thumb, w.SLy, "█", T2.accentTx, T2.accent)
    local rtxt = tostring(w.range)
    cv:put(w.SLx1 + 2, w.SLy, rtxt, T2.accent, alarmBg)

    -- заголовок карты
    local mapCap = NV.loc.t("radar.map") .. " " .. w.GW .. "x" .. w.GH
    cv:put(w.MAPX + 1, 3, mapCap, T2.dimTx, alarmBg)
    if w.geoNote then
      cv:put(w.MAPX + U2.len(mapCap) + 3, 3,
        U2.sub(w.geoNote, 1, 24), T2.err, alarmBg)
    elseif w.dirOK then
      cv:put(w.MAPX + U2.len(mapCap) + 3, 3,
        NV.loc.t("radar.dirmode"), T2.dimTx, alarmBg)
    else
      cv:put(w.MAPX + U2.len(mapCap) + 3, 3,
        NV.loc.t("radar.ringmode"), T2.dimTx, alarmBg)
    end

    -- ЦВЕТНАЯ КАРТА: копируем кэш пиксельных строк + маркеры
    local mapBg = 0x0d1116
    for py = 0, w.MAPH - 1 do
      local segs = w.mapRows[py]
      if segs then
        for _, s in ipairs(segs) do
          cv:put(w.MAPX + s.x, w.MAPY + py, ("▓"):rep(s.n), s.c, mapBg)
        end
      end
    end
    -- центр (радар/геоанализатор)
    cv:put(w.MAPX + w.GW, w.MAPY + w.GH, "+", 0xffffff, 0x8e44ad)
    -- маркеры сущностей
    for _, ep in ipairs(w.entityPos) do
      local px, py = markerXY(w, ep.dx, ep.dz)
      local fg, bg
      if ep.white then fg, bg = T2.titleActT, T2.ok
      elseif ep.kind == "player" then fg, bg = 0xffffff, 0xd95543
      elseif ep.kind == "mob" then fg, bg = T2.titleActT, T2.warn
      else fg, bg = 0xffffff, 0x8a5a2b end
      cv:put(px, py, "█", fg, bg)
    end
    if not w.geo then
      cv:put(w.MAPX + 2, w.MAPY + 1, U2.sub(NV.loc.t("radar.geoNodev"),
        1, w.MAPW - 3), T2.err, alarmBg)
    end
    if w.flash > 0 and w.alarmActive then
      cv:box(w.MAPX, w.MAPY, w.MAPW, w.MAPH, T2.err, alarmBg)
    end

    -- правая колонка: сущности
    cv:put(w.RX, w.entHeadY, U2.sub(NV.loc.t("radar.entities") ..
      " (" .. #w.entities .. ")", 1, w.RW), T2.contentTx, alarmBg)
    UI.listDraw(w.listEnt, cv, w.RX, w.entListY, w.RW, w.entListH)
    if w.entitiesMsg then
      cv:put(w.RX, w.entListY, U2.sub(w.entitiesMsg, 1, w.RW), T2.err, T2.content)
    end
    -- кнопки белого списка
    local addW = U2.len(NV.loc.t("radar.btnadd")) + 2
    cv:put(w.RX, w.wlBtnY, " " .. NV.loc.t("radar.btnadd") .. " ",
      T2.btnTx, T2.btn)
    cv:put(w.RX + addW + 1, w.wlBtnY,
      " " .. NV.loc.t("radar.btnremove") .. " ", T2.btnTx, T2.btn)
    -- белый список
    cv:put(w.RX, w.wlHeadY, U2.sub(NV.loc.t("radar.wl") ..
      " (" .. #w.whitelist .. ")", 1, w.RW), T2.ok, alarmBg)
    UI.listDraw(w.listWl, cv, w.RX, w.wlListY, w.RW, w.wlListH)

    -- строка состояния (рисуется в нижней рамке окна)
    w.status = NV.loc.t(w.alarmActive and "radar.intruder" or
      "radar.statusline", #w.entities, w.range,
      math.floor((computer.totalMemory() - computer.freeMemory()) / 1024))
  end

  -- снимок карты из прошлой сессии (если размер совпал) - карта сразу
  loadMapSnapshot(win)
  -- первый скан сразу
  scanEntities(win)
  win.dirty = true
end

return radar
