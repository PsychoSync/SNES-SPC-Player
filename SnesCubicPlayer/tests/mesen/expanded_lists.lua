local phase, age, frames = "boot", 0, 0
local seen, lastLabel = {[17] = true}, 17
local collapsed, lastUp, textBlankWrites = {[27] = true}, 27, 0
local blank = true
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
    print("LISTS_FAIL " .. message .. " phase=" .. phase .. " age=" .. age ..
        " height=" .. word(0x7e2) .. " spectrum=" .. word(0x384) ..
        " top=" .. word(0x322) .. " pl_top=" .. word(0x3a8) ..
        " footer=" .. text(17, 15, 4) .. "/" .. text(17, 44, 5) ..
        " last=" .. text(15, 2, 3) .. "/" .. text(15, 32, 3))
    emu.stop(1)
end
emu.addEventCallback(function()
    emu.setInput({
        select = (phase == "expand" or phase == "collapse" or phase == "back" or
                  phase == "reverse_expand" or phase == "reverse_collapse" or
                  phase == "reexpand" or phase == "reverse_shrink" or
                  phase == "reverse_grow") and age < 4,
        x = phase == "scene" and age < 8,
        start = phase == "scene" and age < 8,
        down = phase == "songs" or phase == "playlist",
        right = phase == "focus" and age < 8
    }, 0)
end, emu.eventType.inputPolled)
emu.addMemoryCallback(function(_, value)
    blank = (value & 128) ~= 0
    if blank and (phase == "collapse" or phase:sub(1, 7) == "reverse" or phase == "reexpand") then
        textBlankWrites = textBlankWrites + 1
    end
end, emu.callbackType.write, 0x2100, 0x2100, emu.cpuType.snes)
emu.addEventCallback(function()
    age, frames = age + 1, frames + 1
    if frames > 4000 or age > 700 then fail("frame budget"); return end
    if phase == "boot" and frames % 30 == 0 and text(1, 2, 15) == "Snes SPC Player" then
        if word(0x326) ~= 15 then fail("needs the fifteen-song batch"); return end
        for i = 0, 63 do ww(0x580 + i * 2, i % 15) end
        ww(0x390, 64)
        ww(0x3b2, 3)
        go("prepare")
    elseif phase == "prepare" and age > 30 then go("expand")
    elseif phase == "expand" then
        for row = 17, 27 do
            if text(row, 15, 4) == "LEFT" and text(row, 44, 5) == "RIGHT" then
                if row ~= lastLabel and row ~= lastLabel + 1 then
                    fail("footer jumped instead of sliding"); return
                end
                if row ~= lastLabel then
                    print("LISTS_STEP labels_row=" .. row .. " visible_rows=" .. (row - 7))
                end
                seen[row], lastLabel = true, row
            end
        end
        if lastLabel == 27 and word(0x7e2) == 20 then
            for row = 17, 27 do if not seen[row] then fail("missing animation step"); return end end
            if text(26, 11, 1) ~= string.char(196) or
                tonumber(text(20, 2, 3)) ~= 15 or tonumber(text(25, 32, 3)) ~= 20 then
                fail("expanded divider or additional entries missing"); return
            end
            print("LISTS_EXPANDED_PASS rows=20 animation_steps=10")
            go("expanded_check")
        end
    elseif phase == "expanded_check" and age > 6 then
        print("LISTS_SHOT_EXPANDED " .. emu.takeScreenshot():gsub(".", function(c)
            return string.format("%02x", string.byte(c))
        end))
        go("songs")
    elseif phase == "songs" and word(0x320) == 14 then go("songs_check")
    elseif phase == "songs_check" and age > 8 then
        if word(0x322) ~= 0 or tonumber(text(20, 2, 3)) ~= 15 then
            fail("song navigation still uses a ten-row viewport"); return
        end
        go("focus")
    elseif phase == "focus" and age > 16 and word(0x380) == 1 then go("playlist")
    elseif phase == "playlist" and word(0x3a6) == 63 then go("playlist_check")
    elseif phase == "playlist_check" and age > 8 then
        if word(0x3a8) ~= 44 or tonumber(text(25, 32, 3)) ~= 64 then
            fail("playlist scroll or high-slot number is wrong"); return
        end
        print("LISTS_NAVIGATION_PASS songs=15 playlist_slot=64 viewport=20")
        go("collapse")
    elseif phase == "collapse" then
        if age > 8 and word(0x7a6) ~= 0 then fail("Select entered Mode 7 instead of toggling"); return end
        if word(0x7e2) > 10 and word(0x384) ~= 0 then fail("bars covered contracting lists"); return end
        for row = 17, 27 do
            if text(row, 15, 4) == "LEFT" and text(row, 44, 5) == "RIGHT" then
                if row ~= lastUp and row ~= lastUp - 1 then fail("footer jumped upward"); return end
                collapsed[row], lastUp = true, row
            end
        end
        if age > 25 and lastUp == 17 and word(0x384) == 1 then
            for row = 17, 27 do if not collapsed[row] then fail("missing reverse step"); return end end
            if word(0x322) ~= 5 or word(0x3a8) ~= 54 or
                tonumber(text(15, 2, 3)) ~= 15 or tonumber(text(15, 32, 3)) ~= 64 then
                fail("contraction lost cursor visibility"); return
            end
            for c = 1, 63, 2 do
                if text(27, c, 1) ~= " " then fail("reverse left stale BG2 footer"); return end
            end
            print("LISTS_COLLAPSE_PASS animation_steps=10 bars_restored=true cursors=preserved")
            go("reverse_expand")
        end
    elseif phase == "reverse_expand" and age == 8 then
        if word(0x7e2) <= 10 or word(0x7e2) >= 20 then fail("partial expansion not exercised"); return end
        go("reverse_collapse")
    elseif phase == "reverse_collapse" and age > 30 and word(0x384) == 1 then
        if word(0x7e2) ~= 10 or word(0x7a6) ~= 0 then fail("mid-expansion reversal failed"); return end
        go("reexpand")
    elseif phase == "reexpand" and age > 45 and word(0x7e2) == 20 then go("reverse_shrink")
    elseif phase == "reverse_shrink" and age == 8 then
        if word(0x7e2) <= 10 or word(0x7e2) >= 20 then fail("partial contraction not exercised"); return end
        go("reverse_grow")
    elseif phase == "reverse_grow" and age > 45 and word(0x7e2) == 20 then
        if word(0x7a6) ~= 1 or word(0x384) ~= 0 or textBlankWrites ~= 0 then
            fail("reverse toggle blanked or lost expanded view"); return
        end
        print("LISTS_REVERSE_PASS both_directions=true mid_animation=true forced_blank=0")
        go("scene")
    elseif phase == "scene" and age > 80 and word(0x7a6) == 2 then go("back")
    elseif phase == "back" and age > 20 and word(0x7a6) == 0 and not blank and word(0x384) == 1 then
        if word(0x7e2) ~= 10 or word(0x384) ~= 1 or
            word(0x322) ~= 5 or word(0x3a8) ~= 54 or
            text(17, 15, 4) ~= "LEFT" or text(17, 44, 5) ~= "RIGHT" or
            tonumber(text(15, 2, 3)) ~= 15 or tonumber(text(15, 32, 3)) ~= 64 then
            fail("compact layout or cursor visibility was not restored"); return
        end
        if rd(0x354) ~= 0 or word(0x7b4) ~= 0 then fail("Mode 7 chord leaked X/Start"); return end
        if text(3, 54, 7) ~= "X+START" then fail("graphics shortcut hint is stale"); return end
        for c = 1, 63, 2 do
            if text(27, c, 1) ~= " " then fail("expanded footer left BG2 artifacts"); return end
        end
        print("LISTS_PASS expanded=20 compact=10 cursors=preserved footer=restored")
        emu.stop(0)
    end
end, emu.eventType.endFrame)
