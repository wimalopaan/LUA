-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 TomCat1881

-- Radios with customisable function switches (e.g. TX16S MK3, SW1..SW6) can let Lua
-- override the LED colour of each switch. The LED of the switch assigned to the visible
-- tab lights up green, the LEDs of the other assigned switches show a dim base colour. EdgeTX only uses the
-- override if "Lua override" is enabled for the ON and OFF colour of that switch.

local app = ...
local M = {}
M.onColor, M.offColor = {0, 255, 0}, {0x40, 0x40, 0x40}
local shownTab, shownRevision
local managed = {}

function M.available()
    return type(setCFSLedColor) == "function" and type(getSwitchName) == "function"
end

-- Only customisable switches have an LED. Other switches (e.g. "SD") are skipped,
-- so they can still select a tab but never change a function switch LED.
function M.customisable(name)
    if type(getSourceIndex) == "function" and type(getSwitchInfo) == "function" then
        local source = getSourceIndex(name)
        local info = type(source) == "number" and getSwitchInfo(source)
        return type(info) == "table" and info.isCustomisableSwitch == true
    end
    return string.match(name, "^SW%d+$") ~= nil
end

-- getSwitchName returns a position name such as "SW1" followed by a position symbol.
-- setCFSLedColor expects the plain switch name.
function M.ledName(switch)
    if type(switch) ~= "number" or switch == 0 then return nil end
    local name = getSwitchName(math.abs(switch))
    if type(name) ~= "string" then return nil end
    name = string.gsub(name, "^!", "")
    name = string.match(name, "^([%w_]+)")
    if name == nil or name == "" or not M.customisable(name) then return nil end
    return name
end

local function apply(name, on)
    local color = on and M.onColor or M.offColor
    return setCFSLedColor(name, color[1], color[2], color[3]) == true
end

-- Shows tabId on the LEDs. Work is only done when the tab or the configuration changed.
function M.show(tabId)
    if not M.available() or not app.data then return end
    if shownTab == tabId and shownRevision == app.revision then return end
    shownTab, shownRevision = tabId, app.revision
    local desired, order = {}, {}
    for _, tab in ipairs(app.data.tabs) do
        local name = M.ledName(tab.selectSwitch)
        if name then
            if desired[name] == nil then order[#order + 1] = name end
            desired[name] = desired[name] or tab.id == tabId
        end
    end
    local now = {}
    for _, name in ipairs(order) do
        if apply(name, desired[name]) then now[name] = true end
    end
    -- Return LEDs of switches that are no longer assigned to their configured colours.
    for name in pairs(managed) do
        if not now[name] then setCFSLedColor(name) end
    end
    managed = now
end

-- Cancels every override so that EdgeTX shows the configured colours again.
function M.release()
    if not M.available() then return end
    for name in pairs(managed) do setCFSLedColor(name) end
    managed, shownTab, shownRevision = {}, nil, nil
end

return M
