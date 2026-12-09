-- cmd: update - центр обновлений NovaOS (CLI)
-- update              - проверка + установка с HTTP (только если удалённая версия НОВЕЕ)
-- update check        - только проверка
-- update install force- принудительная переустановка при той же версии
-- update floppy       - установка с дискет update-N.pkg
-- update rollback     - откат к предыдущей версии
-- update url <url>    - задать адрес сервера обновлений
--
-- РЕГРЕССИЯ "update качает тот же билд": установка выполняется только если
-- удалённая версия СТРОГО НОВЕЕ локальной (semver) или указан force.
return function(sh, args, io)
  local upd = NV.updater
  local cmd = args[1]
  local force = (args[2] == "force") or (cmd == "force")
  if cmd == "force" then cmd = "install" end
  local function header()
    io.print(NV.loc.t("upd.header", upd.localVersion), NV.theme.accent)
  end
  if cmd == "url" then
    if args[2] then
      upd.cfg.url = args[2]
      upd.saveCfg()
      io.print(NV.loc.t("upd.urlset", args[2]), NV.theme.ok)
      return 0
    end
    io.print(NV.loc.t("upd.currenturl", upd.cfg.url or "-"))
    return 0
  elseif cmd == "check" then
    header()
    local check, err = upd.checkRemote()
    if not check then
      io.print(NV.loc.t("upd.checkfail", tostring(err)), NV.theme.err) return 1
    end
    local n = #check.diff.added + #check.diff.changed
    local cmp = check.cmp or upd.versionCmp(check.version, upd.localVersion)
    if cmp < 0 then
      io.print(NV.loc.t("upd.older", check.version), NV.theme.dimTx)
    elseif n == 0 then
      io.print(NV.loc.t("upd.uptodate", check.version), NV.theme.ok)
      if check.healed then
        io.print(NV.loc.t("upd.selfheal"), NV.theme.dimTx)
      end
    elseif cmp == 0 then
      -- та же версия: расхождение манифеста не повод для переустановки,
      -- но система сама восстановила манифест по файлам на диске
      io.print(NV.loc.t("upd.samedrift", check.version, n), NV.theme.dimTx)
      if check.healed then
        io.print(NV.loc.t("upd.selfheal"), NV.theme.dimTx)
      end
    else
      io.print(NV.loc.t("upd.available", check.version))
      for _, p in ipairs(check.diff.added) do
        io.print("  + " .. p, NV.theme.ok)
      end
      for _, p in ipairs(check.diff.changed) do
        io.print("  ~ " .. p, NV.theme.warn)
      end
      for _, p in ipairs(check.diff.removed) do
        io.print("  - " .. p, NV.theme.dimTx)
      end
      io.print(NV.loc.t("upd.recommend"), NV.theme.warn)
    end
    return 0
  elseif cmd == "floppy" then
    header()
    io.print(NV.loc.t("upd.readfloppy"))
    local entries, err = upd.readFloppyPackages(function(i, n)
      io.print(NV.loc.t("upd.diskprogress", i, n))
    end)
    if not entries then
      io.print(NV.loc.t("upd.checkfail", tostring(err)), NV.theme.err) return 1
    end
    local ok, res = upd.applyEntries(entries, function(cnt)
      io.print("\r" .. NV.loc.t("upd.applying", cnt))
    end)
    if ok then
      io.print(NV.loc.t("upd.applied", res), NV.theme.ok)
      io.print(NV.loc.t("upd.restart"), NV.theme.dimTx)
      return 0
    end
    io.print(NV.loc.t("upd.applyfail", tostring(res)), NV.theme.err) return 1
  elseif cmd == "rollback" then
    header()
    local ok, res = upd.rollback()
    if ok then
      io.print(NV.loc.t("upd.rolledback", tostring(res)), NV.theme.ok)
      return 0
    end
    io.print(NV.loc.t("upd.checkfail", tostring(res)), NV.theme.err) return 1
  elseif cmd == nil or cmd == "install" then
    header()
    local check, err = upd.checkRemote()
    if not check then
      io.print(NV.loc.t("upd.checkfail", tostring(err)), NV.theme.err) return 1
    end
    local n = #check.diff.added + #check.diff.changed
    local cmp = check.cmp or upd.versionCmp(check.version, upd.localVersion)
    if n == 0 then
      io.print(NV.loc.t("upd.uptodate", check.version), NV.theme.ok)
      if check.healed then
        io.print(NV.loc.t("upd.selfheal"), NV.theme.dimTx)
      end
      return 0
    end
    if cmp < 0 then
      io.print(NV.loc.t("upd.older", check.version), NV.theme.err) return 1
    end
    if cmp == 0 and not force then
      -- та же версия: контент мог измениться, но без force не качаем
      io.print(NV.loc.t("upd.samebuild", check.version), NV.theme.warn)
      return 0
    end
    io.print(NV.loc.t("upd.available", check.version))
    io.print(NV.loc.t("upd.downloading", n))
    local ok2, res2 = upd.downloadRemote(check, function(ch)
      io.print("\r" .. NV.loc.t("wget.progress", math.floor(ch.bytes / 1024)))
    end)
    io.print("")
    if not ok2 then
      io.print(NV.loc.t("upd.checkfail", tostring(res2)), NV.theme.err)
      io.print(NV.loc.t("upd.cachetip"), NV.theme.dimTx) return 1
    end
    -- applyStage защищён pcall: раньше любая ошибка применения оставляла
    -- локальный манифест несохранённым, и каждый update заново качал
    -- весь тот же билд
    local ok3, res3 = pcall(upd.applyStage, check.files, check.diff.removed,
      check.version,
      function(cnt) io.print("\r" .. NV.loc.t("upd.applying", cnt)) end)
    io.print("")
    if ok3 then
      io.print(NV.loc.t("upd.applied", check.version), NV.theme.ok)
      io.print(NV.loc.t("upd.restart"), NV.theme.dimTx)
      return 0
    end
    io.print(NV.loc.t("upd.applyfail", tostring(res3)), NV.theme.err) return 1
  else
    io.print(NV.loc.t("usage",
      "update [check|install [force]|floppy|rollback|url <url>]"), NV.theme.dimTx)
    return 1
  end
end
