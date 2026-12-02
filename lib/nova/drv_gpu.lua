-- NovaOS lib: drv_gpu - видеодрайвер: несколько GPU/мониторов, композитор окон,
-- дифф-вывод с учётом бюджета вызовов GPU (~384 set/тик на T3 CPU).
-- Модель: экран = строки сегментов {x, s, fg, bg}; окна рисуют в свой canvas,
-- WM компонует в экранный canvas, flush сравнивает с предыдущим кадром.
local drv_gpu = {
  displays = {},   -- {gpu=proxy, addr=, screen=, w=, h=}
  main = nil,      -- главный дисплей (рабочий стол)
  panel = nil,     -- второй дисплей (панель системной информации)
  onResize = nil,  -- колбэк WM при смене разрешения
}

local U = nil -- utf8 lib, устанавливается init()
drv_gpu.setUtf8 = function(u) U = u end
-- Глифы рамок (вычисляются при первом обращении через utf8)
local glyphCache = {}
local function glyph(name)
  if not glyphCache[name] then
    local cp = { single_tl = 0x250C, single_tr = 0x2510, single_bl = 0x2514,
      single_br = 0x2518, single_h = 0x2500, single_v = 0x2502,
      double_tl = 0x2554, double_tr = 0x2557, double_bl = 0x255A,
      double_br = 0x255D, double_h = 0x2550, double_v = 0x2551 }
    glyphCache[name] = U.char(cp[name])
  end
  return glyphCache[name]
end

-- forward declarations (scan объявлен до canvas/screen)
local newCanvas, screen

