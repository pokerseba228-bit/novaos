-- cmd: cp - копирование файла/каталога
return function(sh, args, io)
  if not args[1] or not args[2] then
    io.print(NV.loc.t("usage", "cp <src> <dst>"), NV.theme.dimTx) return 1
  end
  local src = sh.abspath(args[1])
  local dst = sh.abspath(args[2])
  if NV.vfs.isDir(dst) then dst = dst .. "/" .. (src:match("[^/]+$") or "file") end
  local ok, err = NV.vfs.copy(src, dst)
  if not ok then io.print(NV.loc.t("err.copy", tostring(err)), NV.theme.err) return 1 end
  return 0
end
