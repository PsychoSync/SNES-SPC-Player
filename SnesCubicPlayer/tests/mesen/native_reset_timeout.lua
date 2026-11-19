-- An uncooperative SPC must report a bounded reset failure, not freeze the UI.
local phase, age, frames = "boot", 0, 0
local expected_error = 5
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function ww(a, v)
    emu.write(a, v % 256, emu.memType.snesWorkRam)
    emu.write(a + 1, math.floor(v / 256), emu.memType.snesWorkRam)
end
local function go(p) phase, age = p, 0 end
local function fail(message)
    print("RESET_TIMEOUT_FAIL " .. message .. " error=" .. rd(0x302) ..
        " playing=" .. word(0x324) .. " expected=" .. expected_error)
    emu.stop(1)
end
emu.addEventCallback(function()
    emu.setInput({a = (phase == "first" or phase == "next") and age < 20,
                  down = phase == "responsive" and age < 8}, 0)
end, emu.eventType.inputPolled)
emu.addEventCallback(function()
    age, frames = age + 1, frames + 1
    if frames > 4000 or age > 1800 then fail("frame budget exceeded in " .. phase); return end
    if phase == "boot" and age % 30 == 0 then
        local state = emu.getState()
        if age > 40 and not state["ppu.forcedBlank"] and state["ppu.layers[0].chrAddress"] == 0 then
            ww(0x320, 0)
            go("first")
        end
    elseif phase == "first" then
        if age > 24 then go("playing") end
    elseif phase == "playing" then
        if word(0x324) == 0 and word(0x78e) == 0 and word(0x38e) == 0 and
                (word(0x7d4) == 2 or
                ((word(0x7d4) == 4 or word(0x7d4) == 5) and word(0x334) == 1)) then
            expected_error = word(0x7d4) == 2 and 5 or 3
            local pc = emu.getState()["spc.pc"]
            emu.write(pc, 0x2f, emu.memType.spcRam)
            emu.write((pc + 1) % 65536, 0xfe, emu.memType.spcRam)
            ww(0x320, 1)
            go("settle")
        end
    elseif phase == "settle" then
        if age > 30 then go("next") end
    elseif phase == "next" then
        if age > 24 then go("failure") end
    elseif phase == "failure" then
        if word(0x324) == 0xffff and rd(0x302) == expected_error then
            if rd(0x303) ~= 0 or rd(0x340) ~= 0 then fail("success-shaped reset failure"); return end
            print("RESET_TIMEOUT_REPORTED frames=" .. age)
            ww(0x320, 1)
            ww(0x380, 0)
            go("responsive")
        end
    elseif phase == "responsive" and age >= 45 then
        if word(0x320) ~= 2 or rd(0x302) ~= expected_error then fail("UI froze or hid reset error"); return end
        local text = {}
        for c = 54, 57 do
            local a = (c % 2 == 0 and 0xc000 or 0xc800) + 2 * 64 + math.floor(c / 2) * 2
            local tile = emu.read(a, emu.memType.snesVideoRam) +
                256 * emu.read(a + 1, emu.memType.snesVideoRam)
            text[#text + 1] = string.char(math.floor(tile % 1024 / 2))
        end
        if table.concat(text) ~= "ERR" .. expected_error then fail("reset error was not rendered"); return end
        print("RESET_TIMEOUT_PASS")
        emu.stop(0)
    end
end, emu.eventType.endFrame)
