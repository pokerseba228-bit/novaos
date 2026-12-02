-- cmd: music - CLI музыка
-- music list           - список треков
-- music play <файл>    - играть локальный .ntune
-- music url <адрес>    - скачать и играть трек по ссылке
-- music stop           - остановить
return function(sh, args, io)
  local tune = NV.tune
  local cmd = args[1]
  if cmd == "stop" then
    tune.stop()
    io.print(NV.loc.t("music.stopped"), NV.theme.ok)
    return 0
  elseif cmd == "list" then
    for _, dir in ipairs({ "/app/tracks", "/home" }) do
      local list = NV.vfs.list(dir)
      for name, isDir in pairs(list or {}) do
        if name:match("%.ntune$") then io.print(dir .. "/" .. name) end
      end
    end
    return 0
  elseif cmd == "play" and args[2] then
    local track, err = tune.load(sh.abspath(args[2]))
    if not track then
      io.print(NV.loc.t("music.loadfail", tostring(err)), NV.theme.err) return 1
    end
    local dur = tune.play(track)
    io.print(NV.loc.t("music.playing", track.title, string.format("%.1f", dur)),
      NV.theme.ok)
    return 0
  elseif cmd == "url" and args[2] then
    if not NV.drv_net.inet then
      io.print(NV.loc.t("err.noinet"), NV.theme.err) return 1
    end
    io.print(NV.loc.t("music.downloading"))
    local text, err = NV.drv_net.httpGet(args[2])
    if not text then
      io.print(NV.loc.t("music.loadfail", tostring(err)), NV.theme.err) return 1
    end
    local track = tune.parse(text)
    if #track.channels == 0 then
      io.print(NV.loc.t("music.loadfail", "no channels"), NV.theme.err) return 1
    end
    local dur = tune.play(track)
    io.print(NV.loc.t("music.playing", track.title, string.format("%.1f", dur)),
      NV.theme.ok)
    return 0
  else
    io.print(NV.loc.t("usage",
      "music [list|play <file>|url <url>|stop]"), NV.theme.dimTx)
    return 1
  end
end
