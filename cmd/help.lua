-- cmd: help - справка по командам
return function(sh, args, io)
  io.print("NovaOS shell " .. NV.loc.t("help.commands") .. ":", NV.theme.accent)
  local cmds = sh.commands()
  local line = ""
  for _, c in ipairs(cmds) do
    line = line .. c .. "  "
    if #line > 60 then io.print(line) line = "" end
  end
  if #line > 0 then io.print(line) end
  io.print("")
  io.print(NV.loc.t("help.keys"), NV.theme.dimTx)
  return 0
end
