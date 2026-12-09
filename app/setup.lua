-- NovaOS app: setup - настройки. Вкладки: "Основные" (язык, звук, тема,
-- имя, URL обновлений, BIOS) и "Дисплей" (разрешение рабочего стола,
-- частота кадров, интервал скана радара, память).
local setup = {
  title = "Settings",
  name = "setup",
  icon = "S",
  w = 90, h = 30,
}

-- Кнопки темы: геометрия считается из локализованной подписи
-- (используется и в paint, и в onMouse - зоны совпадают с рисунком)
local THEME_BTNS = {
  { mode = "dark",  key = "st.themedark",  x = 9 },
  { mode = "light", key = "st.themelight", x = 20 },
}

-- пресеты разрешения: применяются только если не выше maxResolution GPU
local RES_PRESETS = { { 80, 25 }, { 100, 30 }, { 120, 35 }, { 160, 50 } }
local FPS_PRESETS = { 10, 20, 30 }
local SCAN_PRESETS = { 1, 2, 5 }

-- Разложить ряд кнопок: возвращает { {x=,w=,label=}, ... }
-- Ширина кнопки = длина подписи + 4 (" [X] "), интервал 1.
-- локальный кэш utf8 (объявлен ДО layoutBtns - иначе глобальный nil)
local U_len
local U_sub

local function layoutBtns(labels, x0)
  local out, x = {}, x0
  for i, l in ipairs(labels) do
    local w = U_len(l) + 4
    out[i] = { x = x, w = w, label = l }
    x = x + w + 1
  end
  return out
end

