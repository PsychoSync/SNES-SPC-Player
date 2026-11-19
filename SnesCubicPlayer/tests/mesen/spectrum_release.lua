-- Inject an in-memory FFT impulse; check gradual zero-target release and hard mute/idle.
local phase, age, frame = "boot", 0, 0
local selected, timeline, lastHeight, changes, peak, zero, started
local darkTile, riseFrame
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function ww(a, v)
    emu.write(a, v % 256, emu.memType.snesWorkRam)
    emu.write(a + 1, math.floor(v / 256), emu.memType.snesWorkRam)
end
local function go(p) phase, age = p, 0 end
local function fail(message) print("RELEASE_FAIL " .. message); emu.stop(1) end
local function fill(value)
    for i = 0, 128 * 29 - 1 do emu.write(timeline + i, value, emu.memType.snesPrgRom) end
    if emu.read(timeline, emu.memType.snesPrgRom) ~= value then fail("timeline injection failed") end
end
local function ready()
    local text = {}
    for c = 2, 16 do
        local address = (c % 2 == 0 and 0xc000 or 0xc800) + 64 + math.floor(c / 2) * 2
        local tile = emu.read(address, emu.memType.snesVideoRam) +
            256 * emu.read(address + 1, emu.memType.snesVideoRam)
        text[#text + 1] = string.char(math.floor((tile % 1024) / 2) % 256)
    end
    return table.concat(text) == "Snes SPC Player"
end
emu.addEventCallback(function()
    emu.setInput({a = phase == "start" and age < 20}, 0)
end, emu.eventType.inputPolled)
emu.addMemoryCallback(function(_, value)
    if phase == "fall" and value ~= lastHeight then
        if lastHeight - value ~= 2 then fail("falloff was not two lines per update"); return end
        lastHeight, changes = value, changes + 1
        zero = value == 0
    elseif phase == "rise" or phase == "rearm" then
        peak = value == 72
    elseif (phase == "mute" or phase == "idle") and value ~= 0 then
        fail("hard silence did not clear on the next update")
    end
end, emu.callbackType.write, 0x700, 0x700, emu.cpuType.snes)
emu.addEventCallback(function()
    frame, age = frame + 1, age + 1
    if frame > 5000 or age > 1800 then fail("frame budget in " .. phase); return end
    if phase == "boot" and frame % 30 == 0 and ready() then
        for i = 0, word(0x326) - 1 do
            local native = emu.read(0x10000 + 512 * i + 0x1bd, emu.memType.snesPrgRom)
            if native == 1 or native == 5 then selected = i; break end
        end
        if selected == nil then fail("no controllable FFT record"); return end
        ww(0x320, selected)
        go("start")
    elseif phase == "start" and age > 24 then go("playing")
    elseif phase == "playing" and word(0x324) == selected and word(0x7e0) == 1
        and word(0x78e) == 0 and word(0x38e) == 0 then
        local rec = 0x10000 + 512 * selected
        local cpu = 0
        for i = 0, 2 do cpu = cpu + emu.read(rec + 0x1b8 + i, emu.memType.snesPrgRom) * 256^i end
        if cpu < 0xc00000 then fail("unexpected timeline mapping"); return end
        timeline = cpu - 0xc00000
        ww(0x382, 0); ww(0x38e, 1)
        fill(0)
        go("dark")
    elseif phase == "dark" and age >= 12 then
        darkTile = emu.read(0xc000 + 18 * 64 + 2, emu.memType.snesVideoRam)
        ww(0x382, 16); ww(0x38e, 1)
        fill(0xff)
        peak = false
        riseFrame = frame
        go("rise")
    elseif phase == "rise" and peak and
        emu.read(0xc000 + 18 * 64 + 2, emu.memType.snesVideoRam) ~= darkTile then
        print("SPECTRUM_LATENCY frames=" .. (frame - riseFrame))
        if frame - riseFrame > 3 then fail("FFT impulse took over three frames to reach VRAM"); return end
        fill(0)
        lastHeight, changes, zero, started = 72, 0, false, frame
        go("fall")
    elseif phase == "fall" and zero then
        if changes ~= 36 or frame - started < 60 or frame - started > 150 then
            fail("release duration or update count"); return
        end
        print("RELEASE_NATURAL_PASS updates=" .. changes .. " frames=" .. (frame - started))
        fill(0xff); peak = false
        go("rearm")
    elseif phase == "rearm" and peak then
        ww(0x382, 0); ww(0x38e, 1)
        go("mute")
    elseif phase == "mute" and age >= 6 then
        for i = 0, 28 do
            if rd(0x700 + i) ~= 0 or rd(0x720 + i) ~= 0 then fail("mute retained a tail"); return end
        end
        ww(0x382, 16); ww(0x38e, 1)
        go("idle_rearm")
    elseif phase == "idle_rearm" and rd(0x700) == 72 then
        ww(0x324, 0xffff)
        go("idle")
    elseif phase == "idle" and age >= 6 then
        for i = 0, 28 do
            if rd(0x700 + i) ~= 0 or rd(0x720 + i) ~= 0 then fail("idle retained a tail"); return end
        end
        print("RELEASE_PASS natural=slower mute=immediate idle=immediate")
        emu.stop(0)
    end
end, emu.eventType.endFrame)
