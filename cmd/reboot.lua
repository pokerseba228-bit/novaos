-- cmd: reboot/shutdown уже есть в OC computer API; обёртки NovaOS
return function(sh, args, io)
  io.print(NV.loc.t("sys.rebooting"), NV.theme.warn)
  NV.drv_snd.stopAll()
  computer.shutdown(true)
end
