local frame, phase, age, pad = 0, "boot", 0, {}
local maxJump, firstCounter, frozen, best, oldSong = 0, 0, 0, 0, 0
local contracted, previousHeight, upper, snapshots = {}, 20, {}, {}
local blankWrites, playingBefore = 0, 0
local patternsChecked = false
local audibleFrames, nativeAudible, nativeTimer = 0, 0, 0
local function voicesActive()
    for v = 0, 7 do
        if emu.read(v * 16 + 8, emu.memType.spcDspRegisters) > 0 then return true end
    end
    return false
end
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) | (rd(a + 1) << 8) end
local function ww(a, v)
    emu.write(a, v & 255, emu.memType.snesWorkRam)
    emu.write(a + 1, (v >> 8) & 255, emu.memType.snesWorkRam)
end
local function game(a) return word(0x1c00 + a) end
local function gw(a, v) ww(0x1c00 + a, v) end
local function expect(ok, message)
    if not ok then
        print("RUNNER_FAIL " .. message .. " phase=" .. phase .. " age=" .. age ..
            " panel=" .. word(0x7e6) .. " game=" .. game(0x28) ..
            " height=" .. word(0x7e2))
        emu.stop(1)
        error(message)
    end
end
local function go(name, input)
    print("RUNNER_PHASE " .. name .. " frame=" .. frame)
    phase, age, pad = name, 0, input or {}
