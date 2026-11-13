-- Experimental 512x224 player, ROM with at least 14 hooked Chrono Trigger songs.
-- Checks the mockup layout, list scrolling, playlist, volume, shuffle, the
-- spectrum switch and that the hook lets the song play. Exit code 0 means pass.

local frame = 0
local steps = {}
local index = 1
local hold = 0
local pad = {}
local waited = 0

local function fail(message)
    print("HIRES_FAIL " .. message)
    emu.stop(1)
end

local function ram(address)
    return emu.read(address, emu.memType.snesWorkRam)
        + 256 * emu.read(address + 1, emu.memType.snesWorkRam)
end

local function r8(address)
    return emu.read(address, emu.memType.snesWorkRam)
end

local function vram16(address)
    return emu.read(address, emu.memType.snesVideoRam)
        + 256 * emu.read(address + 1, emu.memType.snesVideoRam)
end

local function dsp(register)
    return emu.read(register, emu.memType.spcDspRegisters)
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

local CURSOR, TOP, PLAYING = 0x0320, 0x0322, 0x0324
local FOCUS, VOLUME, SPECTRUM, CAP = 0x0380, 0x0382, 0x0384, 0x0386
local PL_COUNT, PL_CUR, PL_TOP, PL_LIST = 0x0390, 0x03A6, 0x03A8, 0x0580
local AUTO_MODE = 0x0354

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

-- The player is ready when the header row shows the title.
steps[1] = {
    until_ready = function() return line(1):sub(3, 17) == "Snes SPC Player" end,
}

check(function()
    expect(line(1):sub(44, 62) == "(C) 2026 PsychoSync", "header text is wrong")
    expect(line(2):sub(5, 11) == "volume:" and line(2):sub(29, 33) == "skip:"
        and line(2):sub(51, 54) == "zip:", "row 2 labels are wrong")
    expect(line(3):sub(5, 11) == "shuffle" and line(3):sub(25, 40) == "add to playlist:"
        and line(3):sub(51, 54) == "gfx:", "row 3 labels are wrong")
    expect(line(4):sub(5, 12) == "playing:" and line(4):sub(51, 55) == "time:",
        "row 4 labels are wrong")
    expect(line(5):sub(15, 19) == "SONGS" and line(5):sub(44, 51) == "PLAYLIST",
        "section titles are wrong")
    expect(line(17):sub(16, 19) == "LEFT" and line(17):sub(45, 49) == "RIGHT",
        "graph labels are wrong")
    expect(line(5):byte(30) == 196, "separator is not CP437 196")
    expect(ram(FOCUS) == 0 and ram(VOLUME) == 16, "initial focus or volume is wrong")
    local state = emu.getState()
    expect(state["ppu.bgMode"] == 5 and not state["ppu.screenInterlace"],
        "player is not in non-interlaced mode 5")
end)

-- Play song 0 and check that the loaded driver answers the spectrum exchange.
press({ a = true })
steps[#steps + 1] = { until_ready = function() return ram(PLAYING) == 0 end, limit = 1500 }
wait(60)
-- The song fades in over two seconds; the master volume is read when that is done.
steps[#steps + 1] = { until_ready = function() return ram(0x078E) == 0 end, limit = 600 }
local fullVolume
check(function()
    expect(ram(CAP) == 1, "the song's driver has no DSP exchange hook")
    fullVolume = dsp(0x0C)
    expect(fullVolume > 0, "the song has no master volume")
end)

-- Scrolling: 12 Down presses move the cursor past the 10 visible rows.
press({ down = true }, 12)
check(function()
    expect(ram(CURSOR) == 12, "cursor did not reach song 13")
    expect(ram(TOP) == 3, "song list did not scroll")
    expect(line(15):sub(2, 5) == "  13" or line(15):sub(1, 5):find("13"), "last list row is not song 13")
end)

-- Y adds the selected song to the playlist; 12 entries need scrolling too.
press({ y = true })
for _ = 1, 11 do
    press({ up = true })
    press({ y = true })
end
check(function()
    expect(ram(PL_COUNT) == 12, "playlist should hold 12 songs, has " .. ram(PL_COUNT))
end)
press({ right = true })
check(function() expect(ram(FOCUS) == 1, "Right did not move into the playlist") end)
press({ down = true }, 11)
check(function()
    expect(ram(PL_CUR) == 11, "playlist cursor did not reach entry 12")
    expect(ram(PL_TOP) == 2, "playlist did not scroll")
end)
press({ b = true })
check(function() expect(ram(PL_COUNT) == 11, "B did not remove the playlist entry") end)
press({ left = true })
check(function() expect(ram(FOCUS) == 0, "Left did not return to the songs") end)

-- Volume: Up past the first song selects it; Left and Right change the level.
press({ up = true }, 14)
check(function() expect(ram(FOCUS) == 2, "Up past song 1 did not select the volume") end)
press({ left = true }, 2)
wait(20)
check(function()
    expect(ram(VOLUME) == 14, "volume level is " .. ram(VOLUME))
    local blocks = 0
    for col = 11, 26 do
        local entry = cell(2, col)
        expect((entry & 0x3FF) == 2, "volume glyph is missing")
        if ((entry >> 10) & 7) == 5 then blocks = blocks + 1 end   -- white; dim ones are off
    end
    expect(blocks == 14, "volume bar shows " .. blocks .. " blocks")
    expect(dsp(0x0C) == (fullVolume * 14) >> 4,
        "master volume is " .. dsp(0x0C) .. ", expected " .. ((fullVolume * 14) >> 4))
end)
press({ down = true })
check(function() expect(ram(FOCUS) == 0, "Down did not leave the volume") end)

press({ x = true })
check(function()
    expect(r8(AUTO_MODE) == 1, "X did not turn shuffle on")
    expect(line(3):sub(13, 17):find("ON"), "shuffle row does not say ON")
end)
press({ x = true })
check(function() expect(r8(AUTO_MODE) == 0, "X did not turn shuffle off") end)

press({ select = true })
check(function()
    expect(ram(SPECTRUM) == 0, "Select did not hide the bars")
    for col = 2, 61 do
        expect((cell(20, col) & 0x3FF) == 0x40, "bars are still on screen")
    end
end)
-- The second Select starts the CUBIC scene (graphics mode 2); the third returns to the bars.
press({ select = true })
steps[#steps + 1] = {
    until_ready = function() return ram(0x07A6) == 2 and emu.getState()["ppu.bgMode"] == 7 end,
    limit = 900,
}
wait(60)
press({ select = true })
steps[#steps + 1] = {
    until_ready = function() return ram(0x07A6) == 0 and ram(SPECTRUM) == 1 end,
    limit = 900,
}
check(function()
    expect(line(1):sub(3, 17) == "Snes SPC Player", "text screen did not come back after the scene")
end)

-- Holding Down: slow for 3 seconds, then faster and faster.
steps[#steps + 1] = { pad = { down = true }, hold = 420, wait = 20, name = "hold" }
check(function()
    expect(ram(CURSOR) > 60, "held Down did not accelerate: cursor " .. ram(CURSOR))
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
        print("HIRES_PASS")
        emu.stop(0)
        return
    end
    if step.until_ready then
        step.count = (step.count or 0) + 1
        if step.until_ready() then
            index = index + 1
        elseif step.count > (step.limit or 900) then
            fail("timed out waiting for the player")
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
