-- Reads accepted records from the full or controls-only adaptive build.
-- native_controls.lua separately covers cursor navigation.
local targets, accepted, volume_targets = {}, {}, {}
local native_ids = {}
local first_native, first_hook, paladin
local function collect_targets(count)
    for i = 0, count - 1 do
        local record = 0x10000 + i * 512
        local hook = emu.read(record + 7, emu.memType.snesPrgRom)
        assert(hook == 0 or hook == 3 or hook == 7, "unexpected record flags")
        local native = emu.read(record + 0x1bd, emu.memType.snesPrgRom)
        native_ids[i] = native
        if hook ~= 0 or native ~= 0 then
            table.insert(accepted, i)
            if native ~= 0 and not first_native then first_native = i end
            if hook ~= 0 and not first_hook then first_hook = i end
            local title = ""
            for j = 8, 25 do title = title .. string.char(emu.read(record + j, emu.memType.snesPrgRom)) end
            if title == "Awakening Dal Gren" then paladin = i end
            local game = ""
            for j = 0x174, 0x193 do
                game = game .. string.char(emu.read(record + j, emu.memType.snesPrgRom))
            end
            if hook ~= 0 and
                (game:match("^Super Mario Kart%s*$") or game:match("^Star Fox%s*$")) then
                volume_targets[i] = true
            end
        end
    end
    assert(first_native and first_hook, "expected both native and service records")
    if paladin then table.insert(targets, paladin) end
    for _, i in ipairs({first_hook, first_native, first_hook}) do table.insert(targets, i) end
    for _, i in ipairs(accepted) do table.insert(targets, i) end
    table.insert(targets, first_hook)
    print("ADAPTIVE_CONTROLLED_RECORDS " .. #accepted)
end
local step, phase, age, frames = 1, "boot", 0, 0
local audible, bars = 0, 0
local volume_stage = 0
local volume_levels = {0, 8, 16}
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function wr(a, v) emu.write(a, v, emu.memType.snesWorkRam) end
local function go(p) phase, age = p, 0 end
local function fail(message)
    print("ADAPTIVE_FAIL " .. message)
    print("ADAPTIVE_SPC_PC " .. tostring(emu.getState()["spc.pc"]))
    emu.stop(1)
end
local function next_record()
    step = step + 1
    if step > #targets then print("ADAPTIVE_PASS"); emu.stop(0); return end
    go("select")
end
local function set_volume()
    wr(0x382, volume_levels[volume_stage]); wr(0x383, 0)
    wr(0x38e, 1)
    go("volume")
end
local function scaled_volume(original, level)
    local magnitude = original < 128 and original or 256 - original
    local scaled = math.floor(magnitude * level / 16)
    return original < 128 and scaled or (256 - scaled) % 256
end
emu.addEventCallback(function()
    emu.setInput({a = (phase == "press" and age < 20)}, 0)
end, emu.eventType.inputPolled)
emu.addEventCallback(function()
    frames, age = frames + 1, age + 1
    if frames > 70000 or age > 1800 then
        fail(string.format("timeout phase=%s target=%d playing=%d hook=%d native=%d error=%d",
            phase, targets[step] or -1, word(0x324), word(0x334), word(0x7d4), rd(0x302)))
        return
    end
    if phase == "boot" then
        if age % 30 == 0 then
            local s = emu.getState()
            if age > 40 and not s["ppu.forcedBlank"]
                and s["ppu.layers[0].chrAddress"] == 0 then
                collect_targets(word(0x326))
                go("select")
            end
        end
    elseif phase == "select" then
        wr(0x320, targets[step]); wr(0x321, 0)
        if age > 30 then go("press") end
    elseif phase == "press" then
        if age > 24 then go("wait") end
    elseif phase == "wait" then
        if word(0x324) == targets[step] and word(0x7d4) == native_ids[targets[step]] and
            (word(0x334) == 1 or word(0x7d4) ~= 0) then
            wr(0x362, 0); wr(0x363, 0xff)
            audible, bars = 0, 0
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
            for i = 0, 28 do if rd(0x700 + i) > 0 then bars = bars + 1; break end end
        end
        if age >= 180 and (audible > 0 or age >= 900) then
            if word(0x324) ~= targets[step] then fail("unexpected song advance"); return end
            if rd(0x302) ~= 0 or rd(0x303) ~= 1 then fail("upload error"); return end
            if audible == 0 then fail("no post-upload voice activity"); return end
            if bars == 0 then fail("bars stayed zero"); return end
            print(string.format("ADAPTIVE_PLAY song=%d hook=%d native=%d audible=%d bars=%d",
                targets[step], word(0x334), word(0x7d4), audible, bars))
            if volume_targets[targets[step]] then
                volume_stage = 1
                set_volume()
            else next_record() end
        end
    elseif phase == "volume" then
        if age >= 45 and word(0x38e) == 0 then
            local level = volume_levels[volume_stage]
            local left = emu.read(0x0c, emu.memType.spcDspRegisters)
            local right = emu.read(0x1c, emu.memType.spcDspRegisters)
            if left ~= scaled_volume(rd(0x3ae), level)
                or right ~= scaled_volume(rd(0x3b0), level) then
                fail(string.format("volume mismatch song=%d level=%d left=%d right=%d",
                    targets[step], level, left, right))
                return
            end
            print(string.format("ADAPTIVE_VOLUME song=%d level=%d left=%d right=%d",
                targets[step], level, left, right))
            volume_stage = volume_stage + 1
            if volume_stage <= #volume_levels then set_volume() else next_record() end
        end
    end
end, emu.eventType.endFrame)
