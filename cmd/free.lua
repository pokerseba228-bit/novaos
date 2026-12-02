-- cmd: free - память
return function(sh, args, io)
  local tm = computer.totalMemory()
  local fm = computer.freeMemory()
  io.print(NV.loc.t("free.line", math.floor(fm / 1024), math.floor(tm / 1024),
    math.floor(fm * 100 / math.max(1, tm))))
  return 0
end
