-- cmd: sysinfo - сводка по железу
return function(sh, args, io)
  io.print("== NovaOS " .. NV.shell.env.NV_VERSION .. " ==", NV.theme.accent)
  io.print(NV.loc.t("sys.uptime", string.format("%.0f", computer.uptime())))
  io.print(NV.loc.t("sys.mem", math.floor(computer.freeMemory() / 1024),
    math.floor(computer.totalMemory() / 1024)))
  local counts = {}
  for _, t in component.list() do
    counts[t] = (counts[t] or 0) + 1
  end
  local types = {}
  for t in pairs(counts) do types[#types + 1] = t end
  table.sort(types)
  for _, t in ipairs(types) do
    io.print(string.format("  %-16s x%d", t, counts[t]))
  end
  return 0
end
