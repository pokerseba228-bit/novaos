-- NovaOS lib: updater - центр обновлений NovaOS
-- Каналы: HTTP (manifest.txt + файлы по base_url) и дискеты (update-N.pkg NPK).
-- Атомарность: скачивание в /var/stage, проверка adler32, бэкап в /var/backup,
-- затем применение. Откат: /var/backup/<версия>.
local updater = {
  cfg = { url = "", channel = "stable" },
  localVersion = "unknown",
  lastCheck = nil, -- результат автопроверки при старте: {time, ok, version, count, err}
}

local MANIFEST = "/etc/nova/manifest.txt"
local VERSION_FILE = "/etc/nova/version"
local STAGE = "/var/stage"
local BACKUP = "/var/backup"

function updater.init()
  local data = NV.vfs.readAll("/etc/nova/update.cfg")
  if data then
    local ok, t = pcall(NV.ser.load, data)
    if ok and type(t) == "table" then
      updater.cfg.url = t.url or ""
      updater.cfg.channel = t.channel or "stable"
    end
  end
  local v = NV.vfs.readAll(VERSION_FILE)
  if v then updater.localVersion = (v:gsub("%s+", "")) end
  updater.ensureDirs()
end

function updater.ensureDirs()
  NV.vfs.mkdir("/var")
  NV.vfs.mkdir("/var/log")
  NV.vfs.mkdir(STAGE)
  NV.vfs.mkdir(BACKUP)
end

function updater.saveCfg()
  local ser = NV.ser
  local data = ser.save({ url = updater.cfg.url, channel = updater.cfg.channel })
  NV.vfs.writeAll("/etc/nova/update.cfg", data)
end

