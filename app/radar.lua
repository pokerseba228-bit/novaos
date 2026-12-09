-- NovaOS app: radar - радар Computronics: цветная карта (геоанализатор)
-- с отмеченными сущностями, белый список в правой колонке, ползунок
-- радиуса, вывод карты на голопроектор, сигнализация.
--
-- ПРОИЗВОДИТЕЛЬНОСТЬ (нагрузка уходит в ОЗУ):
--  * кэш карты в ОЗУ: рельеф сканируется ПО ОДНОЙ СТРОКЕ за тик
--    (геоанализатор), готовые пиксельные строки хранятся кэшем;
--  * скан сущностей радара - раз в cfg.radarScan секунд (по умолч. 2);
--  * двойной буфер голограммы 48x48x48 в ОЗУ: на проектор уходит
--    дифф (только изменившиеся воксели);
--  * перерисовка окна только при реальных изменениях (win.dirty).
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
local GEO_MIN_H, GEO_HEIGHT = -4, 12 -- вертикальный столб скана гео
local GEO_MIN, GEO_MAX, GEO_STEP = 8, 64, 8
local GEO_HIST = 4   -- история замеров для сглаживания шума
local GEO_REFRESH = 3.0 -- полный проход карты, с

function radar.init(win)
  local U, T, UI = NV.utf8, NV.theme, NV.ui
  win.radarProxy, win.geo, win.holo = nil, nil, nil
  for a in component.list("radar") do win.radarProxy = component.proxy(a) end
  for a in component.list("geolyzer") do win.geo = component.proxy(a) end
  for a in component.list("hologram") do win.holo = component.proxy(a) end

  win.entities = {}
  win.entNames = {}
  win.entityPos = {}
  win.range = 32
  win.alarmOn = false
  win.alarmActive = false
  win.flash = 0
  win.nextScan = 0
  win.nextGeo = 0
  win.nextFlash = 0
  win.geoQueue = {}
  win.mapRows = {}
  win.geoVals = {}
  win.geoHist = {}  -- [zi][xi] = история замеров (сглаживание шума гео)
  win.holoOn = (win.holo ~= nil)
  win.holoRaw = false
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
    w.GW = math.max(8, math.floor(w.MAPW / 2)) -- 1 клетка карты = 2 пикселя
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
    w.geoVals = {}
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
  local function buildRowSegs(w, zi)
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

  -- Скан ОДНОЙ строки рельефа (вызывается из onTick не чаще 0.15 с)
  local function scanGeoRow(w, zi)
    if not w.geo then return end
    local x0 = -(math.floor(w.GW / 2))
    local z0 = -(math.floor(w.GH / 2))
    local ok, res = pcall(w.geo.scan, x0, z0 + zi,
      GEO_MIN_H, GEO_HEIGHT, w.GW, 1)
    if not ok or type(res) ~= "table" then
      -- старые geolyzer: scan(x, z, w, d)
      ok, res = pcall(w.geo.scan, x0, z0 + zi, w.GW, 1)
      if not ok or type(res) ~= "table" then return end
    end
    local vals = {}
    for i = 1, w.GW do vals[i] = tonumber(res[i]) or 0 end
    -- сглаживание шума геоанализатора: среднее по истории замеров
    -- (история хранится в ОЗУ, из-за этого карта стабильна и не мигает)
    local hist = w.geoHist[zi]
    if not hist then hist = {} w.geoHist[zi] = hist end
    for i = 1, w.GW do
      local r = hist[i]
      if not r then r = { p = 0 } hist[i] = r end
      r.p = (r.p % GEO_HIST) + 1
      r[r.p] = vals[i]
      local sum, n = 0, 0
      for k = 1, GEO_HIST do
        local v = r[k]
        if v then sum = sum + v n = n + 1 end
      end
      if n > 0 then vals[i] = sum / n end
    end
    w.geoVals[zi] = vals
    buildRowSegs(w, zi)
    w.holoNeed = true
    w.dirty = true
  end

  -- ---------- сущности радара ----------
  -- Направления OC: 2=back(+z), 3=front(-z), 4=left(-x), 5=right(+x)
  local function scanDirections(w)
    local pos = {}
    if not w.radarProxy then return pos, false end
    local dirs = {
      { side = 3, dx = 0,  dz = -1 },
      { side = 2, dx = 0,  dz = 1 },
      { side = 4, dx = -1, dz = 0 },
      { side = 5, dx = 1,  dz = 0 },
    }
    local any = false
    for _, d in ipairs(dirs) do
      local ok, res = pcall(w.radarProxy.getEntitiesInDirection, d.side, w.range)
      if ok and type(res) == "table" then
        any = true
        for _, e in ipairs(res) do
          local name = tostring(type(e) == "table" and e.name or e)
          local dist = tonumber(type(e) == "table" and e.distance or nil) or 0
          local p = pos[name] or {}
          if d.dx ~= 0 then p.dx = d.dx * dist else p.dz = d.dz * dist end
          pos[name] = p
        end
      end
    end
    return pos, any
  end

  local function scanEntities(w)
    if not w.radarProxy then return end
    local ok, res = pcall(w.radarProxy.getEntities, w.range)
    if not ok or type(res) ~= "table" then
      w.entitiesMsg = NV.loc.t("radar.nopower")
      w.dirty = true
      return
    end
    w.entitiesMsg = nil
    local pos, dirOK = scanDirections(w)
    w.dirOK = dirOK
    -- классификация: игроки/мобы (если радар умеет)
    local players, mobs = {}, {}
    local okP, pres = pcall(w.radarProxy.getPlayers, w.range)
    if okP and type(pres) == "table" then
      for _, e in ipairs(pres) do
        players[tostring(type(e) == "table" and e.name or e)] = true
      end
    end
    local okM, mres = pcall(w.radarProxy.getMobs, w.range)
    if okM and type(mres) == "table" then
      for _, e in ipairs(mres) do
        mobs[tostring(type(e) == "table" and e.name or e)] = true
      end
    end
    -- позиции: из направлений или по кругу (если направления нет)
    local n = #res
    w.entityPos = {}
    local list, names = {}, {}
    local intruder = nil
    for i, e in ipairs(res) do
      local name = tostring(type(e) == "table" and (e.name or "?") or e)
      local dist = tonumber(type(e) == "table" and e.distance or nil) or 0
      local white = isWhite(w, name)
      local dx, dz
      local p = pos[name]
      if p then
        dx, dz = p.dx or 0, p.dz or 0
      elseif not dirOK and n > 0 then
        local a = (i - 1) * 2 * math.pi / math.max(1, n)
        dx, dz = math.cos(a) * dist, math.sin(a) * dist
      else
        dx, dz = 0, dist -- направление неизвестно: на оси
      end
      w.entityPos[#w.entityPos + 1] =
        { dx = dx, dz = dz, white = white,
          kind = white and "wl"
            or (players[name] and "player")
            or (mobs[name] and "mob") or "ent" }
      list[#list + 1] = string.format("%-12.12s %5.1f m %s",
        name, dist, white and "[wl]" or "")
      names[#names + 1] = name
      if not white then intruder = name end
    end
    w.entities = res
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
  local HW, HH, HD = 48, 48, 48
  local function holoIdx(x, y, z)
    return x + (y - 1) * HW + (z - 1) * HW * HH
  end

  local function holoInit(w)
    if not w.holo then return end
    -- ДВА буфера 48x48x48 в ОЗУ (по 110 тыс. ячеек): текущий кадр и
    -- отправленный - голограмма обновляется диффом, а не целиком.
    -- Предзаполнение нулями: постоянный расход ОЗУ вместо мусора GC.
    w.holoCur, w.holoSent, w.holoOldIdx, w.holoPrevIdx = {}, {}, {}, {}
    local total = HW * HH * HD
    for i = 1, total do
      w.holoCur[i] = 0
      w.holoSent[i] = 0
    end
    -- setRaw есть у двухслойных голограмм OC; проверяем через pcall:
    -- у proxy OC это функция, у некоторых сборок/моков - callable-объект
    local okR, hasR = pcall(function() return w.holo.setRaw ~= nil end)
    w.holoRaw = (okR and hasR == true) or type(w.holo.setRaw) == "function"
    pcall(w.holo.setScale, 1)
    if w.holoRaw then
      pcall(w.holo.setDepth, 2)
      pcall(w.holo.setPaletteColor, 1, 0x37b24d) -- рельеф: зелёный
      pcall(w.holo.setPaletteColor, 2, 0xe03131) -- сущности: красный
    end
  end
  holoInit(win)

  local function holoSend(w, x, y, z, v)
    if w.holoRaw then
      pcall(w.holo.setRaw, x, y, z, v)
    else
      pcall(w.holo.set, x, y, z, (v or 0) > 0)
    end
  end

  local function clearHolo(w)
    if not w.holo then return end
    for _, idx in ipairs(w.holoOldIdx or {}) do
      local x = (idx - 1) % HW + 1
      local y = math.floor(((idx - 1) % (HW * HH)) / HW) + 1
      local z = math.floor((idx - 1) / (HW * HH)) + 1
      holoSend(w, x, y, z, 0)
      w.holoSent[idx] = 0
    end
    w.holoOldIdx = {}
  end

  -- Построение кадра голограммы из кэша рельефа + позиции сущностей
  local function renderHolo(w)
    if not w.holo or not w.holoOn then return end
    local cur = w.holoCur
    local oldIdx = w.holoOldIdx
    for _, idx in ipairs(oldIdx) do cur[idx] = 0 end
    local newIdx = {}
    local function put(x, y, z, v)
      if x >= 1 and x <= HW and y >= 1 and y <= HH
        and z >= 1 and z <= HD and v > 0 then
        local idx = holoIdx(x, y, z)
        cur[idx] = v
        newIdx[#newIdx + 1] = idx
      end
    end
    -- рельеф: клетка (xi,zi) -> столбик высотой от твёрдости
    local sx = HW / w.GW
    local sz = HD / w.GH
    for zi = 0, w.GH - 1 do
      local vals = w.geoVals[zi]
      if vals then
        for xi = 1, w.GW do
          local v = vals[xi]
          if v > 0.2 then
            local hx = math.floor((xi - 1) * sx) + 1
            local hz = math.floor(zi * sz) + 1
            local hy = math.floor(math.min(v, 9) * 5)
            if hy < 1 then hy = 1 end
            if hy > HD - 2 then hy = HD - 2 end
            put(hx, hy, hz, 1)
            put(hx, hy - 1, hz, 1)
          end
        end
      end
    end
    -- сущности: столбы от рельефа до верха (красный, белый список - микс)
    for _, ep in ipairs(w.entityPos) do
      local hx = math.floor(HW / 2 + ep.dx * sx)
      local hz = math.floor(HD / 2 + ep.dz * sz)
      if hx >= 1 and hx <= HW and hz >= 1 and hz <= HD then
        local v = ep.white and 3 or 2
        for y = 1, HH - 1 do put(hx, y, hz, v) end
      end
    end
    w.holoOldIdx = newIdx
    -- дифф: сравниваем с отправленным кадром, шлём только изменения
    local sent = w.holoSent
    local calls = 0
    for _, idx in ipairs(newIdx) do
      if cur[idx] ~= sent[idx] then
        local x = (idx - 1) % HW + 1
        local y = math.floor(((idx - 1) % (HW * HH)) / HW) + 1
        local z = math.floor((idx - 1) / (HW * HH)) + 1
        holoSend(w, x, y, z, cur[idx])
        sent[idx] = cur[idx]
        calls = calls + 1
        if calls >= 400 then break end -- остаток - в следующий тик
      end
    end
    -- исчезнувшие воксели (были в прошлом кадре, пропали из нового)
    for _, idx in ipairs(oldIdx) do
      if cur[idx] == 0 and sent[idx] ~= 0 and sent[idx] ~= nil then
        local x = (idx - 1) % HW + 1
        local y = math.floor(((idx - 1) % (HW * HH)) / HW) + 1
        local z = math.floor((idx - 1) / (HW * HH)) + 1
        holoSend(w, x, y, z, 0)
        sent[idx] = 0
        calls = calls + 1
        if calls >= 600 then break end
      end
    end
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
    -- скан сущностей: раз в cfg.radarScan секунд (не каждый тик!)
    if w.radarProxy and now >= (w.nextScan or 0) then
      local iv = tonumber(NV.cfg.radarScan) or 2
      if iv < 0.5 then iv = 0.5 end
      w.nextScan = now + iv
      scanEntities(w)
    end
    -- рельеф: одна строка за тик (кэш карты в ОЗУ); очередь
    -- автоматически пополняется раз в GEO_REFRESH секунд - карта живая
    if w.geo and #w.geoQueue == 0 and now >= (w.nextGeoFill or 0) then
      w.nextGeoFill = now + GEO_REFRESH
      for zi = 0, w.GH - 1 do w.geoQueue[#w.geoQueue + 1] = zi end
    end
    if w.geo and #w.geoQueue > 0 and now >= (w.nextGeo or 0) then
      w.nextGeo = now + 0.15
      scanGeoRow(w, table.remove(w.geoQueue, 1))
    end
    -- голограмма: перестраиваем после новых данных
    if w.holo and w.holoOn then
      if w.holoNeed or now >= (w.nextHolo or 0) then
        w.nextHolo = now + 1.0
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
    if w.dirOK then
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

  -- первый скан сразу
  scanEntities(win)
  win.dirty = true
end

return radar
