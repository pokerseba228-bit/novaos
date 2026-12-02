-- NovaOS lib: ev - шина событий: единственный потребитель computer.pullSignal
-- Маршрутизация: слушатели по типу события, доставка в окна через wm,
-- почтовые ящики процессов через kern, аппаратные события (компоненты).
local ev = {
  listeners = {},  -- etype -> {fn,...}
  hooks = {},      -- fn(evtype, ...) на ВСЕ события (wm, input)
}

function ev.on(etype, fn)
  if not ev.listeners[etype] then ev.listeners[etype] = {} end
  local l = ev.listeners[etype]
  for _, f in ipairs(l) do if f == fn then return fn end end
  l[#l + 1] = fn
  return fn
end

function ev.off(etype, fn)
  local l = ev.listeners[etype]
  if not l then return end
  for i, f in ipairs(l) do
    if f == fn then table.remove(l, i) return end
  end
end

function ev.hook(fn)
  ev.hooks[#ev.hooks + 1] = fn
  return fn
end

function ev.unhook(fn)
  for i, f in ipairs(ev.hooks) do
    if f == fn then table.remove(ev.hooks, i) return true end
  end
  return false
end

-- Внутренние события распределяются сразу же (синхронно)
function ev.emit(etype, ...)
  local l = ev.listeners[etype]
  if l then
    for i = #l, 1, -1 do
      local ok, err = pcall(l[i], etype, ...)
      if not ok then
        ev.lastError = err
      end
    end
  end
end

-- Доставка события: хуки -> слушатели -> почтовые ящики всех процессов
function ev.dispatch(etype, ...)
  for _, fn in ipairs(ev.hooks) do
    pcall(fn, etype, ...)
  end
  local l = ev.listeners[etype]
  if l then
    for i = #l, 1, -1 do
      local ok, err = pcall(l[i], etype, ...)
      if not ok then ev.lastError = err end
    end
  end
  -- broadcast в процессы (опционально: процессы сами фильтруют)
  for pid, p in pairs(NV.kern.procs) do
    if p.kind ~= "dead" and p.wants and p.wants[etype] then
      NV.kern.send(pid, etype, ...)
    end
  end
end

-- Главный насос: тянет сигналы OC и запускает внутренние таймеры
function ev.pump(timeout)
  local sig = { computer.pullSignal(timeout or 0.05) }
  if #sig > 0 and sig[1] then
    ev.dispatch(sig[1], table.unpack(sig, 2, #sig))
  end
end

return ev
