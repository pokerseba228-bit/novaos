-- NovaOS app: music - онлайн-плеер NovaTune (звуковая карта Computronics)
-- Играет локальные .ntune треки и треки по URL (прототип)
local music = {
  title = "Music",
  name = "music",
  icon = "M",
  w = 100, h = 30,
}

function music.init(win)
  local U, T, UI = NV.utf8, NV.theme, NV.ui
  win.tracks = UI.newList{}
  win.url = UI.newInput{ w = 40, value = "" }
  win.playing = nil
  win.playDur = 0
  win.playT0 = 0
  win.loop = false
  win.status = NV.drv_snd.card and NV.loc.t("mu.cardok") or NV.loc.t("mu.cardno")

  local function scanTracks()
    local items = {}
    for _, dir in ipairs({ "/app/tracks", "/home" }) do
      for name in pairs(NV.vfs.list(dir) or {}) do
        if name:match("%.ntune$") then
          items[#items + 1] = dir .. "/" .. name
        end
      end
    end
    table.sort(items)
    win.tracks.items = items
    win.dirty = true
  end

  local function startPlay(track)
    NV.tune.stop()
    win.playDur = NV.tune.play(track)
    win.playT0 = computer.uptime()
    win.playing = track.title
    win.status = NV.loc.t("mu.nowplaying", track.title)
    win.dirty = true
  end

  local function playSelected()
    local item = win.tracks.items[win.tracks.selected]
    if not item then return end
    local track, err = NV.tune.load(item)
    if not track then
      win.status = NV.loc.t("music.loadfail", tostring(err))
      NV.drv_snd.sfx("error")
      win.dirty = true
      return
    end
    NV.drv_snd.sfx("click")
    startPlay(track)
  end

  local function playURL()
    local url = win.url.value
    if #url == 0 then return end
    if not NV.drv_net.inet then
      win.status = NV.loc.t("err.noinet")
      win.dirty = true
      return
    end
    win.busy = true
    win.status = NV.loc.t("music.downloading")
    win.dirty = true
    local text, err = NV.drv_net.httpGet(url)
    win.busy = false
    if not text then
      win.status = NV.loc.t("music.loadfail", tostring(err))
      NV.drv_snd.sfx("error")
      win.dirty = true
      return
    end
    local track = NV.tune.parse(text)
    if #track.channels == 0 then
      win.status = NV.loc.t("music.loadfail", "no channels")
      win.dirty = true
      return
    end
    startPlay(track)
  end

  win.onKey = function(w, char, code, name, ctrl)
    if w.url.value and (w.focusedUrl or false) then
      UI.inputKey(w.url, char, code, name)
      if name == "enter" then playURL() end
      w.dirty = true
      return
    end
    if name == "up" or name == "down" then
      UI.listKey(w.tracks, name)
      w.dirty = true
    elseif name == "enter" then
      playSelected()
    elseif name == "escape" then
      NV.tune.stop()
      w.playing = nil
      w.status = NV.loc.t("music.stopped")
      w.dirty = true
    end
  end

  win.onMouse = function(w, typ, x, y)
    if typ ~= "touch" then return end
    if y == 1 then
      if x >= 2 and x <= 8 then playSelected()
      elseif x >= 11 and x <= 17 then
        NV.tune.stop(); w.playing = nil; w.status = NV.loc.t("music.stopped")
      elseif x >= 20 and x <= 27 then
        NV.drv_snd.setTotalVolume(math.max(0.2, NV.cfg.volume - 0.2))
        NV.cfg.volume = math.max(0.2, NV.cfg.volume - 0.2)
        NV.vfs.writeAll("/etc/nova/nova.cfg", NV.ser.save(NV.cfg))
        w.status = NV.loc.t("mu.volume", string.format("%.1f", NV.cfg.volume))
      elseif x >= 30 and x <= 37 then
        NV.drv_snd.setTotalVolume(math.min(1, NV.cfg.volume + 0.2))
        NV.cfg.volume = math.min(1, NV.cfg.volume + 0.2)
        NV.vfs.writeAll("/etc/nova/nova.cfg", NV.ser.save(NV.cfg))
        w.status = NV.loc.t("mu.volume", string.format("%.1f", NV.cfg.volume))
      end
      return
    end
    if y == 3 and x >= 5 and x < 45 then w.focusedUrl = true; w.dirty = true
    elseif y == 3 then w.focusedUrl = false end
    if y == 3 and x >= 47 and x <= 55 then playURL() end
    if y >= 5 and y <= w.h - 4 then
      UI.listMouse(w.tracks, typ, x, y, 0)
      w.dirty = true
    end
  end

  win.onTick = function(w)
    if w.playing and computer.uptime() - w.playT0 > w.playDur + 0.5 then
      if w.loop and w.tracks.items[w.tracks.selected] then
        playSelected()
      else
        w.playing = nil
        w.status = NV.loc.t("mu.done")
      end
      w.dirty = true
    end
  end

  win.paint = function(w, cv)
    local T2, U2 = NV.theme, NV.utf8
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, T2.content)
    cv:put(2, 1, " PLAY ", T2.btnTx, T2.btn)
    cv:put(11, 1, " STOP ", T2.btnTx, T2.btn)
    cv:put(20, 1, " VOL- ", T2.btnTx, T2.btn)
    cv:put(30, 1, " VOL+ ", T2.btnTx, T2.btn)
    cv:put(40, 1, U2.sub(w.status, 1, w.w - 42), T2.accent, T2.content)
    cv:put(2, 3, "URL:", T2.dimTx, T2.content)
    UI.inputDraw(w.url, cv, 6, 3, w.focusedUrl, 40)
    UI.button(cv, 47, 3, 9, NV.loc.t("mu.playurl"), { primary = true })
    if w.url.zone then w.url.zone = { x = 6, y = 3, w = 40, h = 1 } end
    UI.listDraw(w.tracks, cv, 2, 5, w.w - 4, w.h - 9)
    if w.playing then
      local frac = math.min(1, (computer.uptime() - w.playT0) / math.max(0.1, w.playDur))
      UI.progress(cv, 2, w.h - 2, w.w - 24, frac,
        string.format("%.0f/%.0fs %s", computer.uptime() - w.playT0, w.playDur,
          w.loop and "[loop]" or ""))
    else
      cv:put(2, w.h - 2, U2.sub(NV.loc.t("mu.idle"), 1, w.w - 3), T2.dimTx, T2.content)
    end
  end

  scanTracks()
  win.dirty = true
end

return music
