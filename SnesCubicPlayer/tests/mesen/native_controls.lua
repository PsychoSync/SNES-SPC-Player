-- Four native FF6 records: forward, backward, volume, post-upload voice activity.
local targets = {0, 1, 0, 2, 3}
local step, phase, age, audible, frames = 1, "boot", 0, 0, 0
local volumeStage = 0
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function wr(a, v) emu.write(a, v, emu.memType.snesWorkRam) end
local function go(p) phase, age = p, 0 end
local function fail(message)
    print("NATIVE_FAIL " .. message)
    emu.stop(1)
end
emu.addEventCallback(function()
    local pad = {}
    if phase == "boot_a" and age < 30 or phase == "a" and age < 20 then
        pad.a = true
    elseif phase == "down" and age < 8 then pad.down = true
    elseif phase == "up" and age < 8 then pad.up = true end
    emu.setInput(pad, 0)
end, emu.eventType.inputPolled)
emu.addEventCallback(function()
    age = age + 1
    frames = frames + 1
    if frames > 6000 then fail("global frame budget exceeded in " .. phase); return end
    if frames % 300 == 0 then
        print(string.format("NATIVE_PROGRESS frame=%d phase=%s cursor=%d playing=%d",
            frames, phase, word(0x320), word(0x324)))
    end
    if age > 1800 then
        fail(string.format("timeout phase=%s playing=%d cursor=%d adapter=%d timeout=%d",
            phase, word(0x324), word(0x320), word(0x7d4), rd(0x302)))
        return
    end
    if phase == "boot" then
        if age % 30 == 0 then
            local s = emu.getState()
            if age > 40 and not s["ppu.forcedBlank"]
                and s["ppu.layers[0].chrAddress"] == 0 then go("boot_a") end
        end
    elseif phase == "boot_a" then
        if age > 32 then go("wait") end
    elseif phase == "wait" then
        if word(0x324) == targets[step] and word(0x7d4) == 1 then
            audible = 0
            go("observe")
        end
    elseif phase == "observe" then
        if age % 30 == 0 then
            local s = emu.getState()
            for v = 0, 7 do
                if (s["spc.dsp.voices[" .. v .. "].envVolume"] or 0) > 0 then
                    audible = audible + 1
                    break
                end
            end
        end
        if age >= 90 then
            if audible == 0 then fail("no post-upload voice activity"); return end
            if rd(0x302) ~= 0 or rd(0x303) ~= 1 then fail("transfer/command error"); return end
            if word(0x334) ~= 0 then fail("native record unexpectedly hooked"); return end
            print(string.format("NATIVE_PLAY step=%d song=%d audible=%d", step, targets[step], audible))
            if step == 1 and volumeStage < 3 then
                volumeStage = volumeStage + 1
                local levels = {0, 8, 16}
                wr(0x382, levels[volumeStage])
                wr(0x38e, 1)
                go("volume")
            else
                step = step + 1
                if step > #targets then print("NATIVE_PASS"); emu.stop(0); return end
                go("navigate")
            end
        end
    elseif phase == "volume" then
        if age > 30 and word(0x38e) == 0 then
            if rd(0x302) ~= 0 then fail("native volume acknowledgement failed"); return end
            print("NATIVE_VOLUME acknowledged level=" .. word(0x382))
            if volumeStage < 3 then
                volumeStage = volumeStage + 1
                local levels = {0, 8, 16}
                wr(0x382, levels[volumeStage])
                wr(0x38e, 1)
                go("volume")
            else
                audible = 0
                go("observe")
            end
        end
    elseif phase == "navigate" then
        if word(0x320) == targets[step] then go("settle")
        elseif word(0x320) < targets[step] then go("down")
        else go("up") end
    elseif phase == "down" or phase == "up" then
        if age > 30 then go("navigate") end
    elseif phase == "settle" then
        if age > 30 then go("a") end
    elseif phase == "a" then
        if age > 24 then go("wait") end
    end
end, emu.eventType.endFrame)
