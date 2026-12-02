-- cmd: echo - печать текста
return function(sh, args, io)
  io.print(table.concat(args, " "))
  return 0
end