function setup.init(win)
  local U, T, UI = NV.utf8, NV.theme, NV.ui
  U_len = U.len
  U_sub = U.sub
  win.hostname = UI.newInput{ value = NV.cfg.hostname or "nova" }
  win.updUrl = UI.newInput{ value = NV.cfg.url or "" }
  win.focus = nil
  win.message = ""
  win.tab = "main"

  -- максимум GPU (может отсутствовать у эмулятора)
  local maxW, maxH = 160, 50
  do
    local d = NV.drv_gpu.main
    if d then
      local ok, mw, mh = pcall(d.gpu.maxResolution)
      if ok and mw then maxW, maxH = mw, mh end
    end
  end
  win.maxW, win.maxH = maxW, maxH

  local function saveCfg()
    NV.vfs.writeAll("/etc/nova/nova.cfg", NV.ser.save(NV.cfg))
  end

  local function themeBtnW(key)
    return U_len(NV.loc.t(key)) + 4 -- " [X] "
  end

  local function setTheme(mode)
    NV.theme.setMode(mode)
    NV.cfg.theme = mode
    saveCfg()
    NV.wm.invalidate() -- перекрасить весь экран новой палитрой
    local key = mode == "dark" and "st.themedark" or "st.themelight"
    win.message = NV.loc.t("st.themeset", NV.loc.t(key))
    NV.drv_snd.sfx("click")
    win.dirty = true
  end

  local function applyRes(w, h)
    if w > win.maxW then w = win.maxW end
    if h > win.maxH then h = win.maxH end
    if NV.drv_gpu.applyResolution(w, h) then
      NV.cfg.resW, NV.cfg.resH = w, h
      saveCfg()
      NV.drv_snd.sfx("ok")
      win.message = NV.loc.t("st.applied", w .. "x" .. h)
    else
      win.message = NV.loc.t("st.resfail", w .. "x" .. h)
    end
    win.dirty = true
  end

  local function setFps(v)
    NV.cfg.fps = v
    saveCfg()
    NV.drv_snd.sfx("ok")
    win.message = NV.loc.t("st.fpsset", v)
    win.dirty = true
  end

  local function setScan(v)
    NV.cfg.radarScan = v
    saveCfg()
    NV.drv_snd.sfx("ok")
    win.message = NV.loc.t("st.scanset", v)
    win.dirty = true
  end

  local function saveAll()
    NV.cfg.hostname = win.hostname.value
    NV.cfg.url = win.updUrl.value
    saveCfg()
    NV.updater.cfg.url = win.updUrl.value
    NV.updater.saveCfg()
    NV.shell.env.NICK = win.hostname.value
    win.message = NV.loc.t("st.saved")
    NV.drv_snd.sfx("ok")
    win.dirty = true
  end

  -- ---------- ряды кнопок вкладки "Дисплей" (общая геометрия) ----------
  local resLabels = {}
  for _, p in ipairs(RES_PRESETS) do
    resLabels[#resLabels + 1] = p[1] .. "x" .. p[2]
  end
  resLabels[#resLabels + 1] = NV.loc.t("st.resmax")
  win.resBtns = layoutBtns(resLabels, 4)
  win.fpsBtns = layoutBtns({ "10 fps", "20 fps", "30 fps" }, 4)
  local scanLabels = {}
  for _, v in ipairs(SCAN_PRESETS) do scanLabels[#scanLabels + 1] = tostring(v) end
  win.scanBtns = layoutBtns(scanLabels, 4)

  win.onMouse = function(w, typ, x, y)
    if typ ~= "touch" then return end
    -- вкладки
    if y == 1 then
      if x >= 2 and x <= 3 + U_len(NV.loc.t("st.tabmain")) then
        w.tab = "main"; w.dirty = true
      elseif x >= 6 + U_len(NV.loc.t("st.tabmain"))
        and x <= 7 + U_len(NV.loc.t("st.tabmain")) + U_len(NV.loc.t("st.tabdisplay")) then
        w.tab = "display"; w.dirty = true
      end
      return
    end
    if w.tab == "main" then
      if y == 3 then
        if x >= 8 and x <= 13 then
          NV.loc.set("ru")
          NV.cfg.lang = "ru"
          win.message = NV.loc.t("st.langset")
          w.dirty = true
        elseif x >= 15 and x <= 20 then
          NV.loc.set("en")
          NV.cfg.lang = "en"
          win.message = NV.loc.t("st.langset")
          w.dirty = true
        end
      end
      if y == 5 then
        if x >= 2 and x <= 8 then
          NV.cfg.sound = not NV.cfg.sound
          w.dirty = true
        end
      end
      if y == 7 then
        for _, b in ipairs(THEME_BTNS) do
          if x >= b.x and x < b.x + themeBtnW(b.key) then
            setTheme(b.mode)
            return
          end
        end
      end
      if y == 9 and x >= 19 and x < 39 then w.focus = "host"; w.dirty = true end
      if y == 12 and x >= 2 and x < 50 then w.focus = "url"; w.dirty = true end
      if y == 14 and x >= 2 and x <= 8 then saveAll() end
      if y == 14 and x >= 12 and x <= 20 then
        NV.wm.confirm(NV.loc.t("st.flashq"), function(yes)
          if yes then
            local sh = NV.shell
            local buf = {}
            sh.exec("flash /bios/novabios.lua",
              { print = function(t) buf[#buf + 1] = t end })
            w.message = table.concat(buf, " | ")
            w.dirty = true
          end
        end)
      end
    else
      -- ---------- Дисплей ----------
      if y == 4 then
        for i, b in ipairs(w.resBtns) do
          if x >= b.x and x < b.x + b.w then
            NV.drv_snd.sfx("click")
            if i <= #RES_PRESETS then
              applyRes(RES_PRESETS[i][1], RES_PRESETS[i][2])
            else
              applyRes(w.maxW, w.maxH)
            end
            return
          end
        end
      end
      if y == 7 then
        for i, b in ipairs(w.fpsBtns) do
          if x >= b.x and x < b.x + b.w then
            NV.drv_snd.sfx("click")
            setFps(FPS_PRESETS[i])
            return
          end
        end
      end
      if y == 10 then
        for i, b in ipairs(w.scanBtns) do
          if x >= b.x and x < b.x + b.w then
            NV.drv_snd.sfx("click")
            setScan(SCAN_PRESETS[i])
            return
          end
        end
      end
    end
  end

  win.onKey = function(w, char, code, name)
    if w.focus == "host" then
      UI.inputKey(w.hostname, char, code, name)
      w.dirty = true
    elseif w.focus == "url" then
      UI.inputKey(w.updUrl, char, code, name)
      w.dirty = true
    end
  end

  -- ---------- отрисовка ----------
  local function drawTabs(cv, w)
    local mainL, dispL = NV.loc.t("st.tabmain"), NV.loc.t("st.tabdisplay")
    cv:put(2, 1, " " .. mainL .. " ",
      w.tab == "main" and T.titleActT or T.btnTx,
      w.tab == "main" and T.titleAct or T.btn)
    cv:put(6 + U_len(mainL), 1, " " .. dispL .. " ",
      w.tab == "display" and T.titleActT or T.btnTx,
      w.tab == "display" and T.titleAct or T.btn)
    cv:put(2, 2, U_sub(("─"):rep(w.w - 2), 1, w.w - 2),
      T.border, T.content)
  end

  local function paintBtn(cv, b, active, enabled)
    local fg, bg
    if active then fg, bg = T.titleActT, T.titleAct
    elseif enabled == false then fg, bg = T.dimTx, T.content
    else fg, bg = T.btnTx, T.btn end
    cv:put(b.x, b.y or 1, " [" .. b.label .. "] ", fg, bg)
  end

  win.paint = function(w, cv)
    local T2, U2 = NV.theme, NV.utf8
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, T2.content)
    drawTabs(cv, w)
    if w.tab == "main" then
      cv:put(2, 3, NV.loc.t("st.language"), T2.contentTx, T2.content)
      cv:put(8, 3, " [RU] ", NV.cfg.lang == "ru" and T2.titleActT or T2.btnTx,
        NV.cfg.lang == "ru" and T2.titleAct or T2.btn)
      cv:put(15, 3, " [EN] ", NV.cfg.lang == "en" and T2.titleActT or T2.btnTx,
        NV.cfg.lang == "en" and T2.titleAct or T2.btn)
      cv:put(2, 5, UI.checkbox(cv, 2, 5, NV.cfg.sound ~= false,
        NV.loc.t("st.sound") .. " (" ..
        (NV.drv_snd.card and "sound card" or "beep") .. ")"), T2.contentTx, T2.content)
      cv:put(2, 7, NV.loc.t("st.theme"), T2.dimTx, T2.content)
      for _, b in ipairs(THEME_BTNS) do
        local lbl = NV.loc.t(b.key)
        local on = NV.theme.mode == b.mode
        cv:put(b.x, 7, " [" .. lbl .. "] ",
          on and T2.titleActT or T2.btnTx,
          on and T2.titleAct or T2.btn)
      end
      cv:put(2, 9, NV.loc.t("st.hostname"), T2.dimTx, T2.content)
      UI.inputDraw(w.hostname, cv, 19, 9, w.focus == "host", 20)
      cv:put(2, 11, NV.loc.t("st.updurl"), T2.dimTx, T2.content)
      UI.inputDraw(w.updUrl, cv, 2, 12, w.focus == "url", 48)
      UI.button(cv, 2, 14, 7, NV.loc.t("st.save"), { primary = true })
      UI.button(cv, 12, 14, 9, NV.loc.t("st.flash"), { danger = true })
      cv:put(2, 16, U2.sub(NV.loc.t("st.biosnote"), 1, w.w - 3), T2.dimTx, T2.content)
    else
      -- ---------- Дисплей ----------
      cv:put(2, 3, NV.loc.t("st.resolution"), T2.contentTx, T2.content)
      for i, b in ipairs(w.resBtns) do
        local active, enabled
        if i <= #RES_PRESETS then
          active = NV.drv_gpu.main and NV.drv_gpu.main.w == RES_PRESETS[i][1]
            and NV.drv_gpu.main.h == RES_PRESETS[i][2] or false
          enabled = RES_PRESETS[i][1] <= w.maxW
        else
          active = NV.drv_gpu.main
            and NV.drv_gpu.main.w == w.maxW and NV.drv_gpu.main.h == w.maxH
            or false
          enabled = true
        end
        b.y = 4
        paintBtn(cv, b, active, enabled)
      end
      cv:put(2, 6, NV.loc.t("st.fps"), T2.contentTx, T2.content)
      local curFps = tonumber(NV.cfg.fps) or 20
      for i, b in ipairs(w.fpsBtns) do
        b.y = 7
        paintBtn(cv, b, FPS_PRESETS[i] == curFps, true)
      end
      cv:put(2, 9, NV.loc.t("st.scan"), T2.contentTx, T2.content)
      local curScan = tonumber(NV.cfg.radarScan) or 2
      for i, b in ipairs(w.scanBtns) do
        b.y = 10
        paintBtn(cv, b, SCAN_PRESETS[i] == curScan, true)
      end
      -- память: сколько ОЗУ уже занято системой и кэшами
      local tm = computer.totalMemory()
      local fm = computer.freeMemory()
      local used = math.floor((tm - fm) / 1024)
      local tot = math.floor(tm / 1024)
      cv:put(2, 12, U2.sub(NV.loc.t("st.ramuse", used, tot,
        math.floor(used * 100 / math.max(1, tot))), 1, w.w - 3),
        T2.contentTx, T2.content)
      cv:put(2, 14, U2.sub(NV.loc.t("st.resnote"), 1, w.w - 3), T2.dimTx, T2.content)
      cv:put(2, 15, U2.sub(NV.loc.t("st.fpsnote"), 1, w.w - 3), T2.dimTx, T2.content)
      cv:put(2, 16, U2.sub(NV.loc.t("st.scannote"), 1, w.w - 3), T2.dimTx, T2.content)
    end
    if w.message and #w.message > 0 then
      cv:put(2, w.h - 2, U2.sub(w.message, 1, w.w - 3), T2.ok, T2.content)
    end
  end

  win.dirty = true
end

return setup
