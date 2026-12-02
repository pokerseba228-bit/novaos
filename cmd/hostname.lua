-- cmd: hostname - имя компьютера (хранится в /etc/nova/nova.cfg)
return function(sh, args, io)
  if args[1] then
    local data = NV.vfs.readAll("/etc/nova/nova.cfg")
    local cfg = {}
    if data then
      local ok, t = pcall(NV.ser.load, data)
      if ok and type(t) == "table" then cfg = t end
    end
    cfg.hostname = args[1]
    NV.vfs.writeAll("/etc/nova/nova.cfg", NV.ser.save(cfg))
    sh.env.NICK = args[1]
    return 0
  end
  io.print(sh.env.NICK)
  return 0
end
