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
          -- pcall: гонка окружения/пропажа компонента не должна ронять
          -- перечисление устройств при загрузке
          local okw, w, h = pcall(component.invoke, g, "maxResolution")
          if okw and w and (not bw or w > bw) then best, bw, bh = s, w, h end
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

-- Смена разрешения на лету (Настройки -> Дисплей): ставит режим GPU,
-- пересоздаёт экранный canvas и сбрасывает клеточные буферы, затем
-- уведомляет WM (drv_gpu.onResize) - окна и иконки перестраиваются.
function drv_gpu.applyResolution(w, h)
  local d = drv_gpu.main
  if not d then return false end
  if not drv_gpu.setResolution(d, w, h) then return false end
  screen.canvas = newCanvas(d.w, d.h)
  screen.cells = nil
  screen.prev = nil
  if drv_gpu.onResize then pcall(drv_gpu.onResize, d) end
  return true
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
screen = { canvas = nil, cells = nil, prev = nil, cursor = nil,
  pendingX = 1, pendingY = 1 }
drv_gpu.screen = screen

function screen.init(w, h)
  screen.canvas = newCanvas(w, h)
  screen.canvas:clear(nil, NV and NV.theme and NV.theme.desktop or 0x171a1e)
  screen.cells = nil
  screen.prev = nil
end

-- ---------- Клеточный буфер (двойная буферизация за счёт RAM) ----------
-- Экран = плоские массивы ячеек {символ, fg, bg}. Компоновка растеризует
-- canvas в буфер, flush сравнивает его с закоммиченным кадром и отправляет
-- ТОЛЬКО изменившиеся спаны ячеек. Раньше сравнение шло по строкам целиком:
-- одна изменившаяся ячейка в середине строки перерисовывала всю строку.
-- Цена - два буфера W*H ячеек в RAM (для 160x50 это ~48 тыс. записей,
-- незаметно на фоне 64 МБ), выигрыш - меньше вызовов GPU, ровнее картинка.

local function baseColors()
  return (NV and NV.theme and NV.theme.contentTx) or 0xd7dde3,
    (NV and NV.theme and NV.theme.desktop) or 0x171a1e
end

-- Растеризация canvas в клеточный буфер: сегменты строки красятся в
-- порядке добавления (painter's algorithm), поздние перекрывают ранние.
-- Строка раскладывается на символы по lead-байту UTF-8 (без вызовов utf8
-- на каждую ячейку - это горячий путь).
function screen.rasterize()
  local d = drv_gpu.main
  local src = screen.canvas
  if not d or not src then return end
  local w, h = d.w, d.h
  local cells = screen.cells
  if not cells or cells.w ~= w or cells.h ~= h then
    cells = { w = w, h = h, ch = {}, fg = {}, bg = {} }
    screen.cells = cells
  end
  local baseFg, baseBg = baseColors()
  local ch, fg, bg = cells.ch, cells.fg, cells.bg
  for i = 1, w * h do
    ch[i], fg[i], bg[i] = " ", baseFg, baseBg
  end
  for y = 1, h do
    local row = src.rows[y]
    if row then
      local rowBase = (y - 1) * w
      for _, seg in ipairs(row) do
        local s = seg.s
        local cx = seg.x
        local pos, blen = 1, #s
        while pos <= blen and cx <= w do
          local b = s:byte(pos)
          local nb = (b < 0x80) and 1 or (b < 0xE0) and 2
            or (b < 0xF0) and 3 or 4
          local i = rowBase + cx - 1
          ch[i] = s:sub(pos, pos + nb - 1)
          fg[i] = seg.fg or baseFg
          bg[i] = seg.bg or baseBg
          cx = cx + 1
          pos = pos + nb
        end
      end
    end
  end
end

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

-- flush: сравнение клеток с закоммиченным кадром, вывод изменённых спанов.
-- maxCalls - бюджет вызовов GPU за раз; возвращает false, если не всё
-- выведено (остаток - при следующем вызове: коммит послойный, по спанам,
-- поэтому частичный flush корректен).
function screen.flush(d, maxCalls)
  d = d or drv_gpu.main
  if not d then return true end
  maxCalls = maxCalls or 240
  local cur = screen.cells
  if not cur or cur.w ~= d.w or cur.h ~= d.h then
    -- кадр ещё не растеризован / сменилось разрешение: нечего выводить
    return true
  end
  local w, h = d.w, d.h
  local prev = screen.prev
  if not prev or prev.w ~= w or prev.h ~= h then
    prev = { w = w, h = h, ch = {}, fg = {}, bg = {} }
    screen.prev = prev
  end
  local cch, cfg, cbg = cur.ch, cur.fg, cur.bg
  local pch, pfg, pbg = prev.ch, prev.fg, prev.bg
  local calls = 0
  for y = 1, h do
    local rowBase = (y - 1) * w
    local x = 1
    while x <= w do
      local i = rowBase + x - 1
      if cch[i] == pch[i] and cfg[i] == pfg[i] and cbg[i] == pbg[i] then
        x = x + 1
      else
        -- граница изменённого спана (до первой совпавшей ячейки)
        local xEnd = x
        while xEnd <= w do
          local k = rowBase + xEnd - 1
          if cch[k] == pch[k] and cfg[k] == pfg[k] and cbg[k] == pbg[k] then
            break
          end
          xEnd = xEnd + 1
        end
        -- прогонами одинаковых цветов внутри спана
        local sx = x
        while sx < xEnd do
          local si = rowBase + sx - 1
          local fg0, bg0 = cfg[si], cbg[si]
          local gx = sx + 1
          while gx < xEnd and cfg[rowBase + gx - 1] == fg0
            and cbg[rowBase + gx - 1] == bg0 do
            gx = gx + 1
          end
          local len = gx - sx
          -- одинаковый символ на всём прогоне -> fill (1 вызов вместо set)
          local ch0 = cch[si]
          local uniform = true
          for t = 1, len - 1 do
            if cch[si + t] ~= ch0 then uniform = false break end
          end
          if uniform then
            calls = calls + emitFill(d, sx, y, len, ch0, fg0, bg0)
          else
            local parts = {}
            for t = 0, len - 1 do parts[#parts + 1] = cch[si + t] end
            calls = calls + emitText(d, sx, y, table.concat(parts), fg0, bg0)
          end
          -- коммит спана в prev
          for t = 0, len - 1 do
            local k = si + t
            pch[k], pfg[k], pbg[k] = cch[k], cfg[k], cbg[k]
          end
          sx = gx
          if calls >= maxCalls then
            return false -- бюджет исчерпан, продолжим при следующем вызове
          end
        end
        x = xEnd
      end
    end
  end
  return true
end

function screen.invalidate()
  screen.prev = nil -- следующий flush перерисует весь кадр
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
      screen.cells = nil
      screen.prev = nil
    end
    screen.canvas.w = drv_gpu.main.w
    screen.canvas.h = drv_gpu.main.h
    screen.invalidate()
    if drv_gpu.onResize then pcall(drv_gpu.onResize, drv_gpu.main) end
  end
end

drv_gpu.setUtf8 = drv_gpu.setUtf8

return drv_gpu
