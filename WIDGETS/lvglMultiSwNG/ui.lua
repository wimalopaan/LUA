-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Wilhelm Meier

local app = ...
local t = app.t
local M = {}
local editorTitles = {config = t("Global widget settings"), tab = t("Tab settings"), control = t("Control settings")}

local function release(view)
    if view.held then app.set(view.held, 0); view.held = nil end
end

local function navigate(view, page)
    release(view)
    view.page, view.renderRevision = page, nil
    view.tabSelectionSeen = app.tabSelectionSerial
end

local function commit(view, kind, record, remove, accepted)
    local job = app.commit(kind, record, remove, function(ok)
        view.pending, view.renderRevision = nil, nil
        if ok and accepted then accepted() end
    end)
    if job then view.pending, view.renderRevision = job, nil end
end

local function button(text, press, active)
    return {type = "button", text = app.i18n.p("button", text), press = press, active = active}
end

local function row(children, width)
    return {type = "box", flexFlow = lvgl.FLOW_ROW, w = width,
            scrollBar = false, scrollDir = lvgl.SCROLL_OFF, children = children}
end

local function scaled(value)
    -- Legacy EdgeTX versions do not export the native layout dimensions.
    if LCD_W > LCD_H and LCD_W == 320 then return math.floor((value * 4 + 3) / 5) end
    if LCD_W > LCD_H and LCD_W == 800 then return math.floor((value * 3 + 1) / 2) end
    return value
end

local function compactView(view)
    local pad = math.min(scaled(4), math.floor(view.zone.h / 16))
    local width, height = view.zone.w - 2 * pad, view.zone.h - 2 * pad
    local _, smallHeight = lcd.sizeText("M", SMLSIZE)
    local _, lineHeight = lcd.sizeText("M", TINSIZE)
    local _, titleHeight = lcd.sizeText("M", BOLD)
    local statusLines = math.max(0, math.min(2, math.floor((height - smallHeight - pad) / lineHeight)))
    local statusHeight = statusLines * lineHeight
    local showStatus = statusLines > 0
    local headerHeight = showStatus and height - statusHeight - pad or height
    local font = headerHeight >= titleHeight and BOLD or SMLSIZE
    titleHeight = math.min(headerHeight, font == BOLD and titleHeight or smallHeight)
    local size = math.min(scaled(64), headerHeight, math.floor(width / 3))
    local titleX = pad + size + pad
    local items = {
        {type = "image", file = app.dir .. "Logo_small_64_t.png",
         x = pad, y = pad + math.floor((headerHeight - size) / 2), w = size, h = size},
        {type = "label", x = titleX, y = pad + math.floor((headerHeight - titleHeight) / 2),
         w = math.max(1, view.zone.w - pad - titleX), h = titleHeight, font = font,
         text = function() return app.data and app.data.header.name or "MultiSwitch NG" end},
    }
    if showStatus then
        items[#items + 1] = {
            type = "label", x = pad, y = view.zone.h - pad - statusHeight,
            w = width, h = statusHeight, font = TINSIZE,
            text = function() return (string.gsub(app.status(), "[%c]", " ")) end,
        }
    end
    return items
end

