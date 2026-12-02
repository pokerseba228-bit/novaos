-- cmd: chat - отправка сообщения через linked card (получение - в GUI чате)
return function(sh, args, io)
  if not NV.drv_net.link then
    io.print(NV.loc.t("err.nolink"), NV.theme.err) return 1
  end
  if not args[1] then
    io.print(NV.loc.t("usage", "chat <text>"), NV.theme.dimTx) return 1
  end
  local ok, err = NV.drv_net.linkSend(table.concat(args, " "))
  if ok then
    io.print(NV.loc.t("chat.sent"), NV.theme.ok)
    return 0
  end
  io.print(NV.loc.t("chat.fail", tostring(err)), NV.theme.err) return 1
end
