-- NovaOS app: nets - сетевые утилиты: wget, ping, чат (linked card)
local nets = {
  title = "Network",
  name = "nets",
  icon = "N",
  w = 100, h = 30,
}

function nets.init(win)
  local U, T, UI = NV.utf8, NV.theme, NV.ui
  win.lines = {}
  win.url = UI.newInput{ w = 40, value = "" }
  win.msg = UI.newInput{ w = 30, value = "" }
  win.focused = win.url
  win.busy = false
  win.tab = "net" -- net | chat

  local function print(text, color)
    win.lines[#win.lines + 1] = { text = text, color = color }
    if #win.lines > 300 then table.remove(win.lines, 1) end
    win.dirty = true
  end

  print("NovaOS Network. " .. (NV.drv_net.inet and
    NV.loc.t("nets.inetok") or NV.loc.t("nets.inetno")), NV.theme.accent)
  print(NV.drv_net.link and NV.loc.t("nets.linkok") or NV.loc.t("nets.linkno"),
    NV.theme.dimTx)

  if NV.drv_net.link then
    -- подписка процесса на linked события
    local p = NV.kern.procs[NV.kern.self()]
    p.wants = { linked = true }
  end

  local function doWget()
    if win.busy then return end
    local url = win.url.value
    if #url == 0 then print(NV.loc.t("usage", "wget <url>"), NV.theme.dimTx) return end
    win.busy = true
    local out = "/home/" .. ((url:match("[^/%?]+") or "download.bin"):gsub("%%20", "_"))
    print(NV.loc.t("wget.dl", url), NV.theme.dimTx)
    local bytes, err = NV.drv_net.downloadToFile(url, out, function(ch)
      win.progress = { bytes = ch.bytes }
      win.dirty = true
    end)
    win.busy = false
    win.progress = nil
    if bytes then
      print(NV.loc.t("wget.done", out, math.floor(bytes / 1024)), NV.theme.ok)
      NV.drv_snd.sfx("ok")
    else
      print(NV.loc.t("wget.fail", tostring(err)), NV.theme.err)
      NV.drv_snd.sfx("error")
    end
    win.dirty = true
  end

  local function doPing()
    local url = win.url.value
    if #url == 0 then return end
    if not url:match("^https?://") then url = "https://" .. url end
    print(NV.loc.t("nets.pinging", url), NV.theme.dimTx)
    local t0 = computer.uptime()
    local data, err = NV.drv_net.httpGet(url)
    local dt = (computer.uptime() - t0) * 1000
    if data then
      print(NV.loc.t("ping.ok", url, string.format("%.0f", dt), #data), NV.theme.ok)
    else
      print(NV.loc.t("ping.fail", url, tostring(err), string.format("%.0f", dt)),
        NV.theme.err)
    end
    win.dirty = true
  end

  local function doChat()
    if not NV.drv_net.link then
      print(NV.loc.t("err.nolink"), NV.theme.err)
      return
    end
    local text = win.msg.value
    if #text == 0 then return end
    local ok, err = NV.drv_net.linkSend(text)
    if ok then
      print("[" .. NV.shell.env.NICK .. "] " .. text, NV.theme.accent)
      win.msg.value = ""
    else
      print(NV.loc.t("chat.fail", tostring(err)), NV.theme.err)
    end
    win.dirty = true
  end

  win.onKey = function(w, char, code, name, ctrl)
    if w.focused then
      UI.inputKey(w.focused, char, code, name)
      w.dirty = true
    end
    if name == "tab" then
      w.focused = (w.focused == w.url) and w.msg or w.url
      w.dirty = true
    end
  end

  win.onMouse = function(w, typ, x, y)
    if typ ~= "touch" then return end
    if y == 1 then
      if x >= 2 and x <= 7 then doWget()
      elseif x >= 10 and x <= 15 then doPing()
      elseif x >= 18 and x <= 26 then w.tab = "net"
      elseif x >= 29 and x <= 35 then w.tab = "chat"
      end
      return
    end
    if y == 3 and x >= 3 and x < 44 then w.focused = w.url; w.dirty = true end
    if w.tab == "chat" and y == 5 and x >= 3 and x < 34 then
      w.focused = w.msg; w.dirty = true
    end
    if y == 5 and w.tab == "net" then
      if x >= 45 and x < 52 then doWget() end
    end
    if w.tab == "chat" and y == 5 and x >= 36 and x < 43 then doChat() end
  end

  win.onEvent = function(w, e, a1, a2, a3)
    -- принимаем linked-сообщения
    if e == "linked" then
      local data = { a1, a2, a3 }
      local parts = {}
      for i = 1, #data do
        if data[i] ~= nil then parts[#parts + 1] = tostring(data[i]) end
      end
      win.lines[#win.lines + 1] =
        { text = "[linked] " .. table.concat(parts, " "), color = NV.theme.ok }
      win.dirty = true
    end
  end

  win.paint = function(w, cv)
    local T2, U2 = NV.theme, NV.utf8
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, T2.content)
    -- тулбар
    cv:put(2, 1, " wget ", T2.btnTx, T2.btn)
    cv:put(10, 1, " ping ", T2.btnTx, T2.btn)
    cv:put(18, 1, " [NET] ", w.tab == "net" and T2.titleActT or T2.dimTx,
      w.tab == "net" and T2.titleAct or T2.btn)
    cv:put(29, 1, " [CHAT] ", w.tab == "chat" and T2.titleActT or T2.dimTx,
      w.tab == "chat" and T2.titleAct or T2.btn)
    -- url строка
    cv:put(2, 3, "URL:", T2.dimTx, T2.content)
    UI.inputDraw(w.url, cv, 6, 3, w.focused == w.url, 38)
    if w.tab == "net" and w.url.zone then
      UI.button(cv, 45, 3, 7, NV.loc.t("nets.dl"), { primary = true })
      w.url.zone = { x = 6, y = 3, w = 38, h = 1 }
    end
    if w.tab == "chat" then
      cv:put(2, 5, NV.loc.t("nets.msg") .. ":", T2.dimTx, T2.content)
      UI.inputDraw(w.msg, cv, 2 + U2.len(NV.loc.t("nets.msg")) + 3, 5,
        w.focused == w.msg, 26)
      if w.msg.zone then
        UI.button(cv, w.msg.zone.x + w.msg.zone.w + 2, 5, 7,
          NV.loc.t("nets.send"), { primary = true })
      end
    end
    -- консоль
    local viewY = 7
    local viewH = w.h - 8
    local total = #w.lines
    for i = 0, viewH - 1 do
      local li = total - viewH + 1 + i
      if li >= 1 then
        local l = w.lines[li]
        cv:put(2, viewY + i, U2.sub(l.text, 1, w.w - 3), l.color or T2.contentTx,
          T2.inputBg)
      end
    end
    if w.progress then
      UI.progress(cv, 2, w.h - 2, 30,
        (w.progress.bytes % 65536) / 65536,
        NV.loc.t("wget.progress", math.floor(w.progress.bytes / 1024)) .. "K")
    end
  end

  win.dirty = true
end

return nets
