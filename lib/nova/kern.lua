-- NovaOS lib: kern - кооперативный планировщик процессов на корутинах
-- Процесс = корутина + почтовый ящик событий. Сигналы OC тянет только ev.pump.
local kern = {
  procs = {},      -- pid -> proc
  nextpid = 1,
  timers = {},     -- {id, interval, next, fn, pid}
  nexttid = 1,
  stack = {},      -- стек pid выполняющихся процессов (для вложенных spawn)
  onDeath = nil,   -- колбэк (wm закрывает окно процесса)
}

local function newproc(name, fn, kind)
  local pid = kern.nextpid
  kern.nextpid = pid + 1
  local p = {
    pid = pid, name = name or ("proc" .. pid),
    co = coroutine.create(fn),
    status = "ready",     -- ready | wait | dead
    tnext = nil,          -- время пробуждения (sleep)
    inbox = {}, inboxn = 0,
    kind = kind or "app", -- app | sys
  }
  kern.procs[pid] = p
  return p
end

function kern.spawn(name, fn, ...)
  local p = newproc(name, fn)
  local args = { ... }
  kern.resumeProc(p, table.unpack(args, 1, #args))
  return p.pid
end

function kern.resumeProc(p, ...)
  kern.stack[#kern.stack + 1] = p.pid
  local ok, res = coroutine.resume(p.co, ...)
  kern.stack[#kern.stack] = nil
  if coroutine.status(p.co) == "dead" then
    p.status = "dead"
    if not ok then
      p.error = tostring(res)
      if kern.onDeath then kern.onDeath(p, true) end
      return
    end
    if kern.onDeath then kern.onDeath(p, false) end
    return
  end
  if not ok then
    p.status = "dead"
    p.error = tostring(res)
    if kern.onDeath then kern.onDeath(p, true) end
    return
  end
  p.status = res or "wait"
end

function kern.kill(pid)
  local p = kern.procs[pid]
  if p and p.status ~= "dead" then
    p.status = "dead"
    if kern.onDeath then kern.onDeath(p, false) end
  end
  kern.procs[pid] = nil
end

function kern.self()
  return kern.stack[#kern.stack] or nil
end

-- Отправка события процессу в почтовый ящик
function kern.send(pid, etype, ...)
  local p = kern.procs[pid]
  if not p or p.status == "dead" then return false end
  if p.inboxn >= 64 then return false end -- переполнение: отбрасываем
  p.inboxn = p.inboxn + 1
  p.inbox[p.inboxn] = { e = etype, a = { ... } }
  if p.status == "wait" then p.status = "ready" end
  return true
end

-- Получить событие из своего ящика (вызов внутри процесса).
-- С таймаутом: nil, если за timeout ничего не пришло (двигает onTick
-- приложений). Раньше recv не ставил tnext - планировщик будил процесс
-- только по почте, и таймаут никогда не срабатывал.
function kern.recv(timeout)
  local pid = kern.self()
  local p = kern.procs[pid]
  if not p then error("kern.recv outside process", 2) end
  local deadline = timeout and (computer.uptime() + timeout) or nil
  while true do
    if p.inboxn > 0 then
      p.tnext = nil
      local msg = p.inbox[1]
      for i = 2, p.inboxn do p.inbox[i - 1] = p.inbox[i] end
      p.inbox[p.inboxn] = nil
      p.inboxn = p.inboxn - 1
      return msg.e, table.unpack(msg.a, 1, #msg.a)
    end
    if deadline and computer.uptime() >= deadline then
      p.tnext = nil
      return nil -- таймаут без события
    end
    if deadline then p.tnext = deadline end
    coroutine.yield("wait")
    p.tnext = nil
  end
end

-- Пауза процесса (события продолжают накапливаться в ящик)
function kern.sleep(t)
  local pid = kern.self()
  local p = kern.procs[pid]
  if not p then error("kern.sleep outside process", 2) end
  p.tnext = computer.uptime() + (t or 0)
  coroutine.yield("wait")
  p.tnext = nil
end

-- Периодический таймер: fn вызывается в контексте главного цикла
function kern.every(interval, fn)
  local id = kern.nexttid
  kern.nexttid = id + 1
  kern.timers[#kern.timers + 1] = {
    id = id, interval = interval, next = computer.uptime() + interval, fn = fn,
  }
  return id
end

function kern.cancelTimer(id)
  for i, t in ipairs(kern.timers) do
    if t.id == id then table.remove(kern.timers, i) return true end
  end
  return false
end

function kern.fireTimers()
  local now = computer.uptime()
  for i = #kern.timers, 1, -1 do
    local t = kern.timers[i]
    if now >= t.next then
      t.next = now + t.interval
      local ok, err = pcall(t.fn)
      if not ok then kern.cancelTimer(t.id) end
    end
  end
end

-- Один шаг планировщика: будим спящие/ожидающие, резюмируем готовые
function kern.step()
  local now = computer.uptime()
  for pid, p in pairs(kern.procs) do
    if p.status == "wait" then
      local due = p.tnext and now >= p.tnext
      local hasMail = p.inboxn > 0
      if due then p.tnext = nil end
      if due or hasMail then
        p.status = "ready"
        if due and p.inboxn == 0 then
          kern.resumeProc(p, "nv_wake")
        else
          kern.resumeProc(p)
        end
      end
    elseif p.status == "ready" then
      kern.resumeProc(p)
    end
  end
end

function kern.aliveCount()
  local n = 0
  for _, p in pairs(kern.procs) do
    if p.status ~= "dead" then n = n + 1 end
  end
  return n
end

function kern.list()
  local out = {}
  for pid, p in pairs(kern.procs) do
    out[#out + 1] = {
      pid = pid, name = p.name, status = p.status, kind = p.kind,
      error = p.error,
    }
  end
  table.sort(out, function(a, b) return a.pid < b.pid end)
  return out
end

return kern
