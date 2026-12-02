-- cmd: cat - печать файла
return function(sh, args, io)
  if not args[1] then io.print(NV.loc.t("usage", "cat <file>"), NV.theme.dimTx) return 1 end
  local path = sh.abspath(args[1])
  local data, err = NV.vfs.readAll(path)
  if not data then io.print(NV.loc.t("err.read", tostring(err)), NV.theme.err) return 1 end
  io.print(data)
  return 0
end
