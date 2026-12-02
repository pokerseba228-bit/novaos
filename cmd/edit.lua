-- cmd: edit - открыть редактор
return function(sh, args, io)
  if not args[1] then io.print(NV.loc.t("usage", "edit <file>"), NV.theme.dimTx) return 1 end
  local path = sh.abspath(args[1])
  NV.wm.launch("editor", path)
  return 0
end
