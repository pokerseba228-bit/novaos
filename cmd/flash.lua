-- cmd: flash - перепрошивка EEPROM BIOS'ом NovaOS
-- flash                     - показать текущий BIOS
-- flash /bios/novabios.lua  - прошить
return function(sh, args, io)
  local ee
  for a in component.list("eeprom") do ee = component.proxy(a) end
  if not ee then io.print(NV.loc.t("err.noeeprom"), NV.theme.err) return 1 end
  if args[1] then
    local path = sh.abspath(args[1])
    local code, err = NV.vfs.readAll(path)
    if not code then
      io.print(NV.loc.t("err.read", tostring(err)), NV.theme.err) return 1
    end
    if #code > 4096 then
      io.print(NV.loc.t("flash.toolarge", #code), NV.theme.err) return 1
    end
    io.print(NV.loc.t("flash.working"), NV.theme.warn)
    local ok, ferr = pcall(ee.set, code)
    if ok then
      io.print(NV.loc.t("flash.done", math.floor(#code)), NV.theme.ok)
      io.print(NV.loc.t("flash.rebootnote"), NV.theme.dimTx)
      return 0
    end
    io.print(NV.loc.t("flash.fail", tostring(ferr)), NV.theme.err) return 1
  end
  local label = ee.getLabel()
  local size = ee.getSize and ee.getSize() or "?"
  io.print(NV.loc.t("flash.current", tostring(label), tostring(size)))
  io.print(NV.loc.t("usage", "flash /bios/novabios.lua"), NV.theme.dimTx)
  return 0
end
