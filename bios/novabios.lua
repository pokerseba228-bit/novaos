-- NovaBIOS 1.0.0 EEPROM <=4096 | NovaOS | boot/rescue/netboot
local NB = "BOOTSTRAP_URL_HERE"
local I = component.invoke
local function C(a, m, ...)
  local ok, r = pcall(I, a, m, ...)
  if ok then return r end
  return nil, r
end
local G, gx, gy, gw, gh = nil, 1, 1
local function V()
  if G then return G end
  local g, s = component.list("gpu")(), component.list("screen")()
  if g and s then
    C(g, "bind", s)
    local mw = C(g, "maxResolution")
    gw, gh = 80, 25
    if mw and mw >= 160 then gw, gh = 160, 50 end
    C(g, "setResolution", gw, gh)
    C(g, "setBackground", 0x101317)
    C(g, "setForeground", 0xd8dde3)
    C(g, "fill", 1, 1, gw, gh, " ")
    G = g
  end
  return G
end
local function W(s)
  if not V() then return end
  if gx > gw then gx, gy = 1, gy + 1 end
  if gy > gh then gy = gh end
  C(G, "set", gx, gy, tostring(s))
  gy, gx = gy + 1, 1
end
local function RD(a, p)
  local h = C(a, "open", p)
  if not h then return nil end
  local b = {}
  while true do
    local d = C(a, "read", h, 4096)
    if not d then break end
    b[#b + 1] = d
  end
  C(a, "close", h)
  return table.concat(b)
end
local function TRY(a)
  local c = RD(a, "/init.lua")
  if not c then return nil end
  return load(c, "=init.lua", "t", _G)
end
local EE = component.list("eeprom")()
local function BA()
  if EE then return C(EE, "getData") end
end
local function SA(a)
  if EE then C(EE, "setData", a) end
end
local function CAND()
  local t, tmp = {}, {}
  for a in component.list("tmpfilesystem") do tmp[a] = true end
  for a in component.list("filesystem") do
    if not tmp[a] then t[#t + 1] = a end
  end
  table.sort(t, function(x, y)
    return (C(x, "spaceTotal") or 0) > (C(y, "spaceTotal") or 0)
  end)
  local f = BA()
  if f then
    for i = #t, 1, -1 do if t[i] == f then table.remove(t, i) end end
    table.insert(t, 1, f)
  end
  return t
end
local function NET()
  if NB == "BOOTSTRAP_URL_HERE" then W("netboot: no URL") return nil end
  local n = component.list("internet")()
  if not n then W("netboot: no inet") return nil end
  W("netboot: " .. NB)
  local h = C(n, "request", NB)
  if not h then W("request failed") return nil end
  local b = {}
  while true do
    local d = C(h, "read", 4096)
    if not d then break end
    b[#b + 1] = d
  end
  C(h, "close", h)
  local f = load(table.concat(b), "=bootstrap", "t", _G)
  if not f then W("bad bootstrap") return nil end
  return f
end
local function LINE()
  local l, g = {}, V()
  while true do
    local s, _, ch, co = computer.pullSignal()
    if s == "keyDown" then
      if ch and ch >= 32 and ch < 127 then
        l[#l + 1] = string.char(ch)
        if g then C(g, "set", math.min(gw, 6 + #l), gy - 1, string.char(ch)) end
      elseif co == 28 or co == 156 then
        return table.concat(l)
      end
    end
  end
end
local function RESC(r)
  V()
  W("")
  W("NovaBIOS rescue | ls | boot <addr> | netboot | info | reboot")
  if r then W(tostring(r)) end
  while true do
    W("bios> ")
    local k, a = LINE():match("^(%S*)%s*(.-)$")
    if k == "ls" then
      for i, x in ipairs(CAND()) do
        W(i .. " " .. x:sub(1, 8) .. " " .. tostring(C(x, "spaceTotal")))
      end
    elseif k == "boot" then
      local f = TRY(a)
      if f then SA(a) return f() end
      W("boot failed")
    elseif k == "netboot" then
      local f = NET()
      if f then return f() end
    elseif k == "info" then
      W("mem " .. tostring(computer.totalMemory()))
      for x, ty in component.list() do W(ty .. " " .. x:sub(1, 8)) end
    elseif k == "reboot" then
      computer.shutdown(true)
    else
      W("?")
    end
  end
end
V()
W("NovaBIOS 1.0.0 | key=rescue")
local m, t0 = false, computer.uptime()
while computer.uptime() - t0 < 1.2 do
  if computer.pullSignal(0.05) == "keyDown" then m = true break end
end
if m then RESC() return end
local rs
for _, a in ipairs(CAND()) do
  local f = TRY(a)
  if f then
    SA(a)
    computer.beep(880, 0.08)
    return f()
  end
end
local f = NET()
if f then return f() end
computer.beep(220, 0.4)
RESC("no bootable medium")
