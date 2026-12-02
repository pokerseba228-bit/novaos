-- NovaOS app: editor - текстовый редактор с подсветкой Lua
local editor = {
  title = "Editor",
  name = "editor",
  icon = "E",
  w = 110, h = 34,
}

local KEYWORDS = {
  ["and"] = 1, ["break"] = 1, ["do"] = 1, ["else"] = 1, ["elseif"] = 1,
  ["end"] = 1, ["false"] = 1, ["for"] = 1, ["function"] = 1, ["goto"] = 1,
  ["if"] = 1, ["in"] = 1, ["local"] = 1, ["nil"] = 1, ["not"] = 1, ["or"] = 1,
  ["repeat"] = 1, ["return"] = 1, ["then"] = 1, ["true"] = 1, ["until"] = 1,
  ["while"] = 1,
}

local function tokenize(line)
  -- возвращает массив {text=, kind=} kind: kw|str|com|num|plain
  local out = {}
  local i = 1
  local n = #line
  if line:match("^%s*%-%-") then
    out[#out + 1] = { text = line, kind = "com" }
    return out
  end
  while i <= n do
    local c = line:sub(i, i)
    if c == '"' or c == "'" then
      local close = line:find(c, i + 1, true)
      local stop = close or n
      out[#out + 1] = { text = line:sub(i, stop), kind = "str" }
      i = stop + 1
    elseif c:match("[%d]") then
      local j = i
      while j <= n and line:sub(j, j):match("[%d%.xXaAbBcCdDeEfF]") do j = j + 1 end
      out[#out + 1] = { text = line:sub(i, j - 1), kind = "num" }
      i = j
    elseif c:match("[%a_]") then
      local j = i
      while j <= n and line:sub(j, j):match("[%w_]") do j = j + 1 end
      local word = line:sub(i, j - 1)
      out[#out + 1] = { text = word, kind = KEYWORDS[word] and "kw" or "plain" }
      i = j
    else
      out[#out + 1] = { text = c, kind = "plain" }
      i = i + 1
    end
  end
  return out
end

function editor.init(win, path)
  local U, T = NV.utf8, NV.theme
  win.filePath = path or nil
  win.lines = { "" }
  win.cx, win.cy = 1, 1   -- позиция курсора (столбец, строка), 1-based
  win.top = 1             -- верхняя видимая строка
  win.mode = "edit"       -- edit | find
  win.findText = ""
  win.findPos = nil
  win.modified = false
  win.message = ""

  if path and NV.vfs.exists(path) then
    local data, err = NV.vfs.readAll(path)
    if data then
      win.lines = {}
      if #data == 0 then win.lines = { "" } else
        for line in (data .. "\n"):gmatch("([^\r\n]*)\r?\n") do
          win.lines[#win.lines + 1] = line
        end
        if #win.lines == 0 then win.lines = { "" } end
      end
      win.message = NV.loc.t("ed.opened", path)
    else
      win.message = NV.loc.t("err.read", tostring(err))
    end
  elseif path then
    win.message = NV.loc.t("ed.newfile", path)
  end

  local function setTitle()
    local base = win.filePath and win.filePath:match("[^/]+$") or NV.loc.t("ed.untitled")
    NV.wm.setTitle(win, (win.modified and "* " or "") .. base .. " - " ..
      NV.L("app.editor"))
  end
  setTitle()

  local function save()
    if not win.filePath then
      win.message = NV.loc.t("ed.nofile")
      return
    end
    local ok, err = NV.vfs.writeAll(win.filePath, table.concat(win.lines, "\n"))
    if ok then
      win.modified = false
      win.message = NV.loc.t("ed.saved", win.filePath)
      NV.drv_snd.sfx("ok")
    else
      win.message = NV.loc.t("ed.savefail", tostring(err))
      NV.drv_snd.sfx("error")
    end
    setTitle()
    win.dirty = true
  end

  local function doFind()
    if #win.findText == 0 then return end
    local n = #win.lines
    for step = 1, n do
      local idx = (win.cy - 1 + step) % n + 1
      local col = win.lines[idx]:find(win.findText, 1, true)
      if col then
        win.cy, win.cx = idx, col
        win.findPos = true
        win.message = NV.loc.t("ed.found", idx)
        win.dirty = true
        return
      end
    end
    win.message = NV.loc.t("ed.notfound", win.findText)
    win.dirty = true
  end

  win.onKey = function(w, char, code, name, ctrl, shift)
    local L = w.lines
    if w.mode == "find" then
      if name == "escape" then w.mode = "edit"
      elseif name == "enter" then doFind(); w.mode = "edit"
      elseif name == "backspace" then w.findText = U.sub(w.findText, 1, -2)
      elseif char and char >= 32 then
        w.findText = w.findText .. U.char(char)
      end
      w.dirty = true
      return
    end
    if ctrl and name == "s" then save(); return
    elseif ctrl and name == "f" then w.mode = "find"; w.dirty = true; return
    elseif ctrl and name == "q" then NV.wm.close(w); return end
    if name == "up" then
      w.cy = math.max(1, w.cy - 1)
      w.cx = math.min(w.cx, U.len(L[w.cy]) + 1)
    elseif name == "down" then
      w.cy = math.min(#L, w.cy + 1)
      w.cx = math.min(w.cx, U.len(L[w.cy]) + 1)
    elseif name == "left" then
      if w.cx > 1 then w.cx = w.cx - 1
      elseif w.cy > 1 then w.cy = w.cy - 1; w.cx = U.len(L[w.cy]) + 1 end
    elseif name == "right" then
      if w.cx <= U.len(L[w.cy]) then w.cx = w.cx + 1
      elseif w.cy < #L then w.cy = w.cy + 1; w.cx = 1 end
    elseif name == "home" then w.cx = 1
    elseif name == "end" then w.cx = U.len(L[w.cy]) + 1
    elseif name == "pageup" then w.cy = math.max(1, w.cy - (w.h - 6))
    elseif name == "pagedown" then w.cy = math.min(#L, w.cy + (w.h - 6))
    elseif name == "backspace" then
      if w.cx > 1 then
        local line = L[w.cy]
        L[w.cy] = U.sub(line, 1, w.cx - 2) .. U.sub(line, w.cx)
        w.cx = w.cx - 1
      elseif w.cy > 1 then
        w.cx = U.len(L[w.cy - 1]) + 1
        L[w.cy - 1] = L[w.cy - 1] .. L[w.cy]
        table.remove(L, w.cy)
        w.cy = w.cy - 1
      end
      w.modified = true
    elseif name == "delete" then
      local line = L[w.cy]
      if w.cx <= U.len(line) then
        L[w.cy] = U.sub(line, 1, w.cx - 1) .. U.sub(line, w.cx + 1)
      elseif w.cy < #L then
        L[w.cy] = line .. L[w.cy + 1]
        table.remove(L, w.cy + 1)
      end
      w.modified = true
    elseif name == "enter" then
      local line = L[w.cy]
      local indent = line:match("^%s*") or ""
      local tail = U.sub(line, w.cx)
      L[w.cy] = U.sub(line, 1, w.cx - 1)
      if L[w.cy]:match(":%s*$") or L[w.cy]:match("{%s*$") or
        L[w.cy]:match("then%s*$") or L[w.cy]:match("do%s*$") then
        indent = indent .. "  "
      end
      table.insert(L, w.cy + 1, indent .. tail)
      w.cy = w.cy + 1
      w.cx = U.len(indent) + 1
      w.modified = true
    elseif name == "tab" then
      local line = L[w.cy]
      L[w.cy] = U.sub(line, 1, w.cx - 1) .. "  " .. U.sub(line, w.cx)
      w.cx = w.cx + 2
      w.modified = true
    elseif char and char >= 32 and char < 0x110000 then
      local line = L[w.cy]
      L[w.cy] = U.sub(line, 1, w.cx - 1) .. U.char(char) .. U.sub(line, w.cx)
      w.cx = w.cx + 1
      w.modified = true
    end
    -- вертикальный скролл
    local viewH = w.h - 5
    if w.cy < w.top then w.top = w.cy end
    if w.cy >= w.top + viewH then w.top = w.cy - viewH + 1 end
    setTitle()
    w.dirty = true
  end

  win.paint = function(w, cv)
    local T2 = NV.theme
    local U2 = NV.utf8
    local K = { kw = T2.accent, str = T2.ok, com = T2.dimTx, num = T2.warn,
      plain = T2.contentTx }
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, T2.content)
    local numW = math.max(3, tostring(#w.lines):len() + 1)
    local viewH = w.h - 5
    for i = 0, viewH - 1 do
      local li = w.top + i
      local line = w.lines[li]
      if line then
        local rowY = 2 + i
        local isCur = li == w.cy
        local lnStr = tostring(li)
        cv:put(1, rowY, U2.sub((" "):rep(numW) .. lnStr, -numW),
          isCur and T2.accent or T2.dimTx, T2.content)
        local x = numW + 1
        if isCur and w.mode == "find" then
          cv:put(x, rowY, U2.sub("/" .. w.findText, 1, w.w - x), T2.warn, T2.content)
        else
          for _, tok in ipairs(tokenize(line)) do
            local t = tok.text
            local tlen = U2.len(t)
            if tlen + (x - numW) > w.w then
              t = U2.sub(t, 1, w.w - (x - numW))
              tlen = U2.len(t)
            end
            if tlen > 0 then
              cv:put(x, rowY, t, K[tok.kind], T2.content)
              x = x + tlen
              if x > w.w then break end
            end
          end
        end
        if isCur then
          local cxx = numW + math.min(w.cx, U2.len(line) + 1)
          local cch = U2.sub(line, w.cx, w.cx)
          if cch == "" then cch = " " end
          cv:put(cxx, rowY, cch, 0x14161a, T2.accent) -- блок-курсор
        end
      end
    end
    -- статус
    local stat = string.format("Ln %d/%d Col %d", w.cy, #w.lines, w.cx)
    if w.modified then stat = stat .. " [" .. NV.loc.t("ed.modified") .. "]" end
    cv:put(1, w.h - 1, U2.sub(stat, 1, w.w - 2), T2.dimTx, T2.panel)
    cv:put(w.w - U2.len(w.message) - 1, w.h - 1, w.message, T2.panelTx, T2.panel)
    cv:put(1, w.h - 2, ("="):rep(w.w), T2.border, T2.panel)
    cv:put(2, w.h - 2, "Ctrl+S " .. NV.loc.t("ed.save") .. "  Ctrl+F " ..
      NV.loc.t("ed.find") .. "  Ctrl+Q " .. NV.loc.t("ui.close"),
      T2.dimTx, T2.panel)
  end

  win.onMouse = function(w, typ, x, y)
    if typ == "touch" and x > 3 and y >= 2 and y <= w.h - 3 then
      local li = w.top + (y - 2)
      if li <= #w.lines then
        w.cy = li
        w.cx = math.min(x - 3, U.len(w.lines[li]) + 1)
        w.dirty = true
      end
    end
  end

  win.onClose = function(w)
    -- автосохранение не делаем; молча закрываем
  end

  win.dirty = true
end

return editor
