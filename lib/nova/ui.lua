-- NovaOS lib: ui - виджеты: кнопки, списки, поля ввода, прогресс
-- Приложения держат состояние виджетов и вызывают draw/hit вручную.
local ui = {}

local U, T = nil, nil
function ui.init()
  U = NV.utf8
  T = NV.theme
end

-- ---------- Примитивы ----------
function ui.hitRect(z, x, y)
  return x >= z.x and x < z.x + (z.w or 1) and y >= z.y and y < z.y + (z.h or 1)
end

-- Кнопка: возвращает зону попадания {x,y,w}
function ui.button(cv, x, y, w, label, opts)
  opts = opts or {}
  local bg = opts.primary and T.titleAct or (opts.danger and T.err or T.btn)
  local fg = opts.primary and T.titleActT or (opts.danger and T.titleActT or T.btnTx)
  cv:put(x, y, (" "):rep(w), fg, bg)
  local lx = x + math.floor((w - U.len(label)) / 2)
  cv:put(lx, y, label, fg, bg)
  return { x = x, y = y, w = w, h = 1 }
end

function ui.progress(cv, x, y, w, frac, label)
  local filled = math.floor(math.max(0, math.min(1, frac)) * w + 0.5)
  cv:put(x, y, ("="):rep(filled), T.accent, T.inputBg)
  cv:put(x + filled, y, ("."):rep(w - filled), T.dimTx, T.inputBg)
  if label then
    cv:put(x + w + 1, y, label, T.dimTx, T.content)
  end
end

-- ---------- Поле ввода ----------
function ui.newInput(opts)
  opts = opts or {}
  return {
    value = opts.value or "",
    w = opts.w or 20,
    onSubmit = opts.onSubmit,
    onChange = opts.onChange,
    password = opts.password,
  }
end

function ui.inputDraw(st, cv, x, y, focused, w)
  w = w or st.w
  local shown = st.password and ("*"):rep(U.len(st.value)) or st.value
  -- скролл текста чтобы курсор был виден
  local len = U.len(shown)
  local maxShow = w - 2
  local off = 0
  if len > maxShow then off = len - maxShow end
  local vis = U.sub(shown, off + 1, off + maxShow)
  cv:put(x, y, " " .. pad(vis, w - 1), T.contentTx, T.inputBg)
  if focused then
    local cx = x + 1 + math.min(U.len(vis), maxShow)
    cv:put(cx, y, "_", T.accent, T.inputBg)
  end
  st.zone = { x = x, y = y, w = w, h = 1 }
end

local function pad(s, n)
  local len = U.len(s)
  if len >= n then return U.sub(s, 1, n) end
  return s .. (" "):rep(n - len)
end

function ui.inputKey(st, char, code, name)
  if name == "backspace" then
    st.value = U.sub(st.value, 1, -2)
    if st.onChange then st.onChange(st.value) end
  elseif name == "enter" then
    if st.onSubmit then st.onSubmit(st.value) end
    return true
  elseif char and char >= 32 and char < 0x110000 then
    st.value = st.value .. U.char(char)
    if st.onChange then st.onChange(st.value) end
  end
  return false
end

-- ---------- Список со скроллом ----------
function ui.newList(opts)
  opts = opts or {}
  return {
    items = opts.items or {},
    selected = opts.selected or 1,
    top = 1,
    onSelect = opts.onSelect,
    onActivate = opts.onActivate,
  }
end

function ui.listDraw(st, cv, x, y, w, h)
  st.zone = { x = x, y = y, w = w, h = h }
  if st.selected < st.top then st.top = st.selected end
  if st.selected >= st.top + h then st.top = st.selected - h + 1 end
  if st.top < 1 then st.top = 1 end
  cv:fill(x, y, w, h, " ", T.contentTx, T.content)
  for i = 0, h - 1 do
    local idx = st.top + i
    local item = st.items[idx]
    if item then
      local isSel = idx == st.selected
      local fg = isSel and T.selectTx or T.contentTx
      local bg = isSel and T.select or T.content
      cv:put(x, y + i, pad(" " .. tostring(item), w), fg, bg)
    end
  end
  -- скроллбар
  local n = #st.items
  if n > h then
    local sbx = x + w - 1
    cv:put(sbx, y, "^", T.dimTx, T.scroll)
    cv:put(sbx, y + h - 1, "v", T.dimTx, T.scroll)
    local thumbH = math.max(1, math.floor(h * h / n))
    local thumbY = y + 1 + math.floor((h - 2) * (st.top - 1) / (n - h + 1))
    for ty = y + 1, y + h - 2 do
      cv:put(sbx, ty, ("|"), (ty >= thumbY and ty < thumbY + thumbH) and T.accent or T.dimTx, T.scroll)
    end
  end
end

function ui.listMouse(st, typ, x, y, button)
  local z = st.zone
  if not z or not ui.hitRect(z, x, y) then return false end
  local h = z.h
  local w = z.w
  local sbx = z.x + w - 1
  if x == sbx then
    -- клик по скроллбару
    if y == z.y then st.top = st.top - 1
    elseif y == z.y + h - 1 then st.top = st.top + 1
    else
      st.top = math.floor((y - z.y - 1) * (#st.items - h + 1) / math.max(1, h - 2)) + 1
    end
    st.top = math.max(1, math.min(st.top, math.max(1, #st.items - h + 1)))
    return true
  end
  local idx = st.top + (y - z.y)
  if idx >= 1 and idx <= #st.items then
    if st.selected == idx and typ == "touch" then
      if st.onActivate then st.onActivate(st.items[idx], idx) end
    else
      st.selected = idx
      if st.onSelect then st.onSelect(st.items[idx], idx) end
    end
  end
  return true
end

function ui.listKey(st, name)
  if name == "up" then
    st.selected = math.max(1, st.selected - 1)
  elseif name == "down" then
    st.selected = math.min(#st.items, st.selected + 1)
  elseif name == "enter" then
    if st.onActivate then st.onActivate(st.items[st.selected], st.selected) end
    return true
  elseif name == "pageup" then
    st.selected = math.max(1, st.selected - 10)
  elseif name == "pagedown" then
    st.selected = math.min(#st.items, st.selected + 10)
  end
  return false
end

-- ---------- Чекбокс ----------
function ui.checkbox(cv, x, y, checked, label)
  local box = checked and "[x]" or "[ ]"
  cv:put(x, y, box, checked and T.ok or T.dimTx, T.content)
  cv:put(x + 4, y, label, T.contentTx, T.content)
  return { x = x, y = y, w = 4 + U.len(label), h = 1 }
end

-- ---------- Строка заголовка вкладок/меню приложения ----------
function ui.toolbar(cv, y, items, w)
  -- items = {{label=, color=}, ...} рисуются через " | "
  local cx = 1
  for _, it in ipairs(items) do
    local seg = " " .. it.label .. " "
    cv:put(cx, y, seg, it.color or T.btnTx, T.btn)
    cx = cx + U.len(seg) + 1
    if cx >= w then break end
  end
end

return ui
