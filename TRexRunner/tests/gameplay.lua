local frame, phase, age = 0, "boot", 0
local pad = {}
local firstCounter, maxJump, lastScore, frozen = 0, 0, 0, 0

local function word(address)
    return emu.read(address, emu.memType.snesWorkRam)
        | (emu.read(address + 1, emu.memType.snesWorkRam) << 8)
end

local function setWord(address, value)
    emu.write(address, value & 0xff, emu.memType.snesWorkRam)
    emu.write(address + 1, (value >> 8) & 0xff, emu.memType.snesWorkRam)
end

local function expect(condition, message)
    if not condition then
        print("TREX_FAIL " .. message .. " frame=" .. frame .. " phase=" .. phase
            .. " state=" .. word(0x28) .. " pc=" .. tostring(emu.getState()["cpu.pc"]))
        emu.stop(1)
    end
end

local function nextPhase(name)
    print("TREX_PHASE " .. name .. " frame=" .. frame)
    phase, age, pad = name, 0, {}
end

local function screenshot(name)
    local png = emu.takeScreenshot()
    print("PNGHEX_BEGIN " .. name)
    local hex = png:gsub(".", function(c) return string.format("%02x", string.byte(c)) end)
    for start = 1, #hex, 4000 do print("PNGHEX " .. hex:sub(start, start + 3999)) end
    print("PNGHEX_END")
end

emu.addEventCallback(function() emu.setInput(pad, 0) end, emu.eventType.inputPolled)
emu.addEventCallback(function()
    frame, age = frame + 1, age + 1
    if frame > 1500 then expect(false, "timeout") return end
    local state, jump = word(0x28), word(0x2c)
    if jump >= 0x8000 then jump = jump - 0x10000 end
    if phase == "boot" and frame == 30 then
        local ppu = emu.getState()
        expect(ppu["ppu.bgMode"] == 5, "not Mode 5")
        expect(not ppu["ppu.screenInterlace"], "interlace enabled")
        expect(state == 0, "not waiting for start")
        expect(ppu["ppu.layers[1].vscroll"] == 1023, "BG2 scroll latch misaligned")
        screenshot("ready")
        firstCounter = word(0x4c)
        pad = { b = true }
        nextPhase("jump")
        pad = { b = true }
    elseif phase == "jump" then
        if jump < maxJump then maxJump = jump end
        if age == 16 then screenshot("jump") end
        if age == 28 then
            expect(state == 1, "B did not start game")
            expect(maxJump <= -30 * 256, "full jump below 30 pixels")
            expect(maxJump >= -40 * 256, "jump escapes playfield")
            expect(word(0x4c) - firstCounter >= 26, "renderer is not sustaining 60 Hz")
            nextPhase("land")
        end
    elseif phase == "land" and age == 20 then
        expect(jump == 0, "rex did not land")
        expect(word(0x32) > 0, "score not increasing")
        pad = { start = true }
        nextPhase("pause")
        pad = { start = true }
    elseif phase == "pause" and age == 10 then
        expect(state == 3, "Start did not pause")
        frozen = word(0x3a)
        nextPhase("paused")
    elseif phase == "paused" and age == 20 then
        expect(word(0x3a) == frozen, "ground moves while paused")
        pad = { start = true }
        nextPhase("resume")
        pad = { start = true }
    elseif phase == "resume" and age == 8 then
        expect(state == 1, "Start did not resume")
        nextPhase("crash")
    elseif phase == "crash" and state == 2 then
        expect(word(0x34) >= word(0x32), "high score not retained")
        lastScore = word(0x34)
        nextPhase("crashed")
    elseif phase == "crashed" and age == 35 then
        screenshot("crashed")
        nextPhase("restart")
        pad = { a = true }
    elseif phase == "restart" and age == 10 then
        expect(state == 1, "A did not restart")
        expect(word(0x32) < lastScore, "restart did not reset score")
        expect(word(0x34) >= lastScore, "restart reset high score")
        nextPhase("short_jump")
    elseif phase == "short_jump" and age == 30 then
        expect(jump == 0, "short jump did not land")
        nextPhase("duck")
        pad = { down = true }
    elseif phase == "duck" and age == 10 then
        expect(word(0x30) == 1, "Down did not duck")
        screenshot("duck")
        setWord(0x3c, 160)
        setWord(0x3e, 8)
        setWord(0x40, 34)
        nextPhase("bird")
        pad = { down = true }
    elseif phase == "bird" then
        expect(state == 1, "ducking did not avoid the bird")
        if age == 25 then screenshot("bird") end
        if age == 50 then
            setWord(0x3c, 110)
            setWord(0x3e, 7)
            setWord(0x40, 45)
            nextPhase("clear_cactus")
            pad = { b = true }
        end
    elseif phase == "clear_cactus" then
        expect(state == 1, "full jump cannot clear a large cactus")
        if age == 12 then screenshot("cactus") end
        if age == 40 then
            expect(word(0x3c) >= 0x8000 or word(0x3c) < 24, "cactus not passed")
            nextPhase("edge_setup")
        end
    elseif phase == "edge_setup" and age == 5 then
        setWord(0x3c, 446)
        setWord(0x3e, 7)
        setWord(0x40, 45)
        nextPhase("right_edge")
    elseif phase == "right_edge" and age == 3 then
        screenshot("right_edge")
        setWord(0x3c, 0xfff8)
        nextPhase("left_edge")
    elseif phase == "left_edge" and age == 3 then
        screenshot("left_edge")
        nextPhase("negative_one")
        setWord(0x36, 0x0300)
        setWord(0x38, 0)
        setWord(0x3c, 2)
    elseif phase == "negative_one" then
        if age == 1 then
            expect(word(0x3c) == 0xffff, "test did not exercise obstacle X=-1")
        elseif age == 3 then
            screenshot("negative_one")
        elseif age == 26 then
            expect(word(0x3c) == 0x8000, "negative obstacle coordinate became inactive sentinel")
            nextPhase("done")
        end
    elseif phase == "done" and age == 4 then
        print("TREX_PASS")
        emu.stop(0)
    end
end, emu.eventType.endFrame)
