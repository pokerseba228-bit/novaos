-- NovaOS lib: ser - компактная сериализация без eval/load и без экранирования
-- Формат: z;=nil  b0;/b1;=bool  n<число>;  s<len>:<байты>  t<кол-во>:<пары>
-- Длина строки гарантирует точный разбор, экранирование не требуется.
local ser = {}

function ser.save(v)
  local t = type(v)
  if v == nil then return "z;"
  elseif t == "boolean" then return (v and "b1;" or "b0;")
  elseif t == "number" then return "n" .. tostring(v) .. ";"
  elseif t == "string" then return "s" .. #v .. ":" .. v
  elseif t == "table" then
    local n = 0
    for _ in pairs(v) do n = n + 1 end
    local parts = { "t" .. n .. ":" }
    for k, val in pairs(v) do
      parts[#parts + 1] = ser.save(k)
      parts[#parts + 1] = ser.save(val)
    end
    return table.concat(parts)
  else
    error("ser.save: unsupported type " .. t)
  end
end

function ser.load(s)
  local pos = 1
  local function dec()
    local c = s:sub(pos, pos)
    if c == "z" and s:sub(pos, pos + 1) == "z;" then pos = pos + 2; return nil end
    if c == "b" then
      if s:sub(pos, pos + 2) == "b1;" then pos = pos + 3; return true end
      if s:sub(pos, pos + 2) == "b0;" then pos = pos + 3; return false end
    end
    if c == "n" then
      local e = s:find(";", pos, true)
      local num = tonumber(s:sub(pos + 1, e - 1))
      pos = e + 1
      return num
    end
    if c == "s" then
      local e = s:find(":", pos, true)
      local len = tonumber(s:sub(pos + 1, e - 1))
      pos = e + 1
      local raw = s:sub(pos, pos + len - 1)
      pos = pos + len
      return raw
    end
    if c == "t" then
      local e = s:find(":", pos, true)
      local cnt = tonumber(s:sub(pos + 1, e - 1))
      pos = e + 1
      local t = {}
      for _ = 1, cnt do
        local k = dec()
        t[k] = dec()
      end
      return t
    end
    error("ser.load: bad data at " .. pos)
  end
  return dec()
end

-- Таблица -> читаемая строка (логи, отладка)
function ser.dump(v, indent)
  indent = indent or ""
  local t = type(v)
  if t == "table" then
    local parts = { "{\n" }
    for k, val in pairs(v) do
      parts[#parts + 1] = indent .. "  [" .. tostring(k) .. "] = "
        .. ser.dump(val, indent .. "  ") .. "\n"
    end
    parts[#parts + 1] = indent .. "}"
    return table.concat(parts)
  elseif t == "string" then
    return string.format("%q", v)
  else
    return tostring(v)
  end
end

return ser
