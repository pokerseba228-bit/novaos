-- cmd: pwd - текущий каталог
return function(sh, args, io)
  io.print(sh.env.PWD)
  return 0
end