-- ---------- Перечисление устройств ----------
function drv_gpu.scan()
  drv_gpu.displays = {}
  local gpus, screens = {}, {}
  for addr in component.list("gpu") do gpus[#gpus + 1] = addr end
  for addr in component.list("screen") do
    -- screen.isOn может отсутствовать у эмулятора
    local ok, on = pcall(component.invoke, addr, "isOn")
    if not ok or on then screens[#screens + 1] = addr end
  end
  -- сортируем экраны: сначала физически большие (по maxRes нельзя без gpu)
  -- просто берём как есть; gpu сортируем по убыванию maxResolution при бинде
  for _, g in ipairs(gpus) do
    local best, bw, bh
    for _, s in ipairs(screens) do
      local used = false
      for _, d in ipairs(drv_gpu.displays) do
        if d.screen == s then used = true end
      end
      if not used then
        local ok = pcall(component.invoke, g, "bind", s)
        if ok then
          local w, h = component.invoke(g, "maxResolution")
          if w and (not bw or w > bw) then best, bw, bh = s, w, h end
        end
      end
    end
    if best then
      pcall(component.invoke, g, "bind", best)
      pcall(component.invoke, g, "setResolution", bw, bh)
      local ok, depth = pcall(component.invoke, g, "maxDepth")
      if ok and depth then pcall(component.invoke, g, "setDepth", depth) end
      drv_gpu.displays[#drv_gpu.displays + 1] = {
        gpu = component.proxy(g), addr = g, screen = best, w = bw, h = bh,
      }
    end
  end
  -- сортировка дисплеев по площади: самый большой -> главный
  table.sort(drv_gpu.displays, function(a, b)
    return a.w * a.h > b.w * b.h
  end)
  drv_gpu.main = drv_gpu.displays[1]
  drv_gpu.panel = drv_gpu.displays[2]
  if drv_gpu.main then
    screen.canvas = newCanvas(drv_gpu.main.w, drv_gpu.main.h)
    screen.committed = {}
  end
  return drv_gpu.main
end

-- Разрешение: максимум, но не выше 160x50, минимум 80x25
function drv_gpu.setResolution(d, w, h)
  d = d or drv_gpu.main
  if not d then return end
  local mw, mh = d.gpu.maxResolution()
  w = math.min(w or 160, mw or 160)
  h = math.min(h or 50, mh or 50)
  if w < 80 then w = 80 end
  if h < 25 then h = 25 end
  local ok = d.gpu.setResolution(w, h)
  if ok then d.w, d.h = w, h end
  return ok
end

function drv_gpu.getResolution(d)
  d = d or drv_gpu.main
  if not d then return 80, 25 end
  return d.w, d.h
end

-- ---------- Canvas (сегментная модель) ----------
-- canvas.rows[y] = { {x=,s=,fg=,bg=} ... } сегменты строки
local canvasMt = {}
newCanvas = function(w, h)
  return setmetatable({ w = w, h = h, rows = {} }, canvasMt)
end
canvasMt.__index = canvasMt
drv_gpu.newCanvas = newCanvas

-- Добавить сегмент строки (x - 1-based колонка начала, s - utf8 строка)
function canvasMt:put(x, y, s, fg, bg)
  if y < 1 or y > self.h then return end
  local row = self.rows[y]
  if not row then row = {}; self.rows[y] = row end
  -- обрезка по ширине canvas: обрежем строку по глифам
  local n = U.len(s)
  local xEnd = x + n - 1
  if xEnd > self.w then
    s = U.sub(s, 1, self.w - x + 1)
    n = U.len(s)
  end
  if n <= 0 or x > self.w then return end
  row[#row + 1] = { x = x, s = s, fg = fg, bg = bg }
end

function canvasMt:fill(x, y, w, h, ch, fg, bg)
  local line = (ch or " "):rep(w)
  for i = 0, h - 1 do
    self:put(x, y + i, line, fg, bg)
  end
end

function canvasMt:clear(fg, bg)
  self.rows = {}
  self.baseFg = fg
  self.baseBg = bg
end

-- Прямоугольная рамка (single: простая, double: двойная)
function canvasMt:box(x, y, w, h, fg, bg, double)
  local tl = glyph(double and "double_tl" or "single_tl")
  local tr = glyph(double and "double_tr" or "single_tr")
  local bl = glyph(double and "double_bl" or "single_bl")
  local br = glyph(double and "double_br" or "single_br")
  local hv = glyph(double and "double_h" or "single_h")
  local vv = glyph(double and "double_v" or "single_v")
  self:put(x, y, tl, fg, bg)
  self:put(x + w - 1, y, tr, fg, bg)
  self:put(x, y + h - 1, bl, fg, bg)
  self:put(x + w - 1, y + h - 1, br, fg, bg)
  if w > 2 then
    self:put(x + 1, y, hv:rep(w - 2), fg, bg)
    self:put(x + 1, y + h - 1, hv:rep(w - 2), fg, bg)
  end
  if h > 2 then
    for i = y + 1, y + h - 2 do
      self:put(x, i, vv, fg, bg)
      self:put(x + w - 1, i, vv, fg, bg)
    end
  end
end

-- ---------- Экранный композит ----------
screen = { canvas = nil, committed = {}, cursor = nil, pendingX = 1, pendingY = 1 }
drv_gpu.screen = screen

function screen.init(w, h)
  screen.canvas = newCanvas(w, h)
  screen.canvas:clear(nil, NV and NV.theme and NV.theme.desktop or 0x171a1e)
  screen.committed = {}
end

-- Наложение сегмента на список сегментов строки (painter's algorithm).
-- Детерминированно: обрезаем существующие сегменты, вставляем новый по x
-- (без сортировки - table.sort нестабилен и ломает z-порядок).
local function overlayRow(row, seg)
  local sx, ex = seg.x, seg.x + U.len(seg.s) - 1
  local out = {}
  local function push(a, str, fg, bg)
    if U.len(str) > 0 then out[#out + 1] = { x = a, s = str, fg = fg, bg = bg } end
  end
  for _, old in ipairs(row) do
    local ox = old.x
    local olen = U.len(old.s)
    local oe = ox + olen - 1
    if oe < sx or ox > ex then
      out[#out + 1] = old -- вне зоны наложения
    else
      if ox < sx then
        push(ox, U.sub(old.s, 1, sx - ox), old.fg, old.bg)
      end
      if oe > ex then
        push(ex + 1, U.sub(old.s, ex - ox + 2, olen), old.fg, old.bg)
      end
    end
  end
  -- вставляем новый сегмент в отсортированную позицию
  local idx = #out + 1
  for i, s2 in ipairs(out) do
    if s2.x > seg.x then idx = i break end
  end
  table.insert(out, idx, { x = sx, s = seg.s, fg = seg.fg, bg = seg.bg })
  return out
end

-- Слияние строки: painter's algorithm (порядок вставки = z-порядок),
-- затем склейка соседних сегментов с одинаковыми цветами.
local function mergeRow(row, w, baseFg, baseBg)
  local acc = { { x = 1, s = (" "):rep(w), fg = baseFg, bg = baseBg } }
  for _, seg in ipairs(row) do
    acc = overlayRow(acc, seg)
  end
  local merged = {}
  for _, s in ipairs(acc) do
    local last = merged[#merged]
    if last and s.fg == last.fg and s.bg == last.bg
      and last.x + U.len(last.s) == s.x then
      last.s = last.s .. s.s
    else
      merged[#merged + 1] = { x = s.x, s = s.s, fg = s.fg, bg = s.bg }
    end
  end
  return merged
end

-- Компоновка: фон -> окна (z-порядок) -> таскбар -> курсор
screen.compose = nil -- устанавливает wm.lua (замыкание с окнами)

-- ---------- Вывод ----------
local function emitFill(d, x, y, len, ch, fg, bg)
  d.gpu.setBackground(bg)
  d.gpu.setForeground(fg)
  d.gpu.fill(x, y, len, 1, ch or " ")
  return 2
end

local function emitText(d, x, y, s, fg, bg)
  d.gpu.setBackground(bg)
  d.gpu.setForeground(fg)
  d.gpu.set(x, y, s)
  return 2
end

-- flush: сравнение с committed, вывод изменённых сегментов.
-- maxCalls - бюджет вызовов за раз; возвращает false если не всё выведено
function screen.flush(d, maxCalls)
  d = d or drv_gpu.main
  if not d then return true end
  maxCalls = maxCalls or 240
  local calls = 0
  local w, h = d.w, d.h
  local baseFg = (NV and NV.theme and NV.theme.contentTx) or 0xd7dde3
  local baseBg = (NV and NV.theme and NV.theme.desktop) or 0x171a1e
  for y = 1, h do
    local src = screen.canvas.rows[y]
    local merged = (src and #src > 0) and mergeRow(src, w, baseFg, baseBg)
      or { { x = 1, s = (" "):rep(w), fg = baseFg, bg = baseBg } }
    local prev = screen.committed[y]
    local changed = not prev or #prev ~= #merged
    if not changed then
      for i, s in ipairs(merged) do
        local p = prev[i]
        if not p or p.x ~= s.x or p.s ~= s.s or p.fg ~= s.fg or p.bg ~= s.bg then
          changed = true
          break
        end
      end
    end
    if changed then
      local rowDone = true
      for _, s in ipairs(merged) do
        local isSpaces = s.s:find("%S") == nil
        if isSpaces then
          calls = calls + emitFill(d, s.x, y, U.len(s.s), " ", s.fg, s.bg)
        else
          calls = calls + emitText(d, s.x, y, s.s, s.fg, s.bg)
        end
        if calls >= maxCalls then
          rowDone = false
          break
        end
      end
      if rowDone then
        screen.committed[y] = merged
      else
        return false -- строка не докоммичена, будет повторена при следующем flush
      end
    end
  end
  return true
end

function screen.invalidate()
  screen.committed = {}
end

-- ---------- Прямой вывод на второй дисплей (панель) ----------
function drv_gpu.panelClear()
  local p = drv_gpu.panel
  if not p then return end
  p.gpu.setBackground((NV and NV.theme and NV.theme.desktop) or 0x171a1e)
  p.gpu.fill(1, 1, p.w, p.h, " ")
end

function drv_gpu.panelText(x, y, s, fg, bg)
  local p = drv_gpu.panel
  if not p then return end
  if bg then p.gpu.setBackground(bg) end
  p.gpu.setForeground(fg or 0xd7dde3)
  p.gpu.set(x, y, s)
end

function drv_gpu.panelFill(x, y, w, h, ch, fg, bg)
  local p = drv_gpu.panel
  if not p then return end
  if bg then p.gpu.setBackground(bg) end
  p.gpu.setForeground(fg or 0xd7dde3)
  p.gpu.fill(x, y, w, h, ch or " ")
end

-- Реакция на смену железа
function drv_gpu.rescan()
  local oldMain = drv_gpu.main and drv_gpu.main.screen
  drv_gpu.scan()
  if drv_gpu.main then
    if drv_gpu.main.screen ~= oldMain then
      screen.committed = {}
    end
    screen.canvas.w = drv_gpu.main.w
    screen.canvas.h = drv_gpu.main.h
    screen.invalidate()
    if drv_gpu.onResize then pcall(drv_gpu.onResize, drv_gpu.main) end
  end
end

drv_gpu.setUtf8 = drv_gpu.setUtf8

return drv_gpu
