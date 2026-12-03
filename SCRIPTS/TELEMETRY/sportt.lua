-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Wilhelm Meier
-- Test only with safe outputs; do not run another MultiSwitch script.

local interval = 20 -- getTime() ticks are 10 ms
local nextValue, lastTime, lastValue, lastResult = 0, nil, nil, "-"
local accepted, rejected, unavailable, unexpected = 0, 0, 0, 0

local function send()
    local now = getTime()
    if lastTime and now >= lastTime and now - lastTime < interval then return end
    lastTime = now
    if type(sportTelemetryPush) ~= "function" then
        lastResult = "API fehlt"
        return
    end
    local value = nextValue
    nextValue = (nextValue + 1) % 256
    local result = sportTelemetryPush(0, 0x31, 0x5100, value)
    lastValue = value
    if result == true then
        accepted = accepted + 1
        lastResult = "true"
    elseif result == false then
        rejected = rejected + 1
        lastResult = "false"
    elseif result == nil then
        unavailable = unavailable + 1
        lastResult = "nil"
    else
        unexpected = unexpected + 1
        lastResult = "ungueltig"
    end
end

local function run()
    send()
    lcd.clear()
    lcd.drawText(0, 0, "S.Port Test 200ms", SMLSIZE)
    lcd.drawText(0, 10, "ID 0 APP 51 ADR 0", SMLSIZE)
    lcd.drawText(0, 20, "Wert " .. (lastValue or "-") .. " " .. lastResult, SMLSIZE)
    lcd.drawText(0, 30, "OK " .. accepted .. " F " .. rejected, SMLSIZE)
    lcd.drawText(0, 40, "N " .. unavailable .. " ? " .. unexpected, SMLSIZE)
    lcd.drawText(0, 50, "Nur sichere Lasten!", SMLSIZE)
    return 0
end

return {run = run, background = send}
