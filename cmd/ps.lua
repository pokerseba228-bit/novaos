-- cmd: ps - список процессов
return function(sh, args, io)
  io.print(string.format("%-5s %-24s %s", "PID", NV.loc.t("ps.name"),
    NV.loc.t("ps.state")), NV.theme.accent)
  for _, p in ipairs(NV.kern.list()) do
    local state = p.error and ("ERROR: " .. p.error) or p.status
    io.print(string.format("%-5d %-24s %s", p.pid, p.name, state),
      p.error and NV.theme.err or nil)
  end
  return 0
end