-- ---------- Версии (semver) ----------
-- Сравнение "X.Y.Z": возвращает -1 (a<b), 0 (равны), 1 (a>b).
-- Нечисловые части игнорируются, отсутствующие считаются 0.
local function verParts(v)
  local t = {}
  for n in tostring(v or ""):gmatch("%d+") do
    t[#t + 1] = tonumber(n)
  end
  return t
end

function updater.versionCmp(a, b)
  local pa, pb = verParts(a), verParts(b)
  for i = 1, math.max(#pa, #pb) do
    local x, y = pa[i] or 0, pb[i] or 0
    if x ~= y then return x < y and -1 or 1 end
  end
  return 0
end

function updater.versionNewer(a, b)
  return updater.versionCmp(a, b) > 0
end

-- Суммарный размер файлов к скачиванию (added+changed) по манифесту
function updater.updateBytes(check)
  if not check then return 0 end
  local sizes = {}
  for _, f in ipairs(check.files or {}) do sizes[f.path] = f.size or 0 end
  local total = 0
  for _, p in ipairs(check.diff.added or {}) do total = total + (sizes[p] or 0) end
  for _, p in ipairs(check.diff.changed or {}) do total = total + (sizes[p] or 0) end
  return total
end

-- ---------- Автопроверка при запуске компьютера ----------
-- Запускается из init.lua в фоновом процессе: не блокирует загрузку,
-- результат пишется в updater.lastCheck, GUI "Обновления" подхватывает
-- его сам (при открытии и через onTick).
function updater.autoCheck()
  if not updater.cfg.url or updater.cfg.url == "" then return end
  if not NV.drv_net.inet then return end
  if updater.lastCheck then return end -- уже проверяли
  NV.kern.spawn("autoupd", function()
    local check, err = updater.checkRemote()
    local n = 0
    if check then
      n = #check.diff.added + #check.diff.changed
    end
    updater.lastCheck = {
      time = computer.uptime(),
      ok = check ~= nil,
      version = check and check.version or nil,
      count = n,
      healed = check and check.healed or false,
      err = check and nil or tostring(err),
    }
  end)
end

-- ---------- Локальный манифест ----------
-- format: "#NOVAOS <ver>\npath|size|adler\n..."
function updater.readManifest(text)
  local ver = "unknown"
  local files = {}
  for line in text:gmatch("([^\r\n]+)") do
    local mv = line:match("^#NOVAOS%s+(.+)$")
    if mv then ver = mv end
    local p, s, a = line:match("^([^|#][^|]*)|(%d+)|(%d+)$")
    if p then
      files[#files + 1] = { path = p, size = tonumber(s), adler = tonumber(a) }
    end
  end
  return ver, files
end

function updater.loadLocalManifest()
  local text = NV.vfs.readAll(MANIFEST)
  if not text then return updater.localVersion, {} end
  return updater.readManifest(text)
end

function updater.saveLocalManifest(ver, files)
  local parts = { "#NOVAOS " .. ver }
  for _, f in ipairs(files) do
    parts[#parts + 1] = string.format("%s|%d|%d", f.path, f.size, f.adler)
  end
  NV.vfs.writeAll(MANIFEST, table.concat(parts, "\n"))
end

-- Защищённые пути: не трогаются обновлениями (пользовательские/служебные)
local PROTECTED = {
  ["/etc/nova/nova.cfg"] = true,
  ["/etc/nova/manifest.txt"] = true,
  ["/etc/nova/autorun.cfg"] = true,
  ["/etc/nova/radar.cfg"] = true,
  ["/etc/nova/desktop.cfg"] = true, -- позиции иконок рабочего стола
}

local function notProtected(p)
  return not PROTECTED["/" .. p:gsub("^/", "")]
end

-- Самовосстановление локального манифеста по ФАКТИЧЕСКИМ файлам на диске.
-- Лечит "чистая установка требует обновления, хотя версии совпадают":
-- если манифест отсутствует (старый установщик) или разошёлся с диском,
-- пересобираем его из содержимого файлов. Возвращает число записей.
function updater.rebuildLocalManifest(remoteFiles)
  local mfiles = {}
  for _, f in ipairs(remoteFiles or {}) do
    if notProtected(f.path) then
      local data = NV.vfs.readAll("/" .. f.path:gsub("^/", ""))
      if data then
        mfiles[#mfiles + 1] = { path = f.path, size = #data,
          adler = NV.pkg.adler32(data) }
      end
    end
  end
  updater.saveLocalManifest(updater.localVersion, mfiles)
  return #mfiles
end

-- Сравнение манифестов: что менять
function updater.diff(localFiles, remoteFiles)
  local lmap = {}
  for _, f in ipairs(localFiles) do lmap[f.path] = f end
  local rmap = {}
  for _, f in ipairs(remoteFiles) do rmap[f.path] = f end
  local changed, added, removed = {}, {}, {}
  for _, f in ipairs(remoteFiles) do
    local l = lmap[f.path]
    if not l then added[#added + 1] = f.path
    elseif l.adler ~= f.adler then changed[#changed + 1] = f.path end
  end
  for _, f in ipairs(localFiles) do
    if not rmap[f.path] then removed[#removed + 1] = f.path end
  end
  -- фильтр защищённых путей
  local function filt(arr)
    local out = {}
    for _, p in ipairs(arr) do
      if notProtected(p) then out[#out + 1] = p end
    end
    return out
  end
  added, changed, removed = filt(added), filt(changed), filt(removed)
  table.sort(added); table.sort(changed); table.sort(removed)
  return { added = added, changed = changed, removed = removed }
end

-- ---------- HTTP-канал ----------
function updater.checkRemote(onProgress)
  if not updater.cfg.url or updater.cfg.url == "" then
    return nil, NV.loc.t("upd.nourl")
  end
  if not NV.drv_net.inet then
    return nil, NV.loc.t("upd.noinet")
  end
  local url = updater.cfg.url:gsub("/$", "") .. "/manifest.txt"
  local text, err = NV.drv_net.httpGet(url, onProgress)
  if not text then return nil, err end
  local ver, files = updater.readManifest(text)
  if #files == 0 then return nil, NV.loc.t("upd.badmanifest") end
  local _, localFiles = updater.loadLocalManifest()
  local diff = updater.diff(localFiles, files)
  local cmp = updater.versionCmp(ver, updater.localVersion)
  -- САМОВОССТАНОВЛЕНИЕ: та же версия, но манифест расходится с сервером
  -- (старый установщик без манифеста, сбой записи). Пересобираем манифест
  -- по фактическим файлам на диске и пересчитываем расхождение: если после
  -- этого совпадает - система была актуальна, и ложного "требует
  -- обновиться" не появится.
  local healed = false
  local n0 = #diff.added + #diff.changed
  if n0 > 0 and cmp == 0 then
    updater.rebuildLocalManifest(files)
    _, localFiles = updater.loadLocalManifest()
    diff = updater.diff(localFiles, files)
    healed = (#diff.added + #diff.changed) == 0
  end
  return { version = ver, files = files, diff = diff, cmp = cmp,
    healed = healed }
end

-- Скачивание изменённых файлов в /var/stage
function updater.downloadRemote(check, onProgress, onFile)
  local base = updater.cfg.url:gsub("/$", "")
  local todo = {}
  for _, p in ipairs(check.diff.added) do todo[#todo + 1] = p end
  for _, p in ipairs(check.diff.changed) do todo[#todo + 1] = p end
  -- очистка stage
  for name in pairs(NV.vfs.list(STAGE) or {}) do
    NV.vfs.remove(STAGE .. "/" .. name)
  end
  local ok, err = NV.vfs.mkdir(STAGE)
  local done, failed = 0, {}
  for i, path in ipairs(todo) do
    local furl = base .. "/" .. path:gsub("^/", "")
    local data, derr = NV.drv_net.httpGet(furl, onProgress)
    if data then
      -- проверка по манифесту
      local want
      for _, f in ipairs(check.files) do
        if f.path == path then want = f end
      end
      if want and NV.pkg.adler32(data) ~= want.adler then
        failed[#failed + 1] = path .. " (checksum)"
      else
        local sp = STAGE .. "/" .. path
        NV.vfs.mkdir(sp:match("^(.*)/[^/]+$") or "/")
        NV.vfs.writeAll(sp, data)
        done = done + 1
        if onFile then pcall(onFile, i, #todo, path) end
      end
    else
      failed[#failed + 1] = path .. " (" .. tostring(derr) .. ")"
    end
  end
  if #failed > 0 then
    return false, table.concat(failed, "; ")
  end
  return true, #todo
end

-- ---------- Применение и откат (общий для обоих каналов) ----------
function updater.backupFile(path, bdir)
  local src = path
  if NV.vfs.exists(src) then
    local dst = bdir .. path
    NV.vfs.mkdir(dst:match("^(.*)/[^/]+$") or "/")
    NV.vfs.copy(src, dst)
  end
end

function updater.applyStage(remoteFiles, removed, newVer, onFile)
  -- бэкап
  local bdir = BACKUP .. "/" .. (newVer or "rollback")
  NV.vfs.mkdir(bdir)
  local applied = 0
  for name in pairs(NV.vfs.list(STAGE) or {}) do
    local sp = STAGE .. "/" .. name
    if NV.vfs.isDir(sp) then
      -- рекурсивно
      local function walk(dir, rel)
        for nm, isDir in pairs(NV.vfs.list(dir) or {}) do
          local full = dir .. "/" .. nm
          local r = rel .. "/" .. nm
          if isDir then walk(full, r) else
            updater.backupFile(r, bdir)
            NV.vfs.mkdir(r:match("^(.*)/[^/]+$") or "/")
            NV.vfs.copy(full, r)
            applied = applied + 1
            if onFile then pcall(onFile, applied) end
          end
        end
      end
      walk(sp, "/" .. name)
    else
      updater.backupFile("/" .. name, bdir)
      NV.vfs.copy(sp, "/" .. name)
      applied = applied + 1
      if onFile then pcall(onFile, applied) end
    end
  end
  -- удалённые файлы
  for _, p in ipairs(removed or {}) do
    updater.backupFile(p, bdir)
    NV.vfs.remove(p)
  end
  -- новая локальная версия + манифест
  updater.localVersion = newVer or updater.localVersion
  NV.vfs.writeAll(VERSION_FILE, updater.localVersion)
  if remoteFiles then
    local mfiles = {}
    for _, f in ipairs(remoteFiles) do
      if notProtected(f.path) then mfiles[#mfiles + 1] = f end
    end
    updater.saveLocalManifest(updater.localVersion, mfiles)
  end
  -- Эталон целостности (hash.txt) снят со СТАРЫХ файлов: после обновления
  -- он гарантированно устарел. Снимаем, чтобы при следующей загрузке
  -- data.verifyIntegrity создал новый эталон по фактическим файлам -
  -- иначе каждое обновление показывает ложное "hash mismatch".
  pcall(NV.vfs.remove, "/etc/nova/hash.txt")
  return applied
end

function updater.rollback()
  -- ищем самый свежий бэкап (последняя версия в /var/backup)
  local list = NV.vfs.list(BACKUP)
  local dirs = {}
  for name, isDir in pairs(list or {}) do
    if isDir then dirs[#dirs + 1] = name end
  end
  table.sort(dirs)
  if #dirs == 0 then return false, NV.loc.t("upd.nobackup") end
  local last = dirs[#dirs]
  local bdir = BACKUP .. "/" .. last
  local restored = 0
  local function walk(dir, rel)
    for nm, isDir in pairs(NV.vfs.list(dir) or {}) do
      local full = dir .. "/" .. nm
      local r = rel .. "/" .. nm
      if isDir then
        NV.vfs.mkdir(r)
        walk(full, r)
      else
        NV.vfs.mkdir(r:match("^(.*)/[^/]+$") or "/")
        NV.vfs.copy(full, r)
        restored = restored + 1
      end
    end
  end
  walk(bdir, "")
  return true, restored .. " (" .. last .. ")"
end

-- ---------- Дискетный канал ----------
-- ищет update-N.pkg на всех смонтированных дискетах в порядке N
function updater.readFloppyPackages(onDisk)
  local disks = {}
  for _, m in ipairs(NV.vfs.mounts) do
    if m.mount:match("^/fd%d+$") then
      local idx
      for name in pairs(NV.vfs.list(m.mount) or {}) do
        idx = name:match("^update%-(%d+)%.pkg$") or
          (name == "update.pkg" and "1" or nil)
        if idx then disks[tonumber(idx)] = { mount = m.mount, name = name } end
      end
    end
  end
  -- без индексов: одиночный update.pkg
  for _, m in ipairs(NV.vfs.mounts) do
    if m.mount:match("^/fd%d+$") then
      for name in pairs(NV.vfs.list(m.mount) or {}) do
        if name == "update.pkg" and not disks[1] then
          disks[1] = { mount = m.mount, name = name }
        end
      end
    end
  end
  local order = {}
  for i = 1, 9 do
    if disks[i] then order[#order + 1] = i end
  end
  if #order == 0 then return nil, NV.loc.t("upd.nopackage") end
  -- склеиваем содержимое всех дисков в общий список файлов
  local entries = {}
  for _, i in ipairs(order) do
    if onDisk then pcall(onDisk, i, #order) end
    local data, err = NV.vfs.readAll(disks[i].mount .. "/" .. disks[i].name)
    if not data then return nil, tostring(err) end
    local parsed, perr = NV.pkg.parse(data)
    if not parsed then return nil, tostring(perr) end
    local ok, bad = NV.pkg.verify(parsed)
    if not ok then return nil, NV.loc.t("upd.badpkg", table.concat(bad, ", ")) end
    for path, f in pairs(parsed) do
      entries[path] = f
    end
  end
  return entries
end

function updater.applyEntries(entries, onFile)
  -- проверка целостности
  local ok, bad = NV.pkg.verify(entries)
  if not ok then return false, NV.loc.t("upd.badpkg", table.concat(bad, ", ")) end
  local bdir = BACKUP .. "/pkg-" .. math.floor(computer.uptime())
  NV.vfs.mkdir(bdir)
  local applied = 0
  for path, f in pairs(entries) do
    local p = path:gsub("^/", "")
    updater.backupFile("/" .. p, bdir)
    local dst = "/" .. p
    NV.vfs.mkdir(dst:match("^(.*)/[^/]+$") or "/")
    local okw, werr = NV.vfs.writeAll(dst, f.data)
    if not okw then return false, tostring(werr) end
    applied = applied + 1
    if onFile then pcall(onFile, applied) end
  end
  NV.vfs.writeAll(VERSION_FILE, updater.localVersion)
  -- сброс устаревшего эталона целостности (см. applyStage)
  pcall(NV.vfs.remove, "/etc/nova/hash.txt")
  return true, applied
end

return updater
