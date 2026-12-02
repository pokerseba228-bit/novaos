-- NovaOS lib: wm - оконный менеджер: окна, курсор, таскбар, меню, иконки
local wm = {
  windows = {},  -- z-порядок, [1] = нижнее
  byId = {},
  nextId = 1,
  focused = nil,
  menuOpen = false,
  -- курсор мыши НЕ рисуем: в игре курсор и так есть (по просьбам
  -- пользователей); координаты храним числами для таскбара/драгов
  cursor = { x = 1, y = 1, visible = false },
  frameDirty = true, -- кадр изменился: нужна перерисовка (compose+flush)
  pendingFlush = false, -- кадр скомпонован, но не докоммичен на экран
  drag = nil,    -- {win=, dx=, dy=}
  taskbarH = 1,
  apps = {},     -- реестр приложений из /etc/nova/apps.cfg
  clockStr = "--:--",
  lastClick = { t = 0, x = 0, y = 0 },
  onNothing = nil,
}

local U, T, V = nil, nil, nil -- utf8, theme, drv_gpu
local function padEnd(s, n, ch)
  local len = U.len(s)
  if len >= n then return U.sub(s, 1, n) end
  return s .. (ch or " "):rep(n - len)
end
wm.padEnd = padEnd
function wm.init()
  U = NV.utf8
  T = NV.theme
  V = NV.drv_gpu
  NV.kern.onDeath = wm.procDied
  NV.kern.every(10, wm.tickClock)
  -- ПОСТОЯННОЕ ОБНОВЛЕНИЕ ЭКРАНА: раз в refresh секунд кадр целиком
  -- перерисовывается (RAM, часы, содержимое окон). flush в drv_gpu
  -- диффовый: без изменений это не тратит бюджет GPU, при изменениях
  -- экран всегда живой. Интервал настраивается в nova.cfg (refresh,
  -- секунды; по умолчанию 1, минимум 0.2).
  local rt = 1
  if NV.cfg and tonumber(NV.cfg.refresh) then rt = tonumber(NV.cfg.refresh) end
  if rt < 0.2 then rt = 0.2 end
  NV.kern.every(rt, wm.periodicRefresh)
  -- реестр приложений
  local data = NV.vfs.readAll("/etc/nova/apps.cfg")
  if data then
    local ok, reg = pcall(NV.ser.load, data)
    if ok and type(reg) == "table" then wm.apps = reg end
  end
  wm.tickClock()
end

-- Периодическая перерисовка всего кадра (см. wm.init): включает флаги
-- и у окон - приложения, забывшие dirty, тоже не застревают.
function wm.periodicRefresh()
  wm.frameDirty = true
  for _, w in ipairs(wm.windows) do w.dirty = true end
end

function wm.tickClock()
  local t = os.time() -- OC: секунды игрового дня (0..86400)
  local h = math.floor(t / 3600) % 24
  local m = math.floor(t / 60) % 60
  local s = string.format("%02d:%02d", h, m)
  if s ~= wm.clockStr then
    wm.clockStr = s
    wm.frameDirty = true
  end
end

-- Есть что перерисовывать? (вызывается главным циклом)
function wm.needsFrame()
  if wm.frameDirty then return true end
  for _, w in ipairs(wm.windows) do
    if w.dirty then return true end
  end
  return false
end

