-- cmd: ls - список файлов
return function(sh, args, io)
  local path = args[1] and sh.abspath(args[1]) or sh.env.PWD
  local list, err = NV.vfs.list(path)
  if not list then io.print(NV.loc.t("err.nodir", tostring(err)), NV.theme.err) return 1 end
  local dirs, files = {}, {}
  for name, isDir in pairs(list) do
    if isDir then dirs[#dirs + 1] = name else files[#files + 1] = name end
  end
  table.sort(dirs)
  table.sort(files)
  for _, d in ipairs(dirs) do
    io.print(d .. "/", NV.theme.accent)
  end
  for _, f in ipairs(files) do
    local size = NV.vfs.size(path .. "/" .. f)
    io.print(string.format("%-28s %7d", f, size))
  end
  io.print(NV.loc.t("ls.count", #dirs, #files), NV.theme.dimTx)
  return 0
end
