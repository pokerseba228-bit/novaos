-- NovaOS app: updates - центр обновлений (GUI): HTTP + дискеты + откат
local updates = {
  title = "Updates",
  name = "updates",
  icon = "U",
  w = 100, h = 30,
}

function updates.init(win)
  local U, T, UI = NV.utf8, NV.theme, NV.ui
  win.lines = {}
  win.urlIn = UI.newInput{ value = NV.updater.cfg.url or "" }
  win.busy = false

  local function print(text, color)
    win.lines[#win.lines + 1] = { text = text, color = color }
    if #win.lines > 200 then table.remove(win.lines, 1) end
    win.dirty = true
  end

  print(NV.loc.t("upd.header", NV.updater.localVersion), NV.theme.accent)
  print(NV.loc.t("upd.currenturl", NV.updater.cfg.url or "-"), NV.theme.dimTx)

  local function doCheck()
    win.busy = true
    print(NV.loc.t("nets.pinging", NV.loc.t("upd.manifest")), NV.theme.dimTx)
    local check, err = NV.updater.checkRemote()
    win.busy = false
    if not check then
      print(NV.loc.t("upd.checkfail", tostring(err)), NV.theme.err)
      NV.drv_snd.sfx("error")
      return
    end
    local n = #check.diff.added + #check.diff.changed
    if n == 0 then
      print(NV.loc.t("upd.uptodate", check.version), NV.theme.ok)
    else
      print(NV.loc.t("upd.available", check.version), NV.theme.warn)
      for _, p in ipairs(check.diff.added) do print("  + " .. p, NV.theme.ok) end
      for _, p in ipairs(check.diff.changed) do print("  ~ " .. p, NV.theme.warn) end
      for _, p in ipairs(check.diff.removed) do print("  - " .. p, NV.theme.dimTx) end
    end
    NV.drv_snd.sfx("notify")
  end

  local function doInstall()
    if win.busy then return end
    win.busy = true
    local check, err = NV.updater.checkRemote()
    if not check then
      win.busy = false
      print(NV.loc.t("upd.checkfail", tostring(err)), NV.theme.err)
      return
    end
    local n = #check.diff.added + #check.diff.changed
    if n == 0 then
      print(NV.loc.t("upd.uptodate", check.version), NV.theme.ok)
      win.busy = false
      return
    end
    print(NV.loc.t("upd.downloading", n), NV.theme.dimTx)
    local ok, res = NV.updater.downloadRemote(check, nil, function(i, total, path)
      print("  [" .. i .. "/" .. total .. "] " .. path, NV.theme.dimTx)
      win.dirty = true
    end)
    if not ok then
      print(NV.loc.t("upd.checkfail", tostring(res)), NV.theme.err)
      win.busy = false
      NV.drv_snd.sfx("error")
      return
    end
    print(NV.loc.t("upd.applying", n), NV.theme.dimTx)
    local ok2, res2 = NV.updater.applyStage(check.files, check.diff.removed,
      check.version)
    win.busy = false
    if ok2 then
      print(NV.loc.t("upd.applied", check.version), NV.theme.ok)
      print(NV.loc.t("upd.restart"), NV.theme.warn)
      NV.drv_snd.sfx("ok")
    else
      print(NV.loc.t("upd.applyfail", tostring(res2)), NV.theme.err)
      NV.drv_snd.sfx("error")
    end
  end

  local function doFloppy()
    print(NV.loc.t("upd.readfloppy"), NV.theme.dimTx)
    local entries, err = NV.updater.readFloppyPackages(function(i, n)
      print(NV.loc.t("upd.diskprogress", i, n), NV.theme.dimTx)
    end)
    if not entries then
      print(NV.loc.t("upd.checkfail", tostring(err)), NV.theme.err)
      NV.drv_snd.sfx("error")
      return
    end
    local ok, res = NV.updater.applyEntries(entries)
    if ok then
      print(NV.loc.t("upd.applied", tostring(res)), NV.theme.ok)
      print(NV.loc.t("upd.restart"), NV.theme.warn)
      NV.drv_snd.sfx("ok")
    else
      print(NV.loc.t("upd.applyfail", tostring(res)), NV.theme.err)
      NV.drv_snd.sfx("error")
    end
  end

  local function doRollback()
    local ok, res = NV.updater.rollback()
    if ok then
      print(NV.loc.t("upd.rolledback", tostring(res)), NV.theme.ok)
      NV.drv_snd.sfx("ok")
    else
      print(NV.loc.t("upd.checkfail", tostring(res)), NV.theme.err)
      NV.drv_snd.sfx("error")
    end
  end

  local function doSaveUrl()
    NV.updater.cfg.url = win.urlIn.value
    NV.cfg.url = win.urlIn.value
    NV.updater.saveCfg()
    NV.vfs.writeAll("/etc/nova/nova.cfg", NV.ser.save(NV.cfg))
    print(NV.loc.t("upd.urlset", win.urlIn.value), NV.theme.ok)
    win.dirty = true
  end

  win.onMouse = function(w, typ, x, y)
    if typ ~= "touch" then return end
    if y == 1 then
      if x >= 2 and x <= 9 then doCheck()
      elseif x >= 12 and x <= 21 then doInstall()
      elseif x >= 24 and x <= 31 then doFloppy()
      elseif x >= 34 and x <= 45 then doRollback()
      end
      return
    end
    if y == 3 and x >= 5 and x < 66 then win.dirty = true end
    if y == 3 and x >= 68 and x <= 76 then doSaveUrl() end
  end

  win.onKey = function(w, char, code, name)
    UI.inputKey(win.urlIn, char, code, name)
    if name == "enter" then doSaveUrl() end
    win.dirty = true
  end

  win.paint = function(w, cv)
    local T2, U2 = NV.theme, NV.utf8
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, T2.content)
    cv:put(2, 1, " CHECK ", T2.btnTx, T2.btn)
    cv:put(12, 1, " INSTALL ", T2.titleActT, T2.titleAct)
    cv:put(24, 1, " FLOPPY ", T2.btnTx, T2.btn)
    cv:put(34, 1, " ROLLBACK ", T2.btnTx, T2.btn)
    cv:put(2, 3, "URL:", T2.dimTx, T2.content)
    UI.inputDraw(w.urlIn, cv, 6, 3, false, 60)
    UI.button(cv, 68, 3, 9, NV.loc.t("st.save"), {})
    if w.urlIn.zone then w.urlIn.zone = { x = 6, y = 3, w = 60, h = 1 } end
    local viewH = w.h - 6
    local total = #w.lines
    for i = 0, viewH - 1 do
      local li = total - viewH + 1 + i
      if li >= 1 then
        local l = w.lines[li]
        cv:put(2, 5 + i, U2.sub(l.text, 1, w.w - 3), l.color or T2.contentTx, T2.inputBg)
      end
    end
    if w.busy then
      cv:put(w.w - 6, 1, " ... ", T2.accent, T2.inputBg)
    end
  end

  win.dirty = true
end

return updates
