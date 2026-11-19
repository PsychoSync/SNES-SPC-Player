local phase, age, frames = "boot", 0, 0
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function ww(a, v)
    emu.write(a, v & 255, emu.memType.snesWorkRam)
    emu.write(a + 1, (v >> 8) & 255, emu.memType.snesWorkRam)
end
local function text(row, col, count)
    local result = {}
    for c = col, col + count - 1 do
        local a = (c % 2 == 0 and 0xc000 or 0xc800) + row * 64 + (c // 2) * 2
        local tile = emu.read(a, emu.memType.snesVideoRam) +
            256 * emu.read(a + 1, emu.memType.snesVideoRam)
        result[#result + 1] = string.char(((tile & 1023) // 2) & 255)
    end
    return table.concat(result)
end
local function go(p) phase, age = p, 0 end
local function fail(message)
    print("SKIP_PREFETCH_FAIL " .. message .. " phase=" .. phase)
    emu.stop(1)
end
emu.addEventCallback(function()
    emu.setInput({a = phase == "play" and age < 8,
                  r = (phase == "skip" or phase == "retry") and age < 8}, 0)
end, emu.eventType.inputPolled)
emu.addEventCallback(function()
    age, frames = age + 1, frames + 1
    if frames > 5000 or age > 1800 then fail("frame budget"); return end
    if phase == "boot" and frames % 30 == 0 and text(1, 2, 15) == "Snes SPC Player" then
        go("play")
    elseif phase == "play" and age > 20 then go("playing")
    elseif phase == "playing" and word(0x324) == 0 and word(0x78e) == 0 then
        ww(0x362, 60000)
        ww(0x34d, 0xffff)
        emu.write(0x34f, 0, emu.memType.snesWorkRam)
        emu.write(0x340, 0, emu.memType.snesWorkRam)
        emu.write(0x350, 0, emu.memType.snesWorkRam)
        go("skip")
    elseif phase == "skip" and word(0x7bc) == 1 and rd(0x340) == 1 then
        emu.write(0x79a, 1, emu.memType.snesWorkRam)
        emu.write(0xd8, 4, emu.memType.snesWorkRam)
        go("fault")
    elseif phase == "fault" and rd(0x302) == 9 then go("visible")
    elseif phase == "visible" and age > 20 then
        if word(0x324) ~= 0 or word(0x78a) ~= 0xff00 or word(0x7bc) ~= 0 or
            rd(0x340) ~= 0 or text(2, 54, 4) ~= "ERR9" then
            fail("failed prefetch faded playback, stayed pending or hid its error"); return
        end
        print("SKIP_PREFETCH_ERROR_PASS playback=preserved fade=full visible=ERR9 pending=cleared")
        go("retry")
    elseif phase == "retry" and age > 20 then go("recovery")
    elseif phase == "recovery" and word(0x324) == 1 and word(0x78e) == 0 and rd(0x302) == 0 then
        print("SKIP_PREFETCH_PASS explicit_retry=recovered")
        emu.stop(0)
    end
end, emu.eventType.endFrame)
