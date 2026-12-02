-- cmd: clear - очистка экрана терминала
return function(sh, args, io)
  if io.clear then io.clear() end
  return 0
end
