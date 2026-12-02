-- cmd: df - занятое место на устройствах
return function(sh, args, io)
  io.print(string.format("%-8s %-10s %10s %10s", NV.loc.t("df.mount"),
    NV.loc.t("df.label"), NV.loc.t("df.used"), NV.loc.t("df.total")), NV.theme.accent)
  for _, m in ipairs(NV.vfs.mounts) do
    local sp = NV.vfs.space(m.mount)
    if sp then
      io.print(string.format("%-8s %-10s %7dK %7dK%s", sp.mount,
        sp.label, math.floor(sp.used / 1024), math.floor(sp.total / 1024),
        sp.ro and " [ro]" or ""))
    end
  end
  return 0
end
