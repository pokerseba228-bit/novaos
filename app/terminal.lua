-- NovaOS app: terminal - окно терминала с shell
local term = {
  title = "Terminal",
  name = "terminal",
  icon = "T",
  w = 100, h = 30,
}

function term.init(win, cmd0)
  local sh = NV.shell
  win.lines = {}       -- {text=, color=}
  win.input = ""
  win.scroll = 0       -- 0 = прижаты к низу
  win.killFlag = false

  local function print(text, color)
    for line in tostring(text):gmatch("([^\n]*)\n?") do
      win.lines[#win.lines + 1] = { text = line, color = color }
    end
    win.lines[#win.lines + 1] = { text = "", color = nil } -- хвост
    win.lines[#win.lines] = nil
    win.scroll = 0
    win.dirty = true
  end
  local io = {
    print = print,
    clear = function()
      win.lines = {}
      win.dirty = true
    end,
  }

  if cmd0 then
    print("$ " .. cmd0, NV.theme.dimTx)
    sh.exec(cmd0, io)
  end
  print(NV.loc.t("term.welcome"), NV.theme.dimTx)
  print(NV.loc.t("term.hint"), NV.theme.dimTx)

  local function prompt()
    local pwd = sh.env.PWD
    local base = pwd:match("[^/]+$") or "/"
    if pwd == "/" then base = "/" end
    return sh.env.NICK .. "@nova:" .. base .. "$ "
  end

  local function runLine(line)
    print(prompt() .. line, NV.theme.accent)
    sh.pushHistory(line)
    sh.exec(line, io)
  end

  win.onKey = function(w, char, code, name, ctrl, shift)
    if ctrl and name == "l" then
      io.clear()
    elseif ctrl and (name == "c") then
      w.input = ""
      w.dirty = true
    elseif name == "backspace" then
      w.input = NV.utf8.sub(w.input, 1, -2)
      w.dirty = true
    elseif name == "enter" then
      local line = w.input
      w.input = ""
      w.dirty = true
      runLine(line)
    elseif name == "up" then
      local v = sh.historyNav(-1)
      if v then w.input = v end
      w.dirty = true
    elseif name == "down" then
      local v = sh.historyNav(1)
      if v ~= nil then w.input = v end
      w.dirty = true
    elseif name == "tab" then
      local frag = w.input:match("(%S+)$") or ""
      local variants = sh.complete(frag)
      if #variants == 1 then
        w.input = w.input:sub(1, #w.input - #frag) .. variants[1]
      elseif #variants > 1 then
        -- общая часть
        local common = variants[1]
        for _, v in ipairs(variants) do
          local c = ""
          for i = 1, math.min(#common, #v) do
            if common:sub(1, i) == v:sub(1, i) then c = common:sub(1, i) end
          end
          common = c
        end
        w.input = w.input:sub(1, #w.input - #frag) .. common
        print(table.concat(variants, "  "), NV.theme.dimTx)
      end
      w.dirty = true
    elseif name == "pageup" then
      w.scroll = math.min(#w.lines, w.scroll + 10)
      w.dirty = true
    elseif name == "pagedown" then
      w.scroll = math.max(0, w.scroll - 10)
      w.dirty = true
    elseif char and char >= 32 and char < 0x110000 then
      w.input = w.input .. NV.utf8.char(char)
      w.dirty = true
    end
  end

  win.paint = function(w, cv)
    local T = NV.theme
    local U = NV.utf8
    cv:fill(1, 1, w.w, w.h - 1, " ", T.contentTx, T.inputBg)
    local viewH = w.h - 2 -- минус строка ввода
    local total = #w.lines
    local startIdx = math.max(1, total - viewH - w.scroll + 1)
    local y = 1
    for i = startIdx, math.min(total, startIdx + viewH - 1) do
      local l = w.lines[i]
      cv:put(1, y, U.sub(l.text or "", 1, w.w), l.color or T.contentTx, T.inputBg)
      y = y + 1
    end
    -- строка ввода
    local pr = prompt()
    local line = pr .. w.input
    cv:put(1, w.h - 1, NV.utf8.sub(line, 1, w.w - 1), T.ok, T.inputBg)
    cv:put(math.min(w.w, NV.utf8.len(line) + 1), w.h - 1, "_", T.accent, T.inputBg)
  end
end

return term
