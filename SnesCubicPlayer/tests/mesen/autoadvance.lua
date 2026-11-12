-- Auto-advance test for the experimental player: playlist shuffle and volume fades.
-- Adds five songs to the playlist, turns shuffle on and plays. Each song is cut to
-- 10 seconds so the advances come quickly. Checks that every playlist song plays
-- once in a random order (not in list order) and that the master volume fades in
-- at the start of each song and fades out before its end. Exit code 0 means pass.

local ROOT = 0
local PLAYING, PLAY_LIMIT, FADE_MODE = 0x0324, 0x0362, 0x078E
local SONG_LEN = 600                 -- frames: 10 seconds
local ADVANCES = 5

local function rd(address)
    return emu.read(address, emu.memType.snesWorkRam)
end

local function rd16(address)
    return rd(address) + 256 * rd(address + 1)
end

local function wr16(address, value)
    emu.write(address, value % 256, emu.memType.snesWorkRam)
    emu.write(address + 1, value // 256, emu.memType.snesWorkRam)
end

local function mvolL()
    return emu.read(0x0C, emu.memType.spcDspRegisters)
end

local function fail(message)
    print("AUTO_FAIL " .. message)
    emu.stop(1)
end

-- Input plan: Y on songs 0..4 (Down between them), X (shuffle), A (play song 4).
local plan = {{ gap = 700 }}
for index = 0, 4 do
    plan[#plan + 1] = { pad = { y = true }, hold = 8, gap = 14 }
    if index < 4 then plan[#plan + 1] = { pad = { down = true }, hold = 8, gap = 14 } end
end
plan[#plan + 1] = { pad = { x = true }, hold = 8, gap = 14 }
plan[#plan + 1] = { pad = { a = true }, hold = 8, gap = 14 }

local phase = "plan"
local index = 1
local pad = {}
local curPad = {}
local holdLeft, gapLeft = 0, 0
local frame = 0
local lastPlaying = 0xFFFF
local commitFrame = nil
local seq = {}
local volStart, volSteady, volEnd

local function startStep(step)
    curPad = step.pad or {}
    holdLeft = step.hold or 0
    gapLeft = step.gap or 0
end

startStep(plan[1])

emu.addEventCallback(function()
    emu.setInput(pad, 0)
end, emu.eventType.inputPolled)

emu.addEventCallback(function()
    frame = frame + 1
    if phase == "plan" then
        if holdLeft > 0 then
            pad = curPad
            holdLeft = holdLeft - 1
        elseif gapLeft > 0 then
            pad = {}
            gapLeft = gapLeft - 1
        else
            index = index + 1
            if plan[index] == nil then
                phase = "watch"
                pad = {}
            else
                startStep(plan[index])
            end
        end
        return
    end

    local playing = rd16(PLAYING)
    if playing ~= lastPlaying then
        lastPlaying = playing
        if playing ~= 0xFFFF then
            seq[#seq + 1] = playing
            commitFrame = frame
            wr16(PLAY_LIMIT, SONG_LEN)
            volStart, volSteady, volEnd = nil, nil, nil
        end
    end
    if commitFrame ~= nil then
        local age = frame - commitFrame
        if age == 2 then volStart = mvolL() end
        if age == 150 then
            volSteady = mvolL()
            if rd16(FADE_MODE) ~= 0 then fail("fade-in still running after 2.5 seconds") end
        end
        if age == 200 or age == 430 or age == 500 or age == SONG_LEN - 10 then
            print(string.format("AUTO_DBG age=%d mode=%d lvl=%d step=%d playt=%d mvol=%d", age, rd16(FADE_MODE), rd16(0x078A), rd16(0x078C), rd16(0x0360), mvolL()))
        end
        if age == SONG_LEN - 10 then volEnd = mvolL() end
    end
    if volEnd ~= nil and #seq == ADVANCES + 1 then
        print("AUTO_SEQ " .. table.concat(seq, ","))
        if volStart == nil or volSteady == nil or volEnd == nil then
            fail("volume was not sampled")
        end
        if not (volStart < volSteady) then fail("song did not fade in") end
        if not (volEnd * 5 < volSteady) then fail("song did not fade out before its end") end
        local seen = {}
        for k = 1, ADVANCES do
            if seen[seq[k]] then fail("song " .. seq[k] .. " played twice in the playlist") end
            seen[seq[k]] = true
        end
        local ascending = true
        for k = 2, ADVANCES - 1 do
            if seq[k] > seq[k + 1] then ascending = false end
        end
        if ascending then fail("shuffle played the playlist in list order") end
        print("AUTO_PASS")
        emu.stop(0)
    end
    if #seq > ADVANCES + 1 then
        fail("song count ran past the test")
    end
end, emu.eventType.endFrame)
