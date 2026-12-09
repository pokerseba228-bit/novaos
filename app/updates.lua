-- NovaOS app: updates - центр обновлений (GUI)
-- Тулбар CHECK/INSTALL/FLOPPY (+REBOOT NOW после установки),
-- строка версий (локальная/сервер/статус), прогресс-бар с % и скоростью,
-- история последних скачанных файлов, лог.
-- ОТКАТ ТОЛЬКО ЧЕРЕЗ КОНСОЛЬ (update rollback) - кнопки в GUI нет.
-- Адрес сервера обновлений задаётся в Настройках (setup).
local updates = {
  title = "Updates",
  name = "updates",
  icon = "U",
  w = 100, h = 30,
}

-- Кнопки тулбара: единый источник геометрии для paint и onMouse
-- (раньше зоны клика задавались отдельно от отрисовки - съезжали).
local BTNS = {
  { id = "check",    label = " CHECK " },
  { id = "install",  label = " INSTALL " },
  { id = "floppy",   label = " FLOPPY " },
}
local REBOOT_LABEL = " REBOOT NOW " -- 12 колонок, правый край тулбара

function updates.init(win)
  win.lines = {}
  win.busy = false
  win.phase = nil      -- id выполняемого действия (подсветка кнопки)
  win.check = nil      -- последний результат checkRemote
  win.serverVer = nil  -- версия на сервере (последняя известная)
  win.recent = {}      -- история: последние 3 скачанных файла
  win.rebootReady = false
  win.statusText = NV.loc.t("upd.st.idle")
  win.statusColor = NV.theme.dimTx
  win.dl = { active = false, done = 0, total = 0,
    bytesTotal = 0, totalBytes = 0, speed = 0, startedAt = 0, current = 0 }
  win.seenCheck = nil  -- time последней показанной автопроверки

  local U = NV.utf8

  local function print(text, color)
    win.lines[#win.lines + 1] = { text = text, color = color }
    if #win.lines > 200 then table.remove(win.lines, 1) end
    win.dirty = true
  end

  local function setStatus(text, color)
    win.statusText = text
    win.statusColor = color or NV.theme.dimTx
    win.dirty = true
  end

  -- Геометрия тулбара (общая для paint и onMouse)
  local function btnLayout(w)
    local out, cx = {}, 2
    for _, b in ipairs(BTNS) do
      local lw = U.len(b.label)
      out[#out + 1] = { id = b.id, label = b.label, x = cx, w = lw }
      cx = cx + lw + 1
    end
    return out
  end

  -- Результат автопроверки при старте компьютера (в лог + в строку статуса)
  local function applyLastCheck(lc)
    if not lc then return end
    win.serverVer = lc.version
    if not lc.ok then
      print(NV.loc.t("upd.autostart",
        NV.loc.t("upd.st.error") .. " (" .. tostring(lc.err) .. ")"),
        NV.theme.err)
      setStatus(NV.loc.t("upd.st.error"), NV.theme.err)
    else
      -- GATE ПО ВЕРСИЯМ: "требует обновиться" только если версия сервера
      -- СТРОГО НОВЕЕ локальной. Совпадение версий при расхождении манифеста
      -- (чистая установка, старый установщик) - НЕ повод для установки.
      local cmp = NV.updater.versionCmp(lc.version, NV.updater.localVersion)
      if (lc.count or 0) == 0 or cmp < 0 then
        print(NV.loc.t("upd.autostart", NV.loc.t("upd.st.uptodate")),
          NV.theme.ok)
        setStatus(NV.loc.t("upd.st.uptodate"), NV.theme.ok)
        if lc.healed then
          print(NV.loc.t("upd.selfheal"), NV.theme.dimTx)
        end
      elseif cmp == 0 then
        print(NV.loc.t("upd.autostart",
          NV.loc.t("upd.samedrift", lc.version, lc.count)), NV.theme.dimTx)
        setStatus(NV.loc.t("upd.st.same"), NV.theme.dimTx)
      else
        print(NV.loc.t("upd.autostart",
          NV.loc.t("upd.st.available", lc.version)), NV.theme.warn)
        setStatus(NV.loc.t("upd.st.available", lc.version), NV.theme.warn)
        print(NV.loc.t("upd.recommend"), NV.theme.warn)
      end
    end
    win.dirty = true
  end

  -- автопроверка при запуске могла завершиться ДО открытия окна
  local lc0 = NV.updater.lastCheck
  if lc0 then
    win.seenCheck = lc0.time
    applyLastCheck(lc0)
  end

  local function doCheck()
    if win.busy then return end
    win.busy = true
    win.phase = "check"
    setStatus(NV.loc.t("upd.st.checking"))
    print(NV.loc.t("nets.pinging", NV.loc.t("upd.manifest")), NV.theme.dimTx)
    win.dirty = true
    local check, err = NV.updater.checkRemote()
    win.busy = false
    win.phase = nil
    if not check then
      print(NV.loc.t("upd.checkfail", tostring(err)), NV.theme.err)
      setStatus(NV.loc.t("upd.st.error"), NV.theme.err)
      NV.drv_snd.sfx("error")
      win.dirty = true
      return
    end
    win.check = check
    win.serverVer = check.version
    local n = #check.diff.added + #check.diff.changed
    local cmp = check.cmp or
      NV.updater.versionCmp(check.version, NV.updater.localVersion)
    if cmp < 0 then
      -- на сервере сборка старее локальной: обновление не требуется
      print(NV.loc.t("upd.older", check.version), NV.theme.dimTx)
      setStatus(NV.loc.t("upd.st.older"))
    elseif n == 0 then
      print(NV.loc.t("upd.uptodate", check.version), NV.theme.ok)
      setStatus(NV.loc.t("upd.st.uptodate"), NV.theme.ok)
      if check.healed then
        print(NV.loc.t("upd.selfheal"), NV.theme.dimTx)
      end
    elseif cmp == 0 then
      -- та же версия, файлы различаются: НЕ рекомендуем установку в GUI,
      -- переустановка - через консоль (update install force)
      print(NV.loc.t("upd.samedrift", check.version, n), NV.theme.dimTx)
      setStatus(NV.loc.t("upd.st.same"), NV.theme.dimTx)
      if check.healed then
        print(NV.loc.t("upd.selfheal"), NV.theme.dimTx)
      end
    else
      print(NV.loc.t("upd.available", check.version), NV.theme.warn)
      for _, p in ipairs(check.diff.added) do print("  + " .. p, NV.theme.ok) end
      for _, p in ipairs(check.diff.changed) do print("  ~ " .. p, NV.theme.warn) end
      for _, p in ipairs(check.diff.removed) do print("  - " .. p, NV.theme.dimTx) end
      setStatus(NV.loc.t("upd.st.available", check.version), NV.theme.warn)
      print(NV.loc.t("upd.recommend"), NV.theme.warn)
    end
    NV.drv_snd.sfx("notify")
    win.dirty = true
  end

  local function doInstall()
    if win.busy then return end
    win.busy = true
    win.phase = "install"
    win.dirty = true
    print(NV.loc.t("nets.pinging", NV.loc.t("upd.manifest")), NV.theme.dimTx)
    local check, err = NV.updater.checkRemote()
    if not check then
      win.busy = false
      win.phase = nil
      print(NV.loc.t("upd.checkfail", tostring(err)), NV.theme.err)
      setStatus(NV.loc.t("upd.st.error"), NV.theme.err)
      NV.drv_snd.sfx("error")
      win.dirty = true
      return
    end
    win.check = check
    win.serverVer = check.version
    local n = #check.diff.added + #check.diff.changed
    if n == 0 then
      win.busy = false
      win.phase = nil
      print(NV.loc.t("upd.uptodate", check.version), NV.theme.ok)
      setStatus(NV.loc.t("upd.st.uptodate"), NV.theme.ok)
      win.dirty = true
      return
    end
    if NV.updater.versionCmp(check.version, NV.updater.localVersion) < 0 then
      win.busy = false
      win.phase = nil
      print(NV.loc.t("upd.older", check.version), NV.theme.err)
      setStatus(NV.loc.t("upd.st.older"), NV.theme.err)
      win.dirty = true
      return
    end
    local dl = win.dl
    dl.active = true
    dl.done, dl.total = 0, n
    dl.bytesTotal, dl.totalBytes = 0, NV.updater.updateBytes(check)
    dl.speed, dl.startedAt, dl.current = 0, computer.uptime(), 0
    local baseBytes = 0
    local sizes = {}
    for _, f in ipairs(check.files) do sizes[f.path] = f.size or 0 end
    print(NV.loc.t("upd.downloading", n), NV.theme.dimTx)
    local ok, res = NV.updater.downloadRemote(check,
      function(ch) -- прогресс текущего файла: байты + скорость
        dl.current = ch.bytes or 0
        dl.bytesTotal = baseBytes + dl.current
        local dt = computer.uptime() - dl.startedAt
        if dt > 0.2 then dl.speed = dl.bytesTotal / dt end
        win.dirty = true
      end,
      function(i, totalCnt, path) -- файл скачан: история последних 3
        local sz = sizes[path] or dl.current or 0
        baseBytes = baseBytes + sz
        dl.bytesTotal = baseBytes
        dl.done = i
        win.recent[#win.recent + 1] = { path = path, size = sz }
        if #win.recent > 3 then table.remove(win.recent, 1) end
        print("  [" .. i .. "/" .. totalCnt .. "] " .. path, NV.theme.dimTx)
        win.dirty = true
      end)
    dl.active = false
    if not ok then
      win.busy = false
      win.phase = nil
      print(NV.loc.t("upd.checkfail", tostring(res)), NV.theme.err)
      setStatus(NV.loc.t("upd.st.error"), NV.theme.err)
      NV.drv_snd.sfx("error")
      win.dirty = true
      return
    end
    print(NV.loc.t("upd.applying", n), NV.theme.dimTx)
    local ok2, res2 = NV.updater.applyStage(check.files, check.diff.removed,
      check.version)
    win.busy = false
    win.phase = nil
    if ok2 then
      print(NV.loc.t("upd.applied", check.version), NV.theme.ok)
      print(NV.loc.t("upd.rebootmsg", check.version), NV.theme.warn)
      win.rebootReady = true -- появляется кнопка REBOOT NOW
      win.status = NV.loc.t("upd.rebootmsg", check.version)
      NV.drv_snd.sfx("ok")
    else
      print(NV.loc.t("upd.applyfail", tostring(res2)), NV.theme.err)
      setStatus(NV.loc.t("upd.st.error"), NV.theme.err)
      NV.drv_snd.sfx("error")
    end
    win.dirty = true
  end

  local function doFloppy()
    if win.busy then return end
    win.busy = true
    win.phase = "floppy"
    win.dirty = true
    print(NV.loc.t("upd.readfloppy"), NV.theme.dimTx)
    local entries, err = NV.updater.readFloppyPackages(function(i, n)
      print(NV.loc.t("upd.diskprogress", i, n), NV.theme.dimTx)
      win.dirty = true
    end)
    if not entries then
      win.busy = false
      win.phase = nil
      print(NV.loc.t("upd.checkfail", tostring(err)), NV.theme.err)
      setStatus(NV.loc.t("upd.st.error"), NV.theme.err)
      NV.drv_snd.sfx("error")
      win.dirty = true
      return
    end
    -- полоска прогресса по числу файлов пакета
    local totalCnt = 0
    for _ in pairs(entries) do totalCnt = totalCnt + 1 end
    local dl = win.dl
    dl.active = true
    dl.totalBytes, dl.bytesTotal = totalCnt, 0
    dl.total, dl.done, dl.speed = totalCnt, 0, 0
    local ok, res = NV.updater.applyEntries(entries, function(c)
      dl.done, dl.bytesTotal = c, c
      win.dirty = true
    end)
    dl.active = false
    win.busy = false
    win.phase = nil
    if ok then
      print(NV.loc.t("upd.applied", tostring(res)), NV.theme.ok)
      print(NV.loc.t("upd.rebootmsg", NV.updater.localVersion), NV.theme.warn)
      win.rebootReady = true
      win.status = NV.loc.t("upd.rebootmsg", NV.updater.localVersion)
      NV.drv_snd.sfx("ok")
    else
      print(NV.loc.t("upd.applyfail", tostring(res)), NV.theme.err)
      setStatus(NV.loc.t("upd.st.error"), NV.theme.err)
      NV.drv_snd.sfx("error")
    end
    win.dirty = true
  end

  win.onMouse = function(w, typ, x, y)
    if typ ~= "touch" then return end
    if y ~= 1 then return end
    -- REBOOT NOW: правый край тулбара, только после установки
    if w.rebootReady and x >= w.w - U.len(REBOOT_LABEL) - 1
      and x < w.w - 1 then
      NV.drv_snd.sfx("click")
      computer.shutdown(true) -- перезагрузка
      return
    end
    for _, b in ipairs(btnLayout(w)) do
      if x >= b.x and x < b.x + b.w then
        NV.drv_snd.sfx("click")
        if b.id == "check" then doCheck()
        elseif b.id == "install" then doInstall()
        elseif b.id == "floppy" then doFloppy() end
        return
      end
    end
  end

  win.onTick = function(w)
    -- автопроверка при старте завершилась ПОСЛЕ открытия окна
    local lc = NV.updater.lastCheck
    if lc and lc.time ~= w.seenCheck then
      w.seenCheck = lc.time
      applyLastCheck(lc)
    end
    -- скорость обновляется в onProgress (процесс занят загрузкой)
  end

  win.paint = function(w, cv)
    local T2, U2 = NV.theme, NV.utf8
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, T2.content)
    -- тулбар
    for _, b in ipairs(btnLayout(w)) do
      local active = w.phase == b.id
      cv:put(b.x, 1, b.label,
        active and T2.titleActT or T2.btnTx,
        active and T2.titleAct or T2.btn)
    end
    if w.rebootReady then
      cv:put(w.w - U2.len(REBOOT_LABEL) - 1, 1, REBOOT_LABEL,
        T2.titleActT, T2.ok)
    end
    -- строка 2: локальная версия | сервер | статус
    local cx = 2
    local function seg(text, color)
      text = U2.sub(text, 1, math.max(0, w.w - 3 - (cx - 2)))
      cv:put(cx, 2, text, color, T2.content)
      cx = cx + U2.len(text) + 2
    end
    seg(NV.loc.t("upd.version", NV.updater.localVersion), T2.accent)
    seg(NV.loc.t("upd.server", w.serverVer or "-"), T2.info)
    seg(NV.loc.t("upd.status", w.statusText or "?"), w.statusColor)
    -- строка 3: прогресс-бар при загрузке, подсказка - в простое
    local dl = w.dl
    if dl.active then
      local bw = math.max(10, w.w - 26)
      local frac = dl.totalBytes > 0
        and math.min(1, dl.bytesTotal / dl.totalBytes) or 0
      local filled = math.floor(frac * bw + 0.5)
      cv:put(2, 3, ("="):rep(filled), T2.accent, T2.inputBg)
      if filled < bw then
        cv:put(2 + filled, 3, ("."):rep(bw - filled), T2.dimTx, T2.inputBg)
      end
      local pct = math.floor(frac * 100 + 0.5)
      cv:put(bw + 4, 3, string.format("%3d%% %6.1fK/s %d/%d",
        pct, dl.speed or 0, dl.done or 0, dl.total or 0),
        T2.contentTx, T2.content)
    else
      cv:put(2, 3, U2.sub(NV.loc.t("upd.hint"), 1, w.w - 3),
        T2.dimTx, T2.content)
    end
    -- строки 4-7: история последних скачанных файлов (до 3)
    cv:put(2, 4, NV.loc.t("upd.recent"), T2.dimTx, T2.content)
    local start = math.max(1, #w.recent - 2)
    for idx = start, #w.recent do
      local r = w.recent[idx]
      local row = 5 + (idx - start)
      local szs = (r.size or 0) >= 1024
        and string.format("%.1fK", (r.size or 0) / 1024)
        or tostring(r.size or 0) .. "B"
      cv:put(2, row, U2.sub(" " .. r.path, 1, w.w - 10),
        T2.contentTx, T2.inputBg)
      cv:put(w.w - 8, row, string.format("%7s", szs), T2.dimTx, T2.inputBg)
    end
    -- строки 8..h-1: лог
    local logTop = 8
    local viewH = math.max(0, (w.h - 1) - logTop + 1)
    local total = #w.lines
    for i = 0, viewH - 1 do
      local li = total - viewH + 1 + i
      if li >= 1 then
        local l = w.lines[li]
        cv:put(2, logTop + i, U2.sub(l.text, 1, w.w - 3),
          l.color or T2.contentTx, T2.inputBg)
      end
    end
  end

  win.dirty = true
end

return updates
