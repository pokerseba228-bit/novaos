-- cmd: rm - удаление файла/каталога (rm -r <dir>)
return function(sh, args, io)
  local recursive = false
  local target
  for _, a in ipairs(args) do
    if a == "-r" or a == "-rf" then recursive = true
    else target = a end
  end
  if not target then io.print(NV.loc.t("usage", "rm [-r] <path>"), NV.theme.dimTx) return 1 end
  local path = sh.abspath(target)
  if not NV.vfs.exists(path) then
    io.print(NV.loc.t("err.nofile", path), NV.theme.err) return 1
  end
  if NV.vfs.isDir(path) and not recursive then
    io.print(NV.loc.t("err.isdir", path), NV.theme.err) return 1
  end
  local ok, err = NV.vfs.remove(path)
  if not ok then io.print(NV.loc.t("err.remove", tostring(err)), NV.theme.err) return 1 end
  return 0
end
