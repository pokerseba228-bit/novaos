-- NovaOS lib: utf8 - работа с UTF-8 строками (кириллица в OC = 1 колонка)
local utf8 = {}
local function posrelat(i, len)
  if i < 0 then return len + i + 1 elseif i == 0 then return 1 end
  return i
end
function utf8.len(s)
  local n = 0
  local i = 1
  local l = #s
  while i <= l do
    local c = s:byte(i)
    if c < 0x80 then i = i + 1
    elseif c >= 0xC0 and c < 0xE0 then i = i + 2
    elseif c >= 0xE0 and c < 0xF0 then i = i + 3
    elseif c >= 0xF0 and c < 0xF8 then i = i + 4
    else i = i + 1 end -- invalid byte, skip
    n = n + 1
  end
  return n
end
-- Возвращает байтовый индекс N-го символа (1-based). Не существует -> #s+1
function utf8.offset(s, n)
  if n < 1 then return 1 end
  local i, k = 1, 1
  local l = #s
  while i <= l and k < n do
    local c = s:byte(i)
    if c < 0x80 then i = i + 1
    elseif c >= 0xC0 and c < 0xE0 then i = i + 2
    elseif c >= 0xE0 and c < 0xF0 then i = i + 3
    elseif c >= 0xF0 and c < 0xF8 then i = i + 4
    else i = i + 1 end
    k = k + 1
  end
  return i
end
function utf8.sub(s, i, j)
  local len = utf8.len(s)
  i = posrelat(i, len); j = posrelat(j or -1, len)
  if i > j or i > len then return "" end
  if j > len then j = len end
  local b1 = utf8.offset(s, i)
  local b2 = (j < len and (utf8.offset(s, j + 1) - 1)) or #s
  if b2 < b1 then b2 = #s end
  return s:sub(b1, b2)
end
function utf8.char(...)
  local codes = { ... }
  local out = {}
  for _, c in ipairs(codes) do
    if c < 0x80 then out[#out + 1] = string.char(c)
    elseif c < 0x800 then
      out[#out + 1] = string.char(0xC0 + math.floor(c / 0x40), 0x80 + c % 0x40)
    elseif c < 0x10000 then
      out[#out + 1] = string.char(0xE0 + math.floor(c / 0x1000),
        0x80 + math.floor(c / 0x40) % 0x40, 0x80 + c % 0x40)
    else
      out[#out + 1] = string.char(0xF0 + math.floor(c / 0x40000),
        0x80 + math.floor(c / 0x1000) % 0x40,
        0x80 + math.floor(c / 0x40) % 0x40, 0x80 + c % 0x40)
    end
  end
  return table.concat(out)
end
-- Разбивает строку на массив символов (для посторонних вычислений ширины)
function utf8.chars(s)
  local t = {}
  local i = 1
  local l = #s
  while i <= l do
    local o = utf8.offset(s, #t + 1)
    local no = utf8.offset(s, #t + 2)
    if no <= o then break end
    t[#t + 1] = s:sub(o, no - 1)
    i = no
  end
  return t
end
return utf8