-- ---------- Окна ----------
-- Геометрия окна:
--   win.w x win.h  - ВНУТРЕННИЕ размеры (canvas приложений, как раньше);
--   win.fw = w+2, win.fh = h+1 - внешние размеры с тонкой рамкой.
-- Рамка рисуется ВОКРУГ контента (не перекрывает его): колонка слева/справа
-- и строка снизу добавляются к canvas, поэтому приложения со своими
-- статусными строками (терминал, редактор, файлы) ничего не теряют.
function wm.createWindow(opts)
  opts = opts or {}
  local d = V.main
  local sw, sh = (d and d.w) or 80, (d and d.h) or 25
  local w = math.min(opts.w or 60, sw - 6)
  local h = math.min(opts.h or 16, sh - wm.taskbarH - 5)
  local n = #wm.windows
  local x = opts.x or math.max(2, 2 + (n % 6) * 4)
  local y = opts.y or math.max(2, 2 + (n % 6) * 2)
  local win = {
    id = wm.nextId,
    title = opts.title or "window",
    x = x, y = y, w = w, h = h,
    fw = w + 2, fh = h + 1, -- внешние размеры: рамка +2 колонки, +1 строка
    proc = NV.kern.self(),
    app = opts.app,
    status = nil,
    dirty = true,
    dead = false,
    canvas = V.newCanvas(w, h),
  }
  if x + win.fw > sw then x = math.max(1, sw - win.fw) end
  if y + win.fh > sh - wm.taskbarH then
    y = math.max(1, sh - wm.taskbarH - win.fh)
  end
  win.x, win.y = x, y
  wm.nextId = wm.nextId + 1
  wm.windows[#wm.windows + 1] = win
  wm.byId[win.id] = win
  wm.focus(win)
  wm.frameDirty = true
  NV.drv_snd.sfx("open")
  return win
end

function wm.close(win, silent)
  if not win or win.dead then return end
  win.dead = true
  if win.onClose then pcall(win.onClose, win) end
  for i, w in ipairs(wm.windows) do
    if w == win then table.remove(wm.windows, i) break end
  end
  wm.byId[win.id] = nil
  wm.frameDirty = true
  if not silent then NV.drv_snd.sfx("close") end
  if wm.focused == win then
    wm.focused = nil
    local top = wm.windows[#wm.windows]
    if top then wm.focus(top) end
  end
  if win.proc and NV.kern.procs[win.proc] and win.proc ~= NV.kern.self() then
    NV.kern.send(win.proc, "nv_close")
  end
end

function wm.procDied(p, withError)
  -- окно процесса закрывается при смерти процесса
  wm.frameDirty = true
  for i = #wm.windows, 1, -1 do
    local win = wm.windows[i]
    if win.proc and win.proc == p.pid then
      local err = withError and p.error or nil
      wm.close(win, true)
      if err and NV.wm then
        wm.alert(string.format("%s: %s", p.name, (err:gsub("\n", " "))))
      end
    end
  end
end

function wm.focus(win)
  if wm.focused == win then return end
  if not win or win.dead then return end
  -- наверх z-порядка
  for i, w in ipairs(wm.windows) do
    if w == win then table.remove(wm.windows, i) break end
  end
  wm.windows[#wm.windows + 1] = win
  wm.focused = win
  win.dirty = true
  wm.frameDirty = true
end

-- Верхнее окно в точке. ВАЖНО: включает и нижнюю строку РАМКИ
-- (y == w.y + w.fh - 1): рамка визуально часть окна, и клик в неё не
-- должен "проваливаться" на рабочий стол (раньше под тенью/рамкой
-- запускались иконки - выглядело как "клики сквозь окно").
function wm.topAt(x, y)
  for i = #wm.windows, 1, -1 do
    local w = wm.windows[i]
    if x >= w.x and x < w.x + w.fw
      and y >= w.y and y < w.y + w.fh then
      return w
    end
  end
end

function wm.invalidate(win)
  wm.frameDirty = true
  if win then win.dirty = true else
    for _, w in ipairs(wm.windows) do w.dirty = true end
  end
end

function wm.setTitle(win, title)
  win.title = title
end

-- ---------- Сообщения процессам ----------
function wm.alert(text, cb)
  wm.dialog({
    title = NV.loc.t("wm.alert"),
    text = text,
    buttons = { { label = "OK", cb = cb, primary = true } },
  })
end

function wm.confirm(text, cb)
  wm.dialog({
    title = NV.loc.t("wm.confirm"),
    text = text,
    buttons = {
      { label = NV.loc.t("ui.yes"), cb = function() cb(true) end, primary = true },
      { label = NV.loc.t("ui.no"), cb = function() cb(false) end },
    },
  })
end

-- Диалоговое окно (модальность не блокирует процессы; cb по кнопке)
function wm.dialog(opts)
  local win = wm.createWindow{
    title = opts.title or "dialog", w = 44, h = 9, kind = "dialog",
  }
  local btns = opts.buttons or { { label = "OK" } }
  -- геометрия кнопок: зона клика = len+3, интервал 2
  local bw = 0
  for i, b in ipairs(btns) do
    bw = bw + U.len(b.label) + 3 + ((i > 1) and 2 or 0)
  end
  win.content = { text = opts.text or "", btns = btns }
  win.bw = bw
  win.dirty = true
  win.onMouse = function(w, typ, x, y, button)
    local Y = w.h - 3
    if typ == "touch" and y == Y then
      local cx = math.floor((w.w - (w.bw or 10)) / 2)
      for _, b in ipairs(w.content.btns) do
        local lw = U.len(b.label) + 3
        if x >= cx and x < cx + lw then
          NV.drv_snd.sfx("click")
          wm.close(w, true)
          if b.cb then pcall(b.cb) end
          return
        end
        cx = cx + lw + 2
      end
    end
  end
  win.paint = function(w, cv)
    local t = T
    cv:fill(1, 1, w.w, w.h - 2, " ", t.contentTx, t.content)
    cv:put(2, 2, U.sub(w.content.text or "", 1, w.w - 4), t.contentTx, t.content)
    local text = w.content.text or ""
    local l2 = U.sub(text, w.w - 3, -1)
    if U.len(l2) > 0 then
      cv:put(2, 3, U.sub(l2, 1, w.w - 4), t.contentTx, t.content)
    end
    local Y = w.h - 3
    local cx = math.floor((w.w - (w.bw or 10)) / 2)
    for _, b in ipairs(w.content.btns) do
      local lw = U.len(b.label) + 3
      local bg = b.primary and t.titleAct or t.btn
      local fg = b.primary and t.titleActT or t.btnTx
      cv:put(cx, Y, " " .. b.label .. " ", fg, bg)
      cx = cx + lw + 2
    end
  end
  win.onKey = function(w, char, code, name)
    if name == "enter" then
      local b = w.content.btns[1]
      NV.drv_snd.sfx("click")
      wm.close(w, true)
      if b and b.cb then pcall(b.cb) end
    end
  end
  return win
end

-- ---------- Запуск приложений ----------
function wm.launch(name, ...)
  local app = nil
  for _, a in ipairs(wm.apps) do
    if a.name == name then app = a end
  end
  if not app then return nil, "unknown app: " .. tostring(name) end
  local chunk, err = NV.loadModule("/app/" .. name .. ".lua")
  if not chunk then
    wm.alert(NV.loc.t("wm.loadfail", name, tostring(err)))
    return nil, err
  end
  local ok, mod = pcall(chunk)
  if not ok or type(mod) ~= "table" then
    wm.alert(NV.loc.t("wm.loadfail", name, tostring(mod)))
    return nil, "bad module"
  end
  local procFn = function(...)
    local args = { ... }
    local win = wm.createWindow{
      title = NV.loc.t(app.key or app.name),
      w = mod.w or 60, h = mod.h or 16,
    }
    win.app = mod
    NV.kern.send(NV.kern.self(), "nv_init", table.unpack(args, 1, #args))
    while true do
      local e, a1, a2, a3, a4, a5 = NV.kern.recv(0.3)
      if e == "nv_close" then break
      elseif e == "nv_init" then
        local ok2, err2 = pcall(mod.init, win, table.unpack(args, 1, #args))
        if not ok2 then
          win.dirty = true
          NV.wm.alert(NV.loc.t("wm.apperror", name, tostring(err2):gsub("\n", " ")))
          break
        end
      elseif e == "nv_key" then
        if win.onKey then pcall(win.onKey, win, a1, a2, a3, a4, a5) end
      elseif e == "nv_mouse" then
        if win.onMouse then pcall(win.onMouse, win, a1, a2, a3, a4) end
      elseif e == "nv_resize" then
        if win.onResize then pcall(win.onResize, win) end
      elseif e == nil then
        if win.onTick then pcall(win.onTick, win) end
      elseif win.onEvent then
        pcall(win.onEvent, win, e, a1, a2, a3, a4, a5)
      end
    end
    NV.wm.close(win, true)
  end
  local pid = NV.kern.spawn("app:" .. name, procFn, ...)
  return pid
end

-- ---------- Курсор ----------
local cursorGlyph
local function getCursorGlyph()
  if not cursorGlyph then cursorGlyph = U.char(0x25B8) end -- треугольник-указатель
  return cursorGlyph
end

-- ---------- Композиция кадра ----------
function wm.compose()
  local d = V.main
  if not d or not V.screen.canvas then return end
  local scr = V.screen.canvas
  local sw, sh = d.w, d.h
  local tbH = wm.taskbarH
  -- фон: стальные полосы + водяной знак
  for y = 1, sh - tbH do
    local bg = T.desktop
    if y % 4 == 0 then bg = T.panel end
    scr.rows[y] = { { x = 1, s = (" "):rep(sw), fg = T.panelTx, bg = bg } }
  end
  -- водяной знак (версия - из NV.version, не дублируем вручную)
  scr:put(2, 2, U.sub("NovaOS " .. tostring(NV.version or "1.0.0"), 1, sw),
    T.desktopTx, T.desktop)
  -- иконки приложений (2 колонки): рамка стальная, значок - янтарный
  local iy = 4
  for i, app in ipairs(wm.apps) do
    if app.icon ~= false then
      local col = ((i - 1) % 2) * 16 + 2
      local rowY = iy + math.floor((i - 1) / 2) * 3
      local label = NV.loc.t(app.key or app.name)
      local lw = math.max(8, U.len(label) + 2)
      scr:put(col, rowY, "+" .. ("="):rep(lw) .. "+", T.panelTx, T.desktop)
      scr:put(col, rowY + 1, "| ", T.panelTx, T.desktop)
      scr:put(col + 2, rowY + 1, app.icon, T.accent, T.desktop)
      scr:put(col + 3, rowY + 1, " " ..
        padEnd(U.sub(label, 1, lw - 5), lw - 4) .. " |", T.panelTx, T.desktop)
      scr:put(col, rowY + 2, "+" .. ("="):rep(lw) .. "+", T.panelTx, T.desktop)
    end
  end
  -- окна
  for _, win in ipairs(wm.windows) do
    if win.dirty and win.paint then
      win.canvas = V.newCanvas(win.w, win.h)
      pcall(win.paint, win, win.canvas)
      win.dirty = false
    elseif win.dirty and win.app and win.app.paint then
      win.canvas = V.newCanvas(win.w, win.h)
      pcall(win.app.paint, win, win.canvas)
      win.dirty = false
    end
    wm.drawWindow(scr, win)
  end
  -- таскбар
  wm.drawTaskbar(scr, sw, sh)
  -- меню "Пуск"
  if wm.menuOpen then wm.drawMenu(scr) end
  -- курсор (поверх всего)
  if wm.cursor.visible then
    scr:put(wm.cursor.x, wm.cursor.y, getCursorGlyph(), T.accentTx, T.accent)
  end
end

function wm.drawWindow(scr, win)
  local focused = (wm.focused == win)
  local tbg = focused and T.titleAct or T.titleIna
  local tfg = focused and T.titleActT or T.titleInaT
  local bcol = focused and T.borderAct or T.border
  local x, y = win.x, win.y
  local fw, fh = win.fw, win.fh
  -- заголовок (ширина = внешняя)
  local title = U.sub(win.title, 1, fw - 7)
  local pad = fw - U.len(title) - 6
  scr:put(x, y, " " .. title .. (" "):rep(math.max(0, pad)) .. "  ", tfg, tbg)
  scr:put(x + fw - 4, y, " ", tfg, tbg)
  scr:put(x + fw - 3, y, "[x]", T.titleActT, T.err)
  -- содержимое: копия canvas окна во внутреннюю область (x+1..x+fw-2)
  for ry = 1, win.h - 1 do
    local row = win.canvas.rows[ry]
    local target = scr.rows[y + ry]
    if not target then target = {}; scr.rows[y + ry] = target end
    if row then
      for _, seg in ipairs(row) do
        target[#target + 1] = { x = x + seg.x, s = seg.s,
          fg = seg.fg, bg = seg.bg }
      end
    else
      -- пустые строки окна = фон содержимого
      target[#target + 1] = { x = x + 1, s = (" "):rep(win.w),
        fg = T.contentTx, bg = T.content }
    end
  end
  -- тонкая рамка: боковые стороны и низ (верх - строка заголовка).
  -- Рамка добавляется ВОКРУГ canvas и контент не перекрывает.
  for ry = y + 1, y + fh - 2 do
    scr:put(x, ry, " ", T.panelTx, bcol)
    scr:put(x + fw - 1, ry, " ", T.panelTx, bcol)
  end
  scr:put(x, y + fh - 1, (" "):rep(fw), T.panelTx, bcol)
  -- статусная строка поверх нижней стороны рамки
  if win.status then
    scr:put(x + 1, y + fh - 1, U.sub(win.status, 1, fw - 2),
      T.dimTx, bcol)
  end
end

function wm.drawTaskbar(scr, sw, sh)
  local y = sh - wm.taskbarH + 1
  scr.rows[y] = {}
  local row = scr.rows[y]
  row[1] = { x = 1, s = (" "):rep(sw), fg = T.panelTx, bg = T.panel }
  -- кнопка "Пуск"
  scr:put(1, y, "[=" .. NV.loc.t("wm.start") .. "]", T.titleActT, T.titleAct)
  -- кнопки окон
  local cx = U.len(NV.loc.t("wm.start")) + 4
  for _, win in ipairs(wm.windows) do
    local label = U.sub(win.title, 1, 16)
    local active = (wm.focused == win)
    local fg = active and T.titleActT or T.panelTx
    local bg = active and T.titleAct or T.panel
    local seg = " " .. label .. " "
    if cx + U.len(seg) < sw - 8 then
      scr:put(cx, y, seg, fg, bg)
      win.tbX = cx
      win.tbW = U.len(seg)
      cx = cx + U.len(seg)
    else
      win.tbX = nil
    end
  end
  -- RAM и часы
  local free = math.floor(computer.freeMemory() / 1024)
  local ramStr = free .. "K"
  scr:put(sw - 6 - U.len(ramStr), y, ramStr, T.panelTx, T.panel)
  scr:put(sw - 4, y, wm.clockStr, T.accent, T.panel)
end

function wm.drawMenu(scr)
  local h = #wm.apps + 4
  local w = 20
  local x, y = 1, 1
  for i = 0, h - 1 do
    local row = scr.rows[y + i]
    if not row then row = {}; scr.rows[y + i] = row end
    row[#row + 1] = { x = x, s = (" "):rep(w), fg = T.panelTx, bg = T.panel }
  end
  scr:put(x, y, ("="):rep(w), T.titleAct, T.titleAct)
  local i = 0
  for _, app in ipairs(wm.apps) do
    i = i + 1
    local label = " " .. (app.icon or "-") .. " " ..
      U.sub(NV.loc.t(app.key or app.name), 1, w - 5)
    scr:put(x, y + i, padEnd(label, w, " "), T.panelTx, T.panel)
    app.menuY = y + i
  end
  i = i + 1
  scr:put(x, y + i, ("-"):rep(w), T.border, T.panel)
  i = i + 1
  scr:put(x, y + i, padEnd(" " .. NV.loc.t("wm.about"), w, " "), T.panelTx, T.panel)
  wm.aboutY = y + i
  i = i + 1
  scr:put(x, y + i, padEnd(" " .. NV.loc.t("wm.reboot"), w, " "), T.err, T.panel)
  wm.rebootY = y + i
end

function wm.padEnd(s, n, ch)
  local len = U.len(s)
  if len >= n then return U.sub(s, 1, n) end
  return s .. (ch or " "):rep(n - len)
end

-- ---------- События мыши ----------
function wm.mouse(typ, x, y, button, player)
  local d = V.main
  if not d then return end
  -- защита: координаты обязаны быть числами (адрес экрана отброшен в
  -- drv_input, но на всякий случай не даём строкам попасть в геометрию)
  x = tonumber(x) or 1
  y = tonumber(y) or 1
  button = tonumber(button) or 0
  wm.frameDirty = true -- курсор/меню/окна могли измениться
  wm.cursor.x = x
  wm.cursor.y = y
  local sh = d.h
  local tbY = sh - wm.taskbarH + 1
  if typ == "touch" then
    -- ПОРЯДОК ОБРАБОТКИ КЛИКА (сверху вниз по z-порядку):
    -- таскбар -> меню "Пуск" (открыто поверх всего) -> окна (вместе с
    -- рамкой) -> иконки стола -> пусто. Раньше иконки проверялись ПЕРВЫМИ,
    -- а меню/иконки могли не закрываться: клик по иконке/таскбару не доходил
    -- до блока закрытия меню, меню оставалось висеть поверх окон и ловило
    -- их клики - выглядело как "нажатия сквозь окна".
    -- 1) таскбар
    if y == tbY then
      if x <= U.len(NV.loc.t("wm.start")) + 3 then
        NV.drv_snd.sfx("click")
        wm.menuOpen = not wm.menuOpen
        return
      end
      for _, win in ipairs(wm.windows) do
        if win.tbX and x >= win.tbX and x < win.tbX + win.tbW then
          wm.menuOpen = false
          if wm.focused == win then
            NV.drv_snd.sfx("click")
            wm.close(win)
          else
            wm.focus(win)
          end
          return
        end
      end
      return
    end
    -- 2) меню "Пуск"
    if wm.menuOpen then
      if x <= 20 and y <= #wm.apps + 4 then
        for _, app in ipairs(wm.apps) do
          if app.menuY == y then
            wm.menuOpen = false
            NV.drv_snd.sfx("click")
            wm.launch(app.name)
            return
          end
        end
        if wm.aboutY == y then
          wm.menuOpen = false
          wm.about()
          return
        end
        if wm.rebootY == y then
          wm.menuOpen = false
          wm.confirm(NV.loc.t("wm.rebootq"), function(yes)
            if yes then computer.shutdown(true) end
          end)
          return
        end
        -- клик внутри меню мимо пунктов: просто закрыть
        wm.menuOpen = false
        return
      end
      -- клик вне меню: закрыть и обработать точку дальше (окно/иконка)
      wm.menuOpen = false
    end
    -- 3) окна (topAt включает нижнюю строку рамки - не проваливается)
    local hit = wm.topAt(x, y)
    if hit then
      wm.focus(hit)
      if y == hit.y then
        -- заголовок: [x] у правого края внешней ширины
        if x >= hit.x + hit.fw - 4 then
          NV.drv_snd.sfx("close")
          wm.close(hit)
        else
          wm.drag = { win = hit, dx = x - hit.x, dy = y - hit.y, moved = false }
        end
        return
      elseif y <= hit.y + hit.fh - 2 then
        local cx = x - hit.x   -- координаты canvas окна (колонка 1 = левый
        local cy = y - hit.y   -- край внутреннего поля, рамка добавляется снаружи)
        if hit.onMouse then pcall(hit.onMouse, hit, typ, cx, cy, button) end
        return
      else
        return -- нижняя сторона рамки: поглощаем, на стол не пропускаем
      end
    end
    -- 4) иконки рабочего стола. Зона клика = ровно нарисованная рамка
    -- (раньше зона была 16 колонок - шире рисунка, ощущалось как "кнопки
    -- не там, где нарисованы").
    for i, app in ipairs(wm.apps) do
      if app.icon ~= false then
        local col = ((i - 1) % 2) * 16 + 2
        local rowY = 4 + math.floor((i - 1) / 2) * 3
        local label = NV.loc.t(app.key or app.name)
        local lw = math.max(8, U.len(label) + 2)
        if x >= col and x <= col + lw + 1
          and y >= rowY and y <= rowY + 2 then
          NV.drv_snd.sfx("click")
          wm.launch(app.name)
          return
        end
      end
    end
  elseif typ == "drag" then
    if wm.drag and wm.drag.win and not wm.drag.win.dead then
      local win = wm.drag.win
      local d2 = V.main
      local nx = x - wm.drag.dx
      local ny = y - wm.drag.dy
      nx = math.max(1, math.min(nx, d2.w - win.fw))
      ny = math.max(1, math.min(ny, d2.h - wm.taskbarH - win.fh))
      if nx ~= win.x or ny ~= win.y then
        win.x, win.y = nx, ny
        wm.drag.moved = true
      end
    end
  elseif typ == "drop" then
    if wm.drag then
      if not wm.drag.moved then
        -- это был клик без переноса: уже обработан в touch
      end
      wm.drag = nil
    end
  end
end

function wm.about()
  wm.dialog{
    title = NV.loc.t("wm.about"),
    text = NV.loc.t("wm.abouttext", NV.version or "1.0.0"),
    buttons = { { label = "OK", primary = true } },
  }
end

-- ---------- Клавиатура ----------
function wm.key(kb, char, code, name, player)
  wm.frameDirty = true
  local win = wm.focused
  if win and not win.dead and win.proc then
    local s = NV.drv_input.state(kb)
    NV.kern.send(win.proc, "nv_key", char, code, name,
      s.ctrl, s.shift)
  end
end

function wm.tickClockAll() end

return wm
