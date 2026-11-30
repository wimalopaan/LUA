-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Wilhelm Meier

local M = {maxPages = 4, maxSwitches = 12, nameLength = 12, titleLength = 20, defaultTitle = "Funktionen"}
M.menuActions = {"Aus", "Bedienung", "Naechste Seite", "Setup"}
M.controlTypes = {"Schalter", "Taster"}
M.protocols = {"CRSF", "S.Port WM"}
M.retryModes = {"Aus", "Ein"}

function M.remove(items, index)
    local count = #items
    for i = index, count - 1 do items[i] = items[i + 1] end
    items[count] = nil
end

-- Page: {default address, controls, title}.
-- Control: {name, address (-1 inherits), output, state, EdgeTX switch ID, type (0: toggle, 1: momentary)}.
function M.address(page, control)
    return control[2] == -1 and page[1] or control[2]
end

function M.used(config, address, output, except)
    for _, page in ipairs(config.pages) do
        for _, control in ipairs(page[2]) do
            if control ~= except and M.address(page, control) == address and control[3] == output then
                return true
            end
        end
    end
end

function M.free(config, first)
    local endpoints = {}
    for _, page in ipairs(config.pages) do
        for _, control in ipairs(page[2]) do endpoints[M.address(page, control) * 8 + control[3]] = true end
    end
    for offset = 0, 255 do
        local address = (first + offset) % 256
        for output = 1, 8 do
            if not endpoints[address * 8 + output] then return address, output end
        end
    end
end

