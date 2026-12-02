-- NovaOS lib: drv_input - клавиатура и мышь: нормализация событий OC
-- Настоящий OC шлёт клавиатуру как key_down(keyboard, char, code, player),
-- мышь как touch/drag/drop(screen, x, y, button, player). char приходит
-- ЧИСЛОМ (Machine.convertArg: Character -> Integer); драйвер к тому же
-- принимает строку - на всякий случай (некоторые сборки передают строкой).
local drv_input = {
  keys = {},        -- keyboard addr -> {down={code=true}, ctrl=, shift=, alt=}
  lastKeyboards = {},
  keyNames = {
    [1] = "escape", [2] = "1", [3] = "2", [4] = "3", [5] = "4", [6] = "5",
    [7] = "6", [8] = "7", [9] = "8", [10] = "9", [11] = "0", [12] = "minus",
    [13] = "equals", [14] = "backspace", [15] = "tab",
    [16] = "q", [17] = "w", [18] = "e", [19] = "r", [20] = "t", [21] = "y",
    [22] = "u", [23] = "i", [24] = "o", [25] = "p", [26] = "lbracket",
    [27] = "rbracket", [28] = "enter", [29] = "lctrl", [30] = "a", [31] = "s",
    [32] = "d", [33] = "f", [34] = "g", [35] = "h", [36] = "j", [37] = "k",
    [38] = "l", [39] = "semicolon", [40] = "apostrophe", [41] = "grave",
    [42] = "lshift", [43] = "backslash", [44] = "z", [45] = "x", [46] = "c",
    [47] = "v", [48] = "b", [49] = "n", [50] = "m", [51] = "comma",
    [52] = "period", [53] = "slash", [54] = "rshift", [55] = "numpadmult",
    [56] = "lalt", [57] = "space", [58] = "capslock", [59] = "f1",
    [60] = "f2", [61] = "f3", [62] = "f4", [63] = "f5", [64] = "f6",
    [65] = "f7", [66] = "f8", [67] = "f9", [68] = "f10", [87] = "f11",
    [88] = "f12", [156] = "numpadenter", [157] = "rctrl", [160] = "rshift",
    [184] = "ralt", [200] = "up", [203] = "left", [205] = "right",
    [208] = "down", [201] = "pageup", [209] = "pagedown", [210] = "insert",
    [211] = "delete", [199] = "home", [207] = "end", [197] = "pause",
    [198] = "numlock",
  },
}

function drv_input.state(kb)
  local s = drv_input.keys[kb]
  if not s then
    s = { down = {}, ctrl = false, shift = false, alt = false }
    drv_input.keys[kb] = s
  end
  return s
end

-- char из key_down к числу-кодпойнту: число проходит как есть, строка ->
-- код первого UTF-8 символа (копия кодов utf8.char в обратную сторону),
-- пустая/нулевая строка -> nil (непечатаемые клавиши: стрелки, enter...).
function drv_input.charToCode(char)
  if type(char) == "number" then return char end
  if type(char) == "string" and #char > 0 then
    local b = char:byte(1)
    if not b or b == 0 then return nil end
    if b < 0x80 then return b end
    if b >= 0xC0 and b < 0xE0 then
      return (b % 0x20) * 0x40 + (char:byte(2) or 0) % 0x40
    elseif b >= 0xE0 and b < 0xF0 then
      return (b % 0x10) * 0x1000 + (char:byte(2) or 0) % 0x40 * 0x40
        + (char:byte(3) or 0) % 0x40
    elseif b >= 0xF0 and b < 0xF8 then
      return (b % 0x8) * 0x40000 + (char:byte(2) or 0) % 0x40 * 0x1000
        + (char:byte(3) or 0) % 0x40 * 0x40 + (char:byte(4) or 0) % 0x40
    end
  end
  return nil
end

