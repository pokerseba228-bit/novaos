-- cmd: date - дата и время
return function(sh, args, io)
  io.print(os.date("%Y-%m-%d %H:%M:%S") .. "  (uptime " ..
    string.format("%.1f", computer.uptime()) .. "s)")
  return 0
end
