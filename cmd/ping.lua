-- cmd: ping - проверка доступности хоста через HTTP (ICMP в OC недоступен)
return function(sh, args, io)
  if not args[1] then io.print(NV.loc.t("usage", "ping <host|url>"), NV.theme.dimTx) return 1 end
  if not NV.drv_net.inet then
    io.print(NV.loc.t("err.noinet"), NV.theme.err) return 1
  end
  local host = args[1]
  local url = host
  if not url:match("^https?://") then url = "https://" .. url end
  local t0 = computer.uptime()
  local data, err = NV.drv_net.httpGet(url, nil)
  local dt = (computer.uptime() - t0) * 1000
  if data then
    io.print(NV.loc.t("ping.ok", host, string.format("%.0f", dt), #data), NV.theme.ok)
    return 0
  end
  io.print(NV.loc.t("ping.fail", host, tostring(err), string.format("%.0f", dt)), NV.theme.err)
  return 1
end
