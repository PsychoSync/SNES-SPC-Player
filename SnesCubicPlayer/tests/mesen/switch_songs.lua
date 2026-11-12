-- Track-switch test for SnesCubicPlayer (Mesen headless).
-- Plays song 0, then for each next song: move the cursor down, press A,
-- wait for PLAYING to reach the target, and check the transfer and the voices.
-- Exit code 0 means pass.

local SWITCHES = 3
local MAX_WAIT = 1500
local OBSERVE = 180
local MAX_PRESS_TRIES = 5

local phase = "boot"
local phaseFrame = 0
local target = 0
local pressTries = 0
local delivered = false
local fails = 0
local active = 0
local samples = 0
local onsets = 0
local lastAudible = false
local stopped = false

local function rd(addr)
    return emu.read(addr, emu.memType.snesWorkRam)
end

local function rd16(addr)
    return rd(addr) + rd(addr + 1) * 256
end

local function report(msg)
    print(msg)
    fails = fails + 1
end

local function finish()
    if stopped then return end
    stopped = true
    if fails == 0 then print("CUBIC_PASS") end
    emu.stop(fails)
end

local function advance(nextPhase)
    phase = nextPhase
    phaseFrame = 0
    delivered = false
    active = 0
    samples = 0
    onsets = 0
    lastAudible = false
end

emu.addEventCallback(function()
    local pad = {}
    if phase == "press_a_boot" then
        -- Held past the ~5 frame pad sampling lag, or the 65816 never sees it.
        if phaseFrame < 30 then pad = { a = true } end
    elseif phase == "press_a" then
        if phaseFrame < 8 then pad = { a = true } end
    elseif phase == "press_down" then
        if phaseFrame < 8 then pad = { down = true } end
    end
    emu.setInput(pad, 0)
end, emu.eventType.inputPolled)

emu.addEventCallback(function()
    phaseFrame = phaseFrame + 1

    if phase == "boot" then
        local state = emu.getState()
        if phaseFrame > 40 and not state["ppu.forcedBlank"]
            and state["ppu.layers[0].chrAddress"] == 0 then
            advance("press_a_boot")
        elseif phaseFrame > MAX_WAIT then
            report("CUBIC_FAIL player did not finish booting")
            finish()
        end

    elseif phase == "press_a_boot" then
        if phaseFrame > 32 then advance("wait_play") end

    elseif phase == "wait_play" then
        if rd16(0x0324) == target then
            advance("await_audio")
        elseif phaseFrame > MAX_WAIT then
            report("CUBIC_FAIL song " .. target .. " never started")
            finish()
        end

    elseif phase == "press_down" then
        -- The loop can take several frames while a song is staged, so $0329 may never
        -- show the press; the cursor having moved proves it was seen.
        if rd(0x0329) & 0x04 ~= 0 or rd16(0x0320) >= target then delivered = true end
        if phaseFrame > 8 then
            if delivered then
                pressTries = 0
                advance("pre_a")
            else
                pressTries = pressTries + 1
                print(string.format("CUBIC_RETRY Down not delivered to 65816 (try %d)", pressTries))
                if pressTries >= MAX_PRESS_TRIES then
                    report("CUBIC_FAIL Down press never reached the 65816")
                    finish()
                else
                    advance("press_down")
                end
            end
        end

    elseif phase == "pre_a" then
        if phaseFrame > 30 then advance("press_a") end

    elseif phase == "press_a" then
        -- Mesen's testRunner sometimes drops a press before the 65816 samples it.
        -- Retry only when $0328 never showed A, so a dropped press is not a firmware failure.
        if rd(0x0328) & 0x80 ~= 0 or rd(0x032F) ~= 0 or rd(0x0340) ~= 0 then delivered = true end
        if phaseFrame > 8 then
            if delivered then
                advance("wait_switch")
            else
                pressTries = pressTries + 1
                print(string.format("CUBIC_RETRY A not delivered to 65816 (try %d)", pressTries))
                if pressTries >= MAX_PRESS_TRIES then
                    report("CUBIC_FAIL A press never reached the 65816")
                    finish()
                else
                    advance("pre_a")
                end
            end
        end

    elseif phase == "wait_switch" then
        if rd16(0x0324) == target then
            advance("await_audio")
        elseif phaseFrame > MAX_WAIT then
            report(string.format(
                "CUBIC_FAIL switch to song %d never completed: playing=%d cursor=%d play_idx=%d start_req=%d timeout=%d xferok=%d hook=%d",
                target, rd16(0x0324), rd16(0x0320), rd16(0x0332), rd(0x032F), rd(0x0302), rd(0x0303), rd16(0x0334)))
            finish()
        end

    elseif phase == "await_audio" then
        -- The song's lead-in can be silent, so observe only once a voice sounds.
        local st = emu.getState()
        local audible = false
        for v = 0, 7 do
            local env = st["spc.dsp.voices[" .. v .. "].envVolume"]
            if env and env ~= 0 then
                audible = true
                break
            end
        end
        if audible then
            advance("observe")
        elseif phaseFrame > MAX_WAIT then
            report("CUBIC_FAIL song " .. target .. " never produced audio")
            finish()
        end

    elseif phase == "observe" then
        local st = emu.getState()
        samples = samples + 1
        local audibleNow = false
        for v = 0, 7 do
            local env = st["spc.dsp.voices[" .. v .. "].envVolume"]
            if env and env ~= 0 then
                audibleNow = true
                break
            end
        end
        if audibleNow then
            active = active + 1
            if not lastAudible then onsets = onsets + 1 end
        end
        lastAudible = audibleNow
        if phaseFrame >= OBSERVE then
            local playing = rd16(0x0324)
            local cursor = rd16(0x0320)
            local timeout = rd(0x0302)
            local xferok = rd(0x0303)
            local hookLive = rd16(0x0334)
            print(string.format(
                "CUBIC_STATE target=%d playing=%d cursor=%d timeout=%d xferok=%d hook=%d onsets=%d audible=%d/%d",
                target, playing, cursor, timeout, xferok, hookLive, onsets, active, samples))
            if playing ~= target then report("CUBIC_FAIL playing != " .. target) end
            if cursor ~= target then report("CUBIC_FAIL cursor != " .. target) end
            if timeout ~= 0 or xferok ~= 1 then report("CUBIC_FAIL transfer error") end
            if hookLive ~= 1 then report("CUBIC_FAIL hook not live") end
            if onsets < 2 and active * 2 < samples then report("CUBIC_FAIL no note activity") end
            if target >= SWITCHES or fails > 0 then
                finish()
            else
                target = target + 1
                pressTries = 0
                advance("press_down")
            end
        end
    end
end, emu.eventType.endFrame)
