-- cmd: whoami - имя пользователя
return function(sh, args, io)
  io.print(sh.env.NICK .. "@nova")
  return 0
end