-- Установить обработчики в ev
function drv_input.install()
  local ev, wm = NV.ev, NV.wm
  -- ВНИМАНИЕ (ГЛАВНЫЙ УРОК КЛАВИАТУРЫ): настоящий OC шлёт имена сигналов
  -- в snake_case: key_down/key_up (см. Keyboard.scala и документацию).
  -- Раньше мы слушали только keyDown/keyUp (как слал старый эмулятор) -
  -- в игре слушателей не было вовсе, клавиатура была мёртвой. Мыши при
  -- этом повезло: touch/drag/drop в OC называются одинаково в обоих
  -- регистрах. Слушаем ОБА варианта имен.
  local function onKeyDown(_, kb, char, code, player)
    local s = drv_input.state(kb)
    s.down[code] = true
    local name = drv_input.keyNames[code]
    if name == "lctrl" or name == "rctrl" then s.ctrl = true end
    if name == "lshift" or name == "rshift" then s.shift = true end
    if name == "lalt" or name == "ralt" then s.alt = true end
    if wm then wm.key(kb, drv_input.charToCode(char), code, name, player) end
  end
  local function onKeyUp(_, kb, char, code, player)
    local s = drv_input.state(kb)
    s.down[code] = nil
    local name = drv_input.keyNames[code]
    if name == "lctrl" or name == "rctrl" then s.ctrl = false end
    if name == "lshift" or name == "rshift" then s.shift = false end
    if name == "lalt" or name == "ralt" then s.alt = false end
  end
  ev.on("key_down", onKeyDown)
  ev.on("keyDown", onKeyDown) -- совместимость: старый эмулятор/сборки
  ev.on("key_up", onKeyUp)
  ev.on("keyUp", onKeyUp)    -- совместимость: старый эмулятор/сборки
  -- ВНИМАНИЕ: настоящий OC кладёт в сигналы мыши ПЕРВЫМ аргументом адрес
  -- экрана: touch(screen, x, y, button, player). Раньше мы читали
  -- touch(x, y, ...) и в координату x попадала строка-адрес: все сравнения
  -- координат падали ("attempt to compare string with number"), pcall в
  -- ev.dispatch молча глотал ошибки - мышь выглядела полностью мёртвой.
  -- ВТОРАЯ ЛОВУШКА (клики "сквозь окна" при двух мониторах): при втором
  -- экране-панели OC шлёт touch с его адресом и его координатами. Драйвер
  -- раньше выбрасывал адрес - и клик по ПАНЕЛИ рисовался как клик по тем же
  -- координатам ГЛАВНОГО экрана: окна открывались/закрывались "сами".
  -- События не с главного экрана отбрасываем (панель информационная).
  local function fromMainScreen(screenAddr)
    local g = NV.drv_gpu
    -- у дисплея .addr - адрес GPU, а touch/drag/drop несут адрес ЭКРАНА
    -- (поле .screen) - сверяем именно с ним
    local main = g and g.main and g.main.screen or nil
    return (not main) or screenAddr == main
  end
  ev.on("touch", function(_, screenAddr, x, y, button, player)
    if not fromMainScreen(screenAddr) then return end
    if wm then wm.mouse("touch", x, y, button, player) end
  end)
  ev.on("drag", function(_, screenAddr, x, y, button, player)
    if not fromMainScreen(screenAddr) then return end
    if wm then wm.mouse("drag", x, y, button, player) end
  end)
  ev.on("drop", function(_, screenAddr, x, y, button, player)
    if not fromMainScreen(screenAddr) then return end
    if wm then wm.mouse("drop", x, y, button, player) end
  end)
  ev.on("clipboard", function(_, value, player)
    if wm and wm.focused then
      local win = wm.focused
      if win.proc then
        NV.kern.send(win.proc, "clipboard", value)
      end
    end
  end)
end

function drv_input.isCtrl(kb)
  local s = drv_input.keys[kb]
  return s and s.ctrl or false
end

function drv_input.isShift(kb)
  local s = drv_input.keys[kb]
  return s and s.shift or false
end

return drv_input
