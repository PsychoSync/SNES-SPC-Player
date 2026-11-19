-- Lost FF4 service replies must not masquerade as native reset capability.
local phase, age, frames = "boot", 0, 0
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function ww(a, v)
    emu.write(a, v % 256, emu.memType.snesWorkRam)
    emu.write(a + 1, math.floor(v / 256), emu.memType.snesWorkRam)
end
local function go(p) phase, age = p, 0 end
local function fail(s) print("FF4_SERVICE_TIMEOUT_FAIL " .. s); emu.stop(1) end
emu.addEventCallback(function()
    emu.setInput({a = (phase == "first" or phase == "blocked") and age < 20,
                  down = phase == "responsive" and age < 8}, 0)
end, emu.eventType.inputPolled)
emu.addEventCallback(function()
    age, frames = age + 1, frames + 1
    if frames > 3000 or age > 1500 then fail("frame budget in " .. phase); return end
    if phase == "boot" and age % 30 == 0 then
        local s = emu.getState()
        if age > 40 and not s["ppu.forcedBlank"] and s["ppu.layers[0].chrAddress"] == 0 then
            ww(0x320, 0)
            go("first")
        end
    elseif phase == "first" and age > 24 then go("playing")
    elseif phase == "playing" and word(0x324) == 0 and word(0x7d4) == 4 and word(0x334) == 1 then
        for i, byte in ipairs({0xf8, 0x00, 0xd8, 0x8f}) do
            emu.write(0x13c1 + i, byte, emu.memType.spcRam)
        end
        ww(0x334, 0)
        ww(0x376, 1)
        ww(0x378, 5)
        ww(0x362, word(0x360) + 60)
        ww(0x364, 1)
        go("failure")
    elseif phase == "failure" and rd(0x302) == 8 then
        if word(0x334) ~= 0 or word(0x386) ~= 0 then fail("false live capability"); return end
        ww(0x320, 1)
        go("blocked")
    elseif phase == "blocked" and age > 180 then
        if word(0x324) ~= 0 or (rd(0x340) ~= 0 and rd(0x350) == 0) then
            fail("unsupported manual/auto switch"); return
        end
        ww(0x380, 0)
        go("responsive")
    elseif phase == "responsive" and age >= 45 then
        if word(0x320) ~= 2 or rd(0x302) ~= 8 then fail("UI froze or cleared error"); return end
        local text = {}
        for c = 54, 57 do
            local a = (c % 2 == 0 and 0xc000 or 0xc800) + 128 + math.floor(c / 2) * 2
            local tile = emu.read(a, emu.memType.snesVideoRam) +
                256 * emu.read(a + 1, emu.memType.snesVideoRam)
            text[#text + 1] = string.char(math.floor(tile % 1024 / 2))
        end
        if table.concat(text) ~= "ERR8" then fail("service error was not rendered"); return end
        print("FF4_SERVICE_TIMEOUT_PASS")
        emu.stop(0)
    end
end, emu.eventType.endFrame)
