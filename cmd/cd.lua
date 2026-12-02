-- cmd: cd - смена каталога
return function(sh, args, io)
  local path = args[1] and sh.abspath(args[1]) or sh.env.HOME
  if not NV.vfs.exists(path) then
    io.print(NV.loc.t("err.nofile", path), NV.theme.err) return 1
  end
  if not NV.vfs.isDir(path) then
    io.print(NV.loc.t("err.notdir", path), NV.theme.err) return 1
  end
  sh.env.PWD = path
  return 0
end
