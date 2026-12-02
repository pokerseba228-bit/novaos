-- NovaOS lib: theme - тема "Industrial GTNH" (тёмная сталь + янтарь)
-- Цвета 0xRRGGBB (GPU depth 8)
local theme = {
  name = "industrial",
  desktop   = 0x171a1e, -- фон рабочего стола
  desktopTx = 0x565e66, -- текст-водяной знак на столе
  panel     = 0x22262b, -- панели, таскбар
  panelTx   = 0xb8c0c7,
  border    = 0x3d444c, -- рамки окон
  titleAct  = 0xd88a2b, -- заголовок активного окна (янтарь)
  titleActT = 0x14161a,
  titleIna  = 0x2c3138, -- заголовок неактивного
  titleInaT = 0x9aa2aa,
  content   = 0x1c2025, -- фон содержимого окна
  contentTx = 0xd7dde3, -- основной текст
  dimTx     = 0x7d858e, -- приглушённый текст
  accent    = 0xe8a13c, -- янтарный акцент (курсор, выделение)
  accentTx  = 0x14161a,
  select    = 0x4a3410, -- выделение в списках (тёмный янтарь)
  selectTx  = 0xffcf8a,
  btn       = 0x2e343b, -- кнопка
  btnTx     = 0xe2e8ee,
  btnHover  = 0x3a414a,
  ok        = 0x6fae4a, -- успех
  err       = 0xd95543, -- ошибка
  warn      = 0xd8a12b,
  inputBg   = 0x121519, -- поля ввода
  scroll    = 0x31373e,
  shadow    = 0x0e1013, -- тень окна
}
theme.rows = { -- строки статуса
  ok = theme.ok, err = theme.err, warn = theme.warn,
}

function theme.load(cfg)
  -- Будущие темы подгружаются из /etc/nova/theme.cfg (ser-формат)
  if cfg and type(cfg) == "table" then
    for k, v in pairs(cfg) do
      if type(v) == "number" then theme[k] = v end
    end
  end
  return theme
end

return theme
