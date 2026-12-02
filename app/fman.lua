-- NovaOS app: fman - двухпанельный файловый менеджер
local fman = {
  title = "Files",
  name = "fman",
  icon = "F",
  w = 130, h = 36,
}

function fman.init(win)
  local U, T, UI = NV.utf8, NV.theme, NV.ui
  win.panels = {
    { pwd = "/home", list = UI.newList{}, title = "" },
    { pwd = "/",     list = UI.newList{}, title = "" },
  }
  win.active = 1
  win.message = ""

  local function entries(p)
    local out = {}
    local list = NV.vfs.list(p)
    for name, isDir in pairs(list or {}) do
      out[#out + 1] = (isDir and "/" or "") .. name
    end
    table.sort(out, function(a, b)
      local da, db = a:sub(1, 1) == "/", b:sub(1, 1) == "/"
      if da ~= db then return da end
      return a:lower() < b:lower()
    end)
    return out
  end

  local function refresh(pi)
    local p = win.panels[pi]
    p.list.items = entries(p.pwd)
    p.list.selected = math.min(p.list.selected, math.max(1, #p.list.items))
    p.title = p.pwd
    win.dirty = true
  end

  local function selPath(pi)
    local p = win.panels[pi]
    local item = p.list.items[p.list.selected]
    if not item then return p.pwd end
    return p.pwd .. "/" .. item:gsub("^/", "")
  end

  local function openItem(pi)
    local p = win.panels[pi]
    local item = p.list.items[p.list.selected]
    if not item then return end
    local path = selPath(pi)
    if item:sub(1, 1) == "/" then
      p.pwd = path
      p.list.selected = 1
      refresh(pi)
    else
      NV.wm.launch("editor", path)
    end
  end

  local function copyToOther(pi)
    local other = (pi == 1) and 2 or 1
    local src = selPath(pi)
    local dstp = win.panels[other].pwd
    local dst = dstp .. "/" .. (src:match("[^/]+$") or "file")
    if NV.vfs.exists(dst) then
      NV.wm.confirm(NV.loc.t("fm.overwrite", dst), function(yes)
        if yes then
          NV.vfs.copy(src, dst)
          refresh(other)
          win.message = NV.loc.t("fm.copied", src)
          win.dirty = true
        end
      end)
    else
      local ok, err = NV.vfs.copy(src, dst)
      win.message = ok and NV.loc.t("fm.copied", src)
        or NV.loc.t("err.copy", tostring(err))
      refresh(other)
    end
    win.dirty = true
  end

  local function deleteItem(pi)
    local src = selPath(pi)
    local item = win.panels[pi].list.items[win.panels[pi].list.selected]
    if item == "/" or not item then return end
    NV.wm.confirm(NV.loc.t("fm.deleteq", src), function(yes)
      if yes then
        local ok, err = NV.vfs.remove(src)
        win.message = ok and NV.loc.t("fm.deleted", src)
          or NV.loc.t("err.remove", tostring(err))
        refresh(pi)
      end
    end)
  end

  local function newDir(pi)
    win.inputBox = { text = "", active = true, pi = pi }
    win.dirty = true
  end

  refresh(1)
  refresh(2)

  win.onKey = function(w, char, code, name, ctrl)
    if w.inputBox and w.inputBox.active then
      local ib = w.inputBox
      if name == "enter" then
        local pi = ib.pi
        local ok, err = NV.vfs.mkdir(win.panels[pi].pwd .. "/" .. ib.text)
        w.message = ok and NV.loc.t("fm.dircreated") or NV.loc.t("err.mkdir", tostring(err))
        w.inputBox = nil
        refresh(pi)
      elseif name == "escape" then
        w.inputBox = nil
      elseif name == "backspace" then
        ib.text = U.sub(ib.text, 1, -2)
      elseif char and char >= 32 then
        ib.text = ib.text .. U.char(char)
      end
      w.dirty = true
      return
    end
    local p = w.panels[w.active]
    if name == "tab" then
      w.active = (w.active == 1) and 2 or 1
      w.dirty = true
    elseif name == "up" or name == "down" or name == "pageup" or name == "pagedown" then
      UI.listKey(p.list, name)
      w.dirty = true
    elseif name == "enter" then
      openItem(w.active)
    elseif name == "f5" then
      copyToOther(w.active)
    elseif name == "f8" then
      deleteItem(w.active)
    elseif name == "f7" then
      newDir(w.active)
    elseif ctrl and name == "r" then
      refresh(w.active)
      refresh((w.active == 1) and 2 or 1)
    end
  end

  win.onMouse = function(w, typ, x, y, button)
    local zoneH = w.h - 5
    -- тулбар
    if typ == "touch" and y == 1 then
      if x >= 2 and x <= 5 then refresh(w.active); return end
      if x >= 8 and x <= 11 then copyToOther(w.active); return end
      if x >= 14 and x <= 17 then newDir(w.active); return end
      if x >= 20 and x <= 23 then deleteItem(w.active); return end
      if x >= 26 and x <= 29 then w.active = (w.active == 1) and 2 or 1; w.dirty = true; return end
      return
    end
    -- панели
    for pi, p in ipairs(w.panels) do
      local px = (pi == 1) and 2 or (math.floor(w.w / 2) + 1)
      if x >= px and x < px + math.floor(w.w / 2) - 2 and y >= 2 and y <= zoneH then
        if typ == "touch" then
          w.active = pi
          UI.listMouse(p.list, typ, x, y, button) -- zone в координатах canvas
          w.dirty = true
        end
        return
      end
    end
  end

  win.paint = function(w, cv)
    local T2, U2 = NV.theme, NV.utf8
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, T2.content)
    -- тулбар
    local btns = { { 2, "F5" }, { 8, "F7" }, { 14, "F8" }, { 20, "TAB" }, { 26, "R" } }
    for _, b in ipairs(btns) do
      cv:put(b[1], 1, " " .. b[2] .. " ", T2.btnTx, T2.btn)
    end
    local halfW = math.floor(w.w / 2) - 1
    for pi, p in ipairs(w.panels) do
      local px = (pi == 1) and 2 or (math.floor(w.w / 2) + 1)
      local isAct = pi == w.active
      cv:put(px, 2, U2.sub(p.title, 1, halfW - 1),
        isAct and T2.titleActT or T2.dimTx, isAct and T2.titleAct or T2.panel)
      -- список
      local oldZone = p.list.zone
      UI.listDraw(p.list, cv, px, 3, halfW, w.h - 6)
      if p.list.zone ~= oldZone then
        -- корректируем координаты зоны под панель (zone в координатах canvas)
      end
    end
    -- статус
    cv:put(1, w.h - 2, ("="):rep(w.w), T2.border, T2.panel)
    local sp = NV.vfs.space(w.panels[w.active].pwd)
    local stat = w.message
    if sp then
      stat = stat .. "  " .. NV.loc.t("fm.space", math.floor(sp.used / 1024),
        math.floor(sp.total / 1024))
    end
    cv:put(1, w.h - 1, U2.sub(stat, 1, w.w - 1), T2.dimTx, T2.panel)
    -- строка ввода нового каталога
    if w.inputBox and w.inputBox.active then
      cv:put(2, w.h - 1, NV.loc.t("fm.newdir") .. ": " .. w.inputBox.text .. "_",
        T2.accent, T2.inputBg)
    end
  end

  win.dirty = true
end

return fman
