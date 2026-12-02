-- NovaOS app: setup - настройки: язык, звук, тема, имя, URL обновлений, BIOS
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

function setup.init(win)
  local U, T, UI = NV.utf8, NV.theme, NV.ui
  win.hostname = UI.newInput{ value = NV.cfg.hostname or "nova" }
  win.updUrl = UI.newInput{ value = NV.cfg.url or "" }
  win.focus = nil
  win.message = ""

  local function themeBtnW(key)
    return U.len(NV.loc.t(key)) + 4 -- " [X] "
  end

  local function setTheme(mode)
    NV.theme.setMode(mode)
    NV.cfg.theme = mode
    NV.vfs.writeAll("/etc/nova/nova.cfg", NV.ser.save(NV.cfg))
    NV.wm.invalidate() -- перекрасить весь экран новой палитрой
    local key = mode == "dark" and "st.themedark" or "st.themelight"
    win.message = NV.loc.t("st.themeset", NV.loc.t(key))
    NV.drv_snd.sfx("click")
    win.dirty = true
  end

  local function saveAll()
    NV.cfg.hostname = win.hostname.value
    NV.cfg.url = win.updUrl.value
    NV.vfs.writeAll("/etc/nova/nova.cfg", NV.ser.save(NV.cfg))
    NV.updater.cfg.url = win.updUrl.value
    NV.updater.saveCfg()
    NV.shell.env.NICK = win.hostname.value
    win.message = NV.loc.t("st.saved")
    NV.drv_snd.sfx("ok")
    win.dirty = true
  end

  win.onMouse = function(w, typ, x, y)
    if typ ~= "touch" then return end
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

  win.paint = function(w, cv)
    local T2, U2 = NV.theme, NV.utf8
    cv:fill(1, 1, w.w, w.h - 1, " ", T2.contentTx, T2.content)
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
    if w.message and #w.message > 0 then
      cv:put(2, w.h - 2, U2.sub(w.message, 1, w.w - 3), T2.ok, T2.content)
    end
  end

  win.dirty = true
end

return setup