local function actionRow(items, width)
    local height, gap = lvgl.UI_ELEMENT_HEIGHT or scaled(32), scaled(8)
    local itemWidth = math.floor((width - gap * (#items + 1)) / #items)
    for index, item in ipairs(items) do
        item.x, item.y, item.w, item.h = gap + (index - 1) * (itemWidth + gap), gap / 2, itemWidth, height
    end
    return {type = "box", w = width, h = height + gap, scrollBar = false,
            scrollDir = lvgl.SCROLL_OFF, children = items}
end

local function wrapHint(text, width)
    local lines, line = {}, ""
    for word in string.gmatch(t(text), "%S+") do
        local candidate = line == "" and word or line .. " " .. word
        if line ~= "" and lcd.sizeText(candidate, SMLSIZE) > width then
            lines[#lines + 1], line = line, word
        else
            line = candidate
        end
    end
    lines[#lines + 1] = line
    return table.concat(lines, "\n"), #lines
end

local function field(caption, input, width, explanation)
    local height = lvgl.UI_ELEMENT_HEIGHT or scaled(32)
    local captionWidth, gap = math.floor(width * 0.45), scaled(8)
    local inset = math.floor(gap / 2)
    local inputWidth = width - captionWidth - gap
    if explanation then inputWidth = inputWidth - math.floor(width / 4) - gap end
    input.x, input.y = captionWidth + gap, inset
    input.w, input.h = math.min(input.w or scaled(180), inputWidth), height
    local captionLabel = {type = "label", text = t(caption), x = 0, y = inset, w = captionWidth,
                          h = height, align = LEFT | VCENTER}
    local children = {captionLabel, input}
    if explanation then
        local x = input.x + input.w + gap
        local text, lines = wrapHint(explanation, width - x)
        local _, lineHeight = lcd.sizeText("M", SMLSIZE)
        local hintHeight = lines * lineHeight
        local rowHeight = math.max(height, hintHeight)
        captionLabel.h = rowHeight
        input.y = inset + math.floor((rowHeight - height) / 2)
        children[#children + 1] = {
            type = "label", text = text, x = x, y = inset + math.floor((rowHeight - hintHeight) / 2),
            w = width - x, h = hintHeight, font = SMLSIZE,
        }
        height = rowHeight
    end
    return {type = "box", w = width, h = height + gap, scrollBar = false,
            scrollDir = lvgl.SCROLL_OFF, children = children}
end

local function heading(text, width)
    return {type = "label", text = t(text), w = width, h = scaled(26), font = BOLD}
end

local function hint(text, width)
    return {type = "label", text = type(text) == "string" and t(text) or text, w = width, font = SMLSIZE}
end

local function unchanged(revision)
    if app.revision ~= revision then
        app.error = t("Configuration changed in another view; cancel and reopen editor")
        return false
    end
    return true
end

local function number(record, key, low, high)
    return {type = "numberEdit", min = low, max = high, w = scaled(88),
            get = function() return record[key] end,
            set = function(value) record[key] = value end}
end

local function text(record, key, length)
    return {type = "textEdit", value = record[key], length = length, w = scaled(180),
            set = function(value) record[key] = value end}
end

local function toggle(record, key)
    return {type = "toggle", get = function() return record[key] end,
            set = function(value) record[key] = value end}
end

local function edit(view, kind, record)
    view.edit, view.editKind = app.config.copy(record), kind
    view.editRevision, view.editSection, view.editReturn = app.revision, "Basic", view.page
    navigate(view, "editor")
end

local function selectTab(view, id, source)
    local previous = view.tab
    if previous == id then return end
    release(view)
    view.tab, view.renderRevision = id, nil
    if view.page == "control" then app.notifyTabChanged(previous, id, source) end
end

local function switchName(index)
    local name = type(getSwitchName) == "function" and getSwitchName(index)
    return name or t("Unknown switch (%d)", index)
end

local function tabTitle(tab)
    if tab.selectSwitch == 0 then return tab.name end
    return tab.name .. " [" .. switchName(tab.selectSwitch) .. "]"
end

local function controlTitle(control)
    if control.type == 5 then return control.name end
    local names = {}
    if control.switch ~= 0 then names[#names + 1] = switchName(control.switch) end
    if control.type == 3 and control.switch2 ~= 0 then names[#names + 1] = switchName(control.switch2) end
    if #names == 0 then return control.name end
    return control.name .. " [" .. table.concat(names, " / ") .. "]"
end

local function threePosition(control, width, height, active, set)
    local textPad, gap = scaled(2), scaled(2)
    local buttonWidth = math.max(1, math.floor((width - 2 * gap) / 3))
    local labels = {control.leftText, t("Off"), control.rightText}
    local font = control.font
    for _, candidate in ipairs({control.font, SMLSIZE, TINSIZE}) do
        font = candidate
        local _, fontHeight = lcd.sizeText("M", font)
        local fits = fontHeight + 2 * textPad <= height
        for _, label in ipairs(labels) do
            if lcd.sizeText(label, font) + 2 * scaled(4) > buttonWidth then fits = false; break end
        end
        if fits then break end
    end
    local buttons = {}
    for index, position in ipairs({2, 0, 1}) do
        local x = (index - 1) * (buttonWidth + gap)
        buttons[index] = {
            type = "button", name = "c" .. control.id .. "p" .. position, text = labels[index],
            x = x, y = 0, w = index == 3 and math.max(1, width - x) or buttonWidth, h = height,
            font = font, color = control.color, textColor = control.textColor, active = active,
            checked = app.values[control.id] == position,
            press = function()
                set(position)
                return app.values[control.id] == position and 1 or 0
            end,
        }
    end
    return {type = "box", name = "c" .. control.id, w = width, h = height,
            scrollBar = false, scrollDir = lvgl.SCROLL_OFF, children = buttons}
end

local function controlBody(view, control, width, height)
    local id = control.id
    local function active()
        return app.active(control) and (control.type == 5 and control.source == 0
                                       or control.type ~= 5 and control.switch == 0
                                           and (control.type ~= 3 or control.switch2 == 0))
    end
    local function set(value)
        if active() then app.set(id, value) end
    end
    local common = {
        type = control.type == 4 and "momentaryButton" or "button",
        name = "c" .. id, text = controlTitle(control), w = width, h = height,
        color = control.color, textColor = control.textColor, font = control.font,
        active = active,
    }
    if control.type == 1 then
        common.checked = app.values[id] ~= 0
        common.press = function()
            set(app.values[id] == 0 and 1 or 0)
            return app.values[id]
        end
    elseif control.type == 4 then
        common.cornerRadius = math.floor(math.min(width, height) / 2)
        common.press = function() release(view); view.held = id; set(1) end
        common.release = function() if view.held == id then release(view) end end
    elseif control.type == 3 then
        if control.switch == 0 and control.switch2 == 0 then
            return threePosition(control, width, height, active, set)
        end
        local _, lineHeight = lcd.sizeText("M", SMLSIZE)
        local captionHeight = math.min(lineHeight, math.floor(height / 2))
        local positions = threePosition(control, width, height - captionHeight, active, set)
        positions.x, positions.y = 0, captionHeight
        return {type = "box", w = width, h = height, scrollBar = false, scrollDir = lvgl.SCROLL_OFF,
                children = {
                    {type = "label", name = "c" .. id .. "title", text = controlTitle(control),
                     w = width, h = captionHeight, font = SMLSIZE, color = control.textColor, align = CENTER},
                    positions,
                }}
    else
        local input = {type = control.type == 2 and "toggle" or "slider", w = width - 8,
                       h = math.max(20, height - 24), active = active}
        if control.type == 5 then input.min, input.max, input.color = 0, 100, control.color end
        input.get = function() return app.values[id] end
        input.set = set
        if control.type == 2 then
            -- Native toggles ignore w/h and use a fixed size.
            local inputWidth, toggleWidth = input.w, scaled(52)
            input.x, input.y = math.floor((inputWidth - toggleWidth) / 2), 0
            input.w, input.h = toggleWidth, lvgl.UI_ELEMENT_HEIGHT or scaled(32)
            input = {type = "box", w = inputWidth, h = input.h,
                     scrollBar = false, scrollDir = lvgl.SCROLL_OFF, children = {input}}
        end
        return {type = "box", w = width, h = height, flexFlow = lvgl.FLOW_COLUMN,
                children = {{type = "label", text = controlTitle(control), font = control.font,
                             color = control.textColor, w = width - 8, align = CENTER}, input}}
    end
    if control.image ~= "" then
        common.children = {{type = "image", file = "/IMAGES/" .. control.image,
                            x = 0, y = 0, w = height - 8, h = height - 8}}
    end
    return common
end

local function controlWidget(view, control, width, height)
    if control.type == 5 or (app.groupCounts[control.group] or 0) < 2 then
        return controlBody(view, control, width, height)
    end
    local marker = "G" .. control.group
    local markerWidth, markerHeight = lcd.sizeText(marker, TINSIZE)
    markerWidth = markerWidth + 2 * scaled(2)
    local contentWidth = math.max(1, width - markerWidth - scaled(2))
    local content = controlBody(view, control, contentWidth, height)
    content.x, content.y = 0, 0
    return {type = "box", name = "group" .. control.id, w = width, h = height,
            scrollBar = false, scrollDir = lvgl.SCROLL_OFF, children = {
                content,
                {type = "label", name = "g" .. control.id, text = marker, font = TINSIZE,
                 x = width - markerWidth, y = math.floor((height - markerHeight) / 2),
                 w = markerWidth, h = markerHeight, align = CENTER},
            }}
end

local function controlFooter(view, width)
    local items = {
        button("Tab settings", function() navigate(view, "tab") end),
        button("Global", function() edit(view, "config", app.data.header) end),
        button("Info", function() navigate(view, "info") end),
        button("New tab", function()
            local new = app.newTab()
            if new then edit(view, "tab", new) end
        end),
    }
    local gap, padding = scaled(4), 2 * scaled(4)
    local used, height = 3 * gap, lvgl.UI_ELEMENT_HEIGHT or scaled(32)
    for _, item in ipairs(items) do
        item.w = lcd.sizeText(item.text, SMLSIZE) + padding
        used = used + item.w
    end
    items[1].w = items[1].w - math.max(0, used - width)
    local x = 0
    for index, item in ipairs(items) do
        local text, lines = wrapHint(item.text, item.w - padding)
        local _, lineHeight = lcd.sizeText("M", SMLSIZE)
        item.text, item.font = text, SMLSIZE
        item.x, item.y = index == #items and width - item.w or x, 0
        height = math.max(height, lines * lineHeight + padding)
        x = x + item.w + gap
    end
    for _, item in ipairs(items) do item.h = height end
    return {
        {type = "hline", w = width, h = 1},
        {type = "box", name = "controlActions", w = width, h = height,
         scrollBar = false, scrollDir = lvgl.SCROLL_OFF, children = items},
    }
end

local function infoPage(view, width)
    local qrSize = 148
    local back = button("Control", function() navigate(view, "control") end)
    back.name, back.w, back.h = "infoBack", math.min(width, scaled(140)),
        lvgl.UI_ELEMENT_HEIGHT or scaled(32)
    back.x, back.y = math.floor((width - back.w) / 2), 0
    return {
        {type = "label", name = "softwareVersion", text = t("Software version: %d", app.softwareVersion),
         w = width, h = scaled(32), align = CENTER},
        {type = "label", text = t("Website"), w = width, h = scaled(26), align = CENTER},
        {type = "box", w = width, h = qrSize, scrollBar = false, scrollDir = lvgl.SCROLL_OFF,
         children = {{type = "image", name = "websiteQR", file = app.dir .. "website-qr.png",
                      x = math.floor((width - qrSize) / 2), y = 0, w = qrSize, h = qrSize}}},
        {type = "label", name = "website", text = app.website, w = width,
         h = scaled(40), font = SMLSIZE, align = CENTER},
        {type = "box", w = width, h = back.h, scrollBar = false, scrollDir = lvgl.SCROLL_OFF,
         children = {back}},
    }
end

local function tabActions(view, width)
    local tab = app.tabs[view.tab]
    return actionRow({
        button("Edit tab", function() edit(view, "tab", tab) end),
        button("Add control", function()
            local control = app.newControl(tab)
            if control then edit(view, "control", control) end
        end),
    }, width)
end

local function tabControlRow(view, width, control)
    local tab = app.tabs[view.tab]
    local address = app.config.address(control, tab)
    local height, gap = lvgl.UI_ELEMENT_HEIGHT or scaled(32), scaled(8)
    local editWidth, addressWidth = scaled(88), scaled(84)
    local addressX = width - editWidth - gap - addressWidth
    local editButton = button("Edit", function() edit(view, "control", control) end)
    editButton.x, editButton.y, editButton.w, editButton.h = width - editWidth, gap / 2, editWidth, height
    return {type = "box", w = width, h = height + gap, scrollBar = false, scrollDir = lvgl.SCROLL_OFF,
            children = {
                {type = "label", x = 0, y = gap / 2, w = addressX - gap, h = height,
                 text = controlTitle(control), align = LEFT | VCENTER},
                {type = "label", x = addressX, y = gap / 2, w = addressWidth, h = height,
                 text = address .. " / " .. control.output, align = LEFT | VCENTER,
                 color = address ~= tab.address and RED or nil},
                editButton,
            }}
end

local function movePage(view, width, targets)
    local control = view.moveControl
    local names, ids = targets.names, targets.ids
    if not view.moveTarget then view.moveTarget = ids[1] end
    local children = {heading(t("Move %s", control.name), width)}
    if #ids > 0 then
        children[#children + 1] = field("Target tab:", {
            type = "choice", values = names, w = 180,
            get = function()
                return targets.positions[view.moveTarget] or 1
            end,
            set = function(value) view.moveTarget = ids[value] end,
        }, width)
        children[#children + 1] = hint(function()
            local target = app.tabs[view.moveTarget]
            if not target then return t("Target tab no longer exists") end
            if control.address == -1 then
                return t("Inherited address: %d -> %d; output: %d", view.moveAddress, target.address, control.output)
            end
            return t("Explicit address stays %d; output: %d", control.address, control.output)
        end, width)
    else children[#children + 1] = hint("No other tab available", width) end
    children[#children + 1] = hint("Moving also applies the current editor draft.", width)
    return children
end

local function switchPicker(record, key)
    local reserved = app.config.reservedSwitches(app.data, record.kind, record.id)
    local function set(value)
        local conflict = reserved[math.abs(value)]
        if conflict then app.error = conflict; return end
        record[key] = value
    end
    if key == "selectSwitch" or next(reserved) then
        local names, indices, selected = {t("None")}, {0}, 1
        -- Native switch pickers only filter categories, not individual positions.
        if type(switches) == "function" then
            for index, name in switches() do
                if index ~= 0 and not reserved[math.abs(index)] then
                    names[#names + 1], indices[#indices + 1] = name, index
                    if index == record[key] then selected = #names end
                end
            end
        else
            app.error = t("Switch enumeration API unavailable")
        end
        if record[key] ~= 0 and selected == 1 then
            names[#names + 1], indices[#indices + 1] = t("Invalid assignment"), record[key]
            selected = #names
        end
        return {type = "choice", values = names, w = scaled(150),
                get = function() return selected end,
                filter = function(value)
                    local index = indices[value]
                    return index ~= nil and not reserved[math.abs(index)]
                end,
                set = function(value)
                    local index = indices[value]
                    if index ~= nil then
                        set(index)
                        if record[key] == index then selected = value end
                    end
                end}
    end
    local filter = lvgl.SW_SWITCH | lvgl.SW_TRIM | lvgl.SW_LOGICAL_SWITCH | lvgl.SW_CLEAR
    if lvgl.SW_VIRTUAL then filter = filter | lvgl.SW_VIRTUAL end
    return {type = "switch", filter = filter, w = scaled(150),
            get = function() return record[key] end,
            set = set}
end

local function localSwitchPicker(record)
    local names, targets, selected = {t("None")}, {0}, 1
    local count = app.localout.hasVirtual() and 128 or 64
    for target = 1, count do
        if app.localout.available(target) then
            names[#names + 1], targets[#targets + 1] = app.localout.name(target), target
            if target == record.localSwitch then selected = #names end
        end
    end
    if record.localSwitch > 0 and selected == 1 then
        names[#names + 1] = t("Invalid assignment")
        targets[#targets + 1] = record.localSwitch
        selected = #names
    end
    return {type = "choice", values = names, w = scaled(180),
        filter = function(value)
            local target = targets[value]
            return target == 0 or app.localout.available(target) == true
        end,
        get = function() return selected end,
        set = function(value) selected, record.localSwitch = value, targets[value] end}
end

local function typePicker(view, record)
    local ids, names, positions = {}, {}, {}
    for index, id in ipairs(app.config.typeIds[app.data.header.protocol]) do
        ids[index], names[index], positions[id] = id, app.config.types[id], index
    end
    if not positions[record.type] then
        ids[#ids + 1], names[#names + 1] = record.type, app.config.types[record.type]
        positions[record.type] = #ids
    end
    return {type = "choice", values = names, w = scaled(180),
        get = function() return positions[record.type] end,
        set = function(value) record.type = ids[value]; view.renderRevision = nil end}
end

local function importPage(view, width)
    local scan = view.importScan
    local children = {heading("Import configuration", width)}
    if not scan.done then
        children[#children + 1] = hint("Searching model configurations ...", width)
    elseif scan.error then
        children[#children + 1] = hint(scan.error, width)
    elseif #scan.sources == 0 then
        children[#children + 1] = hint("No other model configuration found", width)
    else
        children[#children + 1] = field("Source model:", {
            type = "choice", values = scan.names,
            get = function() return view.importSource end,
            set = function(value) view.importSource, view.renderRevision = value, nil end,
        }, width)
        if scan.errors[view.importSource] then
            children[#children + 1] = hint(scan.errors[view.importSource], width)
        end
        children[#children + 1] = hint("Replaces all widget settings, tabs and controls. The source stays unchanged.", width)
        children[#children + 1] = hint("Check switch, source and output assignments for the current model.", width)
    end
    return children
end

local function importActions(view)
    return {
        button("Import", function()
            if not unchanged(view.importRevision) then return end
            local scan = view.importScan
            local source = scan.sources[view.importSource]
            lvgl.confirm({title = t("Import configuration"),
                message = t("Replace the current widget configuration with %s? Unsaved changes and editor drafts will be discarded.",
                    scan.names[view.importSource]),
                confirm = function()
                    if not unchanged(view.importRevision) then return end
                    local job = app.import(source, function(ok)
                        view.pending, view.renderRevision = nil, nil
                        if ok then
                            view.importScan = nil
                            view.tab = app.data.tabs[1].id
                            navigate(view, "control")
                        end
                    end)
                    if job then view.pending, view.renderRevision = job, nil end
                end})
        end, function()
            local scan = view.importScan
            return scan.done and not scan.error and scan.sources[view.importSource] ~= nil and not app.saveJob
        end),
        button("Cancel", function()
            view.importScan = nil
            navigate(view, "editor")
        end),
    }
end

local function editorPage(view, width)
    local record, kind = view.edit, view.editKind
    local children = {}
    local function section(title) children[#children + 1] = heading(title, width) end
    local function add(caption, input, explanation)
        children[#children + 1] = field(caption, input, width, explanation)
    end
    if kind == "config" and view.editSection == "Virtuals" then
        section("Virtual switches")
        children[#children + 1] = hint("Selected switches are activated after Apply and on startup.", width)
        children[#children + 1] = hint("Other activations are left unchanged. Remove assignments before deactivating.", width)
        children[#children + 1] = actionRow({
            button("Global", function() view.editSection, view.renderRevision = "Basic", nil end),
        }, width)
        for number = 1, 64 do
            local id = app.localTargets[number + 64]
            add(app.localout.name(number + 64) .. ":", {
                type = "toggle",
                get = function() return app.config.virtualEnabled(record, number) and 1 or 0 end,
                set = function(value) app.config.setVirtualEnabled(record, number, value) end,
                active = function()
                    return not (app.config.virtualEnabled(app.data.header, number)
                        and app.localTargets[number + 64])
                end,
            }, id and t("Assigned: %s", app.controls[id].name) or nil)
        end
    elseif kind == "config" then
        section("General")
        add("Name:", text(record, "name", 32))
        add("Auto-Save:", toggle(record, "autoSave"))
        add("Button spacing:", number(record, "buttonSpacing", -1, 40), "-1: default; 0..40 px")
        add("Protocol:", {type = "choice", values = app.config.protocols, w = scaled(180),
            get = function() return record.protocol + 1 end,
            set = function(value) record.protocol = value - 1; view.renderRevision = nil end})
        section(app.config.protocols[record.protocol + 1])
        add("Interval:", number(record, "interval", 5, 1000), "Unit: 10 ms")
        if record.protocol == 1 then
            add("Physical ID:", number(record, "sportPhysicalId", 0, 0x1b))
            add("App ID:", number(record, "sportAppId", 0, 255), "High byte; default 81 (0x51)")
            children[#children + 1] = hint("S.Port WM: no sliders or LED color transmission.", width)
            children[#children + 1] = hint("Do not register the addressed device as a telemetry sensor.", width)
        elseif record.protocol >= 2 then
            children[#children + 1] = hint("Physical ID: 27 (0x1b), frame: 0x10.", width)
            children[#children + 1] = hint(record.protocol == 2 and "Data ID: 0xac00." or "Data ID: 0xfa07.", width)
            children[#children + 1] = hint("ACW: no 3Pos, sliders or LED color transmission.", width)
            children[#children + 1] = hint("Type, options and on-PWM are set per control.", width)
        else
            add("ELRS version:", {type = "choice", values = {"ELRS V3", "ELRS V4"}, w = scaled(180),
                get = function() return record.elrsVersion - 2 end,
                set = function(value) record.elrsVersion = value + 2; view.renderRevision = nil end})
            if record.elrsVersion == 3 then
                add("Destination:", number(record, "destination", 0, 255))
            end
            add("LED colors:", toggle(record, "sendColors"))
            children[#children + 1] = actionRow({
                button("Send colors now", function() app.backend.colors(app.sender, true) end,
                    function() return record.protocol == 0 and app.sender.protocol == 0
                        and record.sendColors == 1 end),
            }, width)
            if app.sender.protocol ~= 0 then
                children[#children + 1] = hint("Apply CRSF before sending colors.", width)
            end
        end
        if app.localout.canActivateVirtual() then
            children[#children + 1] = actionRow({
                button("Virtual switches", function() view.editSection, view.renderRevision = "Virtuals", nil end),
            }, width)
        end
        section("Management")
        children[#children + 1] = actionRow({
            button("Import configuration", function()
                if not unchanged(view.editRevision) then return end
                view.importScan = app.storage.scan(app.modelsDir, app.path)
                view.importSource, view.importRevision = 1, app.revision
                navigate(view, "import")
            end, function() return not app.saveJob end),
        }, width)
    elseif kind == "tab" then
        section("General")
        add("Name:", text(record, "name", 32))
        add("Selection switch:", switchPicker(record, "selectSwitch"))
        add("Default address:", number(record, "address", 0, 255), "Changes all -1 controls")
        section("Layout")
        add("Columns:", number(record, "columns", 1, 4))
        add("Height:", number(record, "height", 0, 240), "0: auto; 30..240")
        if app.tabs[record.id] then
            section("Management")
            local revision = view.editRevision
            children[#children + 1] = actionRow({
                button("Delete tab", function()
                    if not unchanged(revision) then return end
                    lvgl.confirm({title = t("Delete tab"), message = t("Delete this tab and all its controls?"),
                        confirm = function()
                            if not unchanged(revision) then return end
                            commit(view, "tab", record, true, function()
                                view.tab = app.data.tabs[1].id
                                navigate(view, "control")
                            end)
                        end})
                end, function() return #app.data.tabs > 1 end),
            }, width)
        end
    elseif view.editSection == "Inputs" then
        section("Physical inputs")
        if record.type == 5 then
            add("Source:", {type = "source", w = scaled(180),
                get = function() return record.source end, set = function(value) record.source = value end})
            children[#children + 1] = hint("Source: 0..1024 = 0..100%; negative values = 0%.", width)
        else
            add("Switch:", switchPicker(record, "switch"))
            if record.type == 3 then add("Switch 2:", switchPicker(record, "switch2")) end
        end
        add("Activation:", switchPicker(record, "activation"))
        if record.type ~= 5 then
            section("Exclusive group")
            add("Mutex group:", number(record, "group", 0, 255), "0: no group")
        end
        if record.type ~= 5 or record.localSwitch ~= 0 then
            section("Local switch output")
            add("Set switch:", localSwitchPicker(record), "L01..L64: Sticky")
            children[#children + 1] = hint("Independent of CRSF/S.Port; active positions set the switch.", width)
            if record.localSwitch > 0 then
                local valid, err = app.localout.available(record.localSwitch)
                if not valid then children[#children + 1] = hint(err, width) end
            end
        end
    elseif view.editSection == "Appearance" then
        section("Appearance")
        add("Visible:", toggle(record, "visible"))
        if record.type ~= 2 then
            add("Color:", {type = "color",
                get = function() return record.color end, set = function(value) record.color = value end})
        end
        add("Text color:", {type = "color",
            get = function() return record.textColor end, set = function(value) record.textColor = value end})
        add("Font:", {type = "font", w = scaled(100),
            get = function() return record.font end, set = function(value) record.font = value end})
        if record.type == 1 or record.type == 4 then
            add("Image:", {type = "file", folder = "/IMAGES", title = t("Button image"),
                get = function() return record.image end, set = function(value) record.image = value end})
            children[#children + 1] = actionRow({
                button("Clear image", function() record.image = ""; view.renderRevision = nil end,
                    function() return record.image ~= "" end),
            }, width)
        end
    else
        section("Basic")
        add("Name:", text(record, "name", 32))
        add("Type:", typePicker(view, record))
        if record.type == 3 then
            add("Left text:", text(record, "leftText", 32))
            add("Right text:", text(record, "rightText", 32))
        end
        add("Address:", number(record, "address", -1, 255), "-1: tab address")
        add("Output:", number(record, "output", 1, 8),
            app.data.header.protocol >= 2 and "ACW: address * 8 + output; 1..255" or nil)
        if app.data.header.protocol >= 2 then
            section("ACW output")
            add("ACW type:", number(record, "sportType", 0, 255))
            add("ACW options:", number(record, "sportOptions", 0, 255))
            add("On PWM:", number(record, "sportPwmOn", 0, 255), "Off: 0; default: 255")
        end
        if app.controls[record.id] then
            section("Management")
            local revision = view.editRevision
            children[#children + 1] = actionRow({
                button("Move", function()
                    if not unchanged(revision) then return end
                    view.moveControl = app.config.copy(record)
                    view.moveRevision, view.moveTarget = revision, nil
                    view.moveAddress = app.config.address(record, app.tabs[record.tab])
                    navigate(view, "move")
                end, function() return #app.data.tabs > 1 end),
                button("Delete control", function()
                    if not unchanged(revision) then return end
                    lvgl.confirm({title = t("Delete control"), message = t("Delete %s?", record.name),
                        confirm = function()
                            if not unchanged(revision) then return end
                            commit(view, "control", record, true, function() navigate(view, "tab") end)
                        end})
                end),
            }, width)
        end
    end
    return children
end

local function editorActions(view)
    local record, kind = view.edit, view.editKind
    return {
        button("Apply", function()
            if not unchanged(view.editRevision) then return end
            commit(view, kind, record, false, function()
                if kind == "tab" then view.tab = record.id end
                if kind == "control" then view.tab = record.tab end
                navigate(view, kind == "config" and "control" or "tab")
            end)
        end),
        button("Cancel", function() navigate(view, view.editReturn or "control") end),
    }
end

local function moveActions(view)
    local control = view.moveControl
    return {
        button("Move", function()
            if app.revision ~= view.moveRevision then
                app.error = t("Configuration changed in another view; cancel and reopen move")
                return
            end
            local moved = app.config.copy(control)
            moved.tab = view.moveTarget
            commit(view, "control", moved, false, function()
                view.tab = moved.tab
                navigate(view, "tab")
            end)
        end, function() return app.tabs[view.moveTarget] ~= nil and view.moveTarget ~= control.tab end),
        button("Cancel", function() navigate(view, "editor") end),
    }
end

local function exit(view)
    release(view)
    if app.dirty and app.data.header.autoSave == 1 then
        app.save()
        lvgl.exitFullScreen()
    elseif app.dirty then
        lvgl.confirm({title = t("Save configuration"), message = t("Save changes before closing?"),
            confirm = function() app.save(); lvgl.exitFullScreen() end,
            cancel = function() lvgl.exitFullScreen() end})
    else lvgl.exitFullScreen() end
end

local interactive = {
    button = true, momentaryButton = true, toggle = true, slider = true,
    textEdit = true, numberEdit = true, choice = true, switch = true,
    source = true, color = true, font = true, file = true,
}

local function beginBuild(view, full)
    release(view)
    lvgl.clear()
    if app.phase == "ready" and not app.tabs[view.tab] then view.tab = app.data.tabs[1].id end
    view.refs, view.checked, view.pollIndex, view.uiReady = {}, {}, 1, false
    view.full, view.renderRevision, view.renderPhase = full, app.revision, app.phase
    view.buildJob = {phase = "shell", width = LCD_W - 24, index = 1, objects = 0}
    local job = view.buildJob
    job.height = lvgl.PAGE_BODY_HEIGHT or LCD_H - scaled(45)
    job.pad = lvgl.PAD_OUTLINE or scaled(2)
    job.gap, job.rowPad = job.pad, job.pad
    if app.phase == "ready" and view.page == "control" and not view.pending
        and app.data.header.buttonSpacing >= 0 then
        job.gap = app.data.header.buttonSpacing
        job.rowPad = 0
    end
    job.fixed = app.phase == "ready" and view.page ~= "control" and view.page ~= "info" and not view.pending
    job.scrollStatus = job.fixed and (view.page == "tab" or view.page == "editor" or view.page == "import")
    if job.fixed then
        local elementHeight = lvgl.UI_ELEMENT_HEIGHT or scaled(32)
        job.footerHeight = elementHeight + scaled(66)
        job.toolbarHeight = (view.page == "tab" or view.page == "editor" and view.editKind == "control")
            and elementHeight + scaled(8) or 0
        if view.page == "tab" then
            job.toolbarHeight = job.toolbarHeight + scaled(4)
        end
        if job.scrollStatus then job.footerHeight = elementHeight + scaled(12) end
    end
    view.uiJob = view.buildJob
end

local function pageHeader(view, job)
    local headerHeight = LCD_H - job.height
    local icon = headerHeight >= 60 and "Logo_56_inv.png"
        or headerHeight >= 44 and "Logo_40_inv.png" or "Logo_30_inv.png"
    local params = {
        title = app.data and app.data.header.name or "MultiSwitch NG",
        subtitle = t("Controls"), back = function() exit(view) end,
        icon = app.dir .. icon,
        flexFlow = lvgl.FLOW_COLUMN, flexPad = job.gap, scrollDir = lvgl.SCROLL_VER,
    }
    if job.fixed then
        params.flexFlow, params.scrollBar, params.scrollDir = nil, false, lvgl.SCROLL_OFF
        if job.scrollStatus then
            params.scrollBar, params.scrollDir = true, lvgl.SCROLL_VER
        end
    end
    if view.page == "editor" and view.edit then
        params.title, params.subtitle = editorTitles[view.editKind], view.edit.name
        if view.editKind == "config" and view.editSection == "Virtuals" then
            params.title = t("Virtual switches")
        end
        if view.editKind == "tab" and app.tabs and app.tabs[view.edit.id] then
            params.title = t("Edit tab")
        end
    elseif view.page == "tab" and app.tabs and app.tabs[view.tab] then
        params.title, params.subtitle = t("Tab settings"), tabTitle(app.tabs[view.tab])
    elseif view.page == "move" and view.moveControl then
        params.title, params.subtitle = t("Move control to another tab"), view.moveControl.name
    elseif view.page == "info" then
        params.title, params.subtitle = t("Info"), "MultiSwitch NG"
    elseif view.page == "import" then
        params.title, params.subtitle = t("Import configuration"), t("Source model:")
    end
    if app.phase == "ready" and (view.page == "control" or view.page == "tab") and not view.pending then
        local page = view.page
        local tabs, selected = app.data.tabs, app.tabOrder[view.tab]
        params.subtitle = tabTitle(tabs[selected]) .. " (" .. selected .. "/" .. #tabs .. ")"
        local function navigation(offset)
            local target = selected + offset
            local function active()
                return view.uiReady and view.uiJob == job and view.renderRevision == app.revision
                    and app.phase == "ready" and not app.prepare and view.page == page
                    and target >= 1 and target <= #tabs
            end
            return {
                active = active,
                press = function()
                    if active() then selectTab(view, tabs[target].id, "manual") end
                    return 0
                end,
            }
        end
        params.prevButton, params.nextButton = navigation(-1), navigation(1)
    end
    return params
end

local function buildOne(view, job, parent, definition)
    local node = {}
    for key, value in pairs(definition) do
        if key ~= "children" and key ~= "allowBusy" then node[key] = value end
    end
    node.name = node.name or "_node"
    if interactive[node.type] then
        local active = node.active
        local function allowed()
            return view.uiReady and view.uiJob == job and view.renderRevision == app.revision
                and (definition.allowBusy or not app.prepare) and (not active or active())
        end
        node.active = allowed
        for _, key in ipairs({"press", "set"}) do
            local callback = node[key]
            if callback then
                node[key] = function(...)
                    if allowed() then return callback(...) end
                    return 0
                end
            end
            local callback = node.release
            if callback then
                node.release = function(...)
                    if view.uiJob == job then return callback(...) end
                end
            end
        end
    end
    local refs
    if parent then refs = lvgl.build(parent, {node})
    else refs = lvgl.build({node}) end
    if type(refs) ~= "table" or not refs[node.name] then
        app.error, job.failed = t("LVGL object creation failed: %s", node.type), true
        return
    end
    job.objects = job.objects + 1
    job.batchObjects = job.batchObjects + 1
    if node.type == "image" then job.pause = true end
    if definition.name then view.refs[definition.name] = refs[node.name] end
    return refs[node.name]
end

local function nodes(job, items, parent, after)
    job.stack = {{items = items, parent = parent, index = 1}}
    job.phase, job.after = "nodes", after
end

local function stepNodes(view, job)
    local frame = job.stack[#job.stack]
    while frame and frame.index > #frame.items do
        job.stack[#job.stack] = nil
        frame = job.stack[#job.stack]
    end
    if not frame then job.phase = job.after; return end
    local definition = frame.items[frame.index]
    if definition.type == "image" and job.batchObjects > 0 then
        job.pause = true
        return
    end
    frame.index = frame.index + 1
    local ref = buildOne(view, job, frame.parent, definition)
    if ref and definition.children then
        job.stack[#job.stack + 1] = {items = definition.children, parent = ref, index = 1}
    end
end

local function stepBuild(view)
    local job = view.buildJob
    local width = job.fixed and job.width - scaled(16) or job.width
    if job.phase == "shell" then
        if view.full then
            job.page = lvgl.page(pageHeader(view, job))
            if not job.page then app.error, job.failed = t("Cannot create LVGL page"), true end
            job.objects, job.batchObjects, job.pause = job.objects + 1, job.batchObjects + 1, true
            job.phase = "progress"
        else
            nodes(job, compactView(view), nil, "finish")
        end
    elseif job.phase == "progress" then
        buildOne(view, job, job.page, {
            type = "label", x = job.fixed and 12 or 0,
            y = job.fixed and job.height - scaled(26) or 0,
            w = job.width, visible = function() return not view.uiReady end,
            text = function() return t("Building %s: %d%s (%d objects)", t(view.page), job.index,
                job.list and ("/" .. #job.list) or "", job.objects) end,
        })
        job.phase = "layout"
    elseif job.phase == "layout" then
        if job.fixed then
            job.content = buildOne(view, job, job.page, {
                type = "box", name = "settings", x = 12, y = job.toolbarHeight + scaled(4),
                w = job.width, h = job.height - job.toolbarHeight - job.footerHeight - scaled(8),
                flexFlow = lvgl.FLOW_COLUMN, flexPad = scaled(4),
                scrollBar = true, scrollDir = lvgl.SCROLL_VER,
            })
            job.phase = "toolbar"
        else job.content, job.phase = job.page, "prefix" end
    elseif job.phase == "toolbar" then
        if job.toolbarHeight > 0 then
            local toolbar
            if view.page == "tab" then
                toolbar = tabActions(view, job.width)
                toolbar.name = "tabActions"
            else
                local items = {}
                for _, section in ipairs({"Basic", "Inputs", "Appearance"}) do
                    local item = button(section == "Inputs" and "Inputs/outputs" or section, function()
                        view.editSection, view.renderRevision = section, nil
                    end)
                    item.checked = (view.editSection or "Basic") == section
                    items[#items + 1] = item
                end
                toolbar = actionRow(items, job.width)
                toolbar.name = "sections"
            end
            toolbar.x, toolbar.y = 12, 0
            local items = {toolbar}
            if view.page == "tab" then
                items[#items + 1] = {
                    type = "hline", name = "tabActionsSeparator", x = 12,
                    y = toolbar.h + scaled(2), w = job.width, h = 1,
                }
            end
            nodes(job, items, job.page, "prefix")
        else job.phase = "prefix" end
    elseif job.phase == "prefix" then
        if view.pending and not view.pending.done then
            local cancel = button("Cancel update", function() app.cancelUpdate(view.pending) end,
                function() return app.prepare == view.pending end)
            cancel.allowBusy = true
            nodes(job, {{type = "label", w = width, text = app.status}, cancel}, job.content, "finish")
        elseif app.phase ~= "ready" then
            local items = {{type = "label", w = width, text = app.status}}
            if app.phase == "error" then
                items[#items + 1] = button("Retry loading", function()
                    app.error, app.phase = nil, "files"
                    app.loads = {a = app.storage.load(app.path .. ".a.lua"), b = app.storage.load(app.path .. ".b.lua")}
                end)
                items[#items + 1] = button("Create default configuration", function()
                    lvgl.confirm({title = t("Reset configuration"), message = t("Start with one tab and eight buttons?"),
                                  confirm = app.reset})
                end)
            end
            nodes(job, items, job.content, "finish")
        else
            if not app.tabs[view.tab] then view.tab = app.data.tabs[1].id end
            if view.page == "info" then nodes(job, infoPage(view, width), job.content, "finish")
            elseif view.page == "editor" then nodes(job, editorPage(view, width), job.content, "footer")
            elseif view.page == "import" then nodes(job, importPage(view, width), job.content, "footer")
            elseif view.page == "move" then
                job.targets = {names = {}, ids = {}, positions = {}}
                job.phase = "targets"
            elseif view.page == "tab" then
                job.list = app.tabControls[view.tab]
                job.phase = "list"
            else
                job.list = app.visibleControls[view.tab]
                local tab = app.tabs[view.tab]
                job.rowIndex = 0
                if tab.height == 0 then
                    local rows = math.ceil(8 / tab.columns)
                    local available = job.height - 2 * job.pad - (rows - 1) * job.gap - rows * 2 * job.rowPad
                    job.autoHeight, job.extra = math.floor(available / rows), available % rows
                    if app.data.header.buttonSpacing >= 0 and job.autoHeight < 30 then
                        job.autoHeight, job.extra = 30, 0
                    end
                end
                job.phase = "controls"
            end
        end
    elseif job.phase == "targets" then
        local tab = app.data.tabs[job.index]
        if tab then
            if tab.id ~= view.moveControl.tab then
                local targets = job.targets
                targets.names[#targets.names + 1] = tab.name
                targets.ids[#targets.ids + 1] = tab.id
                targets.positions[tab.id] = #targets.ids
            end
            job.index = job.index + 1
        else nodes(job, movePage(view, width, job.targets), job.content, "footer") end
    elseif job.phase == "controls" then
        local control, tab = job.list[job.index], app.tabs[view.tab]
        if not control then
            nodes(job, controlFooter(view, width), job.content, "footer")
        elseif not job.row then
            job.rowIndex = job.rowIndex + 1
            job.buttonHeight = tab.height ~= 0 and tab.height
                or job.autoHeight + (job.rowIndex <= job.extra and 1 or 0)
            job.row = buildOne(view, job, job.content, {
                type = "box", w = width, h = job.buttonHeight + 2 * job.rowPad,
                flexFlow = lvgl.FLOW_ROW, flexPad = job.gap, scrollBar = false, scrollDir = lvgl.SCROLL_OFF,
                borderPad = job.rowPad == 0 and {left = job.pad, right = job.pad, top = 0, bottom = 0} or nil,
            })
            job.column = 0
        else
            local controlWidth = math.floor((width - 16 - (tab.columns - 1) * (job.gap - job.pad))
                / tab.columns) - 12
            nodes(job, {controlWidget(view, control, controlWidth, job.buttonHeight)},
                job.row, "next-control")
        end
    elseif job.phase == "next-control" then
        job.index, job.column = job.index + 1, job.column + 1
        if job.column == app.tabs[view.tab].columns then job.row = nil end
        job.phase = "controls"
    elseif job.phase == "list" then
        local control = job.list[job.index]
        if control then nodes(job, {tabControlRow(view, width, control)}, job.content, "next-row")
        else job.phase = "footer" end
    elseif job.phase == "next-row" then
        job.index, job.phase = job.index + 1, "list"
    elseif job.phase == "footer" then
        if job.fixed then
            local actions
            if view.page == "editor" then actions = editorActions(view)
            elseif view.page == "move" then actions = moveActions(view)
            elseif view.page == "import" then actions = importActions(view)
            else actions = {button("Control", function() navigate(view, "control") end)} end
            if app.data.header.autoSave == 0 then
                actions[#actions + 1] = button("Save", app.save, function() return app.dirty and not app.saveJob end)
            end
            local bar = actionRow(actions, job.width)
            bar.name, bar.x, bar.y = "actions", 12, job.height - job.footerHeight + scaled(4)
            local statusY = job.height - scaled(48)
            if job.scrollStatus then
                bar.y, statusY = job.height - bar.h, job.height + scaled(8)
            end
            local items = {
                {type = "hline", x = 12, y = job.height - job.footerHeight, w = job.width, h = 1},
                bar,
            }
            if job.scrollStatus then
                items[#items + 1] = {
                    type = "hline", name = "statusSeparator", x = 12,
                    y = job.height + scaled(2), w = job.width, h = 1,
                }
            end
            items[#items + 1] = {
                type = "label", name = "status", x = 12, y = statusY,
                w = job.width, h = scaled(44), font = SMLSIZE, text = app.footerStatus,
            }
            nodes(job, items, job.page, "finish")
        else
            local items = {}
            if app.data.header.autoSave == 0 then
                items[#items + 1] = button("Save", app.save, function() return app.dirty and not app.saveJob end)
            end
            items[#items + 1] = {
                type = "label", w = app.data.header.autoSave == 0 and width - 90 or width,
                h = scaled(44), font = SMLSIZE, text = app.footerStatus,
            }
            nodes(job, {row(items, width)}, job.content, "finish")
        end
    elseif job.phase == "nodes" then stepNodes(view, job)
    elseif job.phase == "finish" then
        view.uiReady, view.buildJob = true, nil
    end
    if job.failed then view.buildJob = nil end
end

function M.background(view)
    if not (lvgl.isFullScreen() or lvgl.isAppMode()) or view.page ~= "control"
        or app.phase ~= "ready" or view.pending then
        view.tabSelectionSeen = app.tabSelectionSerial
    end
end

function M.refresh(view)
    local full = lvgl.isFullScreen() or lvgl.isAppMode()
    local serial = app.tabSelectionSerial
    if view.tabSelectionSeen ~= serial then
        local seen = view.tabSelectionSeen
        view.tabSelectionSeen = serial
        if seen ~= nil and full and view.full and view.page == "control"
            and app.phase == "ready" and not view.pending and not app.prepare
            and app.tabs[app.tabSelection] then
            selectTab(view, app.tabSelection, "switch")
        end
    end
    if view.page == "import" and view.importScan and not view.importScan.done then
        app.storage.stepScan(view.importScan)
        if view.importScan.done then view.renderRevision = nil end
    end
    if view.full and not full then
        release(view)
        view.page = "control"
    end
    if view.full ~= full or view.renderRevision ~= app.revision or view.renderPhase ~= app.phase then
        beginBuild(view, full)
    end
    if view.buildJob then
        local job = view.buildJob
        job.batchObjects, job.pause = 0, false
        for _ = 1, 16 do
            if view.buildJob ~= job or job.batchObjects >= 4 or job.pause then break end
            stepBuild(view)
        end
        return
    end
    if view.uiReady and full and view.page == "control" and app.data then
        local list = app.visibleControls[view.tab]
        for _ = 1, math.min(8, #list) do
            if view.pollIndex > #list then view.pollIndex = 1 end
            local control = list[view.pollIndex]
            local value, ref = app.values[control.id], view.refs["c" .. control.id]
            if ref and control.type == 1 and view.checked[control.id] ~= (value ~= 0) then
                ref:set({checked = value ~= 0})
                view.checked[control.id] = value ~= 0
            elseif ref and control.type == 3 and view.checked[control.id] ~= value then
                for position = 0, 2 do
                    view.refs["c" .. control.id .. "p" .. position]:set({checked = value == position})
                end
                view.checked[control.id] = value
            end
            view.pollIndex = view.pollIndex + 1
        end
    end
end

return M
