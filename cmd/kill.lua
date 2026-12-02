-- cmd: kill - завершение процесса
return function(sh, args, io)
  local pid = tonumber(args[1])
  if not pid then io.print(NV.loc.t("usage", "kill <pid>"), NV.theme.dimTx) return 1 end
  local p = NV.kern.procs[pid]
  if not p then io.print(NV.loc.t("err.noproc", pid), NV.theme.err) return 1 end
  NV.kern.kill(pid)
  return 0
end
