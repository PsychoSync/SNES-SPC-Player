-- CUBIC scene (Select cycles graphics modes). Checks that Select reaches the Mode 7
-- scene, that the floor scrolls and the dice animates while a song plays, that a
-- screenshot is produced, and that Select returns to the text player.
-- Exit code 0 means pass. The screenshot is printed as PNGHEX lines.

local frame = 0
local steps = {}
local index = 1
local hold = 0
local pad = {}
local waited = 0

local GX_MODE, GX_SCROLL, GX_DICE_NO = 0x07A6, 0x07A8, 0x07AC
local SPECTRUM = 0x0384

local function fail(message)
    print("SCENE_FAIL " .. message)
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

-- Select once: text without the bars. Select again: the scene.
press({ select = true })
check(function()
    expect(ram(GX_MODE) == 1, "Select did not reach the text-only mode")
    expect(ram(SPECTRUM) == 0, "text-only mode still shows the bars")
end)
press({ select = true })
steps[#steps + 1] = {
    until_ready = function() return ram(GX_MODE) == 2 and bgMode() == 7 end,
    limit = 900,
}

wait(30)
local scroll0, dice0
check(function()
    scroll0 = ram(GX_SCROLL)
    dice0 = ram(GX_DICE_NO)
end)
wait(60)
check(function()
    expect(ram(GX_MODE) == 2, "scene left on its own")
    expect(ram(GX_SCROLL) ~= scroll0, "the floor does not scroll")
    expect(ram(GX_DICE_NO) ~= dice0, "the dice does not animate")
    expect(bgMode() == 7, "scene is not in Mode 7")
    expect(emu.getState()["ppu.mainScreenLayers"] & 0x10 ~= 0, "sprites are not enabled in the scene")
end)

-- Screenshot of the scene. The PNG is printed in hex and decoded by the caller.
check(function()
    local png = emu.takeScreenshot()
    local encoded = hex(png)
    print("PNGHEX_BEGIN " .. #png)
    for start = 1, #encoded, 4000 do
        print("PNGHEX " .. encoded:sub(start, start + 3999))
    end
    print("PNGHEX_END")
end)

-- Select again: back to the text screen with the bars shown. Before that, R skips to
-- the next song from inside the scene, which checks that song changes still run there.
press({ r = true })
steps[#steps + 1] = { until_ready = function() return ram(0x0324) == 1 end, limit = 1500 }
check(function() expect(ram(0x0324) == 1, "R did not change the song in the scene") end)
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
end)

emu.addEventCallback(function()
    emu.setInput(hold > 0 and pad or {}, 0)
end, emu.eventType.inputPolled)

emu.addEventCallback(function()
    frame = frame + 1
    if hold > 0 then
        hold = hold - 1
        return
    end
    if waited > 0 then
        waited = waited - 1
        return
    end
    local step = steps[index]
    if not step then
        print("SCENE_PASS")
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
