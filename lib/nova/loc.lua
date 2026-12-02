-- NovaOS lib: loc - локализация RU/EN
local loc = { lang = "en", dicts = {} }

function loc.load(lang, dict)
  loc.dicts[lang] = dict
  loc.lang = lang
end

function loc.set(lang)
  if loc.dicts[lang] then loc.lang = lang end
end

-- L("key", ...) - перевод; %1 %2 - подстановки
function loc.t(key, ...)
  local d = loc.dicts[loc.lang] or {}
  local s = d[key] or (loc.dicts.en and loc.dicts.en[key]) or key
  local n = select("#", ...)
  if n > 0 then
    for i = 1, n do
      s = s:gsub("%%" .. i, tostring((select(i, ...))))
    end
  end
  return s
end

return loc
