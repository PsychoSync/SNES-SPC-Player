local phase, age, frames = "boot", 0, 0
local gain, native, timer, seconds, clock, steering, left_matrix
local fade_values, fade_count, fade_zero = {}, 0, false
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function ww(a, v)
    emu.write(a, v % 256, emu.memType.snesWorkRam)
    emu.write(a + 1, math.floor(v / 256), emu.memType.snesWorkRam)
end
local function go(p) phase, age = p, 0 end
local function fail(message)
    print("FEEDBACK_FAIL " .. message .. " phase=" .. phase ..
        " playing=" .. word(0x324) .. " native=" .. word(0x7d4) ..
        " fade=" .. word(0x78e) .. " level=" .. word(0x78a) ..
        " delta=" .. word(0x36c) .. " load=" .. rd(0x340) ..
        " cursor=" .. word(0x320) .. " songs=" .. word(0x326) ..
        " focus=" .. word(0x380) .. " pad=" .. word(0x328) ..
        " edges=" .. word(0x374) .. " newp=" .. word(0x3a4) ..
        " pc=" .. tostring(emu.getState()["cpu.pc"]))
    emu.stop(1)
end
local function text(row, first, count)
    local out = {}
    for c = first, first + count - 1 do
        local a = (c % 2 == 0 and 0xc000 or 0xc800) + row * 64 + math.floor(c / 2) * 2
        local tile = emu.read(a, emu.memType.snesVideoRam) +
            256 * emu.read(a + 1, emu.memType.snesVideoRam)
        out[#out + 1] = string.char(math.floor((tile % 1024) / 2))
    end
    return table.concat(out)
end
local function pcm_muted()
    for _, a in ipairs({0x0c, 0x1c, 0x2c, 0x3c}) do
        if emu.read(a, emu.memType.spcDspRegisters) ~= 0 then return false end
    end
    return true
end
local function zero_bars()
    for i = 0, 28 do
        if rd(0x700 + i) ~= 0 or rd(0x720 + i) ~= 0 then return false end
    end
    return true
end
emu.addEventCallback(function()
    emu.setInput({
        a = phase == "play" and age < 8,
        start = (phase == "pause_press" or phase == "resume_press" or
                 phase == "mute_press" or phase == "unmute_press" or
                 phase == "select_two") and age < 8,
        x = phase == "select_two" and age < 8,
        select = phase == "select_one" and age < 8,
        left = phase == "steer_left",
        right = phase == "steer_right"
    }, 0)
end, emu.eventType.inputPolled)
emu.addMemoryCallback(function(_, value)
    if word(0x324) == native and word(0x78e) == 1 and not fade_values[value] then
        fade_values[value], fade_count = true, fade_count + 1
        if value == 0 then fade_zero = true end
    end
end, emu.callbackType.write, 0x2142, 0x2142, emu.cpuType.snes)
emu.addEventCallback(function()
    age, frames = age + 1, frames + 1
    if age > 2400 or frames > 10000 then fail("frame budget"); return end
    if phase == "boot" and age % 30 == 0 and word(0x368) > 5 and
        text(1, 2, 15) == "Snes SPC Player" then
        for i = 0, word(0x326) - 1 do
            local kind = emu.read(0x10000 + i * 512 + 0x1bd, emu.memType.snesPrgRom)
            if kind == 5 and gain == nil then gain = i end
            if kind == 1 then native = i end
        end
        if gain == nil or native == nil then fail("gain/native fixtures missing"); return end
        ww(0x320, native)
        go("play")
    elseif phase == "play" and age > 20 then go("playing")
    elseif phase == "playing" and word(0x324) == native and word(0x78e) == 0 then
        ww(0x3aa, 37)
        go("pause_press")
    elseif phase == "pause_press" and age > 20 then go("pause_wait")
    elseif phase == "pause_wait" and word(0x7b2) == 1 then
        timer, seconds = word(0x360), word(0x3aa)
        clock = (word(0x368) - word(0x7c0)) % 65536
        go("paused")
    elseif phase == "paused" and age >= 120 then
        if word(0x360) ~= timer or word(0x3aa) ~= seconds then fail("native paused clock advanced"); return end
        local now = (word(0x368) - word(0x7c0)) % 65536
        if math.abs(now - clock) > 3 then fail("paused FFT clock advanced"); return end
        if text(4, 2, 6) ~= "paused" then fail("pause label missing"); return end
        if not zero_bars() then fail("pause bars remained lit"); return end
        print("FEEDBACK_PAUSE_PASS sequence=native timer=frozen fft=frozen")
        go("resume_press")
    elseif phase == "resume_press" and age > 20 then go("resume_wait")
    elseif phase == "resume_wait" and word(0x7b2) == 0 and age > 60 then
        if word(0x360) <= timer then fail("native resume clock did not advance"); return end
        ww(0x362, 60000)
        ww(0x364, gain)
        go("preload")
    elseif phase == "preload" and word(0x34d) == gain and rd(0x34f) == 1 then
        ww(0x362, 2000)
        ww(0x360, 1819)
        ww(0x78e, 0)
        ww(0x78a, 0xff00)
        go("fade")
    elseif phase == "fade" and word(0x324) == gain and word(0x334) == 1 then
        if fade_count < 4 or not fade_zero then fail("FF6 fade did not reach zero before wrap"); return end
        if word(0x3aa) ~= 0 then fail("new-song seconds were not reset"); return end
        print("FEEDBACK_FADE_PASS native_levels=" .. fade_count .. " zero=true")
        print("FEEDBACK_TIMER_PASS new_song_seconds=0 upload_time=excluded")
        go("gain_ready")
    elseif phase == "gain_ready" and word(0x78e) == 0 then go("mute_press")
    elseif phase == "mute_press" and age > 20 then go("mute_wait")
    elseif phase == "mute_wait" and word(0x7b2) == 2 then
        timer, seconds = word(0x360), word(0x3aa)
        go("muted")
    elseif phase == "muted" and age >= 120 then
        if word(0x360) <= timer or word(0x3aa) <= seconds then fail("mute-only wrongly paused time"); return end
        if not pcm_muted() or not zero_bars() then fail("mute-only was not silent/dark"); return end
        if text(4, 2, 5) ~= "muted" then fail("mute-only label missing"); return end
        print("FEEDBACK_MUTE_PASS timer=running signed_dry_echo=zero")
        go("unmute_press")
    elseif phase == "unmute_press" and age > 20 then go("unmute_wait")
    elseif phase == "unmute_wait" and word(0x7b2) == 0 and age > 30 then
        if pcm_muted() then fail("unmute failed"); return end
        go("select_one")
    elseif phase == "select_one" and age > 20 then go("select_two")
    elseif phase == "select_two" and age > 20 then
        if word(0x7a6) ~= 2 then fail("scene not entered"); return end
        if rd(0x354) ~= 0 or word(0x7b4) ~= 0 then fail("scene chord changed shuffle/pause"); return end
        go("steer_left")
    elseif phase == "steer_left" and age >= 72 then
        if word(0x7b8) ~= 0 then fail("left steering did not reach bounded orientation"); return end
        steering = emu.read(0x4302, emu.memType.snesMemory) +
            256 * emu.read(0x4303, emu.memType.snesMemory)
        local state = emu.getState()
        left_matrix = {state["ppu.mode7.matrix[0]"], state["ppu.mode7.matrix[1]"],
                       state["ppu.mode7.matrix[2]"], state["ppu.mode7.matrix[3]"]}
        if left_matrix[2] <= 0 or left_matrix[3] >= 0 then fail("left PPU rotation is absent"); return end
        go("steer_right")
    elseif phase == "steer_right" and age >= 96 then
        if word(0x7b8) ~= 8 then fail("right steering did not reach bounded orientation"); return end
        local pointer = emu.read(0x4302, emu.memType.snesMemory) +
            256 * emu.read(0x4303, emu.memType.snesMemory)
        if pointer == steering then fail("steering did not change matrix source"); return end
        if emu.read(0x4300, emu.memType.snesMemory) ~= 3 or
            emu.read(0x4310, emu.memType.snesMemory) ~= 3 then fail("matrix pairs not active"); return end
        local state = emu.getState()
        if state["ppu.mode7.matrix[1]"] ~= -left_matrix[2] or
            state["ppu.mode7.matrix[2]"] ~= -left_matrix[3] or
            state["ppu.mode7.matrix[0]"] ~= left_matrix[1] or
            state["ppu.mode7.matrix[3]"] ~= left_matrix[4] then
            fail("PPU matrix does not mirror the requested yaw"); return
        end
        print("FEEDBACK_STEERING_PASS left=-8 right=8 paired_matrices=true")
        print("FEEDBACK_PASS")
        emu.stop(0)
    end
end, emu.eventType.endFrame)
