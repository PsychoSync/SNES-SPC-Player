-- CUBIC scene (X+Start enters, Select exits). Checks entry into the Mode 7
-- scene, that the floor scrolls while a song plays, that a screenshot is produced, and
-- that Select returns to the text player.
-- Exit code 0 means pass. The screenshot is printed as PNGHEX lines.

local frame = 0
local finished = false
local steps = {}
local index = 1
local hold = 0
local pad = {}
local waited = 0
local reportedStep = 0

local GX_MODE, GX_SCROLL = 0x07A6, 0x07A8
local SPECTRUM = 0x0384
local sceneWatching, lastScroll, lastMove = false, nil, 0
local wraps, sceneFrames = 0, 0
local dmaExpected = {}
local geometryChecks, geometryErrors = 0, 0
local boundaryShots = {}
local visibleChecks, blankWrites = 0, 0

local function fail(message)
    finished = true
    print("SCENE_FAIL " .. message ..
        " playing=" .. tostring(emu.read(0x0324, emu.memType.snesWorkRam)) ..
        " live=" .. tostring(emu.read(0x0334, emu.memType.snesWorkRam)) ..
        " pending=" .. tostring(emu.read(0x0376, emu.memType.snesWorkRam)) ..
        " loading=" .. tostring(emu.read(0x0340, emu.memType.snesWorkRam)) ..
        " error=" .. tostring(emu.read(0x0302, emu.memType.snesWorkRam)) ..
        " pc=" .. tostring(emu.getState()["spc.pc"]))
    local memory = {}
    for address = 0, 0xffff do
        memory[#memory + 1] = string.format("%02x", emu.read(address, emu.memType.spcRam))
    end
    print("SCENE_SPC_RAM " .. table.concat(memory))
    emu.stop(1)
end

local function ram(address)
    return emu.read(address, emu.memType.snesWorkRam)
        + 256 * emu.read(address + 1, emu.memType.snesWorkRam)
end

local function vram16(address)
    return emu.read(address, emu.memType.snesVideoRam)
        + 256 * emu.read(address + 1, emu.memType.snesVideoRam)
end

-- BG1 draws the even characters and BG2 the odd ones (tile = character code * 2).
local function cell(row, col)
    local base = (col % 2 == 0) and 0xC000 or 0xC800
    return vram16(base + row * 64 + (col // 2) * 2)
end

local function line(row)
    local text = {}
    for col = 0, 63 do
        local tile = cell(row, col) & 0x3FF
        text[#text + 1] = (tile % 2 == 0) and string.char((tile // 2) & 0xFF) or "?"
    end
    return table.concat(text)
end

local function expect(condition, message)
    if not condition then fail(message) end
end

local function bgMode()
    return emu.getState()["ppu.bgMode"]
end

local function checkGain()
    if ram(0x07d4) == 5 and ram(0x078e) == 0 and ram(0x0382) > 0 and
        emu.read(0x0340, emu.memType.snesWorkRam) == 0 and
        ram(0x0376) == 0 and
        emu.read(0x0303, emu.memType.snesWorkRam) == 1 then
        expect(emu.read(0x0302, emu.memType.snesWorkRam) == 0,
            "scene gain command timed out")
        expect(ram(0x0334) == 1, "scene lost the gain service")
        expect(emu.read(0x0c, emu.memType.spcDspRegisters) ~= 0 or
            emu.read(0x1c, emu.memType.spcDspRegisters) ~= 0,
            "scene gain snapshot remained muted")
        print("SCENE_GAIN_ACTIVE")
    end

end

local function playbackReady()
    return emu.read(0x0340, emu.memType.snesWorkRam) == 0 and
        ram(0x0376) == 0 and ram(0x078e) == 0
end

local function press(buttons, count)
    for _ = 1, count or 1 do
        steps[#steps + 1] = { pad = buttons, hold = 8, wait = 14 }
    end
end

local function check(fn)
    steps[#steps + 1] = { fn = fn }
end

local function wait(frames)
    steps[#steps + 1] = { wait = frames }
end

local function hex(bytes)
    local out = {}
    for i = 1, #bytes do
        out[#out + 1] = string.format("%02x", bytes:byte(i))
    end

    return table.concat(out)
end

steps[1] = {
    until_ready = function() return line(1):sub(3, 17) == "Snes SPC Player" end,
}

-- Play song 0 so the scene runs while a song plays.
press({ a = true })
steps[#steps + 1] = { until_ready = function() return ram(0x0324) == 0 end, limit = 1500 }
wait(60)

-- Select expands the lists; X+Start enters the scene without pausing/shuffling.
press({ select = true })
check(function()
    expect(ram(GX_MODE) == 1, "Select did not reach the text-only mode")
    expect(ram(SPECTRUM) == 0, "text-only mode still shows the bars")
end)
press({ x = true, start = true })
steps[#steps + 1] = {
    until_ready = function() return ram(GX_MODE) == 2 and bgMode() == 7 end,
    limit = 900,
}

wait(30)
check(function()
    expect(emu.read(0x0354, emu.memType.snesWorkRam) == 0 and ram(0x07b4) == 0,
        "scene chord changed shuffle or pause")
    sceneWatching, lastScroll, lastMove = true, ram(GX_SCROLL), frame
    for channel = 0, 6 do
        for register = 0, 4 do
            local address = 0x4300 + channel * 16 + register
            dmaExpected[address] = emu.read(address, emu.memType.snesMemory)
        end
    end
end)
wait(2400)
local scroll0
check(function()
    scroll0 = ram(GX_SCROLL)
end)
wait(60)
check(function()
    checkGain()
    expect(ram(GX_MODE) == 2, "scene left on its own")
    expect(ram(GX_SCROLL) ~= scroll0, "the floor does not scroll")
    expect(bgMode() == 7, "scene is not in Mode 7")
    expect(emu.getState()["ppu.mainScreenLayers"] & 0x10 ~= 0, "sprites are not enabled in the scene")
end)

-- Screenshot of the scene. The PNG is printed in hex and decoded by the caller.
check(function()
    local png = emu.takeScreenshot()
    local encoded = hex(png)
    print("SCROLL " .. ram(GX_SCROLL))
    print("PNGHEX_BEGIN " .. #png)
    for start = 1, #encoded, 4000 do
        print("PNGHEX " .. encoded:sub(start, start + 3999))
    end
    print("PNGHEX_END")
end)

-- Select again: back to the text screen with the bars shown. Before that, R skips to
-- the next song from inside the scene, which checks that song changes still run there.
local song0
check(function() song0 = ram(0x0324) end)
press({ r = true })
steps[#steps + 1] = {
    until_ready = function() return ram(0x0324) ~= song0 and playbackReady() end,
    limit = 1800,
}
check(function() expect(ram(0x0324) ~= song0, "R did not change the song in the scene") end)
wait(1200)
check(checkGain)
for _ = 1, 2 do
    check(function() song0 = ram(0x0324) end)
    press({ r = true })
    steps[#steps + 1] = {
        until_ready = function() return ram(0x0324) ~= song0 and playbackReady() end,
        limit = 1800,
    }
    wait(1200)
    check(checkGain)
end
check(function()
    expect(wraps >= 2, "long scene test did not exercise scroll wrap")
    print("SCENE_LONG frames=" .. sceneFrames .. " wraps=" .. wraps .. " switches=3")
    sceneWatching = false
end)
press({ select = true })
steps[#steps + 1] = {
    until_ready = function()
        return ram(GX_MODE) == 0 and bgMode() == 5 and ram(SPECTRUM) == 1
    end,
    limit = 900,
}
wait(30)
check(function()
    expect(line(1):sub(3, 17) == "Snes SPC Player", "text screen did not come back")
    expect(ram(SPECTRUM) == 1, "bars are hidden after returning to text")
    expect(emu.getState()["ppu.layers[0].vscroll"] == 1023, "the scene left the text screen scrolled")
end)

emu.addEventCallback(function()
    if finished then return end
    emu.setInput(hold > 0 and pad or {}, 0)
end, emu.eventType.inputPolled)

emu.addEventCallback(function()
    if finished then return end
    frame = frame + 1
    if sceneWatching then
        sceneFrames = sceneFrames + 1
        visibleChecks = visibleChecks + 1
        if sceneFrames % 600 == 0 then
            print("SCENE_PROGRESS frame=" .. frame .. " step=" .. index ..
                " playing=" .. ram(0x0324) .. " loading=" ..
                emu.read(0x0340, emu.memType.snesWorkRam) ..
                " fade=" .. ram(0x078e))
        end
        local camera = (ram(GX_SCROLL) + 512) & 1023
        if (camera >= 1010 or camera <= 12) and ram(0x07b0) == 0 and
            not boundaryShots[camera] then
            local state = emu.getState()
            if state["ppu.mode7.centerY"] == camera then
                local offset = state["ppu.mode7.vscroll"]
                local delta = offset - camera
                -- A frame callback can land between the camera and VOFS stores.
                if camera >= 1010 and delta ~= 7 then
                    geometryChecks = geometryChecks + 1
                    if delta ~= 8 then
                        geometryErrors = geometryErrors + 1
                        if geometryErrors <= 12 then
                            print("SCENE_GEOMETRY_ERROR camera=" .. camera .. " offset=" .. offset)
                        end
                    end
                end
                if not boundaryShots[camera] then
                    boundaryShots[camera] = true
                    print("SCENE_BOUNDARY camera=" .. camera .. " png=" .. hex(emu.takeScreenshot()))
                end
            end
        end
        for address, value in pairs(dmaExpected) do
            expect(emu.read(address, emu.memType.snesMemory) == value,
                string.format("HDMA register %04x was overwritten during song staging", address))
        end
        local scroll = ram(GX_SCROLL)
        if scroll ~= lastScroll then
            if scroll < lastScroll then wraps = wraps + 1 end
            lastScroll, lastMove = scroll, frame
        end
        expect(frame - lastMove < 600, "CPU scene stopped scrolling for ten seconds")
        expect(ram(GX_MODE) == 2, "scene unexpectedly exited")
    end
    if hold > 0 then
        hold = hold - 1
        return
    end
    if waited > 0 then
        waited = waited - 1
        return
    end
    local step = steps[index]
    if index ~= reportedStep then
        reportedStep = index
        print("SCENE_STEP " .. index .. " frame=" .. frame)
    end
    if not step then
        print("SCENE_GEOMETRY checks=" .. geometryChecks .. " errors=" .. geometryErrors)
        if geometryErrors > 0 then fail("camera-relative offset jumped at texture wrap"); return end
        print("SCENE_PASS")
        print("SCENE_VISIBLE checks=" .. visibleChecks .. " forced_blank_writes=" .. blankWrites)
        finished = true
        emu.stop(0)
        return
    end
    if step.until_ready then
        step.count = (step.count or 0) + 1
        if step.until_ready() then
            index = index + 1
        elseif step.count > (step.limit or 900) then
            fail("timed out waiting for the scene at step " .. index)
        end
        return
    end
    index = index + 1
    if step.fn then
        step.fn()
        return
    end
    if step.pad then
        pad = step.pad
        hold = step.hold
    end
    waited = step.wait or 0
end, emu.eventType.endFrame)

emu.addMemoryCallback(function(_, value)
    if sceneWatching and value & 0x80 ~= 0 then
        blankWrites = blankWrites + 1
        fail("track change forced the scene blank")
    end
end, emu.callbackType.write, 0x2100, 0x2100, emu.cpuType.snes)
