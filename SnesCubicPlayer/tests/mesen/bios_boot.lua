-- Run against an experimental OCP ROM with at least one SPC.
local phase = "auto"
local frame = 0
local failed = false
local memoryValues = {}
local checkStates = { {}, {}, {} }
local sawPost = false

local function fail(message)
    if not failed then print("BIOS_FAIL " .. message) end
    failed = true
    emu.stop(1)
end

local function mode()
    return emu.getState()["ppu.bgMode"]
end

local function playerReady()
    local state = emu.getState()
    return state["ppu.bgMode"] == 5
        and state["ppu.layers[0].chrAddress"] == 0
        and not state["ppu.forcedBlank"]
end

local function rd16(address)
    return emu.read(address, emu.memType.snesWorkRam)
        + 256 * emu.read(address + 1, emu.memType.snesWorkRam)
end

local function png32(png, pos)
    local a, b, c, d = string.byte(png, pos, pos + 3)
    return ((a * 256 + b) * 256 + c) * 256 + d
end

local function tile(row, col)
    local address = 0x6000 + row * 128 + col * 2
    return emu.read(address, emu.memType.snesVideoRam)
        + 256 * emu.read(address + 1, emu.memType.snesVideoRam)
end

local function count(values)
    local n = 0
    for _ in pairs(values) do n = n + 1 end
    return n
end

local function signature(row)
    local values = {}
    for col = 0, 31 do values[#values + 1] = tostring(tile(row, col)) end
    return table.concat(values, ",")
end

emu.addEventCallback(function()
    local pad = {}
    if phase == "skip" and frame >= 20 and frame < 180 then
        pad = { a = true }
    elseif phase == "play" and frame < 30 then
        pad = { a = true }
    end
    emu.setInput(pad, 0)
end, emu.eventType.inputPolled)

emu.addEventCallback(function()
    frame = frame + 1
    if phase == "auto" then
        if mode() == 5 and emu.getState()["ppu.layers[0].chrAddress"] == 0x2000
            and not emu.getState()["ppu.forcedBlank"] then
            sawPost = true
            memoryValues[tile(4, 8) .. "," .. tile(4, 9)] = true
            for index = 1, 3 do
                local row = index + 5
                if tile(row, 0) ~= tile(5, 0) then
                    if index > 1 and count(checkStates[index - 1]) ~= 12 then
                        return fail("checks did not finish in sequence")
                    end
                    checkStates[index][signature(row)] = true
                end
            end
        end
        if frame == 30 then
            if mode() ~= 5 then return fail("POST is not in mode 5") end
            if emu.getState()["ppu.screenInterlace"] then
                return fail("POST unexpectedly uses interlace")
            end
            local png = emu.takeScreenshot()
            -- Mesen doubles the scanlines in a non-interlaced hi-res capture.
            if png32(png, 17) ~= 512 or png32(png, 21) ~= 448 then
                return fail("unexpected POST screenshot dimensions")
            end
        elseif frame == 120 and mode() ~= 5 then
            return fail("POST ended too early")
        elseif frame == 90 then
            local state = emu.getState()
            if state["ppu.layers[0].chrAddress"] ~= 0x2000
                or state["ppu.mainScreenLayers"] ~= 3 then
                return fail("BIOS artwork layer is not enabled")
            end
            local priority = emu.read(0x6001, emu.memType.snesVideoRam)
            if (priority & 0x20) == 0 then
                return fail("BIOS text does not have foreground priority")
            end
        elseif frame >= 520 and (playerReady() or frame == 900) then
            if not playerReady() then return fail("POST did not return to the player") end
            if not sawPost or count(memoryValues) ~= 129 then
                return fail("memory did not count through all 129 values from 0 to 128")
            end
            for index = 1, 3 do
                if count(checkStates[index]) ~= 12 then
                    return fail("check " .. index .. " did not populate ten dots and OK")
                end
            end
            phase = "skip"
            frame = 0
            emu.reset()
        end
    elseif phase == "skip" then
        if frame == 15 and mode() ~= 5 then
            return fail("POST did not return after reset")
        elseif frame == 330 then
            if not playerReady() then return fail("A did not skip POST") end
            if rd16(0x0324) ~= 0xFFFF then
                return fail("held skip button started a song")
            end
        elseif frame == 380 then
            if rd16(0x0324) ~= 0xFFFF then
                return fail("skip button started a song after release")
            end
            phase = "play"
            frame = 0
        end
    elseif phase == "play" then
        if rd16(0x0324) == 0 then
            print("BIOS_PASS")
            emu.stop(0)
        elseif frame > 1500 then
            return fail("player did not start a song after POST")
        end
    end
end, emu.eventType.endFrame)
