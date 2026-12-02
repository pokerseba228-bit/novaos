-- cmd: radar - быстрый скан радара Computronics
return function(sh, args, io)
  local radar
  for a in component.list("radar") do radar = component.proxy(a) end
  if not radar then
    io.print(NV.loc.t("err.noradar"), NV.theme.err) return 1
  end
  local range = tonumber(args[1])
  local res
  if range then
    res = radar.getEntities(range)
  else
    res = radar.getEntities()
  end
  if type(res) ~= "table" then
    io.print(NV.loc.t("radar.nopower"), NV.theme.err) return 1
  end
  if #res == 0 then
    io.print(NV.loc.t("radar.clear"), NV.theme.dimTx) return 0
  end
  for _, e in ipairs(res) do
    local name = e.name or "?"
    local d = e.distance and string.format("%.1f", e.distance) or "?"
    local kind = "mob"
    if name:match("player") or type(e) == "string" then kind = "" end
    io.print(string.format("  %-24s %7s m", tostring(name), tostring(d)), NV.theme.warn)
  end
  io.print(NV.loc.t("radar.count", #res))
  return 0
end
