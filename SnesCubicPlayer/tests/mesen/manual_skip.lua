local phase, age, frames = "boot", 0, 0
local gain, native, oldSong, expected, levels, zeroAck, cases
local stagingFrames, fadeBegan, zeroFrame
cases = 0
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function ww(a, v)
    emu.write(a, v & 255, emu.memType.snesWorkRam)
    emu.write(a + 1, (v >> 8) & 255, emu.memType.snesWorkRam)
end
local function go(p) phase, age = p, 0 end
local function source()
    return (cases == 0 or cases == 3) and gain or native
end
local function fail(message)
    print("SKIP_FAIL " .. message .. " phase=" .. phase .. " age=" .. age)
    emu.stop(1)
end
local function ready()
    local text = {}
    for c = 2, 16 do
        local a = (c % 2 == 0 and 0xc000 or 0xc800) + 64 + (c // 2) * 2
        local tile = emu.read(a, emu.memType.snesVideoRam) +
            256 * emu.read(a + 1, emu.memType.snesVideoRam)
        text[#text + 1] = string.char((tile % 1024) // 2)
    end
    return table.concat(text) == "Snes SPC Player"
end
emu.addEventCallback(function()
    emu.setInput({
        a = phase == "play" and age < 8,
        r = cases % 2 == 0 and ((phase == "skip" and age < 8) or
            (phase == "fading" and age % 40 < 8)),
        l = cases % 2 == 1 and ((phase == "skip" and age < 8) or
            (phase == "fading" and age % 40 < 8)),
        start = phase == "pause" and age < 8
    }, 0)
end, emu.eventType.inputPolled)
emu.addMemoryCallback(function(_, value)
    if word(0x7bc) == 2 and word(0x78a) == 0 and value == 0 then
        zeroAck, zeroFrame = true, frames
    end
end, emu.callbackType.write, 0x38e, 0x38e, emu.cpuType.snes)
emu.addMemoryCallback(function(_, value)
    if value == 2 then
        if rd(0x34f) ~= 1 or word(0x34d) ~= expected then
            fail("fade started before its exact target was staged"); return
        end
        fadeBegan = true
    end
end, emu.callbackType.write, 0x7bc, 0x7bc, emu.cpuType.snes)
emu.addEventCallback(function()
    age, frames = age + 1, frames + 1
    if age > 1800 or frames > 12000 then fail("frame budget"); return end
    if phase == "boot" and frames % 30 == 0 and word(0x368) > 5 and ready() then
        for i = 0, word(0x326) - 1 do
            local kind = emu.read(0x10000 + i * 512 + 0x1bd, emu.memType.snesPrgRom)
            if kind == 5 and gain == nil then gain = i end
            if kind == 1 then native = i end
        end
        if gain == nil or native == nil then fail("gain/native fixtures missing"); return end
        ww(0x320, gain)
        go("play")
    elseif phase == "play" and age > 20 then go("playing")
    elseif phase == "playing" and word(0x324) == source() and
        word(0x78e) == 0 and rd(0x340) == 0 then
        ww(0x362, 60000)
        oldSong = word(0x324)
        expected = (oldSong + 1) % word(0x326)
        levels, zeroAck = {}, false
        stagingFrames, fadeBegan, zeroFrame = 0, false, nil
        if cases == 0 then
            ww(0x34d, 0xffff)
            emu.write(0x34f, 0, emu.memType.snesWorkRam)
            emu.write(0x340, 0, emu.memType.snesWorkRam)
            emu.write(0x350, 0, emu.memType.snesWorkRam)
            go("skip")
        elseif cases == 1 then
            ww(0x364, expected)
            go("warm")
        else go("pause") end
    elseif phase == "warm" and rd(0x34f) == 1 and word(0x34d) == expected then
        go("skip")
    elseif phase == "pause" and age > 20 then go("paused")
    elseif phase == "paused" and word(0x7b2) == (cases == 2 and 1 or 2) and
        word(0x38e) == 0 then go("skip")
    elseif phase == "skip" or phase == "fading" then
        if word(0x324) == oldSong then
            if word(0x7bc) ~= 0 then
                if word(0x7bc) == 1 and rd(0x34f) == 0 then
                    stagingFrames = stagingFrames + 1
                    if word(0x78a) ~= 0xff00 or word(0x78e) == 1 then
                        fail("current song faded while prefetch was incomplete"); return
                    end
                elseif word(0x7bc) == 2 then
                    levels[word(0x78a)] = true
                end
                if phase == "skip" then go("fading") end
            end
        else
            if word(0x324) ~= expected then fail("wrong target"); return end
            local count = 0
            for _ in pairs(levels) do count = count + 1 end
            if cases < 2 then
                if not zeroAck then fail("track changed before gain zero was acknowledged"); return end
                if not fadeBegan then fail("fade phase missing"); return end
                if cases == 0 and stagingFrames < 30 then fail("cold prefetch was not exercised"); return end
                if count < 4 then fail("no gradual fade"); return end
                print("SKIP_FADE_PASS driver=" .. (cases == 0 and "FF4" or "FF6") ..
                    " button=" .. (cases == 0 and "R" or "L") .. " levels=" .. count ..
                    " zero_ack=true target=" .. expected .. " staging_frames=" .. stagingFrames ..
                    " handoff_frames=" .. (frames - zeroFrame))
            else
                if count ~= 0 then fail("paused/muted skip waited for a frozen fade"); return end
                print("SKIP_PAUSED_PASS mode=" .. (cases == 2 and "native" or "mute"))
            end
            cases = cases + 1
            if cases == 4 then
                print("SKIP_PASS cases=4 wrap=true native_pause=true mute=true")
                emu.stop(0)
            else
                ww(0x320, source())
                go("settle")
            end
        end
    elseif phase == "settle" and word(0x78e) == 0 and rd(0x340) == 0 then
        go("play")
    end
end, emu.eventType.endFrame)
