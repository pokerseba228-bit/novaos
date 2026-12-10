-- NovaOS lib: drv_snd - звук: Computronics sound card (8 каналов), fallback beep
-- Движок очередей: пачки инструкций <= 4000мс с выдержкой реального времени.
local drv_snd = {
  card = nil,       -- прокси звуковой карты Computronics
  cardAddr = nil,
  totalVolume = 1.0,
  engine = { queue = {}, playing = false, nextAt = 0 },
  available = false,
}

local NOTES = { -- нота -> полутон от A4
  C = -9, ["C#"] = -8, D = -7, ["D#"] = -6, E = -5, F = -4, ["F#"] = -3,
  G = -2, ["G#"] = -1, A = 0, ["A#"] = 1, B = 2,
}
function drv_snd.noteFreq(name)
  -- "A4" | "C#5" | число-герц
  local n, oct = name:match("^([A-G]#?)(%d)$")
  if n then
    local semi = NOTES[n] + (tonumber(oct) - 4) * 12
    return 440 * (2 ^ (semi / 12))
  end
  return tonumber(name)
end

function drv_snd.scan()
  drv_snd.card, drv_snd.cardAddr = nil, nil
  for addr in component.list("sound") do
    local p = component.proxy(addr)
    -- ОТБРАКОВКА МУСОРНОГО ПРОКСИ: на пути resume корутины гонка окружения
    -- изредка подсовывает чужой объект (см. комментарий в oc_emu
    -- component_proxy). Метод проверяем ВНУТРИ pcall-замыкания: индекс
    -- самого pcall(drv_snd.card.setTotalVolume, ...) вычисляется ДО pcall
    -- и при мусоре ронял всю загрузку.
    local okp = false
    if p then okp = pcall(function() return p.setTotalVolume ~= nil end) end
    if okp then
      drv_snd.card = p
      drv_snd.cardAddr = addr
      break
    end
  end
  drv_snd.available = drv_snd.card ~= nil
end

-- Прямой API карты (обёртки с проверками)
local WAVE = { sine = 1, square = 2, sawtooth = 3, noise = 4, triangle = 5 }
function drv_snd.waveCode(name)
  return WAVE[name] or 1
end

function drv_snd.setTotalVolume(v)
  drv_snd.totalVolume = v or 1
  local card = drv_snd.card
  if card then
    -- индекс метода - внутри замыкания: мусорный прокси не роняет ОС
    pcall(function() card:setTotalVolume(drv_snd.totalVolume) end)
  end
end

-- ---------- Низкоуровневое построение партии ----------
-- issue: отправка пачки инструкций в карту
local function cardIssue(batch)
  local c = drv_snd.card
  if not c then return false end
  for _, ins in ipairs(batch) do
    pcall(ins) -- каждая инструкция - закрытие на методы карты
  end
  pcall(c.process)
  return true
end

