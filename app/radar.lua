-- NovaOS app: radar - радар Computronics + сигнализация
local radar = {
  title = "Radar",
  name = "radar",
  icon = "R",
  w = 90, h = 30,
}

function radar.init(win)
  local U, T, UI = NV.utf8, NV.theme, NV.ui
  win.radarProxy = nil
  for a in component.list("radar") do
    win.radarProxy = component.proxy(a)
  end
  win.entities = {}
  win.range = 32
  win.alarmOn = false
  win.alarmActive = false
  win.scanning = false
  win.log = UI.newList{}
  win.whitelist = {}
  win.flash = 0

  -- конфиг: белый список игроков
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

  local function log(text, color)
    win.log.items[#win.log.items + 1] =
      os.date("%H:%M:%S") .. " " .. text
    if #win.log.items > 100 then table.remove(win.log.items, 1) end
    win.log.selected = #win.log.items
    win.dirty = true
  end

  if not win.radarProxy then
    win.message = NV.loc.t("radar.nodevice")
    log(NV.loc.t("radar.nodevice"), NV.theme.err)
  end

  local function sirenStop()
    win.alarmActive = false
    NV.drv_snd.stopAll()
    NV.drv_snd.setTotalVolume(NV.cfg.volume or 1)
  end

  local function sirenStart()
    if win.alarmActive then return end
    win.alarmActive = true
    -- сирена: цикл через таймер движка звука
    local function sirenTick()
      if not win.alarmActive then return end
      NV.drv_snd.playSeq({
        { f = 640, w = "sawtooth", d = 400, v = 0.7 },
        { f = 880, w = "sawtooth", d = 400, v = 0.7 },
      }, { channel = 2, volume = 0.7 })
      NV.kern.every(1, function()
        if not win.alarmActive then return end
      end)
    end
    -- просто запускаем повторяющуюся сирену через таймер приложения
    win.sirenTimer = NV.kern.every(1.0, function()
      if win.alarmActive then
        NV.drv_snd.playSeq({
          { f = 640, w = "sawtooth", d = 400, v = 0.7 },
          { f = 880, w = "sawtooth", d = 400, v = 0.7 },
        }, { channel = 2, volume = 0.7 })
      end
    end)
    sirenTick()
    log(NV.loc.t("radar.alarmlog"), NV.theme.err)
  end

  local function scan()
    if not win.radarProxy or win.scanning then return end
    win.scanning = true
    local ok, res = pcall(win.radarProxy.getEntities, win.range)
    win.scanning = false
    if not ok or type(res) ~= "table" then
      win.message = NV.loc.t("radar.nopower")
      win.dirty = true
      return
    end
    win.entities = res
    -- сигнализация: игрок не из белого списка
    local intruder = nil
    for _, e in ipairs(res) do
      local name = tostring(e.name or e)
      local isPlayer = (e.distance ~= nil) and
        (type(e) == "table" and e.isPlayer or name:match("[Pp]layer") or false)
      -- OCRadar возвращает общий список; проверяем всех, кроме белого списка
      local white = false
      for _, wl in ipairs(win.whitelist) do
        if name:lower():find(wl:lower(), 1, true) then white = true end
      end
      if not white then intruder = name end
    end
    if win.alarmOn and intruder then
      if not win.alarmActive then sirenStart() end
      win.flash = 2
    elseif win.alarmActive then
      sirenStop()
    end
    win.dirty = true
  end

  win.onTick = function(w)
    scan()
    if w.flash > 0 then w.flash = w.flash - 1; w.dirty = true end
  end

  win.onMouse = function(w, typ, x, y)
    if typ ~= "touch" then return end
    if y == 1 then
      if x >= 2 and x <= 9 then scan(); NV.drv_snd.sfx("click") end
      if x >= 12 and x <= 21 then
        win.alarmOn = not win.alarmOn
        if not win.alarmOn then sirenStop() end
        NV.drv_snd.sfx("click")
        log(win.alarmOn and NV.loc.t("radar.armed") or NV.loc.t("radar.disarmed"),
          win.alarmOn and NV.theme.warn or NV.theme.dimTx)
        w.dirty = true
      end
      if x >= 24 and x <= 33 then
        -- + к белому списку: добавляем выделенную сущность
        local item = w.log.items[w.log.selected]
        if item then
          local name = item:match("%d%d:%d%d:%d%d (.+)$") or ""
          if #name > 0 then
            win.whitelist[#win.whitelist + 1] = name
            saveCfg()
            log(NV.loc.t("radar.wladd", name), NV.theme.ok)
          end
        end
      end
      if x >= 36 and x <= 45 then
        if #win.whitelist > 0 then
          table.remove(win.whitelist)
          saveCfg()
          log(NV.loc.t("radar.wlrm"), NV.theme.dimTx)
          w.dirty = true
        end
      end
      return
    end
    if y == 3 and x >= 24 and x <= 28 then
      if x <= 26 then win.range = math.max(8, win.range - 8)
      else win.range = math.min(64, win.range + 8) end
      w.dirty = true
    end
    UI.listMouse(w.log, typ, x, y, 0)
  end

  win.paint = function(w, cv)
    local T2, U2 = NV.theme, NV.utf8
    local bg = (w.flash > 0 and w.alarmActive) and 0x5a1410 or T2.content
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, bg)
    -- тулбар
    cv:put(2, 1, " SCAN ", T2.btnTx, T2.btn)
    if w.alarmOn then
      cv:put(12, 1, " ALARM:ON ", T2.titleActT, w.alarmActive and 0xc03020 or T2.warn)
    else
      cv:put(12, 1, " ALARM:OFF ", T2.btnTx, T2.btn)
    end
    cv:put(24, 1, " +WL ", T2.btnTx, T2.btn)
    cv:put(36, 1, " -WL ", T2.btnTx, T2.btn)
    -- радиус
    cv:put(24, 3, "-", T2.accent, bg)
    cv:put(25, 3, U2.sub(string.format("R:%d", w.range), 1, 4), T2.contentTx, bg)
    cv:put(27, 3, "+", T2.accent, bg)
    if w.message then
      cv:put(30, 3, U2.sub(w.message, 1, w.w - 30), T2.err, bg)
    end
    -- список сущностей
    local y = 5
    if #w.entities == 0 then
      cv:put(2, y, NV.loc.t("radar.clear"), T2.dimTx, bg)
      y = y + 1
    else
      for i, e in ipairs(w.entities) do
        if y < w.h - 10 then
          local name = tostring(type(e) == "table" and (e.name or "?") or e)
          local d = type(e) == "table" and e.distance and
            string.format("%.1f", e.distance) or "-"
          local white = false
          for _, wl in ipairs(w.whitelist) do
            if name:lower():find(wl:lower(), 1, true) then white = true end
          end
          cv:put(2, y, U2.sub(string.format(" %-20s %6s m %s", name, d,
            white and "[wl]" or ""), 1, w.w - 3),
            white and T2.dimTx or T2.warn, bg)
          y = y + 1
        end
      end
    end
    -- журнал
    cv:put(2, w.h - 10, U2.sub(NV.loc.t("radar.wl") .. ": " ..
      table.concat(w.whitelist, ", "), 1, w.w - 3), T2.ok, bg)
    UI.listDraw(w.log, cv, 2, w.h - 9, w.w - 4, 7)
    if w.log.zone then
      w.log.zone = { x = 2, y = w.h - 9, w = w.w - 4, h = 7 }
    end
    cv:put(1, w.h - 1, U2.sub(win.alarmActive and
      NV.loc.t("radar.intruder") or
      NV.loc.t("radar.status", #w.entities), 1, w.w), T2.dimTx, T2.panel)
  end

  scan()
  win.dirty = true
end

return radar
