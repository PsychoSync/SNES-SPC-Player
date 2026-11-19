-- Full SPC uploads: native-reset records, FF6, and any included scheduler services.
local targets, metadata = {}, {}
local step, phase, age, frames = 1, "boot", 0, 0
local audible, bars, sample_checks = 0, 0, 0
local directory_checks = 0
local previous_bars, bar_changes
local fixed_level, fixed_checked, gain_checked
local gain_levels = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 0, 0, 16, 8, 16}
local gain_step, gain_shadows, gain_token
local gain_key_level
local automatic = false
local same_reload = false
local last_playing = 0xffff
local bootstrapChecks, unmutedBootstrap, maxUnmutedBootstrap = 0, 0, 0
local gainKernelChecks = 0
local function rd(a) return emu.read(a, emu.memType.snesWorkRam) end
local function word(a) return rd(a) + 256 * rd(a + 1) end
local function wr(a, v) emu.write(a, v % 256, emu.memType.snesWorkRam) end
local function ww(a, v) wr(a, v); wr(a + 1, math.floor(v / 256)) end
local function spc(a) return emu.read(a % 65536, emu.memType.spcRam) end
local function dsp(a) return emu.read(a, emu.memType.spcDspRegisters) end
local function output(port) return emu.getState()["spc.outputReg[" .. port .. "]"] end
local function status_text(column, count)
    local text = {}
    for c = column, column + count - 1 do
        local a = (c % 2 == 0 and 0xc000 or 0xc800) + 2 * 64 + math.floor(c / 2) * 2
        local tile = emu.read(a, emu.memType.snesVideoRam) +
            256 * emu.read(a + 1, emu.memType.snesVideoRam)
        text[#text + 1] = string.char(math.floor(tile % 1024 / 2))
    end
    return table.concat(text)
end
local function go(p) phase, age = p, 0 end
local function fail(message)
    if phase == "ff4_gain" then
        local state = emu.getState()
        for key, value in pairs(state) do
            if key:find("spc.") and (key:find("cpuRegs") or key:find("outputReg")) then
                print("GAIN_PORT_STATE " .. key .. "=" .. tostring(value))
            end
        end
    end
    print(string.format("RESET_FAIL %s phase=%s step=%d playing=%d native=%d error=%d pc=%s",
        message, phase, step, word(0x324), word(0x7d4), rd(0x302),
        tostring(emu.getState()["spc.pc"])))
    emu.stop(1)
end
local function collect()
    local count = word(0x326)
    local kart, fox, ff6 = false, false, false
    local ff4_count, gain_count = 0, 0
    for i = 0, count - 1 do
        local rec = 0x10000 + i * 512
        local native = emu.read(rec + 0x1bd, emu.memType.snesPrgRom)
        local hook = emu.read(rec + 7, emu.memType.snesPrgRom)
        if native == 0 and hook == 0 then fail("uncontrolled record"); return false end
        metadata[i] = {native = native, hook = hook, blocks = {}}
        kart, fox, ff6 = kart or native == 2, fox or native == 3, ff6 or native == 1
        if native == 4 or native == 5 then
            if hook ~= 7 then fail("FF4 requires gated live service flags"); return false end
            ff4_count = ff4_count + 1
            if native == 5 then gain_count = gain_count + 1 end
        end
        table.insert(targets, i)
    end
    if not ((kart and fox and ff6) or (gain_count > 0 and ff6)) then
        fail("expected native reset suite or gain service with FF6 reference"); return false
    end
    for i = count - 2, 0, -1 do table.insert(targets, i) end
    for _, i in ipairs({1, 0, 2, 0, 0, 0}) do
        if i < count then table.insert(targets, i) end
    end
    print("RESET_RECORDS " .. count .. " transitions=" .. #targets)
    print("FF4_SERVICE_RECORDS " .. ff4_count)
    print("FF4_GAIN_RECORDS " .. gain_count)
    return true
end
local function original(a)
    local page = math.floor(a / 1024)
    local blocks = metadata[targets[step]].blocks
    if blocks[page] ~= nil then
        return blocks[page] == 0 and 0 or blocks[page][a % 1024]
    end
    local entry = 0x10000 + targets[step] * 512 + 40 + page * 4
    local function rom(p) return emu.read(p, emu.memType.snesPrgRom) end
    local mode = rom(entry + 3)
    if mode == 0 then blocks[page] = 0; return 0 end
    local address = rom(entry) + 256 * rom(entry + 1) + 65536 * rom(entry + 2)
    if address >= 0xc00000 then address = address - 0xc00000 end
    local bytes = {}
    if mode == 1 then
        for j = 0, 1023 do bytes[j] = rom(address + j) end
    elseif mode == 2 then
        local length, cursor = 0, address
        while length < 1024 do
            local flags = rom(cursor)
            cursor = cursor + 1
            for bit = 0, 7 do
                if length >= 1024 then break end
                if flags & (1 << bit) ~= 0 then
                    bytes[length] = rom(cursor)
                    cursor, length = cursor + 1, length + 1
                else
                    local low, high = rom(cursor), rom(cursor + 1)
                    cursor = cursor + 2
                    local distance = low + (high >> 4) * 256 + 1
                    local count = (high & 15) + 3
                    if distance > length or length + count > 1024 then
                        fail("invalid LZSS reference"); return nil
                    end
                    for _ = 1, count do
                        bytes[length] = bytes[length - distance]
                        length = length + 1
                    end
                end
            end
        end
    else
        fail("test supports raw/LZSS ROM blocks only"); return nil
    end
    blocks[page] = bytes
    return bytes[a % 1024]
end
local function check_code()
    local native = metadata[targets[step]].native
    local spans = {[1] = {0x200, 0x19b6}, [2] = {0x800, 0x1fff}, [3] = {0x400, 0x2bfe},
                   [4] = {0x800, 0x19a8}, [5] = {0x800, 0x19a8}}
    local mutable = {}
    if native == 5 then
        local entry = original(0x13c3) + 256 * original(0x13c4)
        for a = entry, entry + 255 do
            if spc(a) ~= original(a) then
                fail(string.format("incoming gain kernel mismatch at %04X", a))
                return false
            end
        end
        gainKernelChecks = gainKernelChecks + 1
        for _, site in ipairs({0x0819, 0x081e, 0x0846, 0x084b, 0x087d, 0x0882, 0x10a6, 0x10ab}) do
            mutable[site + 1], mutable[site + 2] = true, true
        end
    end
    if spans[native] then
        for a = spans[native][1], spans[native][2] do
            if not mutable[a] and spc(a) ~= original(a) then
                fail(string.format("incoming code mismatch at %04X", a))
                return false
            end
        end
    end
    return true
end
local function check_samples()
    local native = metadata[targets[step]].native
    local directory = dsp(0x5d) * 256
    for v = 0, 7 do
        if dsp(v * 16 + 8) > 0 then
            local source = dsp(v * 16 + 4)
            if not (native == 3 and source == 0x20) then
                local entry = (directory + source * 4) % 65536
                if native == 4 or native == 5 then
                    for j = 0, 3 do
                        if spc(entry + j) ~= original((entry + j) % 65536) then
                            fail(string.format("incoming FF4 sample directory mismatch at %04X", entry + j))
                            return false
                        end
                    end
                    directory_checks = directory_checks + 1
                end
                local address = spc(entry) + 256 * spc(entry + 1)
                if address >= 0x3000 and address < 0xffb0 then
                    for j = 0, 17 do
                        if spc(address + j) ~= original(address + j) then
                            fail(string.format("incoming BRR mismatch voice=%d source=%d at %04X",
                                v, source, address + j))
                            return false
                        end
                    end
                    sample_checks = sample_checks + 1
                    return true
                end
            end
        end
    end
    return true
end
local function next_record()
    ww(0x380, 0)
    step = step + 1
    if step > #targets then
        print("FF4_DIRECTORY_CHECKS " .. directory_checks)
        print("BOOTSTRAP_CHECKS " .. bootstrapChecks .. " max_unmuted_frames=" .. maxUnmutedBootstrap)
        print("GAIN_KERNEL_CHECKS " .. gainKernelChecks)
        print("RESET_PASS")
        emu.stop(0)
        return
    end
    go("select")
end
emu.addEventCallback(function()
    emu.setInput({a = phase == "press" and age < 20,
                  left = (phase == "fixed" or phase == "ff4_key") and age < 10}, 0)
end, emu.eventType.inputPolled)
emu.addEventCallback(function()
    age, frames = age + 1, frames + 1
    -- Initial staging precedes spc_load; power-on DSP registers are not a restored snapshot.
    if step <= 2 and rd(0x303) == 1 and (phase == "wait" or phase == "automatic") then
        local pc = emu.getState()["spc.pc"]
        if pc < 0x200 or pc >= 0xff00 then
            bootstrapChecks = bootstrapChecks + 1
            local audible = (dsp(0x6c) & 0x40) == 0 and
                (dsp(0x0c) ~= 0 or dsp(0x1c) ~= 0 or dsp(0x2c) ~= 0 or dsp(0x3c) ~= 0)
            unmutedBootstrap = audible and unmutedBootstrap + 1 or 0
            maxUnmutedBootstrap = math.max(maxUnmutedBootstrap, unmutedBootstrap)
            if unmutedBootstrap >= 2 then
                print("BOOTSTRAP_DIAGNOSTIC loading=" .. rd(0x340) .. " transfer=" .. rd(0x303) ..
                    " flg=" .. dsp(0x6c) .. " dry=" .. dsp(0x0c) .. "/" .. dsp(0x1c) ..
                    " echo=" .. dsp(0x2c) .. "/" .. dsp(0x3c) .. " env0=" .. dsp(0x08))
                fail("DSP audible while snapshot bootstrap is stalled"); return
            end
        else
            unmutedBootstrap = 0
        end
    else
        unmutedBootstrap = 0
    end
    if word(0x324) ~= last_playing then
        last_playing = word(0x324)
        local expected = metadata[targets[step]] or {}
        print(string.format("RESET_STATE frame=%d phase=%s step=%d target=%s expected=%s/%s playing=%d native=%d clock=%d limit=%d",
            frames, phase, step, tostring(targets[step]), tostring(expected.native), tostring(expected.hook),
            last_playing, word(0x7d4), word(0x360), word(0x362)))
    end
    if frames > #targets * 1200 + 12000 or age > 1800 then fail("frame budget exceeded"); return end
    if phase == "boot" then
        if age % 30 == 0 then
            local s = emu.getState()
            if age > 40 and not s["ppu.forcedBlank"] and s["ppu.layers[0].chrAddress"] == 0 then
                if not collect() then return end
                go("select")
            end
        end
    elseif phase == "select" then
        ww(0x320, targets[step])
        if age > 30 then
            same_reload = word(0x324) == targets[step]
            if same_reload then ww(0x360, 0x1000) end
            go("press")
        end
    elseif phase == "press" then
        if age > 24 then go("wait") end
    elseif phase == "wait" or phase == "automatic" then
        if word(0x324) == targets[step] and word(0x7d4) == metadata[targets[step]].native and
            (metadata[targets[step]].hook == 0 or word(0x334) == 1) and
            (not same_reload or word(0x360) < 0x1000) and
            (rd(0x340) == 0 or rd(0x350) == 1) and rd(0x32f) == 0 then
            if rd(0x302) ~= 0 or rd(0x303) ~= 1 then fail("complete upload failed"); return end
            -- Hold short jingles while checking them; exercise auto-advance separately.
            ww(0x362, 0xff00)
            if (metadata[targets[step]].native == 4 or metadata[targets[step]].native == 5)
                and word(0x386) ~= 1 then
                fail("FF4 requires a confirmed live service even with an FFT timeline"); return
            end
            if not check_code() then return end
            audible, bars, sample_checks = 0, 0, 0
            previous_bars, bar_changes = nil, 0
            fixed_checked, gain_checked = false, false
            go(word(0x382) == 0 and "muted_load" or "observe")
        end
    elseif phase == "observe" then
        if age <= 30 or age % 30 == 0 then
            for v = 0, 7 do
                if dsp(v * 16 + 8) > 0 then audible = audible + 1; break end
            end
            for i = 0, 28 do if rd(0x700 + i) > 0 then bars = bars + 1; break end end
            local heights = {}
            for i = 0, 28 do heights[i + 1] = rd(0x700 + i) end
            local current_bars = table.concat(heights, ",")
            if previous_bars and current_bars ~= previous_bars then bar_changes = bar_changes + 1 end
            previous_bars = current_bars
            if not check_samples() then return end
        end
        if age >= 60 and word(0x78e) == 0 and ((audible > 0 and bars > 0 and bar_changes > 0 and sample_checks > 0)
            or age >= 900) then
            if audible == 0 or bars == 0 or bar_changes == 0 or sample_checks == 0 then
                fail(string.format("missing activity: voices=%d bars=%d changes=%d brr=%d level=%d dirty=%d fade=%d/%d mix=%d,%d,%d,%d",
                    audible, bars, bar_changes, sample_checks, word(0x382), word(0x38e),
                    word(0x78e), word(0x78a), dsp(0xc), dsp(0x1c), dsp(0x2c), dsp(0x3c))); return
            end
            local native = metadata[targets[step]].native
            if native == 1 and (dsp(0x0c) ~= rd(0x3ae) or dsp(0x1c) ~= rd(0x3b0)) then
                fail("FF6 gain was also applied to the DSP mixer"); return
            end
            if native >= 2 and native ~= 5 and not fixed_checked then
                if dsp(0x0c) ~= rd(0x3ae) or dsp(0x1c) ~= rd(0x3b0) then
                    fail("reset-only record inherited user gain"); return
                end
                fixed_level = word(0x382)
                ww(0x380, 2)
                go("fixed")
            elseif native == 1 and not gain_checked then
                ww(0x382, 8)
                ww(0x38e, 1)
                go("gain")
            elseif native == 5 and not gain_checked then
                if status_text(11, 12) == "FIXED VOLUME" then fail("gain UI is disabled"); return end
                gain_step, gain_shadows = 1, {}
                gain_token = output(2)
                ww(0x78e, 0)
                gain_key_level = word(0x382)
                ww(0x380, 2)
                go("ff4_key")
            else
                print(string.format("RESET_PLAY step=%d song=%d native=%d audible=%d bars=%d brr=%d changes=%d",
                    step, targets[step], native, audible, bars, sample_checks, bar_changes))
                if step == 1 and not automatic then
                    automatic = true
                    step = 2
                    ww(0x78e, 0)
                    ww(0x362, word(0x360) + 240)
                    ww(0x364, 0xffff)
                    go("automatic")
                else
                    if native == 5 then ww(0x382, 0); ww(0x38e, 1) end
                    next_record()
                end
            end
        end
    elseif phase == "fixed" then
        if age >= 45 then
            if status_text(11, 16) ~= "FIXED VOLUME    " then
                fail("fixed-volume status was not rendered"); return
            end
            if word(0x382) ~= fixed_level or rd(0x302) ~= 0 then
                fail("fixed-volume control accepted an unsupported command"); return
            end
            ww(0x380, 0)
            fixed_checked = true
            go("observe")
        end
    elseif phase == "gain" then
        if age >= 45 and word(0x38e) == 0 then
            if rd(0x302) ~= 0 or spc(0xa6) ~= math.floor(word(0x7d8) / 2) then
                fail(string.format("FF6 gain failed original=%d level=%d actual=%d",
                    word(0x7d8), word(0x382), spc(0xa6))); return
            end
            gain_checked = true
            go("observe")
        end
    elseif phase == "muted_load" and age >= 60 and word(0x38e) == 0 then
        local native = metadata[targets[step]].native
        if native == 5 then
            for _, reg in ipairs({0x0c, 0x1c, 0x2c, 0x3c}) do
                if dsp(reg) ~= 0 then fail("incoming gain snapshot was not muted"); return end
            end
        elseif native == 1 and spc(0xa6) ~= 0 then fail("muted skip lost FF6 gain"); return end
        print("RESET_MUTED_LOAD native=" .. native)
        ww(0x78e, 0); ww(0x382, 16); ww(0x38e, 1)
        go("observe")
    elseif phase == "ff4_key" and age >= 45 and word(0x38e) == 0 then
        if word(0x382) ~= gain_key_level - 1 then fail("FF4 gain keyboard control disabled"); return end
        gain_token = output(2)
        ww(0x380, 0)
        ww(0x382, gain_levels[gain_step]); ww(0x38e, 1)
        go("ff4_gain")
    elseif phase == "ff4_gain" and age >= 35 and word(0x38e) == 0 then
        local level = gain_levels[gain_step]
        if rd(0x302) ~= 0 then fail("gain command timeout"); return end
        local token = output(2)
        if token == gain_token then fail("gain acknowledgement was stale"); return end
        gain_token = token
        local regs, sites = {0x0c, 0x1c, 0x2c, 0x3c}, {0x0819, 0x081e, 0x087d, 0x0882}
        for i, reg in ipairs(regs) do
            local target = spc(sites[i] + 1) + 256 * spc(sites[i] + 2)
            if gain_step == 1 then
                if spc(target) ~= 0xc5 then fail("missing muted shadow writer"); return end
                gain_shadows[i] = spc(target + 1) + 256 * spc(target + 2)
            end
            if level == 16 and target ~= 0x10e9 then fail("full gain retained interception"); return end
            if level ~= 16 then
                local raw = spc(gain_shadows[i])
                local signed = raw < 128 and raw or raw - 256
                local expected = math.floor(math.abs(signed) * level / 16)
                if signed < 0 then expected = (-expected) % 256 end
                if dsp(reg) ~= expected then fail("signed MVOL/EVOL gain mismatch"); return end
            end
        end
        if level == 0 then
            for i = 0, 28 do
                if rd(0x700 + i) ~= 0 or rd(0x720 + i) ~= 0 then fail("muted spectrum"); return end
            end
        end
        print("FF4_GAIN_LEVEL " .. level .. " token=" .. token)
        gain_step = gain_step + 1
        if gain_step > #gain_levels then
            gain_checked = true
            go("observe")
        else
            ww(0x382, gain_levels[gain_step]); ww(0x38e, 1)
            go("ff4_gain")
        end
    end
end, emu.eventType.endFrame)
