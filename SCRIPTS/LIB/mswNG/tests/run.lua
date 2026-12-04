-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Wilhelm Meier
-- Run from SCRIPTS/TOOLS: lua ../LIB/mswNG/tests/run.lua

local root = string.match(arg[0], "^(.*)tests/") or ""
local hostIO = io
local hostTable = table
table = nil
local stringMeta = debug.getmetatable("")
debug.setmetatable("", nil)
local core = assert(loadfile(root .. "core.lua"))()
local storage = assert(loadfile(root .. "storage.lua"))(core)
local fs, frames, now, blocked, inactive, writeError, truncate, draws, loads, lastX, handles, switchValues
local peakInstructions = 0
local rightAligned
local lastLeft, valueLeft
local sportFrames
local busy

local function equal(actual, expected)
    assert(actual == expected, "expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local function reset()
    fs, frames, now, draws, loads, handles = {}, {}, 0, {}, {}, 0
    blocked, inactive, writeError, truncate = false, false, false, false
    busy = false
    switchValues = {}
    sportFrames = {}
    local sportReady, crsfReady = false, false
    sportTelemetryPush = function(physicalId, primitive, dataId, value)
        if physicalId == nil then
            sportReady = not busy and not inactive
            if inactive then return nil end
            return sportReady
        end
        assert(sportReady, "S.Port push without a free buffer")
        sportReady = false
        sportFrames[#sportFrames + 1] = {physicalId, primitive, dataId, value, at = now}
        if inactive then return nil end
        return not blocked
    end
    getSwitchValue = function(id) return switchValues[id] end
    getSwitchName = function(id)
        return ({[1] = "SAup", [-1] = "!SAup", [101] = "L01", [-101] = "!L01"})[id]
    end
    switches = function()
        local ids, index = {-101, -1, 0, 1, 101}, 0
        return function() index = index + 1; return ids[index] end
    end
    io = {
        open = function(path, mode)
            if mode == "r" and not fs[path] then return nil, "file error", 2 end
            if mode == "w" then fs[path] = "" end
            handles = handles + 1
            return {path = path, mode = mode, offset = 1}
        end,
        read = function(file, size)
            assert(not file.closed and size <= 96)
            local text = string.sub(fs[file.path], file.offset, file.offset + size - 1)
            file.offset = file.offset + #text
            return text
        end,
        write = function(file, text)
            assert(not file.closed and #text < 96)
            if writeError then return nil, "SD full" end
            fs[file.path] = fs[file.path] .. text
            return file
        end,
        close = function(file)
            assert(not file.closed)
            file.closed = true
            handles = handles - 1
            if truncate and file.mode == "w" then fs[file.path] = string.sub(fs[file.path], 1, -3) end
        end,
    }
    fstat = function(path) if fs[path] then return {size = #fs[path]} end end
    model = {getInfo = function() return {name = "Model/1"} end}
    getTime = function() return now end
    crossfireTelemetryPush = function(kind, payload)
        if kind == nil then
            crsfReady = not busy and not inactive
            if inactive then return nil end
            return crsfReady
        end
        assert(crsfReady, "CRSF push without a free buffer")
        crsfReady = false
        equal(kind, 0x32)
        assert(#payload <= 59)
        local copy = {}
        for i, value in ipairs(payload) do
            assert(value >= 0 and value <= 255 and value % 1 == 0)
            copy[i] = value
        end
        copy.at = now
        frames[#frames + 1] = copy
        if inactive then return nil end
        return not blocked
    end
    loadScript = function(path)
        local name = string.match(path, "([^/]+)$")
        loads[name] = (loads[name] or 0) + 1
        return loadfile(root .. name)
    end
    EVT_ENTER_FIRST, EVT_ENTER_BREAK, EVT_ENTER_LONG, EVT_ENTER_REPT = 0x61, 0x21, 0x81, 0x41
    EVT_MENU_FIRST, EVT_MENU_BREAK, EVT_MENU_LONG, EVT_MENU_REPT = 0x62, 0x22, 0x82, 0x42
    EVT_VIRTUAL_NEXT, EVT_VIRTUAL_PREV, EVT_VIRTUAL_ENTER, EVT_VIRTUAL_EXIT = 1, 2, EVT_ENTER_BREAK, 4
    EVT_VIRTUAL_NEXT_PAGE, EVT_VIRTUAL_PREV_PAGE, EVT_VIRTUAL_MENU = 5, 6, EVT_MENU_BREAK
    SMLSIZE, INVERS, BLINK, RIGHT = 1, 2, 4, 8
    LCD_W, LCD_H = 128, 64
    lcd = {
        clear = function() draws = {}; rightAligned = {}; valueLeft = {}; lastX, lastLeft = 0, 0 end,
        drawText = function(x, y, text, flags)
            assert(x >= 0 and x <= LCD_W and y >= 0 and y + 8 <= LCD_H)
            text = tostring(text)
            local right = math.floor((flags or 0) / RIGHT) % 2 == 1
            local left = right and x - #text * 5 or x
            assert(left >= 0 and left + #text * 5 <= LCD_W, "Text overflows screen: " .. text)
            lastX, lastLeft = left + #text * 5, left
            if right and #text > 0 then
                rightAligned[text], valueLeft[y] = x, left
            elseif not right and valueLeft[y] then
                assert(lastX + 3 <= valueLeft[y], "Label overlaps value: " .. text)
            end
            draws[#draws + 1] = text
        end,
        getLastPos = function() return lastX end,
        getLastLeftPos = function() return lastLeft end,
        drawRectangle = function(x, y, w, h)
            assert(w > 0 and h > 0 and x >= 0 and y >= 0 and x + w <= LCD_W and y + h <= LCD_H)
        end,
    }
    lcd.drawFilledRectangle = lcd.drawRectangle
end

local function finish(job)
    for _ = 1, 1000 do
        if job.done then equal(handles, 0); return job end
        storage.step(job)
    end
    error("storage job never finished")
end

local function packet(...)
    local expected = {...}
    equal(#frames[#frames], #expected)
    for i, value in ipairs(expected) do equal(frames[#frames][i], value) end
end

local function crsfValue(address)
    for i = #frames, 1, -1 do
        local frame = frames[i]
        for offset = frame[4] == 0x07 and 5 or 6, #frame, 3 do
            if frame[offset] == address then return frame[offset + 1] * 256 + frame[offset + 2] end
        end
    end
end

local function tick(sender, config)
    now = now + (config.interpacketpause or 10)
    local count = #frames + #sportFrames
    core.tick(sender, config, now)
    assert(#frames + #sportFrames <= count + 1, "More than one packet per tick")
end

local function run(tool, event)
    local instructions = 0
    debug.sethook(function() instructions = instructions + 100 end, "", 100)
    local result = tool.run(event or 0)
    debug.sethook()
    peakInstructions = math.max(peakInstructions, instructions)
    now = now + 10
    return result
end

local function tool(telemetry)
    local entry = telemetry and "../../TELEMETRY/mswNG.lua" or "../../TOOLS/mswNG.lua"
    local t = assert(loadfile(root .. entry))()
    t.init()
    for _ = 1, 300 do
        if t.background then t.background() end
        run(t)
    end
    return t
end

local function background(t)
    local savedLCD = lcd
    lcd = setmetatable({}, {__index = function() error("LCD accessed in background") end})
    t.background()
    lcd = savedLCD
    now = now + 10
end

local function see(fragment)
    for _, text in ipairs(draws) do
        if string.find(text, fragment, 1, true) then return true end
    end
    error("not on screen: " .. fragment .. " (" .. hostTable.concat(draws, "|") .. ")")
end

reset()
local config = core.defaults()
equal(#config.pages, 1)
equal(#config.pages[1][2], 8)
for _ = 1, 3 do assert(core.addPage(config)) end
assert(not core.addPage(config))
for p, page in ipairs(config.pages) do
    equal(page[1], p - 1)
    for _ = 1, 4 do assert(core.addSwitch(config, page)) end
    equal(#page[2], 12)
    assert(not core.addSwitch(config, page))
end
assert(core.validate(config))
local c = config.pages[1][2][1]
assert(not core.route(config, config.pages[1], c, 1, 1))
assert(not core.pageAddress(config, config.pages[1], 1))
equal(config.pages[1][1], 0)
assert(core.route(config, config.pages[1], c, 255, 8))
equal(c[4], 0)
assert(core.validate(config))
local invalid = core.defaults()
invalid.pages[1][2][1][3] = 9
assert(not core.validate(invalid))
invalid.pages[1][2][1][3] = 1
invalid.pages[1][2][1][1] = "\1"
assert(not core.validate(invalid))

reset()
config = core.defaults()
local sender = core.sender()
config.pages[1][2][1][4] = 1
config.pages[1][2][6][4] = 1
core.rebuild(sender, config)
tick(sender, config)
packet(0, 0xea, 0xa1, 0x07, 0, 4, 1)
local count = #frames
tick(sender, config)
equal(#frames, count)
now = now + config.interval
tick(sender, config)
equal(#frames, count + 1)
assert(core.addPage(config))
config.pages[2][2][8][4] = 1
core.rebuild(sender, config)
blocked = true
tick(sender, config)
packet(0, 0xea, 0xa1, 0x07, 1, 64, 0)
assert(sender.map[1].failed and sender.error)
blocked, inactive = false, true
now = now + 9
tick(sender, config)
assert(sender.map[1].failed and sender.error == "CRSF/ELRS inaktiv")
inactive = false
now = now + 9
tick(sender, config)
assert(not sender.map[1].failed and not sender.error)
hostTable.remove(config.pages)
core.rebuild(sender, config)
blocked = true
tick(sender, config)
packet(0, 0xea, 0xa1, 0x07, 1, 0, 0)
equal(#sender.groups, 2)
blocked = false
now = now + 9
tick(sender, config)
equal(#sender.groups, 1)
assert(not sender.map[1])
-- Removing one output must preserve another active output at the same address.
hostTable.remove(config.pages[1][2], 1)
core.rebuild(sender, config)
tick(sender, config)
packet(0, 0xea, 0xa1, 0x07, 0, 4, 0)
assert(core.pageAddress(config, config.pages[1], 42))
core.rebuild(sender, config)
tick(sender, config)
packet(0, 0xea, 0xa1, 0x09, 2, 0, 0, 0, 42, 0, 0)
equal(sender.groups[1].address, 42)

-- Forty-eight addresses use bounded packets; new states take precedence over failed chunks.
reset()
config = {interval = 100, pages = {}}
for p = 1, 4 do
    local page = {p - 1, {}, "mswNG"}
    config.pages[p] = page
    for s = 1, 12 do page[2][s] = {"S" .. s, (p - 1) * 12 + s - 1, 8, 1} end
end
assert(core.validate(config))
sender = core.sender()
core.rebuild(sender, config)
tick(sender, config)
equal(frames[1][5], 18)
equal(#frames[1], 59)
blocked = true
tick(sender, config)
equal(frames[2][6], 18)
equal(sender.cursor, 19)
blocked = false
now = now + 9
tick(sender, config)
equal(frames[3][6], 36)
tick(sender, config)
equal(frames[4][5], 12)
equal(sender.failedCount, 0)
for _, group in ipairs(sender.groups) do assert(not group.dirty and not group.failed) end
crossfireTelemetryPush = nil
tick(sender, config)
equal(sender.error, "CRSF API fehlt")

-- WM shares the two-bit state words, sends one address and retries only accepted data.
reset()
config = core.defaults()
config.protocol, config.sportPhysicalId, config.sportAppId = 1, 27, 255
config.pages[1][1] = 255
config.pages[1][2][1][4], config.pages[1][2][8][4] = 1, 1
sender = core.sender()
core.rebuild(sender, config)
tick(sender, config)
equal(#frames, 0)
for i, value in ipairs({27, 0x31, 0xffff, 0x4001}) do equal(sportFrames[1][i], value) end
tick(sender, config)
equal(#sportFrames, 1)
now = now + config.interval
tick(sender, config)
equal(#sportFrames, 2)
now = -10
tick(sender, config)
equal(#sportFrames, 3)
config.pages[1][2][1][4] = 0
core.rebuild(sender, config)
blocked = true
tick(sender, config)
assert(sender.error and sender.map[255].failed)
blocked, inactive = false, true
now = now + 9
tick(sender, config)
assert(sender.error and sender.map[255].failed)
inactive = false
now = now + 9
tick(sender, config)
equal(sportFrames[#sportFrames][4], 0x4000)
assert(not sender.error and not sender.map[255].dirty)
sportTelemetryPush = nil
tick(sender, config)
equal(sender.error, "S.Port API fehlt")

-- Rejected WM pushes share a 100 ms retry delay across addresses and foreground/background calls.
reset()
config = core.defaults()
config.protocol = 1
assert(core.addPage(config))
sender = core.sender()
core.rebuild(sender, config)
blocked = true
for time = 0, 99 do
    now = time
    if time == 5 then config.pages[1][2][1][4] = 1 end
    core.rebuild(sender, config)
    core.tick(sender, config, now)
    core.tick(sender, config, now)
end
equal(#sportFrames, 10)
equal(sender.failedCount, 2)
equal(sportFrames[3][3], 0x5100)
equal(sportFrames[3][4], 1)
assert(sender.map[0].failed and sender.map[1].failed)
blocked = false
now = 100
core.tick(sender, config, now)
equal(#sportFrames, 11)
equal(sportFrames[11][3], 0x5100)
equal(sportFrames[11][4], 1)
core.tick(sender, config, now)
equal(#sportFrames, 11)
now = 110
core.tick(sender, config, now)
equal(#sportFrames, 12)
equal(sportFrames[12][4], 0)
assert(not sender.error and not sender.map[0].dirty and not sender.map[1].dirty)
config.pages[1][2][1][4] = 0
core.rebuild(sender, config)
core.tick(sender, config, now)
equal(#sportFrames, 12)
now = 120
core.tick(sender, config, now)
equal(#sportFrames, 13)
equal(sportFrames[13][4], 0)

-- A backwards clock restarts the pause, which is shared across protocol changes.
reset()
config = core.defaults()
config.protocol = 1
sender = core.sender()
core.rebuild(sender, config)
blocked = true
now = 50
core.tick(sender, config, now)
now = 49
core.tick(sender, config, now)
equal(#sportFrames, 2)
now = 58
core.tick(sender, config, now)
equal(#sportFrames, 2)
config.protocol = 0
core.rebuild(sender, config)
blocked = false
core.tick(sender, config, now)
equal(#frames, 0)
now = 59
core.tick(sender, config, now)
equal(#frames, 1)
config.protocol = 1
core.rebuild(sender, config)
core.tick(sender, config, now)
equal(#sportFrames, 2)
now = 68
core.tick(sender, config, now)
equal(#sportFrames, 2)
now = 69
core.tick(sender, config, now)
equal(#sportFrames, 3)
assert(not sender.error)

-- CRSF retries also share the 100 ms delay, including repeated calls at the same time.
reset()
config = core.defaults()
sender = core.sender()
core.rebuild(sender, config)
blocked = true
for time = 0, 99 do
    core.rebuild(sender, config)
    core.tick(sender, config, time)
    core.tick(sender, config, time)
end
equal(#frames, 10)
assert(sender.error and sender.map[0].failed)
blocked = false
core.tick(sender, config, 100)
equal(#frames, 11)
assert(not sender.error and not sender.map[0].failed)

-- Busy and inactive buffers leave unsent data untouched.
for protocol = 0, 1 do
    reset()
    config = core.defaults()
    config.protocol = protocol
    sender = core.sender()
    core.rebuild(sender, config)
    local group, cursor = sender.groups[1], sender.cursor
    local sent = protocol == 1 and sportFrames or frames
    busy = true
    for time = 0, 20 do core.tick(sender, config, time) end
    equal(#sent, 0)
    equal(sender.lastPush, nil)
    equal(sender.cursor, cursor)
    equal(group.last, -1000)
    assert(group.dirty and not group.failed and not sender.error)
    equal(sender.failedCount, 0)
    inactive = true
    core.tick(sender, config, 21)
    equal(sender.error, protocol == 1 and "S.Port inaktiv" or "CRSF/ELRS inaktiv")
    assert(group.dirty and not group.failed)
    inactive, busy = false, false
    config.pages[1][2][1][4] = 1
    core.rebuild(sender, config)
    core.tick(sender, config, 22)
    equal(#sent, 1)
    equal(sent[1][protocol == 1 and 4 or 7], 1)
    equal(sender.lastPush, 22)
    assert(not group.dirty and not sender.error)

    config.protocol = 1 - protocol
    core.rebuild(sender, config)
    assert(sender.off[protocol][1])
    busy = true
    for time = 32, 35 do core.tick(sender, config, time) end
    equal(#sent, 1)
    equal(sender.lastPush, 22)
    equal(#sender.off[protocol], 1)
    assert(sender.offError)
    busy = false
    core.tick(sender, config, 36)
    equal(#sent, 2)
    equal(sent[2][protocol == 1 and 4 or 7], 0)
    equal(#sender.off[protocol], 0)
    assert(not sender.offError)
end

-- Actual pushes observe the pause; inactive RF does not count as a send attempt.
for protocol = 0, 1 do
    reset()
    config = core.defaults()
    config.protocol = protocol
    config.interval, config.interpacketpause = 20, 7
    sender = core.sender()
    core.rebuild(sender, config)
    local sent = protocol == 1 and sportFrames or frames
    local function step(time)
        now = time
        core.tick(sender, config, now)
        core.tick(sender, config, now)
    end
    step(0)
    for time = 1, 6 do
        config.pages[1][2][1][4] = time < 3 and 0 or 1
        core.rebuild(sender, config)
        step(time)
    end
    equal(#sent, 1)
    step(7)
    equal(#sent, 2)
    equal(sent[2][protocol == 1 and 4 or 7], 1)
    for time = 8, 26 do step(time) end
    equal(#sent, 2)
    step(27)
    equal(#sent, 3)
    blocked = true
    config.pages[1][2][1][4] = 0
    core.rebuild(sender, config)
    for time = 28, 33 do step(time) end
    equal(#sent, 3)
    step(34)
    equal(#sent, 4)
    assert(sender.error)
    local retryAt = 34 + config.interpacketpause
    for time = 35, retryAt - 1 do step(time) end
    equal(#sent, 4)
    blocked, inactive = false, true
    step(retryAt)
    equal(#sent, 4)
    inactive = false
    step(retryAt + 1)
    equal(#sent, 5)
    assert(not sender.error)
    for i = 2, #sent do assert(sent[i].at - sent[i - 1].at >= config.interpacketpause) end
end

-- CRSF repeat deadlines belong to individual addresses, not to an entire multi-packet cycle.
do
    reset()
    config = core.defaults()
    config.interval, config.interpacketpause = 23, 7
    config.pages = {}
    for p = 1, 2 do
        local controls = {}
        config.pages[p] = {0, controls, "mswNG"}
        for i = 1, 10 do controls[i] = {"S" .. i, (p - 1) * 10 + i - 1, 1, 0, 0, 0} end
    end
    sender = core.sender()
    core.rebuild(sender, config)
    for time = 0, 37 do
        now = time
        if time == 8 then
            config.pages[2][2][10][4] = 1
            core.rebuild(sender, config)
        end
        core.tick(sender, config, now)
        core.tick(sender, config, now)
    end
    equal(#frames, 6)
    for i, time in ipairs({0, 7, 14, 23, 30, 37}) do equal(frames[i].at, time) end
    equal(frames[1][5], 18)
    equal(frames[2][5], 2)
    equal(frames[3][4], 0x07)
    equal(frames[3][5], 19)
    equal(frames[4][5], 18)
    equal(frames[5][4], 0x07)
    equal(frames[5][5], 18)
    packet(0, 0xea, 0xa1, 0x07, 19, 0, 1)
end

-- A changed address takes precedence over an unchanged address whose interval has expired.
for protocol = 0, 1 do
    reset()
    config = core.defaults()
    config.protocol, config.interval, config.interpacketpause = protocol, 14, 7
    assert(core.addPage(config))
    sender = core.sender()
    core.rebuild(sender, config)
    core.tick(sender, config, 0)
    core.tick(sender, config, 7)
    config.pages[2][2][1][4] = 1
    core.rebuild(sender, config)
    core.tick(sender, config, 14)
    if protocol == 1 then
        equal(sportFrames[#sportFrames][3], 0x5101)
        equal(sportFrames[#sportFrames][4], 1)
    else
        packet(0, 0xea, 0xa1, 0x09, 2, 1, 0, 1, 0, 0, 0)
    end
end

-- Successful sends and shutdowns retain a single pause across repeated protocol changes.
reset()
config = core.defaults()
config.interpacketpause = 7
config.pages[1][2][1][4] = 1
sender = core.sender()
core.rebuild(sender, config)
for time = 0, 28 do
    now = time
    if time == 1 or time == 15 then
        config.protocol = 1 - config.protocol
        core.rebuild(sender, config)
    end
    core.tick(sender, config, now)
    core.tick(sender, config, now)
end
equal(#frames, 3)
equal(#sportFrames, 2)
equal(frames[1].at, 0)
equal(frames[2].at, 7)
equal(sportFrames[1].at, 14)
equal(sportFrames[2].at, 21)
equal(frames[3].at, 28)
equal(frames[2][7], 0)
equal(sportFrames[2][4], 0)
assert(not sender.offError)

-- Rejections always retry after the pause and use the latest state, then resume normal repeats.
for protocol = 0, 1 do
    reset()
    config = core.defaults()
    config.protocol = protocol
    sender = core.sender()
    core.rebuild(sender, config)
    local sent = protocol == 1 and sportFrames or frames
    blocked = true
    core.tick(sender, config, 0)
    equal(#sent, 1)
    for time = 1, 29 do
        core.rebuild(sender, config)
        core.tick(sender, config, time)
        core.tick(sender, config, time)
    end
    equal(#sent, 3)
    assert(sender.error and sender.map[0].failed)
    config.pages[1][2][1][4] = 1
    core.rebuild(sender, config)
    core.tick(sender, config, 30)
    equal(#sent, 4)
    equal(sent[4][protocol == 1 and 4 or 7], 1)
    for time = 31, 39 do core.tick(sender, config, time) end
    equal(#sent, 4)
    blocked = false
    core.tick(sender, config, 40)
    equal(#sent, 5)
    equal(sent[5][protocol == 1 and 4 or 7], 1)
    assert(not sender.error and not sender.map[0].failed)
    config.pages[1][2][1][4] = 0
    core.rebuild(sender, config)
    core.tick(sender, config, 41)
    equal(#sent, 5)
    core.tick(sender, config, 50)
    equal(#sent, 6)
    equal(sent[6][protocol == 1 and 4 or 7], 0)
    core.tick(sender, config, 149)
    equal(#sent, 6)
    core.tick(sender, config, 150)
    equal(#sent, 7)
end

-- Failed CRSF chunks retry without blocking unattempted or newly changed addresses.
reset()
config = {interval = 100, pages = {}}
for p = 1, 2 do
    local controls = {}
    config.pages[p] = {0, controls, "mswNG"}
    for i = 1, 10 do controls[i] = {"S" .. i, (p - 1) * 10 + i - 1, 1, 0, 0, 0} end
end
assert(core.validate(config))
sender = core.sender()
core.rebuild(sender, config)
blocked = true
core.tick(sender, config, 0)
equal(frames[1][5], 18)
blocked = false
core.tick(sender, config, 10)
equal(frames[2][5], 18)
equal(frames[2][6], 18)
assert(sender.error and sender.failedCount == 2)
config.pages[1][2][1][4] = 1
core.rebuild(sender, config)
core.tick(sender, config, 20)
packet(0, 0xea, 0xa1, 0x09, 3, 0, 0, 1, 16, 0, 0, 17, 0, 0)
equal(sender.failedCount, 0)
assert(not sender.error)
core.tick(sender, config, 99)
equal(#frames, 3)
core.tick(sender, config, 110)
equal(frames[4][5], 17)
assert(not sender.error)

-- A rejected zero-state CRSF packet retries alongside changed states before its address is removed.
reset()
config = core.defaults()
assert(core.addPage(config))
config.pages[1][2][1][4], config.pages[2][2][1][4] = 1, 1
sender = core.sender()
core.rebuild(sender, config)
core.tick(sender, config, 0)
hostTable.remove(config.pages)
core.rebuild(sender, config)
blocked = true
core.tick(sender, config, 10)
packet(0, 0xea, 0xa1, 0x07, 1, 0, 0)
config.pages[1][2][1][4] = 0
core.rebuild(sender, config)
blocked = false
core.tick(sender, config, 20)
packet(0, 0xea, 0xa1, 0x09, 2, 0, 0, 0, 1, 0, 0)
assert(not sender.map[1] and not sender.error)

-- Shutdowns stay queued and automatically retry after the packet pause.
for protocol = 0, 1 do
    reset()
    config = core.defaults()
    config.protocol = protocol
    config.pages[1][2][1][4] = 1
    sender = core.sender()
    core.rebuild(sender, config)
    core.tick(sender, config, 0)
    local oldFrames = protocol == 1 and sportFrames or frames
    config.protocol = 1 - protocol
    core.rebuild(sender, config)
    blocked = true
    core.tick(sender, config, config.interpacketpause)
    equal(#oldFrames, 2)
    local retryAt = 2 * config.interpacketpause
    for time = config.interpacketpause + 1, retryAt - 1 do core.tick(sender, config, time) end
    equal(#oldFrames, 2)
    assert(sender.offError and #sender.off[protocol] == 1)
    blocked = false
    core.tick(sender, config, retryAt)
    core.tick(sender, config, retryAt + config.interpacketpause)
    equal(#oldFrames, 3)
    equal(oldFrames[3][protocol == 1 and 4 or 7], 0)
    assert(not sender.offError and #sender.off[protocol] == 0)
end

-- A rejected address must not starve others; rebuilds must preserve WM fairness.
reset()
config = core.defaults()
config.protocol, config.interval = 1, 1000
config.pages[1][2] = {}
for i = 1, 12 do config.pages[1][2][i] = {"S" .. i, i - 1, 1, 1, 0, 0} end
sender = core.sender()
core.rebuild(sender, config)
local nativeSport = sportTelemetryPush
sportTelemetryPush = function(...)
    if select("#", ...) == 0 then return nativeSport() end
    nativeSport(...)
    local frame = sportFrames[#sportFrames]
    return frame[3] % 256 ~= 0
end
for i = 1, 12 do
    core.rebuild(sender, config)
    tick(sender, config)
    if i == 1 then now = now + 9 end
end
equal(#sportFrames, 12)
for i = 1, 12 do equal(sportFrames[i][3], 0x5100 + i - 1) end
assert(sender.error and sender.map[0].failed)
sportTelemetryPush = function(...)
    if select("#", ...) == 0 then return nativeSport() end
    nativeSport(...)
    return 1
end
tick(sender, config)
assert(sender.error and sender.map[0].failed)
sportTelemetryPush = nativeSport
now = now + 9
for _ = 1, 2 do tick(sender, config) end
assert(not sender.error and not sender.map[0].dirty)

-- Removed active addresses are shut down before new WM output; partial removal preserves peers.
reset()
config = core.defaults()
config.protocol = 1
config.pages[1][2][1][4], config.pages[1][2][2][4] = 1, 1
sender = core.sender()
core.rebuild(sender, config)
tick(sender, config)
hostTable.remove(config.pages[1][2], 1)
core.rebuild(sender, config)
tick(sender, config)
equal(sportFrames[#sportFrames][4], 4)
assert(core.pageAddress(config, config.pages[1], 42))
core.rebuild(sender, config)
blocked = true
tick(sender, config)
equal(sportFrames[#sportFrames][3], 0x5100)
equal(sportFrames[#sportFrames][4], 0)
assert(sender.offError)
blocked = false
local shutdownAttempts = #sportFrames
for _ = 1, 9 do
    now = now + 1
    core.tick(sender, config, now)
    equal(#sportFrames, shutdownAttempts)
    assert(sender.offError)
end
tick(sender, config)
equal(sportFrames[#sportFrames][4], 0)
tick(sender, config)
equal(sportFrames[#sportFrames][3], 0x512a)
assert(not sender.offError)
config.pages[1][2] = {}
core.rebuild(sender, config)
tick(sender, config)
equal(sportFrames[#sportFrames][3], 0x512a)
equal(sportFrames[#sportFrames][4], 0)
local emptyFrames = #sportFrames
tick(sender, config)
equal(#sportFrames, emptyFrames)

-- Old transport/IDs survive multiple changes; an unavailable old protocol cannot block the new one.
reset()
config = core.defaults()
config.pages[1][2][1][4] = 1
sender = core.sender()
core.rebuild(sender, config)
tick(sender, config)
config.protocol = 1
core.rebuild(sender, config)
crossfireTelemetryPush = nil
tick(sender, config)
assert(sender.offError)
tick(sender, config)
equal(sportFrames[#sportFrames][4], 1)
config.sportAppId, config.sportPhysicalId = 82, 3
core.rebuild(sender, config)
blocked = true
tick(sender, config)
equal(sportFrames[#sportFrames][1], 0)
equal(sportFrames[#sportFrames][3], 0x5100)
equal(sportFrames[#sportFrames][4], 0)
blocked = false
now = now + 9
tick(sender, config)
tick(sender, config)
tick(sender, config)
equal(sportFrames[#sportFrames][1], 3)
equal(sportFrames[#sportFrames][3], 0x5200)
equal(sportFrames[#sportFrames][4], 1)
assert(sender.offError)
config.protocol = 0
core.rebuild(sender, config)
local restoredCRSF = 0
crossfireTelemetryPush = function(kind, payload)
    if kind == nil then return true end
    equal(kind, 0x32)
    equal(payload[7], 0)
    restoredCRSF = restoredCRSF + 1
    return true
end
tick(sender, config)
equal(restoredCRSF, 1)
tick(sender, config)
equal(sportFrames[#sportFrames][1], 3)
equal(sportFrames[#sportFrames][3], 0x5200)
equal(sportFrames[#sportFrames][4], 0)
assert(not sender.offError)

-- Never accepted or already-off WM outputs do not create stale shutdowns on ID changes.
reset()
config = core.defaults()
config.protocol = 1
sender = core.sender()
core.rebuild(sender, config)
tick(sender, config)
config.sportPhysicalId = 1
core.rebuild(sender, config)
tick(sender, config)
equal(sportFrames[#sportFrames][1], 1)
equal(#sender.off[1], 0)
config.pages[1][2][1][4] = 1
core.rebuild(sender, config)
blocked = true
tick(sender, config)
config.sportAppId = 82
core.rebuild(sender, config)
equal(#sender.off[1], 0)
for key, value in pairs({protocol = 2, sportPhysicalId = 28, sportAppId = 256, interpacketpause = 0}) do
    local invalidConfig = core.defaults()
    invalidConfig[key] = value
    assert(not core.validate(invalidConfig))
end

-- Stored WM settings drive native inputs in the telemetry background, without a foreground UI.
reset()
config = core.defaults()
config.protocol, config.sportPhysicalId, config.sportAppId = 1, 4, 82
config.pages[1][2][1][5] = 101
assert(not finish(storage.save(storage.path(), config, 0, 0)).error)
switchValues[101] = true
local wmTelemetry = assert(loadfile(root .. "../../TELEMETRY/mswNG.lua"))()
wmTelemetry.init()
for _ = 1, 300 do background(wmTelemetry) end
equal(loads["ui.lua"], nil)
equal(#frames, 0)
for i, value in ipairs({4, 0x31, 0x5200, 1}) do equal(sportFrames[#sportFrames][i], value) end
switchValues[101] = false
background(wmTelemetry)
equal(sportFrames[#sportFrames][4], 0)
run(wmTelemetry)
see("Funktionen 1/1")

-- Physical/logical/inverted assignments follow EdgeTX, with one rebuild for a batch.
reset()
config = core.defaults()
config.pages[1][2][1][5] = 1
config.pages[1][2][2][5] = 101
config.pages[1][2][3][5] = -1
config.pages[1][2][4][4] = 1
sender = core.sender()
switchValues[1], switchValues[101], switchValues[-1] = true, false, false
local rebuild, rebuildCount = core.rebuild, 0
core.rebuild = function(...)
    rebuildCount = rebuildCount + 1
    return rebuild(...)
end
core.poll(sender, config)
equal(rebuildCount, 1)
tick(sender, config)
packet(0, 0xea, 0xa1, 0x07, 0, 0, 65)
switchValues[1], switchValues[101], switchValues[-1] = false, true, true
core.poll(sender, config)
equal(rebuildCount, 2)
tick(sender, config)
packet(0, 0xea, 0xa1, 0x07, 0, 0, 84)
core.poll(sender, config)
equal(rebuildCount, 2)
config.pages[1][2][2][5] = 999
core.poll(sender, config)
equal(config.pages[1][2][2][4], 0)
assert(sender.inputError)
getSwitchValue = nil
core.poll(sender, config)
equal(config.pages[1][2][3][4], 0)
equal(config.pages[1][2][4][4], 1)
equal(sender.inputError, "Schalter API fehlt")
core.rebuild = rebuild

-- Two independent slots, read-back verification, recovery and strict parsing.
reset()
local path = storage.path()
assert(string.find(path, "model-4d6f64656c2f31", 1, true))
local missing = finish(storage.load(path))
assert(not missing.error and not missing.result)
config = core.defaults()
config.pages[1][3] = "Deck / Licht"
config.pages[1][2][1][1] = 'Licht "A"'
config.pages[1][2][1][5] = -101
config.menuAction = 1
config.interpacketpause = 7
config.protocol, config.sportPhysicalId, config.sportAppId = 1, 27, 255
config.pages[1][2][2][6], config.pages[1][2][2][4] = 1, 1
local saved = finish(storage.save(path, config, 0, 0))
assert(not saved.error)
equal(saved.slot, 1)
local first = fs[path .. ".a"]
config.pages[1][2][1][1] = "Heck"
config.pages[1][3] = "Maschinenraum"
saved = finish(storage.save(path, config, saved.slot, saved.generation))
assert(not saved.error)
equal(saved.slot, 2)
equal(fs[path .. ".a"], first)
local loaded = finish(storage.load(path))
equal(loaded.result.pages[1][2][1][1], "Heck")
equal(loaded.result.pages[1][2][1][5], -101)
equal(loaded.result.pages[1][3], "Maschinenraum")
equal(loaded.result.menuAction, 1)
equal(loaded.result.interpacketpause, 7)
equal(loaded.result.autoRetry, nil)
equal(loaded.result.protocol, 1)
equal(loaded.result.sportPhysicalId, 27)
equal(loaded.result.sportAppId, 255)
equal(loaded.result.pages[1][2][2][6], 1)
equal(loaded.result.pages[1][2][2][4], 0)
equal(loaded.generation, 2)
local second = fs[path .. ".b"]
fs[path .. ".b"] = string.gsub(second, "4865636b", "4865636a")
loaded = finish(storage.load(path))
assert(loaded.warning and not loaded.error)
equal(loaded.generation, 1)
equal(loaded.result.autoRetry, nil)
fs[path .. ".b"] = second .. "unexpected\n"
loaded = finish(storage.load(path))
assert(loaded.warning and not loaded.error)
equal(loaded.generation, 1)
fs[path .. ".b"] = second
fs[path .. ".b"] = string.sub(fs[path .. ".b"], 1, -5)
loaded = finish(storage.load(path))
assert(loaded.warning and not loaded.error)
equal(loaded.result.pages[1][2][1][1], 'Licht "A"')
equal(loaded.result.pages[1][3], "Deck / Licht")
writeError = true
local failed = finish(storage.save(path, config, loaded.slot, loaded.generation))
assert(failed.error)
equal(fs[path .. ".a"], first)
writeError, truncate = false, true
failed = finish(storage.save(path, config, loaded.slot, loaded.generation))
assert(failed.error)
equal(fs[path .. ".a"], first)
truncate = false
fs[path .. ".a"], fs[path .. ".b"] = "not a config\n", string.rep("x", 400)
loaded = finish(storage.load(path))
assert(loaded.error and not loaded.result)
equal(handles, 0)

-- Force preemption in any gsub callback, reproducing EdgeTX's C-call yield boundary.
reset()
local nativeGsub = string.gsub
string.gsub = function(text, pattern, replacement)
    if type(replacement) == "function" then
        local callback = replacement
        replacement = function(...)
            coroutine.yield()
            return callback(...)
        end
    end
    return nativeGsub(text, pattern, replacement)
end
local nativeRead, nativeWrite = io.read, io.write
io.read = function(...) coroutine.yield(); return nativeRead(...) end
io.write = function(...) coroutine.yield(); return nativeWrite(...) end
local thread = coroutine.create(function()
    model.getInfo = function() return {name = "M/\195\164"} end
    local storagePath = storage.path()
    equal(storagePath, "/SCRIPTS/LIB/mswNG/model-4d2fc3a4")
    local data = core.defaults()
    data.pages[1][2][1][1] = '!"#% /9AZaz~'
    local written = finish(storage.save(storagePath, data, 0, 0))
    assert(not written.error, written.error)
    local restored = finish(storage.load(storagePath))
    assert(not restored.error, restored.error)
    equal(restored.result.pages[1][2][1][1], data.pages[1][2][1][1])
end)
while coroutine.status(thread) ~= "dead" do
    local ok, err = coroutine.resume(thread)
    assert(ok, err)
end
string.gsub = nativeGsub
equal(handles, 0)

-- Unsupported storage formats are rejected even with a valid checksum.
for _, old in ipairs({
    "MSNG 1 7 1 100 238\nP 12 1\nS -1 8 0 4c6567616379\n",
    "MSNG 2 9 1 100\nP 12 1\nS -1 8 0 4c6567616379\n",
    "MSNG 3 10 1 100\nP 12 1 4465636b\nS -1 8 0 4c6567616379\n",
    "MSNG 4 11 1 100 1\nP 12 1 4465636b\nS -1 8 0 1 4c6567616379\n",
    "MSNG 5 12 1 100 1 1 27 255\nP 12 1 4465636b\nS -1 8 0 1 4c6567616379\n",
}) do
    reset()
    local sum = 0
    for i = 1, #old do sum = (sum * 33 + string.byte(old, i)) % 65521 end
    fs[storage.path() .. ".a"] = old .. "E " .. sum .. "\n"
    loaded = finish(storage.load(storage.path()))
    assert(loaded.error and not loaded.result)
    equal(handles, 0)
end

-- Legacy files retain their settings but discard either retry choice when upgraded to format 8.
for _, format in ipairs({6, 7}) do
    for previousRetry = 0, 1 do
        reset()
        path = storage.path()
        local pause = format == 7 and 7 or 10
        local legacy = string.format("MSNG %d 13 1 100 1 1 27 255 %d%s\n", format, previousRetry,
                                     format == 7 and " 7" or "") ..
                       "P 12 1 4465636b\nS -1 8 0 1 4c6567616379\n"
        local sum = 0
        for i = 1, #legacy do sum = (sum * 33 + string.byte(legacy, i)) % 65521 end
        fs[path .. ".a"] = legacy .. "E " .. sum .. "\n"
        loaded = finish(storage.load(path))
        assert(not loaded.error, loaded.error)
        equal(loaded.result.autoRetry, nil)
        equal(loaded.result.interpacketpause, pause)
        equal(loaded.result.protocol, 1)
        equal(loaded.result.sportPhysicalId, 27)
        equal(loaded.result.sportAppId, 255)
        equal(loaded.result.menuAction, 1)
        equal(loaded.result.pages[1][1], 12)
        equal(loaded.result.pages[1][3], "Deck")
        equal(loaded.result.pages[1][2][1][1], "Legacy")
        equal(loaded.result.pages[1][2][1][6], 1)
        equal(loaded.generation, 13)
        sender = core.sender()
        core.rebuild(sender, loaded.result)
        blocked = true
        core.tick(sender, loaded.result, 0)
        blocked = false
        core.tick(sender, loaded.result, pause)
        equal(#sportFrames, 2)
        assert(not sender.error and not sender.map[12].failed)
        saved = finish(storage.save(path, loaded.result, loaded.slot, loaded.generation))
        assert(not saved.error, saved.error)
        assert(string.find(fs[path .. ".b"], "MSNG 8 14 1 100 1 1 27 255 " .. pause .. "\n", 1, true) == 1)
        loaded = finish(storage.load(path))
        assert(not loaded.error, loaded.error)
        equal(loaded.result.autoRetry, nil)
        equal(loaded.result.interpacketpause, pause)
        equal(loaded.result.protocol, 1)
        equal(loaded.generation, 14)
    end
end

for _, format in ipairs({7, 8}) do
    for _, setting in ipairs({"", " 0", " 101", " -1", " 1.5"}) do
        reset()
        local malformed = "MSNG " .. format .. " 1 1 100 0 0 0 81" ..
                          (format == 7 and " 1" or "") .. setting .. "\nP 0 0 4465636b\n"
        local sum = 0
        for i = 1, #malformed do sum = (sum * 33 + string.byte(malformed, i)) % 65521 end
        fs[storage.path() .. ".a"] = malformed .. "E " .. sum .. "\n"
        loaded = finish(storage.load(storage.path()))
        assert(loaded.error and not loaded.result)
    end
end

for _, setting in ipairs({"", " 2"}) do
    reset()
    local malformed = "MSNG 6 1 1 100 0 0 0 81" .. setting .. "\nP 0 0 4465636b\n"
    local sum = 0
    for i = 1, #malformed do sum = (sum * 33 + string.byte(malformed, i)) % 65521 end
    fs[storage.path() .. ".a"] = malformed .. "E " .. sum .. "\n"
    loaded = finish(storage.load(storage.path()))
    assert(loaded.error and not loaded.result)
end

for _, fields in ipairs({{4, "0"}, {1, "2"}, {1, ""}}) do
    reset()
    local malformed = "MSNG 6 1 1 100 " .. fields[1] .. " 0 0 81 1\nP 0 1 4465636b\nS -1 1 0 " ..
        fields[2] .. " 4c69636874\n"
    local sum = 0
    for i = 1, #malformed do sum = (sum * 33 + string.byte(malformed, i)) % 65521 end
    fs[storage.path() .. ".a"] = malformed .. "E " .. sum .. "\n"
    loaded = finish(storage.load(storage.path()))
    assert(loaded.error and not loaded.result)
end

-- Editor navigation, transactional edits, names, page deletion and endpoint retirement.
reset()
local app = {core = core, config = core.defaults(), sender = core.sender(), page = 1}
local changed = 0
app.changed = function() changed = changed + 1; core.rebuild(app.sender, app.config) end
local editor = assert(loadfile(root .. "editor.lua"))(app)
editor.run(EVT_VIRTUAL_ENTER)
for _ = 1, 3 do editor.run(EVT_VIRTUAL_NEXT) end
editor.run(EVT_VIRTUAL_ENTER)
equal(#app.config.pages, 4)
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_PREV)
editor.run(EVT_VIRTUAL_ENTER)
assert(editor.confirm)
editor.run(EVT_VIRTUAL_EXIT)
equal(#app.config.pages, 4)
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_PREV)
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_ENTER)
equal(#app.config.pages, 3)
editor.row = 2
editor.run(EVT_VIRTUAL_ENTER)
equal(editor.screen, "page")
editor.row = 2
editor.run(EVT_VIRTUAL_ENTER)
equal(editor.length, 20)
editor.value = "Deckbeleuchtung     "
editor.run(EVT_VIRTUAL_NEXT_PAGE)
equal(app.config.pages[1][3], "Deckbeleuchtung")
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_NEXT)
editor.run(EVT_VIRTUAL_EXIT)
equal(app.config.pages[1][3], "Deckbeleuchtung")
editor.run(EVT_VIRTUAL_ENTER)
editor.value = string.rep(" ", 20)
editor.run(EVT_VIRTUAL_NEXT_PAGE)
equal(app.message, "Titel darf nicht leer sein")
equal(app.config.pages[1][3], "Deckbeleuchtung")
app.message = nil
editor.run(EVT_VIRTUAL_EXIT)
editor.row = 12
editor.run(EVT_VIRTUAL_ENTER)
equal(#app.config.pages[1][2], 9)
equal(editor.screen, "control")
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_NEXT)
editor.run(EVT_VIRTUAL_NEXT_PAGE)
equal(string.sub(app.config.pages[1][2][9][1], 1, 1), "B")
editor.row = 2
editor.run(EVT_VIRTUAL_ENTER)
editor.value = 0
editor.run(EVT_VIRTUAL_ENTER)
equal(app.message, "Adresse/Ausgang belegt")
equal(app.config.pages[1][2][9][2], 3)
app.message = nil
editor.run(EVT_VIRTUAL_EXIT)
app.config.pages[1][2][9][4] = 1
core.rebuild(app.sender, app.config)
tick(app.sender, app.config)
editor.row = 6
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_ENTER)
equal(#app.config.pages[1][2], 8)
tick(app.sender, app.config)
assert(not app.sender.map[3])
assert(changed > 0)

editor.screen, editor.row, editor.control = "control", 4, 1
editor.run(EVT_VIRTUAL_ENTER)
equal(editor.editing, "switch")
for _ = 1, 3 do editor.run(EVT_VIRTUAL_NEXT) end
equal(editor.displayValue(), "SAup")
editor.run(EVT_VIRTUAL_ENTER)
equal(app.config.pages[1][2][1][5], 1)
equal(editor.switches, nil)
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_NEXT)
equal(editor.displayValue(), "L01")
editor.run(EVT_VIRTUAL_EXIT)
equal(app.config.pages[1][2][1][5], 1)
equal(editor.switches, nil)
editor.run(EVT_VIRTUAL_ENTER)
for _ = 1, 3 do editor.run(EVT_VIRTUAL_PREV) end
editor.run(EVT_VIRTUAL_ENTER)
equal(app.config.pages[1][2][1][5], 0)
local nativeSwitches = switches
switches = nil
editor.run(EVT_VIRTUAL_ENTER)
equal(app.message, "Schalterauswahl fehlt")
app.message, switches = nil, nativeSwitches

editor.screen, editor.row = "global", 3
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_NEXT)
editor.run(EVT_VIRTUAL_ENTER)
equal(app.config.interval, 105)
editor.row = 4
editor.run(EVT_VIRTUAL_ENTER)
equal(editor.displayValue(), "Aus")
for _, label in ipairs({"Bedienung", "Naechste Seite", "Setup"}) do
    editor.run(EVT_VIRTUAL_NEXT)
    equal(editor.displayValue(), label)
end
editor.run(EVT_VIRTUAL_EXIT)
equal(app.config.menuAction, 0)
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_NEXT)
editor.run(EVT_VIRTUAL_ENTER)
equal(app.config.menuAction, 1)
editor.screen, editor.row = "control", 5
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_NEXT)
equal(editor.displayValue(), "Taster")
editor.run(EVT_VIRTUAL_ENTER)
equal(app.config.pages[1][2][1][6], 1)
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_PREV)
editor.run(EVT_VIRTUAL_EXIT)
equal(app.config.pages[1][2][1][6], 1)
editor.screen, editor.row = "global", 5
equal(editor.run(EVT_VIRTUAL_ENTER), "save")
local changesBeforeVersion = changed
editor.run(EVT_VIRTUAL_NEXT)
equal(editor.run(EVT_VIRTUAL_ENTER), nil)
equal(editor.editing, nil)
equal(changed, changesBeforeVersion)
editor.run(EVT_VIRTUAL_NEXT)
equal(editor.item(editor.row), "Protokoll")
editor.run(EVT_VIRTUAL_ENTER)
equal(editor.displayValue(), "CRSF")
editor.run(EVT_VIRTUAL_NEXT)
editor.run(EVT_VIRTUAL_ENTER)
equal(app.config.protocol, 1)
equal(editor.count(), 11)
for _, setting in ipairs({{8, "sportPhysicalId", 1}, {9, "sportAppId", 82}}) do
    editor.row = setting[1]
    editor.run(EVT_VIRTUAL_ENTER)
    editor.run(EVT_VIRTUAL_NEXT)
    editor.run(EVT_VIRTUAL_EXIT)
    editor.run(EVT_VIRTUAL_ENTER)
    editor.run(EVT_VIRTUAL_NEXT)
    editor.run(EVT_VIRTUAL_ENTER)
    equal(app.config[setting[2]], setting[3])
end
editor.row = 7
editor.run(EVT_VIRTUAL_ENTER)
editor.run(EVT_VIRTUAL_PREV)
editor.run(EVT_VIRTUAL_ENTER)
equal(app.config.protocol, 0)
equal(editor.count(), 9)
editor.row = editor.count()
equal(editor.run(EVT_VIRTUAL_ENTER), "close")
editor.run(EVT_VIRTUAL_NEXT)
equal(editor.row, 1)

for protocol = 0, 1 do
    app.config.protocol = protocol
    app.config.interpacketpause = 10
    editor.row = editor.count() - 1
    local pauseLabel, pauseValue = editor.item(editor.row)
    equal(pauseLabel, "Paketpause ms")
    equal(pauseValue, 100)
    editor.run(EVT_VIRTUAL_ENTER)
    editor.run(EVT_VIRTUAL_NEXT)
    editor.run(EVT_VIRTUAL_EXIT)
    equal(app.config.interpacketpause, 10)
    editor.run(EVT_VIRTUAL_ENTER)
    editor.run(EVT_VIRTUAL_NEXT)
    editor.run(EVT_VIRTUAL_ENTER)
    equal(app.config.interpacketpause, 11)
    editor.run(EVT_VIRTUAL_NEXT)
    equal(editor.item(editor.row), "Zurueck")
    equal(editor.run(EVT_VIRTUAL_ENTER), "close")
end

-- A completely empty page remains editable and receives output 1 when adding again.
app.config.pages[1][2] = {}
editor.screen, editor.row = "page", 4
editor.run(EVT_VIRTUAL_ENTER)
equal(#app.config.pages[1][2], 1)
equal(app.config.pages[1][2][1][3], 1)

-- Deletion without EdgeTX's unavailable table library preserves order and other active outputs.
for protocol = 0, 1 do
    for _, case in ipairs({{1, 8}, {4, 8}, {8, 8}, {1, 1}}) do
        reset()
        local deleting = {core = core, config = core.defaults(), sender = core.sender(), page = 1}
        deleting.config.protocol = protocol
        local controls = deleting.config.pages[1][2]
        while #controls > case[2] do controls[#controls] = nil end
        local previous = {}
        for i, c in ipairs(controls) do previous[i], c[4] = c, 1 end
        deleting.changed = function()
            deleting.dirty = true
            core.rebuild(deleting.sender, deleting.config)
        end
        core.rebuild(deleting.sender, deleting.config)
        tick(deleting.sender, deleting.config)
        local deletingEditor = assert(loadfile(root .. "editor.lua"))(deleting)
        deletingEditor.screen, deletingEditor.row, deletingEditor.control = "control", 6, case[1]
        deletingEditor.run(EVT_VIRTUAL_ENTER)
        deletingEditor.run(EVT_VIRTUAL_EXIT)
        equal(#controls, case[2])
        equal(deleting.dirty, nil)
        deletingEditor.run(EVT_VIRTUAL_ENTER)
        deletingEditor.run(EVT_VIRTUAL_ENTER)
        equal(#controls, case[2] - 1)
        equal(deleting.dirty, true)
        equal(deletingEditor.screen, "page")
        local expectedValue = 0
        for i, c in ipairs(controls) do
            equal(c, previous[i < case[1] and i or i + 1])
            expectedValue = expectedValue + 4 ^ (c[3] - 1)
        end
        tick(deleting.sender, deleting.config)
        if protocol == 0 then packet(0, 0xea, 0xa1, 0x07, 0, math.floor(expectedValue / 256), expectedValue % 256)
        else equal(sportFrames[#sportFrames][4], expectedValue) end
        if #controls == 0 then equal(deleting.sender.map[0], nil) end
        assert(core.validate(deleting.config))
    end
end

-- Foreground calls neither advance storage nor poll inputs or transmit, even at the same time as background.
for protocol = 0, 1 do
    reset()
    local foreground = assert(loadfile(root .. "app.lua"))(true)
    foreground.init()
    for _ = 1, 300 do run(foreground) end
    assert(foreground.busy)
    equal(#frames + #sportFrames, 0)
    for _ = 1, 300 do background(foreground) end
    assert(not foreground.busy)
    run(foreground)
    foreground.config.protocol = protocol
    assert(core.addPage(foreground.config))
    local controls = foreground.config.pages[1][2]
    controls[1][5] = 101
    foreground.changed()
    switchValues[101] = true
    local polls, ticks = 0, 0
    local poll, tick = foreground.core.poll, foreground.core.tick
    foreground.core.poll = function(...)
        polls = polls + 1
        return poll(...)
    end
    foreground.core.tick = function(...)
        ticks = ticks + 1
        return tick(...)
    end
    local attempts = #frames + #sportFrames
    foreground.run(EVT_VIRTUAL_NEXT)
    foreground.run(EVT_VIRTUAL_ENTER)
    equal(controls[2][4], 1)
    equal(controls[1][4], 0)
    equal(polls, 0)
    equal(ticks, 0)
    equal(#frames + #sportFrames, attempts)
    now = now + foreground.config.interpacketpause
    foreground.background()
    equal(controls[1][4], 1)
    equal(polls, 1)
    equal(ticks, 1)
    equal(#frames + #sportFrames, attempts + 1)
    foreground.run(0)
    equal(polls, 1)
    equal(ticks, 1)
    if protocol == 1 then equal(sportFrames[#sportFrames][4], 5)
    else packet(0, 0xea, 0xa1, 0x09, 2, 0, 0, 5, 1, 0, 0) end

    foreground.save("close")
    attempts = #frames + #sportFrames
    local openHandles = handles
    for _ = 1, 300 do run(foreground) end
    assert(foreground.busy)
    equal(handles, openHandles)
    equal(#frames + #sportFrames, attempts)
    for _ = 1, 300 do background(foreground) end
    assert(not foreground.busy and not foreground.dirty)
    equal(handles, 0)
    run(foreground, EVT_VIRTUAL_NEXT_PAGE)
    equal(foreground.page, 1)
    run(foreground, EVT_VIRTUAL_NEXT_PAGE)
    equal(foreground.page, 2)
end

-- Output state and selection are independent; markers and alignment match each control type.
for _, size in ipairs({{128, 64}, {212, 64}, {128, 96}, {212, 96}}) do
    reset()
    LCD_W, LCD_H = size[1], size[2]
    local display = {core = core, config = core.defaults(), sender = core.sender(), page = 1}
    local controls = display.config.pages[1][2]
    controls[1] = {"Licht", -1, 1, 0, 0, 0}
    controls[2] = {"Taster", -1, 2, 1, 0, 1}
    controls[3] = {"Extern", -1, 3, 0, 1, 0}
    controls[4] = {"ExternT", -1, 4, 1, 1, 1}
    for i = 8, 5, -1 do controls[i] = nil end
    display.release = function() end
    core.rebuild(display.sender, display.config)
    local ui = assert(loadfile(root .. "ui.lua"))(display)
    local texts, borders, fills
    local clear, text, border, fill = lcd.clear, lcd.drawText, lcd.drawRectangle, lcd.drawFilledRectangle
    lcd.clear = function() clear(); texts, borders, fills = {}, {}, {} end
    lcd.drawText = function(x, y, value, flags)
        text(x, y, value, flags)
        texts[value] = {x = x, y = y, flags = flags}
    end
    lcd.drawRectangle = function(x, y, w, h)
        border(x, y, w, h)
        borders[x .. ":" .. y] = true
    end
    lcd.drawFilledRectangle = function(x, y, w, h)
        fill(x, y, w, h)
        fills[x .. ":" .. y] = true
    end

    local columns = math.max(1, math.floor(LCD_W / 64))
    local width = math.floor(LCD_W / columns)
    local rows = math.min(math.ceil(#controls / columns), math.floor((LCD_H - 19) / 11))
    local height = math.floor((LCD_H - 19) / rows)
    local function cell(index, selected)
        local offset = math.max(0, math.floor((selected - 1) / columns) - rows + 1) * columns
        local position = index - offset - 1
        return (position % columns) * width, 10 + math.floor(position / columns) * height
    end
    local function key(index, selected, inset)
        local x, y = cell(index, selected)
        return (x + (inset or 0)) .. ":" .. (y + (inset or 0))
    end
    now = 0
    ui.run(0)
    equal(texts["Licht"].x, 5)
    equal(texts[">Taster"].x, width + 5)
    local x3 = cell(3, 1)
    local x4 = cell(4, 1)
    equal(texts["^Extern"].x, x3 + 5)
    equal(texts["^ExternT"].x, x4 + 5)
    equal(texts["Licht"].flags, SMLSIZE)
    equal(texts[">Taster"].flags, SMLSIZE + INVERS)
    equal(texts["^Extern"].flags, SMLSIZE)
    equal(texts["^ExternT"].flags, SMLSIZE + INVERS)
    assert(not texts[">^ExternT"] and not texts["TExternT"])
    assert(borders[key(1, 1)] and borders[key(2, 1)])
    assert(not fills[key(1, 1, 1)] and fills[key(2, 1, 1)])
    assert(fills[key(4, 1, 1)])

    now = 50
    ui.run(0)
    assert(not borders[key(1, 1)] and borders[key(2, 1)])
    equal(texts["Licht"].flags, SMLSIZE)
    ui.run(EVT_VIRTUAL_ENTER)
    assert(controls[1][4] == 1 and fills[key(1, 1, 1)] and not borders[key(1, 1)])
    equal(texts["Licht"].flags, SMLSIZE + INVERS)
    now = 100
    ui.run(0)
    assert(borders[key(1, 1)] and fills[key(1, 1, 1)])
    equal(texts["Licht"].flags, SMLSIZE + INVERS)

    for _ = 1, #controls do ui.run(EVT_VIRTUAL_NEXT) end
    assert(texts["Seite >"] and borders[key(5, 5)])
    now = 150
    ui.run(0)
    assert(texts["Seite >"] and not borders[key(5, 5)])
    ui.run(EVT_VIRTUAL_NEXT)
    assert(texts["Setup"] and not borders[key(6, 6)])
    now = 200
    ui.run(0)
    assert(borders[key(6, 6)])
end

-- Tool lifecycle on small/wide/tall LCDs, lazy editor, persistence and failure dialogs.
for _, size in ipairs({{128, 64}, {212, 64}, {128, 96}, {212, 96}}) do
    reset()
    LCD_W, LCD_H = size[1], size[2]
    local t = tool()
    equal(loads["editor.lua"], nil)
    see("Funktionen 1/1")
    run(t, EVT_VIRTUAL_ENTER)
    equal(frames[#frames][7], 1)
    for _ = 1, 9 do run(t, EVT_VIRTUAL_NEXT) end
    run(t, EVT_VIRTUAL_ENTER)
    equal(loads["editor.lua"], 1)
    see("Einstellungen")
    see("Seite bearbeiten")
    equal(rightAligned["1"], LCD_W - 1)
    equal(rightAligned["1000"], LCD_W - 1)
    for _ = 1, 5 do run(t, EVT_VIRTUAL_NEXT) end
    see("Softwareversion")
    equal(rightAligned["12"], LCD_W - 1)
    run(t, EVT_VIRTUAL_ENTER)
    see("Softwareversion")
    for _ = 1, 5 do run(t, EVT_VIRTUAL_PREV) end
    run(t, EVT_VIRTUAL_ENTER)
    for _ = 1, 3 do run(t, EVT_VIRTUAL_NEXT) end
    equal(rightAligned["4"], LCD_W - 1)
    run(t, EVT_VIRTUAL_ENTER)
    run(t, EVT_VIRTUAL_NEXT)
    run(t, EVT_VIRTUAL_ENTER)
    run(t, EVT_VIRTUAL_NEXT)
    run(t, EVT_VIRTUAL_NEXT)
    run(t, EVT_VIRTUAL_NEXT)
    run(t, EVT_VIRTUAL_ENTER)
    run(t, EVT_VIRTUAL_ENTER)
    run(t, EVT_VIRTUAL_NEXT)
    run(t, EVT_VIRTUAL_NEXT_PAGE)
    run(t, EVT_VIRTUAL_EXIT)
    run(t, EVT_VIRTUAL_EXIT)
    for _ = 1, 3 do run(t, EVT_VIRTUAL_NEXT) end
    run(t, EVT_VIRTUAL_ENTER)
    for _ = 1, 300 do run(t) end
    see("Funktionen 1/4")
    run(t, EVT_VIRTUAL_NEXT_PAGE)
    see("Funktionen 2/4")
    run(t, EVT_VIRTUAL_PREV_PAGE)
    see("Funktionen 1/4")
    equal(run(t, EVT_VIRTUAL_EXIT), 2)
    t = tool()
    see("Funktionen 1/4")
    equal(frames[#frames][8], 0) -- runtime switch states are never restored from disk
    equal(handles, 0)
end

-- MENU actions are disabled by default and only affect the control screen.
reset()
local input = assert(loadfile(root .. "app.lua"))(true)
input.init()
for _ = 1, 300 do background(input) end
run(input)
assert(core.addPage(input.config))
input.changed()
for _, event in ipairs({EVT_MENU_FIRST, EVT_MENU_LONG, EVT_MENU_REPT, EVT_VIRTUAL_MENU}) do run(input, event) end
equal(input.config.pages[1][2][1][4], 0)
equal(input.page, 1)
equal(loads["editor.lua"], nil)
input.config.menuAction = 2
run(input, EVT_MENU_FIRST)
equal(input.page, 1)
run(input, EVT_VIRTUAL_MENU)
equal(input.page, 2)
run(input, EVT_VIRTUAL_MENU)
equal(input.page, 1)
input.config.menuAction = 3
run(input, EVT_VIRTUAL_MENU)
see("Einstellungen")
input.config.menuAction = 2
run(input, EVT_VIRTUAL_MENU)
equal(input.page, 1)
see("Einstellungen")
run(input, EVT_VIRTUAL_EXIT)
input.config.menuAction = 1
for _ = 1, 9 do run(input, EVT_VIRTUAL_NEXT) end
run(input, EVT_MENU_FIRST)
see("Einstellungen")
run(input, EVT_VIRTUAL_MENU)
see("Einstellungen")

-- The physical key behind virtual MENU varies; every phase must follow that key.
for _, menuBreak in ipairs({0x22, 0x29, 0x2a, 0x2b}) do
    reset()
    EVT_VIRTUAL_MENU = menuBreak
    local first, long, repeated = menuBreak + 0x40, menuBreak + 0x60, menuBreak + 0x20
    input = assert(loadfile(root .. "app.lua"))(true)
    input.init()
    for _ = 1, 300 do background(input) end
    run(input)
    input.config.menuAction = 1
    local controls = input.config.pages[1][2]
    controls[2][6] = 1
    input.changed()
    run(input, first)
    equal(controls[1][4], 1)
    run(input, long)
    run(input, repeated)
    run(input, menuBreak)
    equal(controls[1][4], 1)
    run(input, EVT_VIRTUAL_ENTER)
    equal(controls[1][4], 0)
    run(input, EVT_VIRTUAL_NEXT)
    run(input, EVT_VIRTUAL_ENTER)
    equal(controls[2][4], 0)
    run(input)
    see("Menutaste nutzen")
    run(input, EVT_VIRTUAL_EXIT)
    run(input, first)
    equal(controls[2][4], 1)
    background(input)
    packet(0, 0xea, 0xa1, 0x07, 0, 0, 4)
    run(input, long)
    for _ = 1, 8 do
        now = now + 40
        run(input, repeated)
        background(input)
        run(input)
        equal(controls[2][4], 1)
    end
    -- Some keys (notably SHIFT) produce no REPT events while held.
    for _ = 1, 8 do
        now = now + 40
        run(input)
        background(input)
        equal(controls[2][4], 1)
    end
    run(input, menuBreak)
    equal(controls[2][4], 0)
    background(input)
    packet(0, 0xea, 0xa1, 0x07, 0, 0, 0)
    run(input, first)
    run(input, EVT_VIRTUAL_PREV)
    equal(controls[2][4], 0)
    run(input, menuBreak)
    equal(controls[1][4], 0)
    run(input, EVT_VIRTUAL_ENTER)
    run(input, EVT_VIRTUAL_NEXT)
    run(input, first)
    blocked = true
    run(input, menuBreak)
    background(input)
    equal(controls[2][4], 0)
    assert(input.sender.failedCount > 0)
    blocked = false
    run(input)
    now = now + 10
    background(input)
    packet(0, 0xea, 0xa1, 0x07, 0, 0, 1)
    run(input, first)
    now = now + 80
    background(input)
    equal(controls[2][4], 1)
    background(input)
    equal(controls[2][4], 0)
    equal(controls[1][4], 1)
    packet(0, 0xea, 0xa1, 0x07, 0, 0, 1)
    run(input, menuBreak)
    equal(controls[2][4], 0)
    run(input, EVT_VIRTUAL_NEXT)
    run(input, first)
    run(input, EVT_VIRTUAL_EXIT)
    equal(controls[2][4], 0)
    run(input, first)
    run(input, EVT_VIRTUAL_NEXT_PAGE)
    equal(controls[2][4], 0)
    run(input, EVT_VIRTUAL_NEXT)
    run(input, first)
    equal(controls[2][4], 1)
    input.save("close")
    equal(controls[2][4], 0)
    for _ = 1, 300 do background(input) end
    run(input)
    controls[1][5] = 1
    switchValues[1] = true
    background(input)
    run(input, first)
    run(input, menuBreak)
    equal(controls[1][4], 1)
    see("Steuerung durch")
    run(input, EVT_VIRTUAL_EXIT)
    run(input, EVT_VIRTUAL_NEXT)
    run(input, first)
    equal(controls[2][4], 1)
    now = -1
    background(input)
    equal(controls[2][4], 0)
end

-- Long titles persist and reserve room for the page number and unsaved marker.
for _, size in ipairs({{128, 64}, {212, 64}}) do
    reset()
    LCD_W, LCD_H = size[1], size[2]
    local titled = assert(loadfile(root .. "app.lua"))(true)
    titled.init()
    for _ = 1, 300 do background(titled) end
    run(titled)
    titled.config.pages[1][3] = "ABCDEFGHIJKLMNOPQRST"
    assert(core.addPage(titled.config))
    titled.config.pages[2][3] = "Deck"
    titled.changed()
    run(titled)
    see(LCD_W == 128 and "ABCDEFGHIJKLMNOPQRS 1/2 *" or "ABCDEFGHIJKLMNOPQRST 1/2 *")
    titled.save("close")
    for _ = 1, 300 do background(titled) end
    run(titled)
    see("ABCDEFGHIJKLMNOPQRST 1/2")
    local reopened = tool(true)
    see("ABCDEFGHIJKLMNOPQRST 1/2")
    run(reopened, EVT_VIRTUAL_NEXT_PAGE)
    see("Deck 2/2")
    run(reopened, EVT_VIRTUAL_PREV_PAGE)
    see("ABCDEFGHIJKLMNOPQRST 1/2")
    local invalidTitle = core.defaults()
    invalidTitle.pages[1][3] = string.rep("X", 21)
    assert(not core.validate(invalidTitle))
end

for _, size in ipairs({{128, 64}, {212, 64}, {128, 96}}) do
    reset()
    LCD_W, LCD_H = size[1], size[2]
    config = core.defaults()
    for _ = 1, 3 do assert(core.addPage(config)) end
    for _, page in ipairs(config.pages) do
        for _ = 1, 4 do assert(core.addSwitch(config, page)) end
    end
    config.pages[4][2] = {}
    saved = finish(storage.save(storage.path(), config, 0, 0))
    assert(not saved.error)
    loaded = finish(storage.load(storage.path()))
    equal(#loaded.result.pages[1][2], 12)
    equal(#loaded.result.pages[4][2], 0)
    local fullTool = tool()
    for _ = 1, 13 do run(fullTool, EVT_VIRTUAL_NEXT) end
    see("Setup")
    run(fullTool, EVT_VIRTUAL_ENTER)
    see("Einstellungen")
    run(fullTool, EVT_VIRTUAL_EXIT)
    run(fullTool, EVT_VIRTUAL_PREV_PAGE)
    see("Funktionen 4/4")
    see("Seite >")
    run(fullTool, EVT_VIRTUAL_NEXT)
    run(fullTool, EVT_VIRTUAL_ENTER)
    see("Einstellungen")
end

-- Telemetry loads and operates without ever opening the LCD, including hidden pages.
reset()
config = core.defaults()
for _ = 1, 3 do assert(core.addPage(config)) end
config.pages[1][2][1][5] = 1
config.pages[4][2][8][5] = 101
config.pages[2][2][1][5] = -1
saved = finish(storage.save(storage.path(), config, 0, 0))
assert(not saved.error)
switchValues[1], switchValues[101], switchValues[-1] = true, true, false
local telemetry = assert(loadfile(root .. "../../TELEMETRY/mswNG.lua"))()
telemetry.init()
for _ = 1, 300 do background(telemetry) end
equal(loads["ui.lua"], nil)
equal(loads["editor.lua"], nil)
equal(frames[1][8], 1) -- no initial off pulse for an already active physical switch
packet(0, 0xea, 0xa1, 0x09, 4, 0, 0, 1, 1, 0, 0, 2, 0, 0, 3, 64, 0)
switchValues[1], switchValues[101], switchValues[-1] = false, false, true
background(telemetry)
packet(0, 0xea, 0xa1, 0x09, 3, 0, 0, 0, 1, 0, 1, 3, 0, 0)
run(telemetry)
see("Funktionen 1/4")
run(telemetry, EVT_VIRTUAL_ENTER)
run(telemetry)
see("Steuerung durch Schalter")
equal(frames[#frames][8], 0)
run(telemetry, EVT_VIRTUAL_EXIT)
run(telemetry, EVT_VIRTUAL_NEXT)
run(telemetry, EVT_VIRTUAL_ENTER) -- manual output 2 remains on when hidden
for _ = 1, 150 do background(telemetry) end
for address, value in ipairs({4, 1, 0, 0}) do equal(crsfValue(address - 1), value) end
local uiLoads = loads["ui.lua"]
run(telemetry)
equal(loads["ui.lua"], uiLoads + 1)
for _ = 1, 9 do run(telemetry, EVT_VIRTUAL_NEXT) end
run(telemetry, EVT_VIRTUAL_ENTER)
background(telemetry)
run(telemetry, EVT_VIRTUAL_ENTER) -- foreground editor survives interleaved background calls
background(telemetry)
run(telemetry, EVT_VIRTUAL_PREV)
background(telemetry)
run(telemetry, EVT_VIRTUAL_ENTER)
see("Seiten loeschen?")
run(telemetry, EVT_VIRTUAL_EXIT)
run(telemetry, EVT_VIRTUAL_EXIT)
run(telemetry, EVT_VIRTUAL_EXIT)
local before = #frames
now = now + config.interval
background(telemetry)
assert(#frames > before, "EXIT must not terminate telemetry output")

-- A background save completes with switch evaluation still running.
local live = assert(loadfile(root .. "app.lua"))(true)
live.init()
for _ = 1, 300 do background(live) end
live.config.pages[1][2][2][5] = 1
live.changed()
live.save("close")
switchValues[1] = true
for _ = 1, 300 do background(live) end
assert(not live.busy and not live.dirty)
equal(live.config.pages[1][2][2][4], 1)
loaded = finish(storage.load(storage.path()))
equal(loaded.result.pages[1][2][2][5], 1)
equal(loaded.result.pages[1][2][2][4], 0)
equal(handles, 0)

reset()
local t = tool()
for _ = 1, 9 do run(t, EVT_VIRTUAL_NEXT) end
run(t, EVT_VIRTUAL_ENTER)
run(t, EVT_VIRTUAL_ENTER)
run(t, EVT_VIRTUAL_NEXT)
run(t, EVT_VIRTUAL_ENTER)
run(t, EVT_VIRTUAL_EXIT)
run(t, EVT_VIRTUAL_EXIT)
run(t)
see("Aenderungen speichern?")
writeError = true
run(t, EVT_VIRTUAL_ENTER)
for _ = 1, 10 do run(t) end
see("Speichern:")
equal(handles, 0)
run(t, EVT_VIRTUAL_EXIT)
run(t, EVT_VIRTUAL_EXIT)
run(t, EVT_VIRTUAL_NEXT)
equal(run(t, EVT_VIRTUAL_ENTER), 2)

reset()
fs[storage.path() .. ".a"] = "broken\n"
t = tool()
see("SD-Fehler")
equal(#frames, 0)
equal(run(t, EVT_VIRTUAL_EXIT), 2)

io = hostIO
table = hostTable
debug.setmetatable("", stringMeta)
print("MultiSwitchNG tests passed; peak call instructions (host): " .. peakInstructions)
