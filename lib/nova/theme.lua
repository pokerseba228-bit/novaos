-- NovaOS lib: theme - темы оформления.
-- Две встроенные палитры: "dark" (Industrial - тёмная сталь + янтарь)
-- и "light" (Paper - светлая бумага + медь). Переключение:
--   theme.setMode("dark"|"light")  theme.toggle()
-- Выбор сохраняется в nova.cfg (поле theme) и применяется при загрузке
-- через theme.init(cfg). Палитра меняет поля ТАБЛИЦЫ на месте, поэтому
-- все модули, держащие ссылку T = NV.theme, сразу видят новые цвета.
-- Цвета 0xRRGGBB (GPU depth 8).
local theme = {}

-- тон-разнообразие: палитры различают фон стола, панели, содержимого,
-- полей ввода, выделения и кнопок; у активной рамки окна свой тон.
local DARK = {
  desktop   = 0x15181d, -- фон рабочего стола
  desktopTx = 0x50585f, -- текст-водяной знак на столе
  panel     = 0x22262c, -- панели, таскбар, меню
  panelTx   = 0xb8c0c7,
  border    = 0x39414a, -- рамка неактивного окна
  borderAct = 0xa8721f, -- рамка активного окна (приглушённый янтарь)
  titleAct  = 0xd88a2b, -- заголовок активного окна
  titleActT = 0x14161a,
  titleIna  = 0x2b3138, -- заголовок неактивного
  titleInaT = 0x8f97a0,
  content   = 0x1c2025, -- фон содержимого окна
  contentTx = 0xd7dde3, -- основной текст
  dimTx     = 0x7d858e, -- приглушённый текст
  accent    = 0xe8a13c, -- янтарный акцент (курсор, выделение, прогресс)
  accentTx  = 0x14161a,
  select    = 0x4a3410, -- выделение в списках (тёмный янтарь)
  selectTx  = 0xffcf8a,
  btn       = 0x2e343b, -- кнопка
  btnTx     = 0xe2e8ee,
  btnHover  = 0x3a414a,
  ok        = 0x6fae4a, -- успех
  err       = 0xd95543, -- ошибка
  warn      = 0xd8a12b, -- предупреждение
  info      = 0x5c8fd6, -- информационный (версии, ссылки)
  inputBg   = 0x121519, -- поля ввода, строки лога
  scroll    = 0x31373e, -- скроллбар
}

local LIGHT = {
  desktop   = 0xd6dce1,
  desktopTx = 0x87919a,
  panel     = 0xc2c9d0,
  panelTx   = 0x272e34,
  border    = 0x99a3ac,
  borderAct = 0xb5761c,
  titleAct  = 0xd88a2b,
  titleActT = 0x1d1a15,
  titleIna  = 0xaab3bb,
  titleInaT = 0x3a424a,
  content   = 0xeceff2,
  contentTx = 0x21262b,
  dimTx     = 0x64707a,
  accent    = 0xa8671a,
  accentTx  = 0xffffff,
  select    = 0xf3d9a9,
  selectTx  = 0x54380c,
  btn       = 0xd5dbe0,
  btnTx     = 0x21262b,
  btnHover  = 0xbfc7cf,
  ok        = 0x3c8a3c,
  err       = 0xbb4433,
  warn      = 0xa8790b,
  info      = 0x2e6ca8,
  inputBg   = 0xf8fafc,
  scroll    = 0xccd3da,
}

local palettes = { dark = DARK, light = LIGHT }

-- Применить палитру: копирует поля в theme на месте.
-- Неизвестное имя = тёмная (совместимость со старым cfg "industrial").
function theme.setMode(mode)
  local p = palettes[mode] or DARK
  for k, v in pairs(p) do theme[k] = v end
  theme.mode = palettes[mode] and mode or "dark"
  theme.rows = { ok = theme.ok, err = theme.err, warn = theme.warn }
  return theme.mode
end

function theme.toggle()
  return theme.setMode(theme.mode == "dark" and "light" or "dark")
end

-- Применить тему из конфига при загрузке ОС
function theme.init(cfg)
  local t = cfg and cfg.theme
  if t == "light" then return theme.setMode("light") end
  return theme.setMode("dark")
end

return theme
