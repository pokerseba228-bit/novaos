-- NovaOS app: monitor - системный монитор: процессы/память/диски/железо
local monitor = {
  title = "Monitor",
  name = "monitor",
  icon = "M",
  w = 100, h = 30,
}

function monitor.init(win)
  local U, T, UI = NV.utf8, NV.theme, NV.ui
  win.tab = "proc"
  win.procList = UI.newList{}
  win.memHist = {}
  win.killsel = nil

  local function refreshProcs()
    local items = {}
    for _, p in ipairs(NV.kern.list()) do
      items[#items + 1] = string.format("%-4d %-22s %s %s",
        p.pid, p.name, p.status, p.error or "")
    end
    win.procList.items = items
    win.dirty = true
  end

  win.onMouse = function(w, typ, x, y)
    if typ == "touch" then
      if y == 1 then
        if x >= 2 and x <= 9 then w.tab = "proc"
        elseif x >= 12 and x <= 18 then w.tab = "mem"
        elseif x >= 21 and x <= 28 then w.tab = "disk"
        elseif x >= 31 and x <= 36 then w.tab = "hw"
        end
        w.dirty = true
        return
      end
      if w.tab == "proc" and y >= 3 and y <= w.h - 4 then
        UI.listMouse(w.procList, typ, x, y, button)
        w.dirty = true
        return
      end
      if w.tab == "proc" and y == w.h - 3 then
        if x >= 3 and x <= 9 then
          -- kill по выделенному pid
          local item = w.procList.items[w.procList.selected]
          if item then
            local pid = tonumber(item:match("^(%d+)"))
            if pid and pid ~= NV.kern.self() then
              NV.wm.confirm(NV.loc.t("mon.killq", pid), function(yes)
                if yes then
                  NV.kern.kill(pid)
                  refreshProcs()
                end
              end)
            end
          end
        end
        if x >= 12 and x <= 22 then refreshProcs() end
      end
    end
  end

  win.onKey = function(w, char, code, name)
    if w.tab == "proc" then
      UI.listKey(w.procList, name)
      w.dirty = true
    end
    if name == "f5" then refreshProcs() end
  end

  win.onTick = function(w)
    if w.tab == "mem" then
      w.memHist[#w.memHist + 1] = computer.freeMemory()
      if #w.memHist > 60 then table.remove(w.memHist, 1) end
      w.dirty = true
    end
  end

  win.paint = function(w, cv)
    local T2, U2 = NV.theme, NV.utf8
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, T2.content)
    local tabs = { { 2, 9, "PROCS", "proc" }, { 12, 18, "MEM", "mem" },
      { 21, 28, NV.loc.t("mon.disks"), "disk" }, { 31, 36, "HW", "hw" } }
    for _, t in ipairs(tabs) do
      local act = w.tab == t[4]
      cv:put(t[1], 1, " " .. t[3] .. " ", act and T2.titleActT or T2.btnTx,
        act and T2.titleAct or T2.btn)
    end
    if w.tab == "proc" then
      UI.listDraw(w.procList, cv, 2, 3, w.w - 4, w.h - 7)
      UI.button(cv, 3, w.h - 3, 7, "KILL", { danger = true })
      UI.button(cv, 12, w.h - 3, 11, NV.loc.t("ui.refresh"), {})
    elseif w.tab == "mem" then
      local tm = computer.totalMemory()
      local fm = computer.freeMemory()
      cv:put(3, 3, NV.loc.t("mon.memtitle"), T2.contentTx, T2.content)
      UI.progress(cv, 3, 4, 60, fm / math.max(1, tm),
        string.format("%dK/%dK", math.floor(fm / 1024), math.floor(tm / 1024)))
      -- график истории
      local gx, gy, gw = 3, 6, w.w - 8
      local gh = w.h - 11
      cv:box(gx, gy, gw, gh, T2.border, T2.content)
      local maxMem = tm
      for i = 1, #w.memHist do
        local val = w.memHist[i]
        local bx = gx + 2 + math.floor((i - 1) / math.max(1, #w.memHist) * (gw - 4))
        local by = gy + gh - 2 - math.floor(val / maxMem * (gh - 3))
        cv:put(bx, math.max(gy + 1, by), "*", T2.accent, T2.content)
      end
    elseif w.tab == "disk" then
      local y = 3
      for _, m in ipairs(NV.vfs.mounts) do
        if y < w.h - 3 then
          local sp = NV.vfs.space(m.mount)
          if sp then
            cv:put(3, y, U2.sub(string.format("%-6s %-10s", m.mount, sp.label),
              1, 18), T2.contentTx, T2.content)
            UI.progress(cv, 22, y, 40,
              sp.used / math.max(1, sp.total),
              string.format("%dK/%dK%s", math.floor(sp.used / 1024),
                math.floor(sp.total / 1024), sp.ro and " ro" or ""))
          end
          y = y + 1
        end
      end
    elseif w.tab == "hw" then
      local counts, order = {}, {}
      for _, t in component.list() do
        if not counts[t] then counts[t] = 0; order[#order + 1] = t end
        counts[t] = counts[t] + 1
      end
      table.sort(order)
      local y = 3
      for _, t in ipairs(order) do
        if y < w.h - 3 then
          local mark = " "
          if t == "sound" then mark = "*" end
          if t == "radar" then mark = "*" end
          if t == "internet" then mark = "*" end
          cv:put(3, y, string.format("%-18s x%d %s", t, counts[t], mark),
            T2.contentTx, T2.content)
          y = y + 1
        end
      end
    end
    cv:put(1, w.h - 1, U2.sub(NV.loc.t("mon.uptime",
      string.format("%.0f", computer.uptime())), 1, w.w), T2.dimTx, T2.panel)
  end

  refreshProcs()
  win.dirty = true
end

return monitor
