-- NovaOS lib: drv_net - сеть: HTTP через интернет-карту, linked card чат
-- read() карты возвращает "" пока данных нет и nil на EOF - не блокирует надолго.
local drv_net = {
  inet = nil,
  link = nil,
  linkAddr = nil,
  nick = "user",
}

function drv_net.scan()
  drv_net.inet = nil
  for addr in component.list("internet") do
    drv_net.inet = component.proxy(addr)
    break
  end
  drv_net.link, drv_net.linkAddr = nil, nil
  for addr in component.list("linked_card") do
    drv_net.link = component.proxy(addr)
    drv_net.linkAddr = addr
    break
  end
end

-- ---------- URL helpers ----------
function drv_net.fixURL(url)
  -- pastebin.com/XXXX -> raw; pastebin.com/raw/XXXX как есть; github raw как есть
  url = url:gsub("^https?://pastebin%.com/raw/", "https://pastebin.com/raw/")
  local pb = url:match("^https?://pastebin%.com/([%w]+)$")
  if pb then return "https://pastebin.com/raw/" .. pb end
  return url
end

-- ---------- HTTP GET ----------
-- cb(ch) - вызывается по мере поступления данных; ch = {state=, bytes=, total=, err=}
-- Выполняется в контексте процесса-корутины; не блокирует UI надолго.
-- Возвращает полный текст или nil, err.
function drv_net.httpGet(url, onProgress)
  local inet = drv_net.inet
  if not inet then return nil, "no internet card" end
  url = drv_net.fixURL(url)
  local h, err = inet.request(url)
  if not h then return nil, tostring(err or "request failed") end
  -- ВАЖНО: НЕ вызываем h.finishConnect() из процессов: внутри он делает
  -- computer.pullSignal, а настоящий сигнал достаётся только главному циклу
  -- (ev.pump) - в корутине процесса он не приходит, и проверка обновлений
  -- висела навсегда. Вместо этого просто опрашиваем read(): до
  -- установления соединения он возвращает "", по завершении - nil.
  local parts, total = {}, 0
  local idle = 0
  local lastYield = computer.uptime()
  while true do
    local d = h.read(8192)
    if d == nil then break end -- EOF
    if #d > 0 then
      parts[#parts + 1] = d
      total = total + #d
      idle = 0
      if onProgress then pcall(onProgress, { state = "rx", bytes = total }) end
      -- Отдаём управление планировщику даже при АКТИВНОЙ передаче:
      -- без этого скачивание большого файла монополизировало корутину и
      -- замораживало перерисовку UI (прогресс-бар не двигался).
      if computer.uptime() - lastYield > 0.05 then
        local pid = NV and NV.kern and NV.kern.self()
        local pself = pid and NV.kern.procs[pid] or nil
        if pself then
          pself.tnext = computer.uptime() + 0.01
          coroutine.yield("wait")
          pself.tnext = nil
        else
          coroutine.yield("wait") -- вне процесса: уступить главному циклу
        end
        lastYield = computer.uptime()
      end
    else
      -- данных нет: ждём, мягко уступая планировщику (0.05с за итерацию)
      idle = idle + 1
      if idle > 600 then -- ~30с
        pcall(h.close)
        return nil, "timeout"
      end
      local pid = NV and NV.kern and NV.kern.self()
      local pself = pid and NV.kern.procs[pid] or nil
      if pself then
        pself.tnext = computer.uptime() + 0.05
        coroutine.yield("wait")
        pself.tnext = nil
      else
        coroutine.yield("wait") -- вне процесса: уступить главному циклу
      end
    end
  end
  pcall(h.close)
  local code = 0
  pcall(function()
    local r = h.response()
    if type(r) == "number" then code = r end
  end)
  if code ~= 0 and (code < 200 or code >= 300) then
    return nil, "HTTP " .. tostring(code)
  end
  return table.concat(parts)
end

-- Скачивание в файл с прогрессом (внутри процесса)
function drv_net.downloadToFile(url, path, onProgress)
  local data, err = drv_net.httpGet(url, onProgress)
  if not data then return nil, err end
  local ok, werr = NV.vfs.writeAll(path, data)
  if not ok then return nil, tostring(werr or "write failed") end
  return #data
end

-- ---------- Linked card чат ----------
function drv_net.linkSend(text)
  if drv_net.link then
    local ok, err = pcall(drv_net.link.send, drv_net.nick, text)
    return ok, err
  end
  return false, "no linked card"
end

function drv_net.install()
  NV.ev.on("linked", function(_, ...)
    -- broadcast в процессы, подписанные на чат
    local args = { ... }
    for pid, p in pairs(NV.kern.procs) do
      if p.wants and p.wants["linked"] then
        NV.kern.send(pid, "linked", table.unpack(args, 1, #args))
      end
    end
  end)
end

return drv_net
