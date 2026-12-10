-- cmd: diag - полная диагностика системы с перезагрузкой.
-- Пишет PHASE 1 отчёта в /var/diag_report.txt, ставит флаг /var/diag.flag
-- и перезагружает ПК. После старта ОС САМА допишет в отчёт лог загрузки
-- от подачи питания (PHASE 2, init.lua) и состояние свежей системы с
-- бенчмарками (PHASE 3), затем снимет флаг и покажет уведомление.
-- Готовый отчёт: cat /var/diag_report.txt (или открыть в редакторе) и
-- прислать разработчику скриншотом/файлом.
-- Вариант "diag noreboot" - только отчёт, без флага и перезагрузки.
return function(sh, args, io)
  if not NV.diag then
    io.print("diag: библиотека диагностики не загружена", NV.theme.err)
    return 1
  end
  local noReboot = false
  for _, a in ipairs(args) do
    if a == "noreboot" or a == "-n" then noReboot = true end
  end
  io.print("Собираю информацию о системе (бенчмарки могут занять пару секунд)...",
    NV.theme.accent)
  local ok, n = NV.diag.runPhase1()
  if not ok then
    io.print("diag: не удалось записать " .. NV.diag.reportPath, NV.theme.err)
    return 1
  end
  io.print("Отчёт: " .. NV.diag.reportPath ..
    " (" .. tostring(n) .. " строк)", NV.theme.contentTx)
  if noReboot then
    io.print("Режим noreboot: без флага и перезагрузки.", NV.theme.dimTx)
    return 0
  end
  NV.diag.flagSet()
  io.print("Флаг диагностики установлен.", NV.theme.contentTx)
  io.print("Перезагрузка: после старта ОС допишет в отчёт лог", NV.theme.warn)
  io.print("загрузки (PHASE 2) и бенчмарки свежей системы (PHASE 3).",
    NV.theme.warn)
  pcall(computer.beep, 660, 0.08)
  pcall(function() NV.drv_snd.stopAll() end)
  computer.shutdown(true)
end
