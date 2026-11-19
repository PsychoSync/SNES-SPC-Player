-- Spectrum timeline check (Mesen headless). Prefer a long FFT timeline to exercise bank crossing.
-- Holds A to start the selected song, turns the bars on once it plays, then prints every 2nd frame: the
-- engine's entry index, the frame count since the song started, and the 29 left and right band
-- targets. A screenshot is printed as hex at the end. tests/mesen/check_spectrum_bars.py
-- compares the targets with the timeline stored in the ROM.

local SPECTRUM_ON = 0x0384
local PLAYING = 0x0324
local FRAME_CNT = 0x0368             -- VBL_CNT, not main-loop iterations
local TL_BASE = 0x07C0
local TL_LEN = 0x07C2
local TL_IDX = 0x07C4
local TGT_L = 0x0680
local TGT_R = 0x06C0
local PRESS_FRAMES = 30
local OBSERVE = 600
local SHOT_AFTER = 400

local frame = 0
local onFrame = nil
local pressedAt = nil
local readyAt = nil
local idleChecks = 0
local warped = false
local muteAt = nil
local zipChecked = false
local zipAt, savedPlaying = nil, nil
local readingsAfter = 0
local lastSample = nil

local function fail(message)
    print("TL_FAIL " .. message)
    emu.stop(1)
end

local function rd(addr)
    return emu.read(addr, emu.memType.snesWorkRam)
end

local function rd16(addr)
    return rd(addr) + rd(addr + 1) * 256
end

