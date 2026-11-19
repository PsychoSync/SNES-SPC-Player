-- Four-object intro, manual song browser, playback, and repeatable entry/return.
local frame, entered, phase, age = 0, nil, 0, 0
local pad, finished = {}, false
local captured, seen = {}, {}
local priorTop, changes = nil, 0
local firstStart
local actions, actionIndex = {}, 1
local points = { [20]=true, [60]=true, [120]=true, [185]=true, [290]=true, [410]=true, [1100]=true }

local function ram(a)
    return emu.read(a, emu.memType.snesWorkRam) +
        256 * emu.read(a + 1, emu.memType.snesWorkRam)
end
local function expect(ok, message)
    if not ok and not finished then
        finished = true
        print("REFLECTIONS_FAIL " .. message .. " frame=" .. frame .. " age=" .. age)
        emu.stop(1)
    end
end
local function hex(s)
    return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end
local function capture(label)
    local map = {}
    for i = 0, 447 do
        map[#map + 1] = string.format("%02x", emu.read(0xf000 + i, emu.memType.snesVideoRam))
    end
    print("REFLECTIONS_CAPTURE " .. label .. " track=" .. ram(0x07ac) ..
        " top=" .. ram(0x07f0) .. " selected=" .. ram(0x0320) ..
        " map=" .. table.concat(map) .. " png=" .. hex(emu.takeScreenshot()))
end
local function titleReady()
    return emu.read(0xc042, emu.memType.snesVideoRam) == string.byte("S") * 2
end

local function check(fn)
    actions[#actions + 1] = { fn=fn, frames=1 }
end
local function press(buttons, frames)
    actions[#actions + 1] = { pad=buttons, frames=frames or 8 }
    actions[#actions + 1] = { frames=12 }
end
local function selection(cursor, top)
    expect(ram(0x0320) == cursor and ram(0x07f0) == top, "selection/viewport mismatch")
    for row = 0, 3 do
        local a = 0xf000 + row * 128 + 4
        local tile = emu.read(a, emu.memType.snesVideoRam) +
            256 * emu.read(a + 1, emu.memType.snesVideoRam)
        expect(((tile & 0x100) ~= 0) == (top + row == cursor), "wrong blue selection row")
    end
end
check(function() selection(0, 0) end)
press({ up=true }, 80)
check(function()
    selection(0, 0)
    expect(ram(0x0380) == 0, "Up at first song changed focus")
end)
press({ down=true }, 180)
check(function() selection(14, 11); capture("bottom") end)
press({ up=true }, 180)
check(function() selection(0, 0) end)
for _ = 1, 4 do press({ down=true }) end
check(function() selection(4, 1); capture("browsed") end)
for _ = 1, 2 do press({ up=true }) end
check(function() selection(2, 1); capture("selected_middle") end)
actions[#actions + 1] = { frames=80 }
check(function() selection(2, 1) end)
press({ a=true })
actions[#actions + 1] = { ready=function()
    return ram(0x0324) == 2 and emu.read(0x0340, emu.memType.snesWorkRam) == 0 and
        ram(0x0376) == 0 and ram(0x078e) == 0
end }
check(function()
    selection(2, 1)
    capture("playing")
end)
press({ down=true })
check(function() selection(3, 1) end)
press({ a=true })
actions[#actions + 1] = { ready=function()
    return ram(0x0324) == 3 and emu.read(0x0340, emu.memType.snesWorkRam) == 0 and
        ram(0x0376) == 0 and ram(0x078e) == 0
end }
check(function()
    selection(3, 1)
    capture("switched")
    print("REFLECTIONS_BROWSER_PASS idle=stable up=true down=true repeat=true bounds=true A=plays_selected playing_switch=true")
end)

emu.addEventCallback(function()
    emu.setInput(pad, 0)
end, emu.eventType.inputPolled)

emu.addEventCallback(function()
    if finished then return end
    frame = frame + 1
    if frame > 4800 then expect(false, "timeout"); return end
    if phase == 0 then
        if titleReady() then phase, entered = 1, frame; pad = { x=true, start=true } end
    elseif phase == 1 then
        if frame - entered > 10 then pad = {} end
        if ram(0x07a6) == 2 and ram(0x07ac) < 211 and
            emu.getState()["ppu.bgMode"] == 7 then
            phase, entered = 2, frame
            firstStart = ram(0x07f6)
        end
    elseif phase == 2 then
        age = frame - entered
        local track = ram(0x07ac)
        local top = ram(0x07f0)
        if priorTop and top ~= priorTop then changes = changes + 1 end
        priorTop = top
        for group, range in pairs({ console={0,41}, red={42,51}, left={52,56}, right={57,61} }) do
            local visible = false
            for i = range[1], range[2] do
                local y = emu.read(0x15000 + i * 4 + 1, emu.memType.snesWorkRam)
                if y < 224 or y > 240 then visible = true end
            end
            if visible and not seen[group] then
                seen[group] = track
                print("REFLECTIONS_FIRST " .. group .. " track=" .. track .. " age=" .. age)
            end
        end
        if points[age] and not captured[age] then
            captured[age] = true
            capture("age" .. age)
        end
        if age == 1120 then
            expect(seen.left and seen.right and seen.console and seen.red, "missing object")
            expect(seen.left >= 30 and seen.left < 60, "left drop delay")
            expect(seen.right >= 90 and seen.right < 120, "right drop delay")
            expect(seen.console >= 150 and seen.red >= 150, "paired drop delay")
            expect(math.abs(seen.console - seen.red) <= 3, "paired drop not simultaneous")
            expect(changes == 0, "song list moved without D-pad navigation")
            expect(emu.read(0x0354, emu.memType.snesWorkRam) == 0 and ram(0x07b4) == 0,
                "entry chord changed player state")
            if finished then return end
            print("REFLECTIONS_SEQUENCE_PASS")
            print("REFLECTIONS_LIST_PASS idle_changes=" .. changes)
            phase, entered = 5, frame
        end
    elseif phase == 5 then
        local action = actions[actionIndex]
        if not action then
            phase, entered, pad = 3, frame, { select=true }
            return
        end
        if not action.started then
            action.started, pad = frame, action.pad or {}
            if action.fn then action.fn() end
        end
        if finished then return end
        expect(frame - action.started < 900, "browser action timed out")
        if (action.ready and action.ready()) or
            (not action.ready and frame - action.started >= action.frames) then
            actionIndex, pad = actionIndex + 1, {}
        end
    elseif phase == 3 then
        if frame - entered > 10 then pad = {} end
        if frame - entered > 600 then expect(false, "player title not restored"); return end
        if ram(0x07a6) == 0 and frame - entered > 30 and titleReady() then
            expect(ram(0x0320) == 3, "player did not retain scene selection")
            if finished then return end
            print("REFLECTIONS_RETURN_PASS")
            phase, entered = 4, frame
            pad = { x=true, start=true }
        end
    elseif phase == 4 then
        if frame - entered > 10 then pad = {} end
        if frame - entered > 600 then expect(false, "scene did not re-enter"); return end
        if ram(0x07a6) == 2 and ram(0x07f6) ~= firstStart and
            emu.getState()["ppu.bgMode"] == 7 then
            expect(ram(0x07ac) < 30, "intro did not restart")
            selection(3, 0)
            if finished then return end
            print("REFLECTIONS_REENTRY_PASS")
            finished = true
            print("REFLECTIONS_PASS")
            emu.stop(0)
        end
    end
end, emu.eventType.endFrame)
