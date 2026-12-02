-- cmd: uname - информация о системе
return function(sh, args, io)
  local arch = select(2, pcall(_G._VERSION)) or _VERSION
  io.print("NovaOS " .. tostring(NV.shell.env.NV_VERSION) .. " on " .. _VERSION ..
    " (OpenComputers, GTNH)")
  return 0
end
