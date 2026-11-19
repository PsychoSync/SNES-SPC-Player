local frames, fault, reported, navigation, startAge = 0, false, false, 0, nil
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function text(row, col, count)
    local result = {}
    for c = col, col + count - 1 do
        local a = (c % 2 == 0 and 0xc000 or 0xc800) + row * 64 + (c // 2) * 2
        local tile = emu.read(a, emu.memType.snesVideoRam) +
            256 * emu.read(a + 1, emu.memType.snesVideoRam)
        result[#result + 1] = string.char((tile % 1024) // 2)
    end
    return table.concat(result)
end
local function fail(message)
    print("PACKET_TIMEOUT_FAIL " .. message .. " fault=" .. tostring(fault) ..
        " playing=" .. word(0x324) .. " error=" .. rd(0x302) .. " title=" .. text(1, 2, 15))
    emu.stop(1)
end
emu.addMemoryCallback(function()
    if not fault and emu.read(2, emu.memType.spcRam) == 0x8f and
        emu.read(4, emu.memType.spcRam) == 0xe0 and
        emu.read(7, emu.memType.spcRam) == 0xe1 then
        emu.write(12, 0x2f, emu.memType.spcRam)
        emu.write(13, 0xfe, emu.memType.spcRam)
        fault = true
    end
end, emu.callbackType.write, 0x2143, 0x2143, emu.cpuType.snes)
emu.addEventCallback(function()
    emu.setInput({a = startAge ~= nil and startAge < 8,
                  down = reported and navigation < 8}, 0)
end, emu.eventType.inputPolled)
emu.addEventCallback(function()
    frames = frames + 1
    if startAge == nil and frames % 30 == 0 and text(1, 2, 15) == "Snes SPC Player" then
        startAge = 0
    elseif startAge ~= nil then startAge = startAge + 1 end
    if frames > 1800 then fail("no bounded transfer error"); return end
    if fault and not reported and rd(0x302) == 5 then
        if rd(0x303) ~= 0 or rd(0x340) ~= 0 or word(0x324) ~= 0xffff then
            fail("success-shaped packet failure"); return
        end
        reported = true
    elseif reported then
        navigation = navigation + 1
        if navigation >= 90 then
            if word(0x320) == 0 or text(2, 54, 4) ~= "ERR5" then
                fail("navigation froze or error was hidden"); return
            end
            print("PACKET_TIMEOUT_PASS visible=ERR5 navigation=responsive success=0")
            emu.stop(0)
        end
    end
end, emu.eventType.endFrame)
