-- cmd: mkdir - создание каталога
return function(sh, args, io)
  if not args[1] then io.print(NV.loc.t("usage", "mkdir <dir>"), NV.theme.dimTx) return 1 end
  local ok, err = NV.vfs.mkdir(sh.abspath(args[1]))
  if not ok then io.print(NV.loc.t("err.mkdir", tostring(err)), NV.theme.err) return 1 end
  return 0
end
