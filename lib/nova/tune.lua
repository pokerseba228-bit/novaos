-- NovaOS lib: tune - NovaTune: формат синтез-треков для звуковой карты
-- NTUNE1 <title> [loop]
-- C <idx> <wave> <vol>     - канал (1..8), wave: sine|square|triangle|sawtooth|noise
-- N <note|freq> <ms>       - нота (A4, C#5 или частота Гц) в текущем канале
-- D <ms>                   - пауза в текущем канале
-- Каналы играют параллельно, каждый со своей линией времени.
local tune = {
  WAVES = { sine = true, square = true, triangle = true, sawtooth = true, noise = true },
}

function tune.parse(text)
  local track = { title = "untitled", loop = false, channels = {} }
  local cur = nil
  for line in text:gmatch("([^\r\n]+)") do
    line = line:gsub("^%s+", ""):gsub("%s+$", "")
    if line:sub(1, 1) ~= "#" and #line > 0 then
      local head = line:match("^(%S+)") or ""
      if head == "NTUNE1" then
        local rest = line:sub(8)
        track.title = (rest:match("^(%S+)") or "untitled"):gsub("_", " ")
        track.loop = rest:find("loop", 1, true) ~= nil
      elseif head == "C" then
        local idx, wave, vol = line:match("^C%s+(%d+)%s+(%S+)%s+([%d%.]+)")
        if idx then
          cur = {
            idx = math.max(1, math.min(8, tonumber(idx))),
            wave = tune.WAVES[wave] and wave or "square",
            vol = tonumber(vol) or 0.5,
            notes = {},
          }
          track.channels[#track.channels + 1] = cur
        end
      elseif head == "N" and cur then
        local n, ms = line:match("^N%s+([%w#%.]+)%s+(%d+)")
        if n then
          cur.notes[#cur.notes + 1] = { f = NV.drv_snd.noteFreq(n), d = tonumber(ms) }
        end
      elseif head == "D" and cur then
        local ms = line:match("^D%s+(%d+)")
        if ms then
          cur.notes[#cur.notes + 1] = { f = 0, d = tonumber(ms) }
        end
      end
    end
  end
  return track
end

function tune.duration(track)
  local total = 0
  for _, ch in ipairs(track.channels) do
    local t = 0
    for _, n in ipairs(ch.notes) do t = t + n.d end
    if t > total then total = t end
  end
  return total / 1000
end

-- Проигрывание через звуковую карту: раскладываем по каналам пачками <=4с
function tune.play(track, opts)
  opts = opts or {}
  if not NV.drv_snd.card then
    -- fallback: последовательный beep по главному каналу
    local ch0 = track.channels[1]
    if ch0 then
      local notes = {}
      for _, n in ipairs(ch0.notes) do
        if n.f and n.f > 0 then
          notes[#notes + 1] = { f = n.f, w = ch0.wave, d = math.min(n.d, 300),
            v = ch0.vol }
        end
      end
      NV.drv_snd.playSeq(notes)
    end
    return tune.duration(track)
  end
  local card = NV.drv_snd.card
  local started = computer.uptime()
  for _, ch in ipairs(track.channels) do
    local batch = {}
    local t = 0
    local chIdx = ch.idx
    batch[#batch + 1] = function()
      card.open(chIdx)
      card.setWave(chIdx, NV.drv_snd.waveCode(ch.wave))
      card.setVolume(chIdx, ch.vol)
      card.setADSR(chIdx, 10, 40, 0.8, 60)
    end
    for _, n in ipairs(ch.notes) do
      if n.f > 0 then
        batch[#batch + 1] = function()
          card.setFrequency(chIdx, n.f)
        end
      end
      batch[#batch + 1] = function() card.delay(n.d) end
      t = t + n.d
      if t >= 3800 then
        NV.drv_snd.pushBatch(batch, t)
        batch = {}
        t = 0
        batch[1] = function() card.open(chIdx) end
      end
    end
    batch[#batch + 1] = function() card.close(chIdx) end
    if t > 0 then NV.drv_snd.pushBatch(batch, t) end
  end
  return tune.duration(track)
end

function tune.stop()
  NV.drv_snd.stopAll()
end

function tune.load(path)
  local text, err = NV.vfs.readAll(path)
  if not text then return nil, err end
  local track = tune.parse(text)
  if #track.channels == 0 then return nil, "no channels in track" end
  return track
end

return tune
