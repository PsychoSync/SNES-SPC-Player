-- A lost gain reply must stay pending, release its request, and report ERR4.
local phase, age, frames = "boot", 0, 0
local target, command_site
local released, timeouts = false, 0
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function ww(a, v)
    emu.write(a, v % 256, emu.memType.snesWorkRam)
    emu.write(a + 1, math.floor(v / 256), emu.memType.snesWorkRam)
end
local function spc(a) return emu.read(a, emu.memType.spcRam) end
local function go(p) phase, age = p, 0 end
local function fail(message) print("FF4_GAIN_TIMEOUT_FAIL " .. message); emu.stop(1) end
local function text(row, col, count)
    local chars = {}
    for c = col, col + count - 1 do
        local address = (c % 2 == 0 and 0xc000 or 0xc800) + row * 64 + math.floor(c / 2) * 2
        local tile = emu.read(address, emu.memType.snesVideoRam) +
            256 * emu.read(address + 1, emu.memType.snesVideoRam)
        chars[#chars + 1] = string.char(math.floor((tile % 1024) / 2) % 256)
    end
    return table.concat(chars)
end
emu.addEventCallback(function()
    emu.setInput({a = phase == "start" and age < 20,
                  down = phase == "navigation" and age < 60}, 0)
end, emu.eventType.inputPolled)
emu.addMemoryCallback(function(_, value)
    released = value == 0
end, emu.callbackType.write, 0x2140, 0x2140, emu.cpuType.snes)
emu.addMemoryCallback(function(_, value)
    if value == 4 then
        if not released then fail("gain request was held after timeout"); return end
        timeouts = timeouts + 1
    end
end, emu.callbackType.write, 0x302, 0x302, emu.cpuType.snes)
emu.addEventCallback(function()
    age, frames = age + 1, frames + 1
    if age > 1800 or frames > 6000 then fail("frame budget in " .. phase); return end
    if phase == "boot" and age % 30 == 0 and text(1, 2, 15) == "Snes SPC Player" then
        for i = 0, word(0x326) - 1 do
            if emu.read(0x10000 + i * 512 + 0x1bd, emu.memType.snesPrgRom) == 5 then target = i end
        end
        if target == nil then fail("no gain service"); return end
        ww(0x320, target)
        go("start")
    elseif phase == "start" and age > 24 then go("playing")
    elseif phase == "playing" and word(0x324) == target and word(0x334) == 1
        and word(0x78e) == 0 and word(0x38e) == 0 then
        local matches = 0
        for a = 0x3000, 0xffaf do
            if spc(a) == 0x68 and spc(a + 1) == 0x80 and spc(a + 2) == 0xb0
                and spc(a + 3) == 3 and spc(a + 4) == 0x5f and spc(a + 7) == 0x68
                and spc(a + 8) == 0x91 and spc(a + 9) == 0x90 then
                matches, command_site = matches + 1, a + 1
            end
        end
        if matches ~= 1 then fail("ambiguous gain dispatcher"); return end
        emu.write(command_site, 0x91, emu.memType.spcRam)
        ww(0x362, 0xff00)
        ww(0x382, 8); ww(0x38e, 1)
        go("failure")
    elseif phase == "failure" and rd(0x302) == 4 then
        go("navigation")
    elseif phase == "navigation" and age >= 180 then
        if word(0x38e) ~= 1 then fail("unacknowledged gain was cleared"); return end
        if text(2, 54, 4) ~= "ERR4" then fail("timeout was not rendered"); return end
        if word(0x320) == target then fail("navigation froze"); return end
        if timeouts == 0 then fail("no observed released timeout"); return end
        emu.write(command_site, 0x80, emu.memType.spcRam)
        go("recovery")
    elseif phase == "recovery" and word(0x38e) == 0 and rd(0x302) == 0 then
        if word(0x382) ~= 8 or word(0x334) ~= 1 then fail("recovery lost control state"); return end
        if emu.read(0x0c, emu.memType.spcDspRegisters) == 0 then fail("gain recovery remained muted"); return end
        print("FF4_GAIN_TIMEOUT_PASS pending_request=1 visible=ERR4 navigation=responsive recovery=acknowledged")
        emu.stop(0)
    end
end, emu.eventType.endFrame)
