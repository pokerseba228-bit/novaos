-- NovaOS lib: diag - сборщик диагностики системы.
-- Используется командой diag (cmd/diag.lua) и автофинализацией при
-- загрузке (init.lua). Принципы:
--   1. Диагностика НЕ ИМЕЕТ ПРАВА ронять ОС: каждый шаг в pcall.
--   2. Отчёт - обычный текст /var/diag_report.txt (легко прислать
--      разработчику скриншотом или файлом: cat /var/diag_report.txt).
--   3. Три фазы отчёта:
--      PHASE 1 - состояние системы в момент запуска diag (пишет cmd);
--      PHASE 2 - лог загрузки от подачи питания (пишет init.lua, только
--                если стоит флаг /var/diag.flag);
--      PHASE 3 - состояние свежезагруженной системы + бенчмарки
--                (автофинализация init.lua, флаг после этого снимается).
local diag = {
  reportPath = "/var/diag_report.txt",
  flagPath = "/var/diag.flag",
}

local function add(out, s) out[#out + 1] = tostring(s) end

local function fmtKB(n)
  return tostring(math.floor((n or 0) / 1024)) .. "KB"
end

local function pct(a, b)
  if not b or b <= 0 then return 0 end
  return math.floor(a * 100 / b)
end

local function s3(dt)
  return string.format("%.3f", math.max(dt or 0, 0))
end

-- ---------- флаг диагностики (переживает перезагрузку) ----------
function diag.flagOn()
  local ok, res = pcall(NV.vfs.exists, diag.flagPath)
  return ok and res or false
end

function diag.flagSet()
  pcall(NV.vfs.mkdir, "/var")
  pcall(NV.vfs.writeAll, diag.flagPath, "1")
end

function diag.flagClear()
  pcall(NV.vfs.remove, diag.flagPath)
end

-- ---------- секции отчёта ----------
local function sectionMem(out)
  local tm = computer.totalMemory()
  local fm = computer.freeMemory()
  local heap = "?"
  pcall(function() heap = tostring(math.floor(collectgarbage("count"))) .. "KB" end)
  add(out, "[MEM] свободно=" .. fmtKB(fm) .. " всего=" .. fmtKB(tm) ..
    " (" .. pct(fm, tm) .. "%) luaHeap=" .. heap)
end

local function sectionVer(out)
  local ver = "?"
  pcall(function()
    ver = (NV.vfs.readAll("/etc/nova/version") or "?"):gsub("%s+", "")
  end)
  add(out, "[VER] NV.version=" .. tostring(NV.version) ..
    " /etc/nova/version=" .. tostring(ver) ..
    " uptime=" .. string.format("%.1f", computer.uptime()) .. "s")
  pcall(function()
    local cur = computer.getArchitecture()
    local names = {}
    for _, a in ipairs(computer.getArchitectures()) do
      names[#names + 1] = tostring(a)
    end
    add(out, "[ARCH] cpu=" .. tostring(cur) .. " доступно=" ..
      table.concat(names, ","))
  end)
end

local function sectionCfg(out)
  local c = NV.cfg or {}
  local nick = "?"
  pcall(function() nick = tostring(NV.shell.env.NICK) end)
  add(out, string.format(
    "[CFG] lang=%s theme=%s fps=%s res=%sx%s radarScan=%s nodatacard=%s nick=%s",
    tostring(c.lang), tostring(c.theme), tostring(c.fps),
    tostring(c.resW), tostring(c.resH), tostring(c.radarScan),
    tostring(c.nodatacard), nick))
end

local function sectionComponents(out)
  local list = {}
  pcall(function()
    for a, t in component.list() do
      list[#list + 1] = { a = a, t = t }
    end
  end)
  table.sort(list, function(x, y)
    if x.t == y.t then return x.a < y.a end
    return x.t < y.t
  end)
  add(out, "[COMP] всего=" .. #list)
  for _, c in ipairs(list) do
    add(out, "  " .. c.t .. " " .. c.a)
  end
end

local function sectionGpu(out)
  local dg = NV.drv_gpu
  if not dg or not dg.main then
    add(out, "[GPU] ГЛАВНЫЙ ДИСПЛЕЙ ОТСУТСТВУЕТ")
    return
  end
  local d = dg.main
  local mw, mh, dep, mdep = -1, -1, -1, -1
  pcall(function() mw, mh = d.gpu.maxResolution() end)
  pcall(function() dep = d.gpu.getDepth() end)
  pcall(function() mdep = d.gpu.maxDepth() end)
  add(out, string.format("[GPU] дисплеев=%d main=%s", #dg.displays,
    tostring(d.addr)))
  add(out, string.format("  res=%dx%d max=%sx%s depth=%s/%s bind=%s",
    d.w or 0, d.h or 0, tostring(mw), tostring(mh),
    tostring(dep), tostring(mdep), tostring(d.screen)))
  if dg.panel then
    add(out, string.format("  panel=%dx%d %s", dg.panel.w or 0,
      dg.panel.h or 0, tostring(dg.panel.addr)))
  end
end

local function sectionFs(out)
  add(out, "[FS] монтирования:")
  pcall(function()
    for _, m in ipairs(NV.vfs.mounts) do
      local sp = NV.vfs.space(m.mount)
      if sp then
        add(out, string.format("  %-7s %-10s %6dK/%6dK %s %s",
          m.mount, sp.label, math.floor((sp.used or 0) / 1024),
          math.floor((sp.total or 0) / 1024),
          sp.ro and "[ro]" or "[rw]", tostring(m.addr)))
      end
    end
  end)
end

local function sectionData(out)
  local dd = NV.data
  if dd and dd.dev then
    add(out, string.format(
      "[DATA] карта данных addr=%s tier-маска=%d hash=%s deflate=%s",
      tostring(dd.addr), dd.tier or 0,
      tostring(dd.has and dd.has() or false),
      tostring(dd.hasDeflate and dd.hasDeflate() or false)))
  else
    add(out, "[DATA] карты данных НЕТ (nodatacard=" ..
      tostring(NV.cfg and NV.cfg.nodatacard or false) .. ")")
  end
end

local function sectionSwap(out)
  local st = {}
  pcall(function() st = NV.swap.stats() end)
  add(out, string.format(
    "[SWAP] файлов=%d байт=%d hit/miss=%d/%d put/evict=%d/%d",
    st.items or 0, st.bytes or 0, st.hits or 0, st.misses or 0,
    st.puts or 0, st.evicts or 0))
end

local function sectionNet(out)
  local inet = "?"
  pcall(function() inet = component.list("internet")() or "нет" end)
  local url = ""
  pcall(function()
    url = tostring(NV.updater and NV.updater.cfg and NV.updater.cfg.url or "")
  end)
  add(out, "[NET] internet=" .. tostring(inet) .. " url=" .. url)
end

local function sectionProc(out)
  local procs = {}
  pcall(function() procs = NV.kern.list() end)
  local alive = 0
  for _, p in ipairs(procs) do
    if p.status ~= "dead" then alive = alive + 1 end
  end
  local timers = 0
  pcall(function() timers = #NV.kern.timers end)
  add(out, string.format("[PROC] процессов=%d таймеров=%d", alive, timers))
  for _, p in ipairs(procs) do
    add(out, string.format("  pid=%-3d %-18s %-6s %s%s", p.pid,
      tostring(p.name), tostring(p.status), tostring(p.kind),
      p.error and ("  ERR: " .. tostring(p.error):gsub("\n", " ")) or ""))
  end
end

local function sectionWm(out)
  local n = 0
  pcall(function()
    for _ in ipairs(NV.wm.windows) do n = n + 1 end
  end)
  local pf, dr, urgent = "?", "?", "?"
  pcall(function() pf = tostring(NV.wm.pendingFlush) end)
  pcall(function() dr = tostring(NV.wm.iconDrag ~= nil) end)
  pcall(function() urgent = tostring(NV.wm.urgentFrame) end)
  add(out, string.format("[WM] окон=%d pendingFlush=%s urgentFrame=%s iconDrag=%s",
    n, pf, urgent, dr))
end

local function sectionLogs(out)
  local logs = {
    { "/var/log/kernel.log", 12 },
    { "/var/log/integrity.log", 6 },
  }
  for _, lg in ipairs(logs) do
    local lines = {}
    pcall(function()
      local data = NV.vfs.readAll(lg[1])
      if data then
        for line in (data .. "\n"):gmatch("([^\r\n]*)\r?\n") do
          lines[#lines + 1] = line
        end
      end
    end)
    add(out, "[LOG " .. lg[1] .. "] строк=" .. #lines .. ", хвост:")
    for i = math.max(1, #lines - lg[2] + 1), #lines do
      add(out, "  " .. lines[i])
    end
    if #lines == 0 then add(out, "  (пусто)") end
  end
end

-- ---------- сбор состояния системы ----------
function diag.collect(out)
  sectionMem(out)
  sectionVer(out)
  sectionCfg(out)
  sectionComponents(out)
  sectionGpu(out)
  sectionFs(out)
  sectionData(out)
  sectionSwap(out)
  sectionNet(out)
  sectionProc(out)
  sectionWm(out)
  sectionLogs(out)
end

-- ---------- бенчмарки ----------
function diag.bench(out)
  local up = computer.uptime

  -- 1. ЦПУ: целочисленный цикл
  pcall(function()
    local t0 = up()
    local acc = 0
    for i = 1, 200000 do acc = acc + i % 7 end
    local dt = math.max(up() - t0, 0.001)
    add(out, string.format("bench cpu_int: 200000 итер за %ss = %.0f ops/s (chk=%d)",
      s3(dt), 200000 / dt, acc % 100))
  end)

  -- 2. Строки: конкатенация + длина
  pcall(function()
    local t0 = up()
    local parts = {}
    for i = 1, 2000 do parts[#parts + 1] = tostring(i % 97) end
    local s = table.concat(parts, ",")
    local dt = math.max(up() - t0, 0.001)
    add(out, string.format("bench string: 2000 конкат (итог %d байт) за %ss",
      #s, s3(dt)))
  end)

  -- 3. ОЗУ: аллокация таблицы (реальная скорость роста кучи)
  pcall(function()
    local t0 = up()
    local free0 = computer.freeMemory()
    local t = {}
    for i = 1, 20000 do t[i] = i * 3 end
    local alloc = free0 - computer.freeMemory()
    local dt = math.max(up() - t0, 0.001)
    add(out, string.format(
      "bench mem: 20000 записей за %ss, занято %dKB, свободно=%s",
      s3(dt), math.floor(alloc / 1024), fmtKB(computer.freeMemory())))
    t = nil
  end)

  -- 4. GPU: fill + set (цена вывода для diff-рендера)
  pcall(function()
    local d = NV.drv_gpu and NV.drv_gpu.main
    if not d then add(out, "bench gpu: дисплея нет") return end
    local g = d.gpu
    local t0 = up()
    for i = 1, 16 do
      g.setBackground(0x101317) g.setForeground(0xd8dde3)
      g.fill(2, 2, math.max(4, (d.w or 80) - 4), 1, " ")
    end
    for i = 1, 16 do
      g.setForeground(0xd8dde3)
      g.set(2, math.min(d.h or 25, 3), "diag-bench-" .. i)
    end
    local dt = math.max(up() - t0, 0.001)
    add(out, string.format("bench gpu: 32 вызова fill/set за %ss = %.0f выз/с",
      s3(dt), 32 / dt))
  end)

  -- 5. Дрейф таймера: сколько РЕАЛЬНО длится ожидание 0.05с.
  -- В процессе (cmd) спим через kern.sleep, в главном цикле (автодиаг)
  -- - через ev.pump (единственный легальный потребитель сигналов).
  pcall(function()
    local inProc = NV.kern and NV.kern.self and NV.kern.self() ~= nil
    local t0 = up()
    local sum, n = 0, 0
    for i = 1, 3 do
      local t1 = up()
      if inProc then
        NV.kern.sleep(0.05)
      else
        NV.ev.pump(0.05)
      end
      sum = sum + (up() - t1)
      n = n + 1
    end
    local total = up() - t0
    add(out, string.format(
      "bench sleep-drift(%s): 3x0.05с = %ss реально (ср %.3fс, drift %+.3f)",
      inProc and "kern.sleep" or "ev.pump", s3(total),
      n > 0 and sum / n or 0, (n > 0 and sum / n or 0) - 0.05))
  end)

  -- 6. ФС: запись/чтение 8KB в /tmp (tmpfs)
  pcall(function()
    local p = "/tmp/diag_bench.tmp"
    local data = string.rep("NovaOS-diag-", 682)
    local t0 = up()
    NV.vfs.writeAll(p, data)
    local t1 = up()
    local back = NV.vfs.readAll(p)
    local t2 = up()
    local okr = back == data
    pcall(NV.vfs.remove, p)
    add(out, string.format(
      "bench fs(/tmp): write8KB=%ss read8KB=%ss roundtrip=%s",
      s3(t1 - t0), s3(t2 - t1), tostring(okr)))
  end)

  -- 7. Карта данных: sha256 + deflate/inflate (аппаратные ускорители)
  pcall(function()
    local dd = NV.data
    if not dd or not dd.dev then
      add(out, "bench data: карты данных нет - пропущено")
      return
    end
    local blob = string.rep("abcdefgh", 256)
    local t0 = up()
    local hex = dd.sha256hex(blob)
    local t1 = up()
    local big = string.rep("NovaOS compress test line. ", 300)
    local t2 = up()
    local packed, perr = dd.deflate(big)
    local t3 = up()
    local unpacked = packed and dd.inflate(packed) or nil
    local t4 = up()
    add(out, string.format(
      "bench data: sha256(2KB)=%s hex=%s deflate(8KB)=%s ->%d%% " ..
      "inflate=%s roundtrip=%s %s",
      s3(t1 - t0), hex and hex:sub(1, 12) .. ".." or "FAIL",
      s3(t3 - t2), packed and pct(#packed, #big) or -1,
      s3(t4 - t3), tostring(unpacked == big),
      (not packed and perr) and ("ERR:" .. tostring(perr)) or ""))
  end)

  -- 8. Геоанализатор: один скан-столбец (цена скана для радара-карты)
  pcall(function()
    local addr = component.list("geolyzer")()
    if not addr then add(out, "bench geolyzer: компонента нет") return end
    local p = component.proxy(addr)
    local t0 = up()
    local ok, res = pcall(p.scan, 0, 0)
    local dt = up() - t0
    local n = ok and type(res) == "table" and #res or 0
    add(out, string.format("bench geolyzer: scan(0,0)=%s значений=%d %s",
      s3(dt), n, ok and "" or ("ERR " .. tostring(res))))
  end)

  -- 9. Радар: getEntities(8) - аппаратная пауза + энергия.
  -- Именно этот вызов подозревается в "зависаниях" радара: чем он
  -- дольше на машине пользователя, тем заметнее лаги скана.
  pcall(function()
    local addr = component.list("radar")()
    if not addr then add(out, "bench radar: компонента нет") return end
    local p = component.proxy(addr)
    local t0 = up()
    local ok, res = pcall(p.getEntities, 8)
    local dt = up() - t0
    local n = ok and type(res) == "table" and #res or 0
    add(out, string.format("bench radar: getEntities(8)=%s сущностей=%d %s",
      s3(dt), n, ok and "" or ("ERR " .. tostring(res))))
  end)

  -- 10. Голограмма: опрос без записи
  pcall(function()
    local addr = component.list("hologram")()
    if not addr then add(out, "bench hologram: компонента нет") return end
    local p = component.proxy(addr)
    local md, sc = -1, "?"
    pcall(function() md = p.maxDepth() end)
    pcall(function() sc = tostring(p.getScale()) end)
    add(out, string.format("bench hologram: maxDepth=%s scale=%s addr=%s",
      tostring(md), sc, tostring(addr)))
  end)
end

-- ---------- сборка отчёта ----------
local function header(out, phase)
  add(out, "")
  add(out, string.rep("=", 64))
  add(out, "NovaOS DIAGNOSTIC REPORT | " .. phase)
  add(out, string.rep("=", 64))
end

function diag.writeReport(lines, mode)
  pcall(NV.vfs.mkdir, "/var")
  if mode == "w" then
    local ok, err = NV.vfs.writeAll(diag.reportPath,
      table.concat(lines, "\n") .. "\n")
    return ok and true or false, err
  end
  local h, err = NV.vfs.open(diag.reportPath, "a")
  if not h then return false, err end
  h:write(table.concat(lines, "\n") .. "\n")
  h:close()
  return true
end

-- PHASE 1: состояние системы в момент вызова diag (перезаписывает отчёт).
function diag.runPhase1()
  local out = {}
  header(out, "PHASE 1: runtime (команда diag, до перезагрузки)")
  local okc, errc = pcall(diag.collect, out)
  if not okc then add(out, "[СБОЙ СБОРА] " .. tostring(errc)) end
  add(out, "[BENCH]")
  local okb, errb = pcall(diag.bench, out)
  if not okb then add(out, "[СБОЙ БЕНЧМАРКОВ] " .. tostring(errb)) end
  local ok = diag.writeReport(out, "w")
  return ok, #out
end

-- PHASE 3: автофинализация при загрузке (вызывает init.lua, когда стоит
-- флаг): дописывает состояние свежей системы + бенчмарки, снимает флаг.
function diag.autorun()
  if not diag.flagOn() then return false end
  local out = {}
  header(out, "PHASE 3: runtime свежей загрузки (автофинализация)")
  pcall(diag.collect, out)
  add(out, "[BENCH]")
  pcall(diag.bench, out)
  add(out, "")
  add(out, "=== REPORT COMPLETE ===")
  local ok = diag.writeReport(out, "a")
  diag.flagClear()
  return ok
end

return diag
