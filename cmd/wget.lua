-- cmd: wget - скачивание файла по HTTP
return function(sh, args, io)
  if not args[1] then io.print(NV.loc.t("usage", "wget <url> [out]"), NV.theme.dimTx) return 1 end
  local url = args[1]
  local out = args[2] or sh.abspath((url:match("[^/%?]+") or "download.bin"))
  if not NV.drv_net.inet then
    io.print(NV.loc.t("err.noinet"), NV.theme.err) return 1
  end
  io.print(NV.loc.t("wget.dl", url), NV.theme.dimTx)
  local bytes, err = NV.drv_net.downloadToFile(url, out, function(ch)
    io.print("\r" .. NV.loc.t("wget.progress", math.floor(ch.bytes / 1024)))
  end)
  if bytes then
    io.print(NV.loc.t("wget.done", out, math.floor(bytes / 1024)), NV.theme.ok)
    return 0
  end
  io.print(NV.loc.t("wget.fail", tostring(err)), NV.theme.err)
  return 1
end