function M.addPage(config)
    if #config.pages >= M.maxPages then return nil, "Max. 4 Seiten" end
    local addresses = {}
    for _, page in ipairs(config.pages) do
        for _, control in ipairs(page[2]) do addresses[M.address(page, control)] = true end
    end
    local address = 0
    while addresses[address] do address = address + 1 end
    if address == 256 then return nil, "Keine freie Adresse" end
    local page = {address, {}, M.defaultTitle}
    for output = 1, 8 do page[2][output] = {"Ausgang " .. output, -1, output, 0, 0, 0} end
    config.pages[#config.pages + 1] = page
    return true
end

function M.defaults()
    local config = {pages = {}, interval = 100, menuAction = 0, autoRetry = 1,
                    protocol = 0, sportPhysicalId = 0, sportAppId = 0x51}
    M.addPage(config)
    return config
end

local function integer(value, low, high)
    return type(value) == "number" and value == math.floor(value) and value >= low and value <= high
end

local function validText(value, length)
    return type(value) == "string" and #value >= 1 and #value <= length and not string.find(value, "[^ -~]")
end

function M.validate(config)
    if type(config) ~= "table" or not integer(config.interval, 5, 1000)
        or not integer(config.menuAction or 0, 0, 3) or type(config.pages) ~= "table"
        or (config.protocol ~= nil and not integer(config.protocol, 0, 1))
        or (config.sportPhysicalId ~= nil and not integer(config.sportPhysicalId, 0, 27))
        or (config.sportAppId ~= nil and not integer(config.sportAppId, 0, 255))
        or (config.autoRetry ~= nil and not integer(config.autoRetry, 0, 1))
        or #config.pages < 1 or #config.pages > M.maxPages then
        return nil, "Ungueltige Einstellungen"
    end
    local endpoints = {}
    for _, page in ipairs(config.pages) do
        if type(page) ~= "table" or not integer(page[1], 0, 255)
            or type(page[2]) ~= "table" or #page[2] > M.maxSwitches
            or not validText(page[3], M.titleLength) then
            return nil, "Ungueltige Seite"
        end
        for _, control in ipairs(page[2]) do
            if type(control) ~= "table" or not validText(control[1], M.nameLength)
                or not integer(control[2], -1, 255) or not integer(control[3], 1, 8)
                or not integer(control[5] or 0, -32767, 32767)
                or not integer(control[6] or 0, 0, 1) then
                return nil, "Ungueltiger Schalter"
            end
            local key = M.address(page, control) * 8 + control[3]
            if endpoints[key] then return nil, "Adresse/Ausgang belegt" end
            endpoints[key] = true
        end
    end
    return true
end

function M.addSwitch(config, page)
    if #page[2] >= M.maxSwitches then return nil, "Max. 12 Schalter" end
    local address, output = M.free(config, page[1])
    if not address then return nil, "Kein freier Ausgang" end
    page[2][#page[2] + 1] = {"Ausgang " .. output, address == page[1] and -1 or address, output, 0, 0, 0}
    return true
end

function M.route(config, page, control, address, output)
    if control[2] == address and control[3] == output then return true end
    local actual = address == -1 and page[1] or address
    if M.used(config, actual, output, control) then return nil, "Adresse/Ausgang belegt" end
    control[2], control[3], control[4] = address, output, 0
    return true
end

function M.pageAddress(config, page, address)
    local previous = page[1]
    if previous == address then return true end
    page[1] = address
    local ok, err = M.validate(config)
    if not ok then page[1] = previous; return nil, err end
    for _, control in ipairs(page[2]) do
        if control[2] == -1 then control[4] = 0 end
    end
    return true
end

function M.sender()
    return {groups = {}, map = {}, cursor = 1, last = -1000, pending = true, payload = {},
            off = {[0] = {}, [1] = {}}, failedCount = 0, protocol = 0}
end

function M.rebuild(sender, config)
    local protocol = config.protocol or 0
    local physicalId, appId = config.sportPhysicalId or 0, config.sportAppId or 0x51
    if sender.protocol ~= protocol
        or (protocol == 1 and (sender.physicalId ~= physicalId or sender.appId ~= appId)) then
        local queue = sender.off[sender.protocol]
        for _, group in ipairs(sender.groups) do
            if group.active then
                queue[#queue + 1] = {address = group.address, physicalId = sender.physicalId,
                                     appId = sender.appId}
            end
        end
        sender.groups, sender.map, sender.failedCount = {}, {}, 0
        sender.error, sender.cursor = nil, 1
    end
    sender.protocol, sender.physicalId, sender.appId = protocol, physicalId, appId
    for _, group in ipairs(sender.groups) do
        group.used, group.previous, group.value = false, group.value, 0
    end
    for _, page in ipairs(config.pages) do
        for _, control in ipairs(page[2]) do
            local address = M.address(page, control)
            local found = sender.map[address]
            if not found then
                found = {address = address, value = 0, dirty = true, last = -1000}
                sender.groups[#sender.groups + 1] = found
                sender.map[address] = found
            end
            found.used = true
            found.value = found.value + (control[4] or 0) * 4 ^ (control[3] - 1)
        end
    end
    for _, group in ipairs(sender.groups) do
        if group.value ~= group.previous then group.dirty = true end
    end
    if protocol == 1 then
        for i = #sender.groups, 1, -1 do
            local group = sender.groups[i]
            if not group.used then
                if group.active then
                    local queue = sender.off[1]
                    queue[#queue + 1] = {address = group.address, physicalId = physicalId, appId = appId}
                end
                if group.failed then sender.failedCount = sender.failedCount - 1 end
                sender.map[group.address] = nil
                M.remove(sender.groups, i)
            end
        end
    end
    -- Keep removed addresses until an all-off packet has entered the transmit FIFO.
    sender.cursor = protocol == 1 and math.min(sender.cursor, math.max(1, #sender.groups)) or 1
    sender.pending = true
end

function M.poll(sender, config)
    local changed, reason = false
    for _, page in ipairs(config.pages) do
        for _, control in ipairs(page[2]) do
            local id = control[5] or 0
            if id ~= 0 then
                local value
                if type(getSwitchValue) == "function" then value = getSwitchValue(id)
                else reason = reason or "Schalter API fehlt" end
                if value == nil then reason = reason or ("Schalter fehlt: " .. control[1]) end
                local state = value == true and 1 or 0
                if state ~= control[4] then control[4], changed = state, true end
            end
        end
    end
    sender.inputError = reason
    if changed then M.rebuild(sender, config) end
end

local function due(group, config, now)
    return group.dirty or (config.autoRetry ~= 0 and group.failed)
        or now < group.last or now - group.last >= config.interval
end

local function recordGroup(sender, group, now, queued, reason)
    group.last, group.dirty = now, false
    if queued then
        group.active = group.value ~= 0
        if group.failed then sender.failedCount = sender.failedCount - 1 end
        group.failed = nil
    else
        if not group.failed then sender.failedCount = sender.failedCount + 1 end
        group.failed = reason
    end
end

local function pendingError(sender)
    if sender.failedCount > 0 then
        for _, group in ipairs(sender.groups) do
            if group.failed then return group.failed end
        end
    end
end

local function retryReady(config, failedAt, now)
    return config.autoRetry == 0 or not failedAt or now < failedAt or now - failedAt >= 10
end

local function pushCRSF(sender, config, now, payload)
    if not retryReady(config, sender.crsfFailedAt, now) then return end
    local queued = crossfireTelemetryPush(0x32, payload)
    sender.crsfFailedAt = not queued and now or nil
    return not not queued, queued == nil and "CRSF/ELRS inaktiv" or "CRSF FIFO belegt"
end

local function tickCRSF(sender, config, now)
    if type(crossfireTelemetryPush) ~= "function" then
        sender.error = "CRSF API fehlt"
        return
    end
    sender.error = pendingError(sender)
    local autoRetry = config.autoRetry ~= 0
    if autoRetry and not sender.pending and now >= sender.last
        and now - sender.last < config.interval then return end
    local groups, payload = sender.groups, sender.payload
    if #groups == 0 then sender.error = nil; return end
    for i = #payload, 1, -1 do payload[i] = nil end
    payload[1], payload[2], payload[3], payload[4] = 0x00, 0xea, 0xa1, 0x07
    local count, scanned = 0, 0
    local limit = autoRetry and (#groups - sender.cursor + 1) or #groups
    for offset = 0, limit - 1 do
        local group = groups[(sender.cursor + offset - 1) % #groups + 1]
        scanned = offset + 1
        if autoRetry or due(group, config, now) then
            payload[#payload + 1] = group.address
            payload[#payload + 1] = math.floor(group.value / 256)
            payload[#payload + 1] = group.value % 256
            count = count + 1
            if count == 18 then break end
        end
    end
    if count == 0 then return end
    if count > 1 then
        for i = #payload, 5, -1 do payload[i + 1] = payload[i] end
        payload[4], payload[5] = 0x09, count
    end
    local queued, reason = pushCRSF(sender, config, now, payload)
    if queued == nil then return end
    for i = count == 1 and 5 or 6, #payload, 3 do
        recordGroup(sender, sender.map[payload[i]], now, queued, reason)
    end
    sender.error = pendingError(sender)
    if not queued and autoRetry then
        sender.pending = true
        return
    end
    sender.cursor = sender.cursor + scanned
    if autoRetry then
        sender.pending = sender.cursor <= #groups
        if not sender.pending then sender.cursor, sender.last = 1, now end
    else
        sender.cursor = (sender.cursor - 1) % #groups + 1
        sender.pending = sender.failedCount > 0
        for _, group in ipairs(groups) do
            if group.dirty then sender.pending = true; break end
        end
    end
    if queued and (not autoRetry or not sender.pending) then
        for i = #groups, 1, -1 do
            local group = groups[i]
            if not group.used and not group.dirty and not group.failed and not group.active then
                sender.map[group.address] = nil
                M.remove(groups, i)
                if i < sender.cursor then sender.cursor = sender.cursor - 1 end
            end
        end
        sender.cursor = #groups > 0 and (sender.cursor - 1) % #groups + 1 or 1
    end
end

local sportError = "S.Port: HF/FIFO/Sensor pruefen"

local function pushSport(sender, config, now, physicalId, appId, address, value)
    if not retryReady(config, sender.sportFailedAt, now) then return end
    local queued = type(sportTelemetryPush) == "function"
        and sportTelemetryPush(physicalId, 0x31, appId * 256 + address, value) == true
    sender.sportFailedAt = not queued and now or nil
    return queued
end

local function tickSport(sender, config, now)
    if type(sportTelemetryPush) ~= "function" then sender.error = "S.Port API fehlt"; return end
    sender.error = pendingError(sender)
    local groups = sender.groups
    for offset = 0, math.min(8, #groups) - 1 do
        local index = (sender.cursor + offset - 1) % #groups + 1
        local group = groups[index]
        if due(group, config, now) then
            local queued = pushSport(sender, config, now, sender.physicalId, sender.appId, group.address, group.value)
            if queued == nil then return end
            sender.cursor = index % #groups + 1
            recordGroup(sender, group, now, queued, sportError)
            sender.error = pendingError(sender)
            return
        end
    end
    sender.cursor = #groups > 0 and (sender.cursor + math.min(8, #groups) - 1) % #groups + 1 or 1
end

local function tickOff(sender, config, now)
    local protocol = sender.protocol
    if #sender.off[protocol] == 0 then
        if sender.offTurn then sender.offTurn = false; return end
        protocol = 1 - protocol
        if #sender.off[protocol] == 0 then return end
        sender.offTurn = true
    end
    local queue = sender.off[protocol]
    local item, queued = queue[1]
    if config.autoRetry == 0 and item.last and now >= item.last
        and now - item.last < config.interval then return true end
    if protocol == 1 then
        queued = pushSport(sender, config, now, item.physicalId, item.appId, item.address, 0)
    elseif type(crossfireTelemetryPush) == "function" then
        local payload = sender.payload
        for i = #payload, 1, -1 do payload[i] = nil end
        payload[1], payload[2], payload[3], payload[4] = 0, 0xea, 0xa1, 0x07
        payload[5], payload[6], payload[7] = item.address, 0, 0
        queued = pushCRSF(sender, config, now, payload)
    end
    if queued ~= nil then item.last = now end
    if queued then M.remove(queue, 1) end
    return true
end

function M.tick(sender, config, now)
    if not tickOff(sender, config, now) then
        if sender.protocol == 1 then tickSport(sender, config, now)
        else tickCRSF(sender, config, now) end
    end
    sender.offError = (#sender.off[0] > 0 or #sender.off[1] > 0)
        and "Alte Abschaltung ausstehend" or nil
end

return M