-- Добавить в очередь движка: batch = список функций-инструкций, dur = мс
function drv_snd.pushBatch(batch, dur)
  local eng = drv_snd.engine
  eng.queue[#eng.queue + 1] = { batch = batch, dur = dur }
  if not eng.playing then
    eng.playing = true
    eng.nextAt = computer.uptime()
    if NV.kern and not NV._sndTimer then
      NV._sndTimer = NV.kern.every(0.1, drv_snd.tick)
    end
  end
end

function drv_snd.stopAll()
  local eng = drv_snd.engine
  eng.queue = {}
  eng.playing = false
  local c = drv_snd.card
  if c then
    for ch = 1, 8 do
      pcall(function() c:close(ch) end)
    end
    pcall(function() c:process() end)
  end
end

function drv_snd.tick()
  local eng = drv_snd.engine
  if not eng.playing then
    if NV._sndTimer and NV.kern then
      NV.kern.cancelTimer(NV._sndTimer)
      NV._sndTimer = nil
    end
    return
  end
  if computer.uptime() < eng.nextAt then return end
  local item = eng.queue[1]
  if not item then
    eng.playing = false
    return
  end
  table.remove(eng.queue, 1)
  cardIssue(item.batch)
  -- следующая пачка: чуть раньше конца звучания текущей (без стыков)
  eng.nextAt = computer.uptime() + math.max(0.05, item.dur / 1000 - 0.08)
end

-- ---------- SFX-пресеты ----------
-- sfx(name): boot|click|open|close|error|notify|ok
local SFX = {
  boot = {
    { f = 523.25, w = "sine",   v = 0.5, d = 90 },
    { f = 659.25, w = "sine",   v = 0.5, d = 90 },
    { f = 783.99, w = "sine",   v = 0.5, d = 90 },
    { f = 1046.5, w = "sine",   v = 0.6, d = 220 },
  },
  click = { { f = 1250, w = "square", v = 0.12, d = 30 } },
  open  = { { f = 700, w = "triangle", v = 0.3, d = 60 },
            { f = 900, w = "triangle", v = 0.3, d = 60 } },
  close = { { f = 900, w = "triangle", v = 0.3, d = 60 },
            { f = 600, w = "triangle", v = 0.3, d = 60 } },
  error = { { f = 220, w = "sawtooth", v = 0.5, d = 160 },
            { f = 185, w = "sawtooth", v = 0.5, d = 200 } },
  notify = { { f = 880, w = "sine", v = 0.4, d = 100 },
             { f = 1174.7, w = "sine", v = 0.4, d = 140 } },
  ok = { { f = 660, w = "square", v = 0.3, d = 70 },
         { f = 990, w = "square", v = 0.3, d = 110 } },
}

function drv_snd.sfx(name)
  local preset = SFX[name]
  if not preset then return end
  if drv_snd.card then
    local batch, t = {}, 0
    for i, n in ipairs(preset) do
      local ch = 1
      batch[#batch + 1] = function()
        drv_snd.card.open(ch)
        drv_snd.card.setWave(ch, drv_snd.waveCode(n.w))
        drv_snd.card.setFrequency(ch, n.f)
        drv_snd.card.setVolume(ch, n.v)
        drv_snd.card.setADSR(ch, 5, math.min(40, n.d / 3), 0.7, math.min(60, n.d / 2))
      end
      batch[#batch + 1] = function() drv_snd.card.delay(n.d) end
      t = t + n.d
    end
    batch[#batch + 1] = function()
      drv_snd.card.close(1)
    end
    drv_snd.pushBatch(batch, t)
  else
    -- fallback: computer.beep - частота, длительность в секундах
    local n = preset[1]
    pcall(computer.beep, n.f, math.min(0.3, n.d / 1000))
  end
end

-- Проиграть последовательность нот: notes = { {f=,w=,v=,d=}, ... } по каналам
-- Ноты идут последовательно на одном канале; poly = каждая нота свой канал
function drv_snd.playSeq(notes, opts)
  opts = opts or {}
  if drv_snd.card then
    local batch = {}
    local t = 0
    local ch = opts.channel or 1
    batch[#batch + 1] = function()
      drv_snd.card.open(ch)
      drv_snd.card.setVolume(ch, opts.volume or 0.5)
    end
    for _, n in ipairs(notes) do
      batch[#batch + 1] = function()
        drv_snd.card.setWave(ch, drv_snd.waveCode(n.w or "square"))
        drv_snd.card.setFrequency(ch, n.f)
      end
      batch[#batch + 1] = function() drv_snd.card.delay(n.d) end
      t = t + n.d
      if t >= 3800 then
        -- разрезаем пачку по лимиту очереди
        drv_snd.pushBatch(batch, t)
        batch, t = {}, 0
        local cch = ch
        batch[#batch + 1] = function() drv_snd.card.open(cch) end
      end
    end
    batch[#batch + 1] = function() drv_snd.card.close(ch) end
    if t > 0 then drv_snd.pushBatch(batch, t) end
  else
    for _, n in ipairs(notes) do
      pcall(computer.beep, n.f, math.min(0.5, n.d / 1000))
    end
  end
end

return drv_snd