end
local function text(row, col, count)
    local s = {}
    for c = col, col + count - 1 do
        local a = (c % 2 == 0 and 0xc000 or 0xc800) + row * 64 + (c // 2) * 2
        local t = emu.read(a, emu.memType.snesVideoRam) |
            (emu.read(a + 1, emu.memType.snesVideoRam) << 8)
        s[#s + 1] = string.char(((t & 1023) // 2) & 255)
    end
    return table.concat(s)
end
local function shot(name)
    print("RUNNER_SHOT " .. name .. " " .. emu.takeScreenshot():gsub(".", function(c)
        return string.format("%02x", string.byte(c))
    end))
end
local function checkPatterns()
    for t = 0, 559 do
        local base = t < 504 and (0xa000 + t * 16) or (0x4000 + (t - 504) * 32)
        for y = 0, 7 do
            expect(emu.read(base + y * 2, emu.memType.snesVideoRam) ==
                rd(0x16000 + t * 8 + y), "game plane-0 DMA differs from WRAM t=" ..
                t .. " y=" .. y .. " vram=" ..
                emu.read(base + y * 2, emu.memType.snesVideoRam) ..
                " wram=" .. rd(0x16000 + t * 8 + y))
            expect(emu.read(base + y * 2 + 1, emu.memType.snesVideoRam) == 0,
                "game plane 1 was not cleared")
        end
        if t >= 504 then
            for b = 16, 31 do
                expect(emu.read(base + b, emu.memType.snesVideoRam) == 0,
                    "game planes 2/3 were not cleared")
            end
        end
    end
end
emu.addEventCallback(function() emu.setInput(pad, 0) end, emu.eventType.inputPolled)
emu.addMemoryCallback(function(_, v)
    if phase ~= "boot" and (v & 128) ~= 0 then blankWrites = blankWrites + 1 end
end, emu.callbackType.write, 0x2100, 0x2100, emu.cpuType.snes)
emu.addMemoryCallback(function(_, v)
    if v == 0x80 and phase == "enter" and word(0x7e6) == 2 and not patternsChecked then
        checkPatterns()
        patternsChecked = true
    end
end, emu.callbackType.write, 0x2115, 0x2115, emu.cpuType.snes)
emu.addEventCallback(function()
    frame, age = frame + 1, age + 1
    expect(frame < 12000 and age < 2500, "timeout")
    local state, jump = game(0x28), game(0x2c)
    if phase == "music_play" and voicesActive() then audibleFrames = audibleFrames + 1 end
    if phase == "native_paused" and voicesActive() then nativeAudible = nativeAudible + 1 end
    if jump >= 0x8000 then jump = jump - 0x10000 end
    if phase == "boot" and frame % 30 == 0 and text(1, 2, 15) == "Snes SPC Player" then
        expect(word(0x326) == 15, "needs fifteen-song fixture")
        for a = 0, 16 * 64 - 1 do
            upper[a] = emu.read(0xc000 + a, emu.memType.snesVideoRam)
            upper[2048 + a] = emu.read(0xc800 + a, emu.memType.snesVideoRam)
        end
        shot("before")
        go("enter", {x = true, select = true})
    elseif phase == "enter" then
        if age == 8 then pad = {} end
        if word(0x7e6) == 2 and age > 30 then
            expect(rd(0x354) == 0 and word(0x7a6) == 0, "chord changed shuffle/view")
            for a = 0, 16 * 64 - 1 do
                expect(upper[a] == emu.read(0xc000 + a, emu.memType.snesVideoRam) and
                    upper[2048 + a] == emu.read(0xc800 + a, emu.memType.snesVideoRam),
                    "upper player changed on entry")
            end
            expect(patternsChecked, "no complete framebuffer DMA observed")
            expect(text(17, 15, 4) ~= "LEFT", "footer labels remain")
            shot("ready")
            firstCounter = game(0x4c)
            go("jump", {b = true})
        end
    elseif phase == "jump" then
        maxJump = math.min(maxJump, jump)
        if age == 16 then shot("jump") end
        if age == 28 then
            expect(state == 1 and maxJump <= -30 * 256 and maxJump >= -40 * 256,
                "held jump physics differ")
            expect(game(0x4c) - firstCounter >= 26, "idle game is below 60 Hz updates=" ..
                (game(0x4c) - firstCounter))
            go("land")
        end
    elseif phase == "land" and age == 20 then
        expect(jump == 0 and game(0x32) > 0, "landing or score failed")
        go("pause", {start = true})
    elseif phase == "pause" and age == 10 then
        expect(state == 3 and word(0x7b4) == 0, "Start reached the music player")
        frozen = game(0x3a)
        go("paused", {x = true, y = true, left = true, right = true})
    elseif phase == "paused" and age == 20 then
        expect(game(0x3a) == frozen, "game pause did not freeze ground")
        expect(rd(0x354) == 0 and word(0x390) == 0 and word(0x380) == 0 and
            word(0x320) == 0, "game inputs mutated player state")
        go("resume", {start = true})
    elseif phase == "resume" and age == 8 then
        expect(state == 1, "Start did not resume")
        go("crash")
    elseif phase == "crash" and state == 2 then
        best = game(0x34)
        expect(best >= game(0x32) and best > 0, "best score missing")
        go("crashed")
    elseif phase == "crashed" and age == 35 then
        shot("crashed")
        go("restart", {a = true})
    elseif phase == "restart" and age == 10 then
        expect(state == 1 and game(0x32) < best and game(0x34) >= best,
            "restart or retained best failed")
        go("short_jump")
    elseif phase == "short_jump" and age == 30 then
        expect(jump == 0, "short jump did not land")
        go("duck", {down = true})
    elseif phase == "duck" and age == 10 then
        expect(game(0x30) == 1, "Down did not duck")
        shot("duck")
        gw(0x3c, 160); gw(0x3e, 8); gw(0x40, 34)
        go("bird", {down = true})
    elseif phase == "bird" then
        expect(state == 1, "ducking failed to avoid bird")
        if age == 25 then shot("bird") end
        if age == 50 then
            gw(0x3c, 110); gw(0x3e, 7); gw(0x40, 45)
            go("cactus", {b = true})
        end
    elseif phase == "cactus" then
        expect(state == 1, "jump failed to clear large cactus")
        if age == 12 then shot("cactus") end
        if age == 40 then go("edge_setup") end
    elseif phase == "edge_setup" and age == 5 then
        gw(0x3c, 446); gw(0x3e, 7); gw(0x40, 45)
        go("right_edge")
    elseif phase == "right_edge" and age == 3 then
        shot("right_edge")
        gw(0x3c, 0xfff8)
        go("left_edge")
    elseif phase == "left_edge" and age == 3 then
        shot("left_edge")
        gw(0x36, 0x300); gw(0x38, 0); gw(0x3c, 2)
        go("negative_one")
    elseif phase == "negative_one" then
        if age == 1 then expect(game(0x3c) == 0xffff, "X=-1 was not exercised") end
        if age == 3 then shot("negative_one") end
        if age == 26 then
            expect(game(0x3c) == 0x8000, "negative obstacle never retired")
            expect(blankWrites == 0, "game entry/gameplay forced blank")
            print("RUNNER_GAMEPLAY_PASS jump=true duck=true collision=true pause=true restart=true edges=true")
            go("exit", {select = true})
        end
    elseif phase == "exit" then
        if age == 8 then pad = {} end
        if age > 25 and word(0x7e6) == 0 then
            expect(word(0x384) == 1 and word(0x7a6) == 0 and word(0x7e2) == 10,
                "spectrum view did not return")
            expect(text(17, 15, 4) == "LEFT" and text(17, 44, 5) == "RIGHT",
                "compact footer not restored")
            for i = 0, 4095 do
                expect(emu.read(0x4000 + i, emu.memType.snesVideoRam) ==
                    emu.read(0x3e0000 + i, emu.memType.snesPrgRom), "bar patterns not restored")
            end
            go("expand", {select = true})
        end
    elseif phase == "expand" then
        if age == 8 then pad = {} end
        if age > 60 and word(0x7e2) == 20 then
            go("contract", {x = true, select = true})
        end
    elseif phase == "contract" then
        if age == 8 then pad = {} end
        local height = word(0x7e2)
        expect(height <= previousHeight and height >= previousHeight - 1, "divider jumped upward")
        previousHeight, contracted[height] = height, true
        if age > 4 and word(0x7e6) ~= 2 then
            expect(text(7 + height, 15, 4) ~= "LEFT", "contraction retained footer labels")
        end
        if age > 60 and word(0x7e6) == 2 then
            for h = 10, 20 do expect(contracted[h], "missing contraction step") end
            expect(game(0x34) >= best and state == 0, "reentry lost session best")
            shot("expanded_entry")
            go("exit_expanded", {select = true})
        end
    elseif phase == "exit_expanded" then
        if age == 8 then pad = {} end
        if age > 80 and word(0x7e6) == 0 and word(0x7e2) == 20 then
            expect(word(0x7a6) == 1 and word(0x384) == 0 and text(27, 15, 4) == "LEFT",
                "expanded view not restored")
            print("RUNNER_LAYOUT_PASS compact=true expanded=true contraction_steps=10 restoration=true")
            go("scene", {x = true, start = true})
        end
    elseif phase == "scene" and age > 80 and word(0x7a6) == 2 then
        go("scene_chord", {x = true, select = true})
    elseif phase == "scene_chord" and age == 20 then
        expect(word(0x7e6) == 0 and word(0x7a6) == 2, "hidden game launched from Mode 7")
        go("scene_release")
    elseif phase == "scene_release" and age == 10 then go("back", {select = true})
    elseif phase == "back" then
        if age == 8 then pad = {} end
        if age > 120 and word(0x7a6) == 0 and word(0x384) == 1 then
            go("partial_expand", {select = true})
        end
    elseif phase == "partial_expand" and age == 10 then
        expect(word(0x7e2) > 10 and word(0x7e2) < 20, "partial expansion not exercised")
        go("partial_chord", {x = true, select = true})
    elseif phase == "partial_chord" then
        if age == 8 then pad = {} end
        if age > 50 and word(0x7e6) == 2 then
            expect(word(0x7e2) == 10 and rd(0x354) == 0, "partial expansion entry failed")
            go("partial_exit", {select = true})
        end
    elseif phase == "partial_exit" then
        if age == 8 then pad = {} end
        if age > 80 and word(0x7e6) == 0 and word(0x7e2) == 20 then
            print("RUNNER_PARTIAL_ENTRY_PASS chord_held_select=true restoration=true")
            go("shrinking", {select = true})
        end
    elseif phase == "shrinking" and age == 8 then
        expect(word(0x7a6) == 0 and word(0x7e2) > 15 and word(0x7e2) < 20,
            "partial contraction not exercised")
        go("shrinking_chord", {x = true, select = true})
    elseif phase == "shrinking_chord" and age >= 3 and word(0x7e6) == 1 then
        expect(word(0x7e2) >= 13, "runner missed in-progress contraction")
        expect(tonumber(text(18, 2, 3)) == 13, "runner entry erased still-visible list rows")
        go("cancel_release")
    elseif phase == "cancel_release" and age == 4 then go("cancel_shrinking", {select = true})
    elseif phase == "cancel_shrinking" then
        if age == 8 then pad = {} end
        if word(0x7e6) == 0 and word(0x7e2) > 10 then
            expect(word(0x384) == 0, "cancel enabled spectrum before lists contracted")
        end
        if age > 50 and word(0x7e6) == 0 and word(0x7e2) == 10 then
            expect(word(0x7a6) == 0 and word(0x384) == 1 and
                text(17, 15, 4) == "LEFT", "cancel lost reverse animation target")
            print("RUNNER_REVERSE_CANCEL_PASS list_rows_preserved=true spectrum_delayed=true")
            go("play", {a = true})
        end
    elseif phase == "play" and age == 8 then go("loading")
    elseif phase == "loading" and word(0x324) == 0 and rd(0x340) == 0 and word(0x78e) == 0 then
        ww(0x362, 60000)
        oldSong, playingBefore, blankWrites = word(0x324), word(0x3aa), 0
        for a = 0, 255 do snapshots[a] = rd(0x2000 + a) end
        go("music_enter", {x = true, select = true})
    elseif phase == "music_enter" then
        if age == 8 then pad = {} end
        if age > 40 and word(0x7e6) == 2 then
            for a = 0, 255 do expect(snapshots[a] == rd(0x2000 + a), "runner damaged SPC header") end
            go("music_play", {b = true})
        end
    elseif phase == "music_play" and age == 90 then
        expect(word(0x324) == oldSong and word(0x3aa) > playingBefore and word(0x7b4) == 0,
            "music did not continue")
        expect(audibleFrames > 45, "music voices stopped during gameplay")
        go("skip_r", {r = true})
    elseif phase == "skip_r" then
        if age == 8 then pad = {} end
        if word(0x324) == 1 and rd(0x340) == 0 and word(0x78e) == 0 then
            expect(word(0x7e6) == 2 and word(0x7a6) < 2, "R closed the game")
            go("skip_l", {l = true})
        end
    elseif phase == "skip_l" then
        if age == 8 then pad = {} end
        if word(0x324) == 2 and rd(0x340) == 0 and word(0x78e) == 0 then
            expect(word(0x7e6) == 2 and blankWrites == 0, "L closed or blanked the game")
            ww(0x362, 60000); ww(0x364, 8)
            go("auto_prefetch")
        end
    elseif phase == "auto_prefetch" and rd(0x34f) == 1 and word(0x34d) == 8 then
        ww(0x360, 60000 - word(0x790))
        go("auto_native")
    elseif phase == "auto_native" and word(0x324) == 8 and rd(0x340) == 0 and word(0x78e) == 0 then
        expect(word(0x7e6) == 2 and word(0x7d4) == 1, "automatic FF6 switch lost the game")
        gw(0x28, 1); gw(0x3c, 0x8000); gw(0x42, 1000)
        go("native_pause", {x = true, start = true})
    elseif phase == "native_pause" and age == 12 then
        expect(state == 3 and word(0x7b2) == 0 and word(0x7b4) == 0 and word(0x7a6) < 2,
            "game X+Start escaped or paused the native FF6 music")
        frozen, nativeTimer = game(0x3a), word(0x360)
        go("native_paused")
    elseif phase == "native_paused" and age == 70 then
        expect(game(0x3a) == frozen and word(0x360) > nativeTimer and nativeAudible > 35,
            "game pause froze or silenced native music")
        go("native_resume", {start = true})
    elseif phase == "native_resume" and age == 12 then
        expect(state == 1 and word(0x7b2) == 0 and blankWrites == 0,
            "game resume changed musical pause or blanked")
        print("RUNNER_AUDIO_PASS voices_active=true staged_header_intact=true skip_r=true skip_l=true auto_ff6=true game_only_pause=true no_forced_blank=true")
        print("RUNNER_PASS")
        emu.stop(0)
    end
end, emu.eventType.endFrame)