local function words(base)
    local out = {}
    for band = 0, 28 do
        out[#out + 1] = rd16(base + band * 2)
    end
    return table.concat(out, ",")
end

local function zero_bars()
    for band = 0, 28 do
        if rd(0x0700 + band) ~= 0 or rd(0x0720 + band) ~= 0 then return false end
    end
    return true
end

local function write16(address, value)
    emu.write(address, value & 255, emu.memType.snesWorkRam)
    emu.write(address + 1, (value >> 8) & 255, emu.memType.snesWorkRam)
end

local function screen_text(row, first, last)
    local text = {}
    for column = first, last do
        local address = (column % 2 == 0 and 0xC000 or 0xC800) + row * 64 + (column // 2) * 2
        local tile = emu.read(address, emu.memType.snesVideoRam)
            + 256 * emu.read(address + 1, emu.memType.snesVideoRam)
        text[#text + 1] = string.char(((tile & 1023) // 2) & 255)
    end
    return table.concat(text)
end

local function zip_label() return screen_text(2, 54, 59) end
local function player_ready() return screen_text(1, 2, 16) end

local function shot()
    local png = emu.takeScreenshot()
    print("TL_SHOT_BEGIN " .. #png)
    for offset = 1, #png, 256 do
        local hex = {}
        for index = offset, math.min(offset + 255, #png) do
            hex[#hex + 1] = string.format("%02x", string.byte(png, index))
        end
        print("TL_SHOT " .. table.concat(hex))
    end
    print("TL_SHOT_END")
end

emu.addEventCallback(function()
    local pad = {}
    if pressedAt ~= nil and frame < pressedAt + PRESS_FRAMES then pad = { a = true } end
    emu.setInput(pad, 0)
end, emu.eventType.inputPolled)

-- Bar-height stores happen after every target has been computed. End-frame
-- callbacks can interrupt the engine midway through clearing/writing targets.
emu.addMemoryCallback(function()
    if onFrame == nil or zipAt ~= nil or frame < readingsAfter or rd16(PLAYING) == 0xFFFF then return end
    local key = rd16(TL_IDX) .. ":" .. rd16(0x0782)
    if key == lastSample then return end
    lastSample = key
    print(string.format("TL frame=%d idx=%d playing=%d att=%d L=%s R=%s",
        (rd16(FRAME_CNT) - rd16(TL_BASE)) & 65535, rd16(TL_IDX), rd16(PLAYING), rd16(0x0782),
        words(TGT_L), words(TGT_R)))
end, emu.callbackType.write, 0x0700, 0x071C, emu.cpuType.snes)

emu.addEventCallback(function()
    frame = frame + 1
    if pressedAt == nil then
        -- Use the rendered player title, as in cubic_scene.lua.
        if frame % 30 == 0 then
        if player_ready() == "Snes SPC Player" then
            readyAt = readyAt or frame
            if frame - readyAt > 40 then
                if not zero_bars() then fail("bars were lit before playback"); return end
                idleChecks = idleChecks + 1
                print("TL_IDLE_PASS checks=" .. idleChecks)
                for song = 0, rd16(0x0326) - 1 do
                    local record = 0x10000 + song * 512
                    local count = emu.read(record + 0x1bb, emu.memType.snesPrgRom) +
                        256 * emu.read(record + 0x1bc, emu.memType.snesPrgRom)
                    if count > 2450 and emu.read(record + 0x1bf, emu.memType.snesPrgRom) == 1 then
                        write16(0x0320, song)
                        break
                    end
                end
                print("TL_SELECTED song=" .. rd16(0x0320))
                pressedAt = frame
            end
        else
            readyAt = nil
        end
        end
    end
    if onFrame == nil and pressedAt ~= nil and frame > pressedAt + PRESS_FRAMES
        and rd16(PLAYING) ~= 0xFFFF then
        emu.write(SPECTRUM_ON, 1, emu.memType.snesWorkRam)
        onFrame = frame
        print(string.format("TL_ON frame=%d playing=%d len=%d", frame, rd16(PLAYING), rd16(TL_LEN)))
    end
    if onFrame ~= nil then
        local since = frame - onFrame
        if since == 30 then
            write16(0x0364, (rd16(PLAYING) + 1) % rd16(0x0326))
        end
        if not zipChecked and zipAt == nil and rd(0x034F) == 1 and rd(0x0340) == 0
            and rd16(0x034D) ~= rd16(PLAYING) then
            savedPlaying, zipAt = rd16(PLAYING), frame
            write16(PLAYING, 0xFFFF)     -- prove completed-preload reporting does not depend on PLAYING
            write16(0x0388, 1)
        end
        if zipAt ~= nil then
            if frame - zipAt < 30 then return end
            local staged = rd16(0x034D)
            local codec = emu.read(0xC10000 + staged * 512 + 0x16E, emu.memType.snesMemory)
            local want = ({[0]="NONE  ", [1]="NONE  ", [2]="LZSS  ", [3]="EXOMIZ"})[codec]
            if zip_label() ~= want then
                fail("finished preload codec: want " .. tostring(want) .. " got " .. zip_label()); return
            end
            print("ZIP_PASS " .. want .. " staged=" .. staged .. " no_playing=true")
            write16(PLAYING, savedPlaying)
            write16(0x0388, 1)
            zipAt, zipChecked = nil, true
            readingsAfter = frame + 4
            return
        end
        if since >= 120 and not warped and rd16(TL_LEN) > 2450 and rd16(0x07E0) == 1 then
            write16(TL_BASE, (rd16(FRAME_CNT) - 2250 * 4) & 65535)
            warped = true
            readingsAfter = frame + 4
            print("TL_BANK_TEST index=2250")
        end
        if since == SHOT_AFTER then shot() end
        if since >= OBSERVE then
            if not zipChecked then fail("completed preload was not exercised"); return end
            if muteAt == nil and (rd16(0x07D4) == 1 or rd16(0x07D4) == 5
                or rd16(0x07D4) == 0 and rd16(0x0386) ~= 0) then
                write16(0x0382, 0)
                write16(0x038E, 1)
                muteAt = frame
            elseif muteAt == nil or frame - muteAt > 30 then
                if muteAt ~= nil and not zero_bars() then fail("mute left visible bars"); return end
                print("TL_DONE bank_test=" .. tostring(warped) .. " mute_test=" .. tostring(muteAt ~= nil))
                emu.stop(0)
            end
        end
    elseif frame > 3000 then
        local state = emu.getState()
        print("TL_DIAGNOSTIC title=" .. player_ready() .. " mode=" .. tostring(state["ppu.bgMode"])
            .. " ready=" .. tostring(readyAt) .. " pressed=" .. tostring(pressedAt)
            .. " playing=" .. rd16(PLAYING))
        print("TL_FAIL never started")
        emu.stop(1)
    end
end, emu.eventType.endFrame)
