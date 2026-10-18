.cpu "65816"
.enc "none"
.as
.xs

LOWRES = LOWRES_PLACEHOLDER

PHASE = $0010
TICK = $0012
FRAME = $0013
STATE = $0014
LINE = $0015
READY = $0016
NEEDBUILD = $0017
PAUSE = $0019
D = $001a
RIBLO = $001c
SHIFT = $0022
PTR = $0024
PTR2 = $0028
DIR = $002c
AUTO = $002d
JOYPREV = $002e
JOYNEW = $0030
CMODE = $0032
BWPH = $0033
PALDIRTY = $0034
CURSOR = $0035
LSTART = $0036
PLAYTRK = $0037
PSTATE = $0038
CMD = $0039
NEEDUI = $003a
UIREADY = $003b
EVENTS = $003c
TMP = $003e
UISRC = $0040
ROWN = $0042
IDX = $0044
TARGET = $0046
CNT = $0048
TMPC = $004a
BLINK = $004b
BANKSEL = $0050
VMODE = $004c
VSEL = $004d
VMASK = $004e
VDIRTY = $004f
VPDIRTY = $0072
VCUR = $0077        ; cursor row (0..15) for the voice page
BLINKROW = $0051
TP = $0052
TBLBANK = $0054
LOADED = $0055
BANKBASE = $0056
TRKCOUNT = $0057
PLAYBANK = $0058
PLAYHERE = $0059
FSEC = $005a
SECS = $005b
MINS = $005c
PLM = $005d
PLS = $005e
TENS = $005f
ONES = $0060
SCEND = $0061
ADVB = $0063
FXON = $0064
SWAPREQ = $0065
WALLBANK = $0066
WINDIRTY = $0067
WK = $0069
WTRK = $006a
WSRC = $006b
WDST = $006d
WTMP = $006f
WSRCBANK = $0071
M7ON = $0073
M7REQ = $0074
M7SRC = $0075
M7SWI = $0078
M7SCRY = $0079
M7TREQ = $007b
M7MODE = $007c
M7ANG = $007d
M7SCL = $007e
M7SGN = $007f
M7RES = $0080
M7MAT = $0082
M7FLY = $008a  ; 1 = flying (tree hidden, NOW FLYING, Y toggles)
M7HIDE = $008b ; 1 = tree hidden, sky and clouds shown (B toggles)
WALLSEL = $008c
WALLREQ = $008d
UIBUF = $0600
LINEBUF = $0400
MAPADR0 = MAPADR0_PLACEHOLDER
.include "../build/m7.inc"
PAUSE_FRAMES = 45
; Mode 7 tree state (see tree.s). TBP is a 3-byte long pointer into bank $FF.
TBP = $00c0
OAMBUF = $0a00
OAMHI = $0c00
TRNX = $0c40
TRNY = $0c41
TRNA = $0c42
TRNI = $0c43
TRW = $0c44
TMOV_N = $0c45
TMOV_CUR = $0c46
TMOV_TOP = $0c47
TMOV_DIR = $0c48
TRN = $0c49
TRSS = $0c4a
TRDIRTY = $0c4b
TRFOC = $0c4c
GCUR = $0c4d
GTOP = $0c4e
SCUR = $0c4f
STOP = $0c50
SN = $0c51
SF = $0c52
TRPJ = $0c53
TRPG = $0c54
TRG = $0c55
TRCX = $0c56
TRCN = $0c57
TRCTOP = $0c58
TRCBASE = $0c59
TRCSONG = $0c5a
TRCROWS = $0c5b
TRCR = $0c5c
TRCJ = $0c5d
TRCF = $0c5e
TRCC = $0c5f
TGTBANK = $0c60
; Title scroll: frame timer, row index, scratch, and a loop position per song record (see tr_scroll_tick in tree.s).
TRSCT = $0c63
TRSCI = $0c62
TRSCW = $0c65
TRSPOS = $0d00
; Sky clouds: 4 x-positions (drift). Flying scroll step per frame (16-bit, signed).
CLDBASE = $0c67
M7FSTEP = $0c6b
MAPON = $0c6f
SKYX = $0c6d
SKYY = $0c6e
.if LOWRES
WINDOW_ROWS = 15
TRKARR = $0740
UI_ROW_BYTES = 52
UI_SELECTED_ROW = UIBUF+$00d0
UI_OLD_ROW = UIBUF+$0104
LINEBUF_SIZE = 208
.else
WINDOW_ROWS = 14
TRKARR = $06e0
UI_ROW_BYTES = 22
UI_SELECTED_ROW = UIBUF+$006e
UI_OLD_ROW = UIBUF+$00a4
LINEBUF_SIZE = 416
.endif
BG1_TILES = BG1_BANK_PLACEHOLDER*$10000
DEDICATED_VRAM = DEDICATED_VRAM_PLACEHOLDER
LISTROW0 = LISTROW0_PLACEHOLDER
STATEROW = STATEROW_PLACEHOLDER
BG1_TILES_SIZE = SIZE_PLACEHOLDER

* = $008000
reset:
    sei
    clc
    xce
    rep #$38
    .al
    .xl
    ldx #$1fff
    txs
    lda #$0000
    tcd
    sep #$20
    .as

    ; Force blank while the PPU is configured.
    lda #$80
    sta $2100
    stz $4200
    stz $420b
    stz $420c
    stz M7ON
    stz M7REQ
    stz M7TREQ
    stz M7MODE
    stz WALLSEL
    stz WALLREQ

    ; Clear all 64 KiB of VRAM.
    lda #$80
    sta $2115
    rep #$10
    .xl
    ldx #$0000
    stx $2116
    ldx #$8000
clear_vram:
    stz $2118
    stz $2119
    dex
    bne clear_vram

    ; BG1 chars $0000, BG2 chars $4000, BG1 map $6000, BG2 map $6800 (word addresses).
    lda #$62
    sta $2107
    lda #$6a
.if LOWRES
    sta $2109
    lda #$00
    sta $210b
    lda #$04
    sta $210c
.else
    sta $2108
    lda #$40
    sta $210b
.endif

    ; Palette: 64 colors starting at CGRAM 0.
    stz $2121
    ldx #palette
    ldy #palette_end-palette
    lda #$00
    jsr dma_to_cgram

    ; Bank 1 is the first bank loaded; PLAYBANK is $ff because nothing is playing yet.
    ; load_bank DMAs the wallpaper, which needs FXON clear.
    stz FXON
    lda #$ff
    sta PLAYBANK
    lda #$00
    jsr load_bank

    ; Mode 5: BG1 is 4bpp, BG2 is 2bpp, both with 512-pixel-wide hi-res columns.
.if LOWRES
    ; Mode 1 with BG3 on top: BG1 is the tunnel, BG3 the 2bpp text drawn over it.
    lda #$09
    sta $2105
    stz $2133
    lda #$05
    sta $212c
    sta $212d
.else
    lda #$05
    sta $2105
    ; Screen interlace: 448 visible lines from two alternating fields.
    lda #$01
    sta $2133
    ; Both screens carry BG1 and BG2; the main and sub screens supply the
    ; even and odd pixel columns in the hi-res modes.
    lda #$03
    sta $212c
    sta $212d
.endif
    ; The panel rectangle (window 1) is a color-math window: inside it, BG1 and the backdrop
    ; are averaged with a light fixed color, so the tunnel shows through a pale panel.
    ; BG2 holds only the dark text and is left out of the math so it stays solid.
    lda #$a0
    sta $2125
    stz $212b
    stz $2123
    stz $212e
    stz $212f
    lda #$10
    sta $2130
    lda #$61
    sta $2131
    lda #$38
    sta $2132
    lda #$5c
    sta $2132
    lda #$9f
    sta $2132

    ; HDMA channel 1 feeds WH0-WH3 ($2126-$2129) with one entry per scanline.
    lda #$04
    sta $4310
    lda #$26
    sta $4311
    ldx #<>window
    stx $4312
    lda #`window
    sta $4314
    lda #$02
    sta $420c

    stz $210d
    stz $210d
    stz $210e
    stz $210e
    stz $210f
    stz $210f
    stz $2110
    stz $2110
    stz $2111
    stz $2111
    stz $2112
    stz $2112

    stz PHASE
    stz TICK
    stz FRAME
    stz STATE
    stz READY
    stz NEEDBUILD
    lda #$ff
    sta LINE
    lda #$01
    sta DIR
    sta AUTO
    lda #$01
    sta CMODE
    stz FXON
    stz SWAPREQ
    stz BWPH
    stz PALDIRTY
    stz CURSOR
    stz LSTART
    lda #$04
    sta PSTATE
    stz NEEDUI
    stz UIREADY
    stz CMD
    stz BANKSEL
    stz VMODE
    stz VSEL
    stz VMASK
    stz VDIRTY
.if LOWRES
    stz VPDIRTY
.endif
    stz BLINK
    stz BLINKROW
    lda #$01
    sta WINDIRTY
    lda #$00
    sta PLAYBACK_PAUSED
    sta PLAYING_HOOK_SUPPORTED
    sta CURRENT_HOOK_SUPPORTED
    lda #$ff
    sta PLAYTRK
    lda #$01
    sta NEEDUI
    ldx #$0000
init_trk:
    sta TRKARR,x
    inx
    cpx #$0020
    bne init_trk
    rep #$20
    .al
    stz JOYPREV
    stz JOYNEW
    stz EVENTS
    stz TARGET
    stz IDX
    stz ROWN
    sep #$20
    .as
    lda #PAUSE_FRAMES
    sta PAUSE

    lda #$81
    sta $4200
    lda #$0f
    sta $2100

main_loop:
    lda M7REQ
    beq no_m7_req
    stz M7REQ
    jsr do_m7_toggle
no_m7_req:
    lda M7TREQ
    beq no_m7t
    stz M7TREQ
    jsr do_m7_transform
no_m7t:
    lda WALLREQ
    beq no_wall_req
    stz WALLREQ
    jsr do_wall_cycle
no_wall_req:
    wai
    lda MAPON
    beq no_map_frame
    jsr map_frame
no_map_frame:
    lda M7MODE
    beq m7_ev
    stz EVENTS
    stz EVENTS+1
    jsr m7_tr_step
    jmp main_loop
m7_ev:
    jsr handle_events
    jsr check_expiry
    lda M7ON
    beq m7_idle
    stz SWAPREQ
    jsr m7_fly_step
    jsr tr_scroll_tick
    lda M7FLY
    ora M7HIDE
    beq m7_tree_build
    jsr sky_build_oam
    bra m7_tree_clean
m7_tree_build:
    lda TRDIRTY
    beq m7_tree_clean
    stz TRDIRTY
    jsr tr_build_oam
m7_tree_clean:
    lda CMD
    beq main_loop
    jsr do_command
    jmp main_loop
m7_idle:
    lda SWAPREQ
    beq no_swap
    stz SWAPREQ
    jsr do_fx_swap
no_swap:
    lda CMD
    beq no_cmd
    jsr do_command
no_cmd:
    lda VDIRTY
    beq no_vdirty
    lda PSTATE
    cmp #$01
    bne no_vdirty
    stz VDIRTY
    jsr do_mute
no_vdirty:
    lda VMODE
    bne blink_allowed
    lda PSTATE
    cmp #$04
    beq blink_allowed
    lda CURSOR
    cmp PLAYHERE
    beq no_blink
blink_allowed:
    lda FRAME
    and #$10
    cmp BLINK
    beq no_blink
    sta BLINK
    lda #$01
    sta NEEDUI
    lda VMODE
    beq no_blink
    lda #$01
    sta VPDIRTY
no_blink:
    lda NEEDUI
    beq no_ui
    stz NEEDUI
    jsr build_ui
no_ui:
    lda NEEDBUILD
    bne need_build
    jmp main_loop
need_build:
    stz NEEDBUILD
    jsr build_buffer
    lda #$01
    sta READY
    jmp main_loop

; Buttons collected by the NMI since the last visit: L/R skip, Start play/pause,
; Y/B move the list cursor, A switches the cursor track on or off.
handle_events:
    .as
    rep #$20
    .al
    lda EVENTS
    sta TMP
    stz EVENTS
    sep #$20
    .as
    lda TMP
    ora TMP+1
    bne ev_any
    rts
ev_any:
    lda MAPON
    beq ev_not_map
    jmp map_events
ev_not_map:
    lda M7ON
    beq ev_not_m7
    jmp tree_events
ev_not_m7:
    ; X + Select enters or leaves the voice box.
    lda TMP+1
    and #$20
    beq ev_no_select
    lda JOYPREV
    and #$40
    beq ev_no_select
.if LOWRES
    lda VMODE
    eor #$01
    sta VMODE
    lda #$01
    sta NEEDUI
    sta WINDIRTY
    sta VPDIRTY
    rts
.else
    lda VMODE
    eor #$01
    sta VMODE
    lda #$01
    sta NEEDUI
    rts
.endif
ev_no_select:
    lda VMODE
    beq ev_main
.if LOWRES
    jmp voice_events_lo
.else
    jmp voice_events
.endif
ev_main:
    lda TMP+1
    and #$10
    beq ev_no_start
    lda CURSOR
    cmp PLAYHERE
    bne ev_play
    lda PSTATE
    cmp #$01
    beq ev_pause
    cmp #$02
    bne ev_play
ev_pause:
    lda #$04
    sta CMD
    bra ev_no_start
ev_play:
    lda #$01
    sta CMD
ev_no_start:
    lda TMP
    and #$20
    beq ev_no_l
    lda #$03
    sta CMD
ev_no_l:
    lda TMP
    and #$10
    beq ev_no_r
    lda #$02
    sta CMD
ev_no_r:
    ; Y moves the bank cursor; A applies it. Empty banks are skipped by apply_bank.
    lda TMP+1
    and #$40
    beq ev_no_y
    lda BANKSEL
    inc a
    cmp #$03
    bcc ev_bank_store
    lda #$00
ev_bank_store:
    sta BANKSEL
    bra ev_normal_ui
ev_no_y:
    lda TMP+1
    and #$08
    beq ev_no_up
    lda TRKCOUNT
    beq ev_normal_ui
    lda CURSOR
    bne ev_up_dec
    lda TRKCOUNT
ev_up_dec:
    dec a
    sta CURSOR
    bra ev_normal_ui
ev_no_up:
    lda TMP+1
    and #$04
    beq ev_no_down
    lda TRKCOUNT
    beq ev_normal_ui
    lda CURSOR
    inc a
    cmp TRKCOUNT
    bcc ev_down_store
    lda #$00
ev_down_store:
    sta CURSOR
ev_no_down:
    lda TMP
    and #$80
    beq ev_normal_ui
    jsr apply_bank
ev_normal_ui:
    jsr fix_lstart
    lda #$01
    sta NEEDUI
    rts

; A applies the BANK cursor. Applying the loaded bank just returns the cursor to the top.
; Switching banks reloads that bank's BG2 graphics and list state, but playback continues.
; Wallpaper (default) and effect tiles/maps are DMA'd into the same BG1 VRAM.
; Callers must be in forced blank or during reset.
show_wallpaper_vram:
    .as
    .xl
    ldx #$0000
    stx $2116
    ldx #$0000
    ldy #WALL_TILES_SIZE
    lda WALLBANK
    jsr dma_to_vram_bank
    ldx #$6000
    stx $2116
    ldx #WALL_MAP_OFFSET
    ldy #$1000
    lda WALLBANK
    jsr dma_to_vram_bank
    ; Palette 2 (CGRAM 32-47) and the backdrop (CGRAM 0) come from the same wallpaper bank.
    lda #$20
    sta $2121
    ldx #WALL_PAL_OFFSET
    ldy #32
    lda WALLBANK
    jsr dma_to_cgram
    stz $2121
    ldx #WALL_BACKDROP_OFFSET
    ldy #2
    lda WALLBANK
    jsr dma_to_cgram
    rts

show_tunnel_vram:
    .as
    .xl
    ldx #$0000
    stx $2116
    ldx #<>BG1_TILES
    ldy #BG1_TILES_SIZE
    lda #`BG1_TILES
    jsr dma_to_vram_bank
    ldx #$6000
    stx $2116
    ldx #bg1_map
    ldy #bg1_map_end-bg1_map
    jsr dma_to_vram
    rts

; Toggles the effects screen (X+Left). Runs in the main loop under forced blank.
do_fx_swap:
    rep #$10
    .xl
    lda FXON
    eor #$01
    sta FXON
    stz $4200
    lda #$80
    sta $2100
    lda FXON
    beq fx_hide
    jsr show_tunnel_vram
    stz CMODE
    stz TICK
    lda #$01
    sta PALDIRTY
    stz $2121
    stz $2122
    stz $2122
    bra fx_done
fx_hide:
    jsr show_wallpaper_vram
    lda #$01
    sta CMODE
    stz PALDIRTY
fx_done:
    lda #$0f
    sta $2100
    lda #$81
    sta $4200
    rts

; Cycles the built-in wallpaper (X+Y) on the track list. Runs in the main loop under forced blank.
do_wall_cycle:
    sep #$20
    .as
    rep #$10
    .xl
    lda VMODE
    bne dwc_done
    lda FXON
    bne dwc_done
    lda M7ON
    bne dwc_done
    lda M7MODE
    bne dwc_done
    lda WALLSEL
    inc a
    cmp #WALL_CHOICES
    bcc dwc_store
    lda #$00
dwc_store:
    sta WALLSEL
    lda #WALL_FIRST_BANK
    clc
    adc WALLSEL
    sta WALLBANK
    stz $4200
    lda #$80
    sta $2100
    jsr show_wallpaper_vram
    lda #$0f
    sta $2100
    lda #$81
    sta $4200
dwc_done:
    rts

; Toggles the Mode 7 visualizer (X+Right). Runs in the main loop under forced blank.
do_m7_toggle:
    rep #$10
    .xl
    lda M7ON
    eor #$01
    sta M7ON
    stz $4200
    lda #$80
    sta $2100
    lda M7ON
    beq m7_off
    jsr m7_enter
    bra m7_toggle_done
m7_off:
    jsr m7_leave
m7_toggle_done:
    lda #$0f
    sta $2100
    lda #$81
    sta $4200
    rts

m7_enter:
    .as
    .xl
    stz MAPON
    ldx #$0000
    stx $2116
    ldx #$0000
    ldy #$8000
    lda #M7_BANK
    jsr dma_to_vram_bank
    stz $2121
    ldx #M7_PAL
    ldy #512
    lda #M7_BANK
    jsr dma_to_cgram
    ldx #M7_CYC
    stx M7SRC
    lda #$07
    sta $2105
    stz $2133
    lda #$01
    sta $212c
    stz $212d
    stz $2130
    stz $2131
    stz $211a
    stz $210d
    stz $210d
    stz $210e
    stz $210e
    stz M7SCRY
    stz M7SCRY+1
    stz M7SWI
    stz M7MODE
    stz M7FLY
    stz M7HIDE
    lda #$01
    sta M7FSTEP
    stz M7FSTEP+1
    lda #$83
    sta $211f
    stz $211f
    lda #$38
    sta $2120
    lda #$1f
    sta $2120
    lda #$02
    sta $4320
    lda #$1b
    sta $4321
    ldx #M7_TA
    stx $4322
    lda #M7_BANK
    sta $4324
    lda #$02
    sta $4330
    lda #$1c
    sta $4331
    ldx #M7_ZERO
    stx $4332
    lda #M7_BANK
    sta $4334
    lda #$02
    sta $4340
    lda #$1d
    sta $4341
    ldx #M7_ZERO
    stx $4342
    lda #M7_BANK
    sta $4344
    lda #$02
    sta $4350
    lda #$1e
    sta $4351
    ldx #M7_TD
    stx $4352
    lda #M7_BANK
    sta $4354
    ; Font (OBJ, name base $C000) and the sky/floor split table (channel 1, $212C).
    lda #$03
    sta $2101
    ldx #$6000
    stx $2116
    ldx #M7_FONT
    ldy #M7_FONT_BYTES
    lda #M7_BANK
    jsr dma_to_vram_bank
    ; Cloud tiles follow the font (tile 95 = word $6000 + 95*16).
    ldx #$65f0
    stx $2116
    ldx #M7_CLOUD
    ldy #M7_CLOUD_BYTES
    lda #M7_BANK
    jsr dma_to_vram_bank
    lda #$00
    sta $4310
    lda #$2c
    sta $4311
    ldx #M7_SKY
    stx $4312
    lda #M7_BANK
    sta $4314
    lda #$3e
    sta $420c
    jsr tr_init
    rts

m7_leave:
    .as
    .xl
    stz MAPON
    stz M7MODE
    stz M7FLY
    stz M7HIDE
    lda #$00
    sta ST_PERSP
    stz $2101
    stz $420c
    stz $210f
    stz $210f
    ; Channel 1 (window table) was idle during Mode 7; reset its table pointer before re-enabling mid-frame.
    lda #$04
    sta $4310
    lda #$26
    sta $4311
    ldx #<>window
    stx $4312
    lda #`window
    sta $4314
    lda #$02
    sta $420c
    stz $210d
    stz $210d
    stz $210e
    stz $210e
.if LOWRES
    lda #$09
    sta $2105
    stz $2133
    lda #$05
    sta $212c
    sta $212d
.else
    lda #$05
    sta $2105
    lda #$01
    sta $2133
    lda #$03
    sta $212c
    sta $212d
.endif
.if LOWRES
    stz $2108
    stz $210b
.else
    lda #$6a
    sta $2108
    lda #$40
    sta $210b
.endif
    lda #$10
    sta $2130
    lda #$61
    sta $2131
    stz $2121
    ldx #palette
    ldy #palette_end-palette
    lda #$00
    jsr dma_to_cgram
    ldx TP
    phx
    lda BANKSEL
    jsr load_bank
    plx
    stx TP
    lda #$01
    sta NEEDUI
    sta NEEDBUILD
    sta WINDIRTY
    sta VPDIRTY
    sta PALDIRTY
    rts

; Sway (horizontal, from a sine table) and roll (vertical, accumulating) scroll, once per frame.
m7_vis_scroll:
    .as
    .xl
    rep #$30
    .al
    .xl
    lda M7SWI
    and #$00ff
    asl a
    tax
    lda m7_sway,x
    sep #$20
    .as
    sta $210d
    xba
    sta $210d
    rep #$20
    .al
    lda M7SCRY
    clc
    adc M7FSTEP
    and #$03ff
    sta M7SCRY
    sep #$20
    .as
    sta $210e
    xba
    sta $210e
    inc M7SWI
    rts

; Runs in the NMI while the visualizer is up: sway/roll, or the transform matrix, plus the colour cycle every four frames.
m7_nmi_frame:
    .as
    .xl
    jsr tr_oam_dma
    lda MAPON
    beq m7_nmi_mode
    jmp map_nmi
m7_nmi_mode:
    lda M7MODE
    beq m7_nmi_vis
    jsr m7_tr_nmi
    bra m7_nmi_cycle
m7_nmi_vis:
    jsr m7_vis_scroll
m7_nmi_cycle:
    lda MAPON
    bne m7_nmi_done
    lda FRAME
    and #$03
    bne m7_nmi_done
    lda #$01
    sta $2121
    ldx M7SRC
    ldy #28
    lda #M7_BANK
    jsr dma_to_cgram
    rep #$20
    .al
    lda M7SRC
    clc
    adc #28
    cmp #M7_CYC_END
    bcc m7_src_ok
    lda #M7_CYC
m7_src_ok:
    sta M7SRC
    sep #$20
    .as
m7_nmi_done:
    rts

; Transform mode (X+Start). Enter/leave run from the main loop; the matrix is written from the NMI.
; X+Start cycles main -> water visualizer -> transform -> main.
do_m7_transform:
    .as
    .xl
    stz M7FLY
    stz M7HIDE
    lda M7ON
    bne dmt_on
    lda VMODE
    bne dmt_skip
    lda FXON
    bne dmt_skip
    jmp do_m7_toggle
dmt_on:
    lda M7MODE
    bne dmt_to_map
    lda MAPON
    bne dmt_to_main
    jsr m7_tr_enter
    rts
dmt_to_map:
    jsr m7_tr_leave
    jsr map_enter
    rts
dmt_to_main:
    jmp do_m7_toggle
dmt_skip:
    rts

m7_tr_enter:
    .as
    .xl
    stz $420c
    lda #$11
    sta $212c
    lda #$80
    sta $211f
    stz $211f
    lda #$70
    sta $2120
    stz $2120
    stz $210d
    stz $210d
    stz $210e
    stz $210e
    stz M7SCRY
    stz M7SCRY+1
    stz M7ANG
    lda #64
    sta M7SCL
    lda #$01
    sta M7MODE
    rts

m7_tr_leave:
    .as
    .xl
    stz M7MODE
    lda #$3e
    sta $420c
    lda #$83
    sta $211f
    stz $211f
    lda #$38
    sta $2120
    lda #$1f
    sta $2120
    rts

; Main loop, transform mode: L/R rotate (2 per frame), Up zooms in, Down zooms out.
m7_tr_step:
    .as
    .xl
    lda JOYPREV
    and #$20
    beq m7_tr_noleft
    lda M7ANG
    sec
    sbc #2
    sta M7ANG
m7_tr_noleft:
    lda JOYPREV
    and #$10
    beq m7_tr_noright
    lda M7ANG
    clc
    adc #2
    sta M7ANG
m7_tr_noright:
    lda JOYPREV+1
    and #$08
    beq m7_tr_noup
    lda M7SCL
    cmp #17
    bcc m7_tr_noup
    dec M7SCL
m7_tr_noup:
    lda JOYPREV+1
    and #$04
    beq m7_tr_nodown
    lda M7SCL
    cmp #200
    bcs m7_tr_nodown
    inc M7SCL
m7_tr_nodown:
    rts

; NMI: builds A=cos, B=sin, C=-sin, D=cos (8.8, scale 64 = 1.0) and writes $211B-$211E.
m7_tr_nmi:
    .as
    .xl
    rep #$30
    .al
    .xl
    lda M7ANG
    and #$00ff
    asl a
    tax
    lda m7_sine,x
    sta M7RES
    sep #$20
    .as
    jsr m7_scale
    rep #$20
    .al
    lda M7RES
    sta M7MAT+2
    eor #$ffff
    inc a
    sta M7MAT+4
    lda M7ANG
    and #$00ff
    clc
    adc #64
    and #$00ff
    asl a
    tax
    lda m7_sine,x
    sta M7RES
    sep #$20
    .as
    jsr m7_scale
    rep #$20
    .al
    lda M7RES
    sta M7MAT+0
    sta M7MAT+6
    sep #$20
    .as
    lda M7MAT+0
    sta $211b
    lda M7MAT+1
    sta $211b
    lda M7MAT+2
    sta $211c
    lda M7MAT+3
    sta $211c
    lda M7MAT+4
    sta $211d
    lda M7MAT+5
    sta $211d
    lda M7MAT+6
    sta $211e
    lda M7MAT+7
    sta $211e
    rts

; In: M7RES = signed sine sample (×128). Out: M7RES = sample × M7SCL / 32, signed.
m7_scale:
    .as
    .xl
    stz M7SGN
    lda M7RES+1
    bpl m7_scale_pos
    lda #$01
    sta M7SGN
    rep #$20
    .al
    lda M7RES
    eor #$ffff
    inc a
    sta M7RES
    sep #$20
    .as
m7_scale_pos:
    lda M7RES
    sta $4202
    lda M7SCL
    sta $4203
    nop
    nop
    nop
    nop
    rep #$20
    .al
    lda $4216
    lsr a
    lsr a
    lsr a
    lsr a
    lsr a
    sta M7RES
    sep #$20
    .as
    lda M7SGN
    beq m7_scale_done
    rep #$20
    .al
    lda #$0000
    sec
    sbc M7RES
    sta M7RES
    sep #$20
    .as
m7_scale_done:
    rts

apply_bank:
    .as
    lda M7ON
    beq ab_no_m7
    jsr do_m7_toggle
ab_no_m7:
    lda BANKSEL
    cmp LOADED
    bne ab_switch
    stz CURSOR
    stz LSTART
    lda #$01
    sta WINDIRTY
    rts
ab_switch:
    rep #$30
    .al
    .xl
    lda BANKSEL
    and #$00ff
    tax
    sep #$20
    .as
    lda bank_tracks,x
    beq ab_done
    stz $4200
    lda #$80
    sta $2100
    lda BANKSEL
    jsr load_bank
    stz CURSOR
    stz LSTART
    stz BLINKROW
    lda #$01
    sta WINDIRTY
    lda STATE
    beq ab_idle
    ; A scrolling row goes back to static text from the new bank's blob.
    stz STATE
    lda #$02
    sta PAUSE
    bra ab_ready
ab_idle:
    lda #PAUSE_FRAMES
    sta PAUSE
ab_ready:
    stz READY
    stz NEEDBUILD
    lda #$0f
    sta $2100
    lda #$81
    sta $4200
ab_done:
    rts

; Voice box controls: left/right pick a voice, A switches it on or off.
voice_events:
    .as
    lda TMP+1
    and #$02
    beq ve_no_left
    lda VSEL
    bne ve_dec
    lda #$08
ve_dec:
    dec a
    sta VSEL
ve_no_left:
    lda TMP+1
    and #$01
    beq ve_no_right
    lda VSEL
    inc a
    cmp #$08
    bcc ve_store
    lda #$00
ve_store:
    sta VSEL
ve_no_right:
    lda TMP
    and #$80
    beq ve_no_a
    rep #$20
    .al
    lda VSEL
    and #$00ff
    tax
    sep #$20
    .as
    lda voice_bits,x
    eor VMASK
    sta VMASK
    lda #$01
    sta VDIRTY
ve_no_a:
    lda #$01
    sta NEEDUI
.if LOWRES
    sta VPDIRTY
.endif
    rts

.if LOWRES
; Voice page (256x224): up/down move through the eight voices, L/R skip, Start pauses.
; A mutes or unmutes the voice under the cursor.
voice_events_lo:
    .as
    lda TMP+1
    and #$10
    beq vel_no_start
    lda PSTATE
    cmp #$01
    beq vel_pause
    cmp #$02
    bne vel_no_start
vel_pause:
    lda #$04
    sta CMD
vel_no_start:
    lda TMP
    and #$20
    beq vel_no_l
    lda #$03
    sta CMD
vel_no_l:
    lda TMP
    and #$10
    beq vel_no_r
    lda #$02
    sta CMD
vel_no_r:
    lda TMP+1
    and #$08
    beq vel_no_up
    lda VSEL
    bne vel_up_dec
    lda #$08
vel_up_dec:
    dec a
    sta VSEL
vel_no_up:
    lda TMP+1
    and #$04
    beq vel_no_down
    lda VSEL
    inc a
    cmp #$08
    bcc vel_down_store
    lda #$00
vel_down_store:
    sta VSEL
vel_no_down:
    lda TMP
    and #$80
    beq vel_no_a
    rep #$20
    .al
    lda VSEL
    and #$00ff
    tax
    sep #$20
    .as
    lda voice_bits,x
    eor VMASK
    sta VMASK
    lda #$01
    sta VDIRTY
vel_no_a:
    lda #$01
    sta NEEDUI
    sta VPDIRTY
    rts
.endif

voice_bits:
    .byte $01,$02,$04,$08,$10,$20,$40,$80

; Send the voice mute mask to the running SPC driver.
do_mute:
    .as
    lda PLAYING_HOOK_SUPPORTED
    beq dm_done
    stz $4200
    lda VMASK
    sta APUIO1
    lda #$87
    jsr send_apu_command
    lda #$81
    sta $4200
dm_done:
    rts

; Patch the loaded snapshot so the driver honours the mute mask: command $87 stores it, and
; the driver's per-pass shadow register flush ORs it into KOFF and masks it out of KON.
patch_voice_hooks:
    php
    sep #$20
    .as
    rep #$10
    .xl
    stz VDIRTY
    lda CURRENT_HOOK_SUPPORTED
    beq pvh_done
    ldx #$0000
pvh_dispatch:
    lda voice_dispatch,x
    sta APU_RAM+$fa00,x
    inx
    cpx #voice_dispatch_end-voice_dispatch
    bne pvh_dispatch
    ldx #$0000
pvh_hook:
    lda voice_flush_hook,x
    sta APU_RAM+$fb10,x
    inx
    cpx #voice_flush_hook_end-voice_flush_hook
    bne pvh_hook
    lda #<APU_CONTROL_DISPATCH
    sta APU_RAM+$14c0
    lda #>APU_CONTROL_DISPATCH
    sta APU_RAM+$14c1
    lda #$3f
    sta APU_RAM+$028b
    lda #$10
    sta APU_RAM+$028c
    lda #$fb
    sta APU_RAM+$028d
    lda VMASK
    sta APU_RAM+$fb00
    eor #$ff
    sta APU_RAM+$fb01
pvh_done:
    plp
    rts

voice_dispatch:
    .byte $e4,$b4,$8f,$d1,$f4,$68,$84,$d0,$03,$5f,$e8,$fa
    .byte $68,$85,$d0,$03,$5f,$20,$fa
    .byte $e4,$f5,$c5,$00,$fb,$48,$ff,$c5,$01,$fb,$6f
voice_dispatch_end:
voice_flush_hook:
    .byte $e6,$ad,$02,$d0,$03,$05,$00,$fb,$ad,$01,$d0,$03,$25,$01,$fb,$c4,$f3,$6f
voice_flush_hook_end:

; Keep the cursor inside the visible story window and flag a redraw when it moves.
fix_lstart:
    .as
    lda CURSOR
    cmp LSTART
    bcs fl_below
    sta LSTART
    bra fl_moved
fl_below:
    sec
    sbc #WINDOW_ROWS-1
    bcc fl_done
    cmp LSTART
    bcc fl_done
    beq fl_done
    sta LSTART
fl_moved:
    lda #$01
    sta WINDIRTY
fl_done:
    rts

; CMD 1 plays the cursor track, 2/3 move to the next/previous enabled track, 4 toggles pause.
do_command:
    .as
    lda CMD
    stz CMD
    cmp #$04
    bne dc_not_pause
    jmp do_pause
dc_not_pause:
    sta TMPC
    ; An empty bank has no songs to play or skip to.
    lda TRKCOUNT
    bne dc_has_tracks
    rts
dc_has_tracks:
    lda TMPC
    cmp #$01
    beq dc_cursor
    lda PLAYHERE
    cmp #$ff
    bne dc_base
    lda CURSOR
dc_base:
    sta TARGET
    stz TARGET+1
    lda TRKCOUNT
    sta CNT
dc_find:
    lda TMPC
    cmp #$02
    bne dc_prev
    lda TARGET
    inc a
    cmp TRKCOUNT
    bcc dc_chk
    lda #$00
    bra dc_chk
dc_prev:
    lda TARGET
    bne dc_dec
    lda TRKCOUNT
dc_dec:
    dec a
dc_chk:
    sta TARGET
    ldy TARGET
    lda TRKARR,y
    bne dc_found
    dec CNT
    bne dc_find
    rts
dc_found:
    lda TARGET
    sta CURSOR
    bra dc_play
dc_cursor:
    lda CURSOR
    sta TARGET
    stz TARGET+1
dc_play:
    jsr fix_lstart
    lda BANKBASE
    clc
    adc TARGET
    sta UI_SELECTED
    lda LOADED
    sta TGTBANK
dc_play_go:
    stz PSTATE
    jsr build_ui
    lda #$81
    sta $4200
    wai
    wai
    stz $4200
    jsr copy_selected_track
    jsr patch_track_hooks
    sep #$20
    .as
    rep #$10
    .xl
    jsr patch_voice_hooks
    lda PLAYING_HOOK_SUPPORTED
    beq dc_load
    lda #$84
    jsr send_apu_command
    lda APU_COMMAND_SUCCESS
    beq dc_fail
dc_load:
    jsr spc_load
    lda APU_TRANSFER_SUCCESS
    beq dc_fail
    lda TARGET
    sta PLAYTRK
    sta PLAYHERE
    lda TGTBANK
    sta PLAYBANK
    lda CURRENT_HOOK_SUPPORTED
    sta PLAYING_HOOK_SUPPORTED
    lda #$00
    sta PLAYBACK_PAUSED
    lda #$01
    sta PSTATE
    ; Start the play timer from the track's ID666 length (0 disables auto-advance).
    rep #$30
    .al
    .xl
    lda UI_SELECTED
    and #$00ff
    tax
    sep #$20
    .as
    lda track_len_min,x
    sta PLM
    lda track_len_sec,x
    sta PLS
    stz FSEC
    stz SECS
    stz MINS
    stz BLINK
    bra dc_done
dc_fail:
    lda #$03
    sta PSTATE
dc_done:
    lda #$81
    sta $4200
    lda #$01
    sta NEEDUI
    rts

; Auto-advance once the play timer reaches the track's ID666 length.
check_expiry:
    .as
    lda PSTATE
    cmp #$01
    bne ce_none
    lda PLM
    ora PLS
    beq ce_none
    lda MINS
    cmp PLM
    bcc ce_none
    bne ce_fire
    lda SECS
    cmp PLS
    bcc ce_none
ce_fire:
    jsr advance_track
ce_none:
    rts

; Next track in the bank; after the last track, the next bank that has songs (wrapping).
advance_track:
    .as
    lda M7ON
    beq at_not_m7
    lda #$00
    jmp tr_step
at_not_m7:
    lda PLAYBANK
    cmp LOADED
    beq at_loaded
    sta BANKSEL
    jsr apply_bank
at_loaded:
    lda PLAYTRK
    inc a
    cmp TRKCOUNT
    bcc at_same_bank
    lda PLAYBANK
    sta ADVB
at_next_bank:
    lda ADVB
    inc a
    cmp #$03
    bcc at_bank_store
    lda #$00
at_bank_store:
    sta ADVB
    rep #$20
    .al
    lda ADVB
    and #$00ff
    tax
    sep #$20
    .as
    lda bank_tracks,x
    beq at_next_bank
    lda ADVB
    cmp LOADED
    beq at_bank_ready
    sta BANKSEL
    jsr apply_bank
at_bank_ready:
    stz CURSOR
    bra at_play
at_same_bank:
    sta CURSOR
at_play:
    lda #$01
    sta CMD
    rts

do_pause:
    .as
    lda PLAYING_HOOK_SUPPORTED
    beq dp_done
    stz $4200
    lda PLAYBACK_PAUSED
    beq dp_expect_paused
    lda #$5a
    bra dp_store
dp_expect_paused:
    lda #$a5
dp_store:
    sta APU_RESPONSE
    lda #$85
    jsr send_apu_command
    lda APU_COMMAND_SUCCESS
    beq dp_fail
    ldx #$003c
dp_wait:
    lda APUIO0
    cmp APU_RESPONSE
    beq dp_ok
    jsr wait_vblank
    dex
    bne dp_wait
    bra dp_fail
dp_ok:
    lda PLAYBACK_PAUSED
    eor #$01
    sta PLAYBACK_PAUSED
    inc a
    sta PSTATE
    bra dp_end
dp_fail:
    lda #$03
    sta PSTATE
dp_end:
    lda #$81
    sta $4200
    lda #$01
    sta NEEDUI
dp_done:
    rts

; Fill UIBUF: four track-list rows (marker + 20 characters) and the state row.
build_ui:
    rep #$30
    .al
    .xl
    ldx #$0000
    stz ROWN
    lda VMODE
    and #$00ff
    beq ui_rowloop
.if LOWRES
    sep #$20
    rts
.else
    jmp build_voice_rows
.endif
ui_rowloop:
    ; Bank box: each prebuilt variant is 128 bytes (BANKSEL * 128).
    lda BANKSEL
    and #$00ff
    xba
.if LOWRES == 0
    lsr a
.endif
    clc
    adc #BLOB_SCREEN
    tay
    ldx #$0000
ui_bank_copy:
    lda [TP],y
    sta UIBUF,x
    inx
    inx
    iny
    iny
.if LOWRES
    cpx #$009c
.else
    cpx #$0058
.endif
    bne ui_bank_copy
    ; Selected track row: static_rows stride is 52 bytes (13 * 4).
    lda CURSOR
    and #$00ff
    sta TMP
    asl a
    asl a
    sta CNT
    lda TMP
    asl a
    asl a
    asl a
    clc
    adc CNT
    clc
    adc TMP
    asl a
    asl a
    clc
    adc #BLOB_STATIC
    tay
    ldx #$0000
ui_selected_copy:
    lda [TP],y
    sta UI_SELECTED_ROW,x
    inx
    inx
    iny
    iny
    cpx #$0034
    bne ui_selected_copy
    ; Old blink row: static_rows stride is 52 bytes (13 * 4).
    lda BLINKROW
    and #$00ff
    sta TMP
    asl a
    asl a
    sta CNT
    lda TMP
    asl a
    asl a
    asl a
    clc
    adc CNT
    clc
    adc TMP
    asl a
    asl a
    clc
    adc #BLOB_STATIC
    tay
    ldx #$0000
ui_old_copy:
    lda [TP],y
    sta UI_OLD_ROW,x
    inx
    inx
    iny
    iny
    cpx #$0034
    bne ui_old_copy
ui_state:
    ; Status slots: (PSTATE * 32 + PLAYTRK) * 32 bytes. NOT PLAYING is PSTATE 4 at 4096.
    lda PSTATE
    and #$00ff
    cmp #$0004
    bne ui_status_index
.if LOWRES
    lda #$2000
.else
    lda #$1000
.endif
    bra ui_status_base
ui_status_index:
    asl a
    asl a
    asl a
    asl a
    asl a
    sta TMP
    lda PLAYTRK
    and #$001f
    clc
    adc TMP
    asl a
    asl a
    asl a
    asl a
    asl a
.if LOWRES
    asl a
.endif
ui_status_base:
    clc
    adc #BLOB_STATE
    tay
.if LOWRES
    ldx #$009c
    lda #$001a
.else
    ldx #$0058
    lda #$000b
.endif
    sta CNT
ui_status_copy:
    lda [TP],y
    sta UIBUF,x
    inx
    inx
    iny
    iny
    dec CNT
    bne ui_status_copy
    sep #$20
    .as
    lda PSTATE
    cmp #$01
    bne ui_status_done
    ; Replace the 00:00 placeholder in the PLAYING row with the running time.
    lda SECS
    stz TENS
split_tens:
    cmp #10
    bcc split_done
    sec
    sbc #10
    inc TENS
    bra split_tens
split_done:
    sta ONES
.if LOWRES
    ; State row words 19-23 hold MM:SS (colon at 21). Seconds first, then TENS/ONES are
    ; reused for the minutes, clamped to 99.
    rep #$30
    .al
    .xl
    lda TENS
    and #$00ff
    asl a
    clc
    adc #BLOB_TIMER_SEC_TENS
    tay
    lda [TP],y
    sta UIBUF+156+44
    lda ONES
    and #$00ff
    asl a
    clc
    adc #BLOB_TIMER_SEC_ONES
    tay
    lda [TP],y
    sta UIBUF+156+46
    sep #$20
    .as
    lda MINS
    cmp #100
    bcc lt_min_ok
    lda #99
lt_min_ok:
    stz TENS
lt_min_split:
    cmp #10
    bcc lt_min_done
    sec
    sbc #10
    inc TENS
    bra lt_min_split
lt_min_done:
    sta ONES
    rep #$30
    .al
    .xl
    lda TENS
    and #$00ff
    asl a
    clc
    adc #BLOB_TIMER_MIN_TENS
    tay
    lda [TP],y
    sta UIBUF+156+38
    lda ONES
    and #$00ff
    asl a
    clc
    adc #BLOB_TIMER_MIN_ONES
    tay
    lda [TP],y
    sta UIBUF+156+40
.else
    rep #$30
    .al
    .xl
    lda MINS
    and #$00ff
    asl a
    clc
    adc #BLOB_TIMER_MIN
    tay
    lda [TP],y
    sta UIBUF+$64
    lda TENS
    and #$00ff
    asl a
    clc
    adc #BLOB_TIMER_TENS
    tay
    lda [TP],y
    sta UIBUF+$66
    lda ONES
    and #$00ff
    asl a
    clc
    adc #BLOB_TIMER_ONES
    tay
    lda [TP],y
    sta UIBUF+$68
.endif
ui_status_done:
    sep #$20
    .as
    lda #$01
    sta UIREADY
    rts

; Voice box: row 0 shows the voice numbers, row 1 an O (on) or X (off) under each, the
; other two rows stay empty. The selected number blinks.
build_voice_rows:
    .al
    .xl
    ldx #$0000
    lda #$2000
vr_clear:
    sta UIBUF,x
    inx
    inx
    cpx #$0058
    bne vr_clear
    stz IDX
vr_loop:
    lda IDX
    asl a
    clc
    adc IDX
    sta TMP
    and #$0001
    sta CNT
    lda TMP
    and #$fffe
    tax
    lda VSEL
    and #$00ff
    cmp IDX
    bne vr_show
    lda BLINK
    and #$00ff
    bne vr_marks
vr_show:
    lda IDX
    asl a
    ora CNT
    asl a
    clc
    adc #BLOB_VDIGITS
    tay
    lda [TP],y
    sta UIBUF,x
vr_marks:
    lda VMASK
    and #$00ff
    ldy IDX
vr_shift:
    cpy #$0000
    beq vr_shifted
    lsr a
    dey
    bra vr_shift
vr_shifted:
    and #$0001
    asl a
    ora CNT
    asl a
    clc
    adc #BLOB_VMARKS
    tay
    lda [TP],y
    sta UIBUF+UI_ROW_BYTES,x
    inc IDX
    lda IDX
    cmp #$0008
    bne vr_loop
    ldx #$0058
    jmp ui_state

; Build the 416 bytes (52 characters, 8 plane-0 rows each) of the scrolling line
; at pixel offset D: every byte combines two neighbouring ribbon bytes.
build_buffer:
    rep #$20
    .al
    lda D
    and #$0007
    sta SHIFT
    lda D
    and #$fff8
    clc
    adc RIBLO
    adc #BLOB_RIBBON
    sta PTR
    clc
    adc #8
    sta PTR2
    sep #$20
    .as
    lda TBLBANK
    sta PTR+2
    sta PTR2+2
    ldy #$0000
build_loop:
    lda [PTR],y
    xba
    lda [PTR2],y
    rep #$20
    .al
    ldx SHIFT
    beq build_store
build_shift:
    asl a
    dex
    bne build_shift
build_store:
    xba
    sep #$20
    .as
    sta LINEBUF,y
    iny
    cpy #LINEBUF_SIZE
    bne build_loop
    rts

; X = source address in bank $00, Y = byte count. The caller sets VRAM address.
; A = bank index (0-2). Loads that bank's BG2 characters and BG2 map into VRAM and
; points TP/TBLBANK at its blob. The caller must force blank and disable NMI first.
load_bank:
    rep #$30
    .al
    .xl
    and #$00ff
    tax
    sep #$20
    .as
    txa
    sta LOADED
    lda bank_base,x
    sta BANKBASE
    lda bank_tracks,x
    sta TRKCOUNT
    lda bank_blob,x
    sta TBLBANK
    lda WALLSEL
    clc
    adc #WALL_FIRST_BANK
    sta WALLBANK
    stz TP
    stz TP+1
    lda PLAYBANK
    cmp LOADED
    bne lb_not_playing
    lda PLAYTRK
    bra lb_set_playhere
lb_not_playing:
    lda #$ff
lb_set_playhere:
    sta PLAYHERE
    ldx #$4000
    stx $2116
    ldx #BLOB_CHARS
    ldy #BG2_CHARS_SIZE
    lda TBLBANK
    jsr dma_to_vram_bank
    ldx #$6800
    stx $2116
    ldx #BLOB_MAP
    ldy #$1000
    lda TBLBANK
    jsr dma_to_vram_bank
    ; While the effects screen is up, fx_hide restores the wallpaper when it is closed.
    lda FXON
    bne lb_done
    jsr show_wallpaper_vram
lb_done:
    rts

dma_to_vram:
    lda #$00
dma_to_vram_bank:
    pha
    lda #$80
    sta $2115
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    stx $4302
    pla
    sta $4304
    sty $4305
    lda #$01
    sta $420b
    rts

; A = source bank, X = source offset, Y = byte count. Callers set $2121 first.
dma_to_cgram:
    pha
    stz $4300
    lda #$22
    sta $4301
    stx $4302
    pla
    sta $4304
    sty $4305
    lda #$01
    sta $420b
    rts

.if LOWRES
; Selects the BG3 map for the current page and refreshes the voice rows when marked dirty.
page_nmi:
    .as
    lda VMODE
    beq pn_track
    lda #$6c
    bra pn_set
pn_track:
    lda #$6a
pn_set:
    sta $2109
    lda VMODE
    beq pn_vp
    jsr title_row
pn_vp:
    lda VPDIRTY
    beq pn_done
    stz VPDIRTY
    jsr voice_words
pn_done:
    rts

; Page 2: the playing track's scrolling line (dedicated characters) or a blank row at TITLE_VRAM.
title_row:
    .as
    .xl
    ldx #<>blank_row
    lda STATE
    beq tr_go
    lda PLAYBANK
    cmp LOADED
    bne tr_go
    ldx #<>dedicated_row
tr_go:
    stx $4302
    stz $4304
    lda #$80
    sta $2115
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    rep #$20
    .al
    lda #TITLE_VRAM_PLACEHOLDER
    sta $2116
    lda #52
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    rts

; Digit map words for voices 1-8, indexed by 2 * row.
voice_digit_words:
    .word VW_D1, VW_D2, VW_D3, VW_D4, VW_D5, VW_D6, VW_D7, VW_D8

; Writes the voice page rows (page 2 only): one row per voice.
; Each row is 32 map words starting at screen row 4. Cursor at column 3.
; Voice rows: ON/MUTED at column 23.
voice_words:
    .as
    lda #$80
    sta $2115
    lda VSEL
    sta VCUR
    rep #$30
    .al
    .xl
    ldx #$0000
vw_row:
    txa
    asl a
    asl a
    asl a
    asl a
    asl a
    clc
    adc #$6c80
    sta WDST
    clc
    adc #$0003
    sta $2116
    sep #$20
    .as
    txa
    cmp VCUR
    rep #$20
    .al
    bne vw_cur_sp
    lda #VW_GT
    bra vw_cur_put
vw_cur_sp:
    lda #VW_SP
vw_cur_put:
    sta $2118
    ; The selected voice's number blinks (same phase as the track number); the others stay lit.
    lda WDST
    clc
    adc #$000b
    sta $2116
    txa
    asl a
    tay
    sep #$20
    .as
    txa
    cmp VCUR
    bne vw_digit_show
    lda BLINK
    bne vw_digit_hide
vw_digit_show:
    rep #$20
    .al
    lda voice_digit_words,y
    bra vw_digit_put
vw_digit_hide:
    rep #$20
    .al
    lda #VW_SP
vw_digit_put:
    sta $2118
    txa
    tay
    lda WDST
    clc
    adc #$0017
    sta $2116
    sep #$20
    .as
    lda voice_bits,y
    and VMASK
    rep #$20
    .al
    bne vw_muted
    lda #VW_O
    sta $2118
    lda #VW_N
    sta $2118
    lda #VW_SP
    sta $2118
    sta $2118
    sta $2118
    jmp vw_next
vw_muted:
    lda #VW_M
    sta $2118
    lda #VW_U
    sta $2118
    lda #VW_T
    sta $2118
    lda #VW_E
    sta $2118
    lda #VW_D
    sta $2118
    jmp vw_next
vw_next:
    inx
    cpx #$0008
    bcs vw_end
    jmp vw_row
vw_end:
    sep #$20
    .as
    rts

.endif

nmi:
    rep #$30
    .al
    .xl
    pha
    phx
    phy
    sep #$20
    .as
    lda $4210
    inc FRAME
    ; Play timer: counts frames while playing (60 per second, so NTSC runs slightly fast).
    lda PSTATE
    cmp #$01
    bne timer_done
    inc FSEC
    lda FSEC
    cmp #60
    bcc timer_done
    stz FSEC
    lda SECS
    inc a
    cmp #60
    bcs timer_minute
    sta SECS
    bra timer_redraw
timer_minute:
    stz SECS
    lda MINS
    cmp #99
    bcs timer_redraw
    inc MINS
timer_redraw:
    lda #$01
    sta NEEDUI
timer_done:
    lda M7ON
    beq m7_nmi_off
    jsr m7_nmi_frame
    jmp ui_dma_done
m7_nmi_off:
    ; CMODE 0: auto cycling, 1: frozen colors, 2: black and white.
    lda CMODE
    bne pal_check
    inc TICK
    lda TICK
    cmp #$03
    bcc pal_check
    stz TICK
    lda PHASE
    inc a
    and #$3f
    sta PHASE
    lda #$01
    sta PALDIRTY
pal_check:
    lda PALDIRTY
    bne pal_upload
    jmp pal_done
pal_upload:
    stz PALDIRTY
    lda CMODE
    cmp #$02
    beq pal_bw
    lda PHASE
    rep #$20
    .al
    and #$003f
    asl a
    asl a
    asl a
    clc
    adc #<>cycle
    bra pal_src
pal_bw:
    .as
    lda BWPH
    rep #$20
    .al
    and #$0003
    asl a
    asl a
    asl a
    clc
    adc #<>bwcycle
pal_src:
    sta $4302
    sep #$20
    .as
    lda #$11
    sta $2121
    lda #$00
    sta $4300
    lda #$22
    sta $4301
    lda #`cycle
    sta $4304
    ldx #$0008
    stx $4305
    lda #$01
    sta $420b
pal_done:

.if LOWRES
    ; Page 2 owns the BG3 map at $6C00; skip the track-list path while it is shown.
    jsr page_nmi
    lda VMODE
    beq pg_track
    jmp ui_dma_done
pg_track:
.endif
    ; Redraw the track window when its contents move.
    jsr window_update

    ; Track list and state text, built by the main loop.
    lda UIREADY
    bne ui_dma_run
    jmp ui_dma_done
ui_dma_run:
    stz UIREADY
    rep #$20
    .al
    lda #UIBUF
    sta UISRC
    sep #$20
    .as
    lda #$80
    sta $2115
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    stz $4304
    ldy #$0000
ui_dma_loop:
    rep #$20
    .al
    lda ui_rows,y
    sta $2116
    lda UISRC
    sta $4302
    clc
    adc #UI_ROW_BYTES
    sta UISRC
    lda #UI_ROW_BYTES
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    iny
    iny
.if LOWRES
    cpy #$0008
.else
    cpy #$000a
.endif
    bne ui_dma_loop
    ; Restore the old selected row if the track cursor moved, then blink the new row.
    lda BLINKROW
    cmp CURSOR
    beq ui_current_row
    ; The playing line belongs to the scroller until playback stops.
    cmp PLAYHERE
    bne ui_restore_old
    lda PSTATE
    cmp #$04
    bne ui_current_row
ui_restore_old:
    lda BLINKROW
    jsr window_slot
    bcc ur_in
    jmp ui_current_row
ur_in:
    jsr slot_vram
    rep #$20
    .al
    lda WTMP
    sta $2116
    sep #$20
    .as
    ldx #<>UI_OLD_ROW
    stx $4302
    stz $4304
    lda #$80
    sta $2115
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    ldx #$0034
    stx $4305
    lda #$01
    sta $420b
ui_current_row:
    lda CURSOR
    sta BLINKROW
    lda PSTATE
    cmp #$04
    beq ui_selected_pick
    lda CURSOR
    cmp PLAYHERE
    bne ui_selected_pick
    jmp ui_dma_done
ui_selected_pick:
    lda CURSOR
    jsr window_slot
    bcc usp_show
    jmp ui_dma_done
usp_show:
    lda BLINK
    beq ui_selected_restore
    ldx #<>blank_row
    bra ui_selected_dma
ui_selected_restore:
    ldx #<>UI_SELECTED_ROW
ui_selected_dma:
    stx $4302
    stz $4304
    lda #$80
    sta $2115
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    lda CURSOR
    jsr window_slot
    jsr slot_vram
    rep #$20
    .al
    lda WTMP
    sta $2116
    sep #$20
    .as
    ldx #$0034
    stx $4305
    lda #$01
    sta $420b
ui_dma_done:

    ; Controller: up/down pick the line (and stop auto-advance), start toggles auto.
joy_wait:
    lda $4212
    and #$01
    bne joy_wait
    rep #$20
    .al
    lda $4218
    eor JOYPREV
    and $4218
    sta JOYNEW
    lda $4218
    sta JOYPREV
    ; X+Y cycles the built-in wallpaper (not in Mode 7, where Y toggles flying).
    sep #$20
    .as
    lda M7ON
    rep #$20
    .al
    bne wall_key_done
    lda JOYPREV
    and #$0040
    beq wall_key_done
    lda JOYNEW
    and #$4000
    beq wall_key_done
    lda JOYNEW
    and #$bfff
    sta JOYNEW
    sep #$20
    .as
    lda #$01
    sta WALLREQ
    rep #$20
    .al
wall_key_done:
    ; X+Start toggles the Mode 7 transform mode; Start itself must not play/pause.
    lda JOYPREV
    and #$0040
    beq joy_ev
    lda JOYNEW
    and #$1000
    beq joy_ev
    lda JOYNEW
    and #$efff
    sta JOYNEW
    sep #$20
    .as
    lda #$01
    sta M7TREQ
    rep #$20
    .al
joy_ev:
    lda JOYNEW
    ora EVENTS
    sta EVENTS
    sep #$20
    .as
joy_done:
    lda JOYNEW+1
    and #$01
    beq m7_key_done
    lda JOYPREV
    and #$40
    beq m7_key_done
    lda M7ON
    bne m7_key_req
    lda VMODE
    bne m7_key_done
    lda FXON
    bne m7_key_done
m7_key_req:
    lda #$01
    sta M7REQ
m7_key_done:
    lda VMODE
    bne color_done
    ; Left/right d-pad: colour controls (X held = toggle auto cycling).
    lda JOYNEW+1
    and #$02
    beq not_left
    lda JOYPREV
    and #$40
    beq plain_left
    lda #$01
    sta SWAPREQ
    bra color_done
plain_left:
    lda FXON
    beq color_done
    lda CMODE
    cmp #$02
    beq leave_bw
    lda #$01
    sta CMODE
    lda PHASE
    inc a
    and #$3f
    sta PHASE
    bra dirty
leave_bw:
    lda #$01
    sta CMODE
    bra dirty
not_left:
    lda JOYNEW+1
    and #$01
    beq color_done
    lda FXON
    beq color_done
    lda CMODE
    beq color_done
    cmp #$02
    beq shift_bw
    lda #$02
    sta CMODE
    bra dirty
shift_bw:
    inc BWPH
dirty:
    lda #$01
    sta PALDIRTY
color_done:

    lda STATE
    beq idle_tick
    jmp scroll_state
idle_tick:
    dec PAUSE
    bne to_exit
    jmp start_line
to_exit:
    jmp nmi_exit

; Window slot for track A (.as). Carry clear: A is the slot; carry set: outside the window.
window_slot:
    .as
    sec
    sbc LSTART
    cmp #WINDOW_ROWS
    bcs ws_out
    clc
    rts
ws_out:
    sec
    rts

; VRAM word address of window slot A (.as) into WTMP.
slot_vram:
    .as
    rep #$20
    .al
    and #$00ff
    asl a
    asl a
    asl a
    asl a
    asl a
.if LOWRES == 0
    asl a
.endif
    clc
    adc #MAPADR0
    sta WTMP
    sep #$20
    .as
    rts

; Redraw every window row from the current LSTART when WINDIRTY is set (NMI, .as).
window_update:
    .as
    lda WINDIRTY
    bne wu_go
    rts
wu_go:
    stz WINDIRTY
    rep #$20
    .al
    lda #BLOB_STATIC
    sta WTMP
    lda LSTART
    and #$00ff
    tax
    beq wu_base
wu_mul:
    lda WTMP
    clc
    adc #52
    sta WTMP
    dex
    bne wu_mul
wu_base:
    lda #MAPADR0
    sta WDST
    sep #$20
    .as
    stz WK
wu_row:
    lda LSTART
    clc
    adc WK
    sta WTRK
    lda WTRK
    cmp TRKCOUNT
    bcc wu_track
    ldx #<>blank_row
    stz WSRCBANK
    bra wu_src
wu_track:
    lda STATE
    beq wu_static
    lda PLAYBANK
    cmp LOADED
    bne wu_static
    lda WTRK
    cmp LINE
    bne wu_static
    ldx #<>dedicated_row
    stz WSRCBANK
    bra wu_src
wu_static:
    ldx WTMP
    lda TBLBANK
    sta WSRCBANK
wu_src:
    stx WSRC
    lda #$80
    sta $2115
    rep #$20
    .al
    lda WDST
    sta $2116
    sep #$20
    .as
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    ldx WSRC
    stx $4302
    lda WSRCBANK
    sta $4304
    ldx #52
    stx $4305
    lda #$01
    sta $420b
    rep #$20
    .al
    lda WTMP
    clc
    adc #52
    sta WTMP
    lda WDST
    clc
.if LOWRES
    adc #32
.else
    adc #64
.endif
    sta WDST
    sep #$20
    .as
    inc WK
    lda WK
    cmp #WINDOW_ROWS
    bne wu_row
    lda #$01
    sta UIREADY
    rts

scroll_state:
    lda PLAYHERE
    cmp LINE
    beq same_line
    ; Another track started: put this line back to static text and re-pick.
    lda #$01
    sta WINDIRTY
    stz STATE
    lda #$02
    sta PAUSE
    jmp nmi_exit
same_line:
.if LOWRES
    ; 224 lines is not interlaced, so the gate is frame parity.
    lda FRAME
    and #$01
    bne sl_field
.else
    ; Gate on the interlace field, not a frame count, so the phase survives NMI gaps during loads.
    lda $213f
    and #$80
    bne sl_field
.endif
    jmp to_exit
sl_field:
    lda READY
    bne sl_ready
    jmp to_exit
sl_ready:
    ; Only the low bytes (plane 0) are written; the high bytes stay clear.
    ldx #DEDICATED_VRAM
    stx $2116
    lda #$00
    sta $2115
    sta $4300
    lda #$18
    sta $4301
    ldx #LINEBUF
    stx $4302
    stz $4304
    ldx #LINEBUF_SIZE
    stx $4305
    lda #$01
    sta $420b
    stz READY
    lda D
    ora D+1
    bne not_first
    lda #$01
    sta WINDIRTY
not_first:
    rep #$20
    .al
    lda D
    cmp SCEND
    sep #$20
    .as
    beq finish
advance:
    rep #$20
    .al
    inc D
    inc D
    sep #$20
    .as
    lda #$01
    sta NEEDBUILD
    bra nmi_exit
finish:
    lda #$01
    sta WINDIRTY
    stz STATE
    lda #PAUSE_FRAMES
    sta PAUSE
    bra nmi_exit

start_line:
    lda PLAYBANK
    cmp LOADED
    beq sl_bank_ok
    ; The playing bank is not on screen; retry until the user returns to it.
    lda #$04
    sta PAUSE
    jmp nmi_exit
sl_bank_ok:
    lda PLAYHERE
    cmp TRKCOUNT
    bcc line_store
    lda #$04
    sta PAUSE
    jmp nmi_exit
line_store:
    sta LINE
    rep #$20
    .al
    lda #$0000
    sta RIBLO
    lda LINE
    and #$00ff
    tax
    beq line_calc_done
line_calc:
    lda RIBLO
    clc
    adc #RIBBON_BYTES
    sta RIBLO
    dex
    bne line_calc
line_calc_done:
    sep #$20
    .as
    lda BANKBASE
    clc
    adc PLAYHERE
    rep #$20
    .al
    and #$00ff
    asl a
    tax
    lda track_scroll,x
    sta SCEND
    sep #$20
    .as
    lda #$01
    sta STATE
    sta NEEDBUILD
    stz READY
    stz D
    stz D+1

nmi_exit:
    rep #$30
    .al
    .xl
    ply
    plx
    pla
    rti

irq:
    rti

ui_rows:
.if LOWRES
    .word LISTROW0, LISTROW0+32, LISTROW0+64, STATEROW
.else
    .word LISTROW0, LISTROW0+64, LISTROW0+128, LISTROW0+192, STATEROW
.endif

.include "../asm/tree.s"
.include "../build/spc_engine.s"
.include "../build/map.inc"
.include "../asm/map.s"
.as
.xl

palette:
    .binary "../build/palette.bin"
palette_end:
bg1_map:
    .binary "../build/bg1_map.bin"
bg1_map_end:
cycle:
    .binary "../build/cycle.bin"
bwcycle:
    .binary "../build/bwcycle.bin"
window:
    .binary "../build/window.bin"
blank_row:
    .binary "../build/blank_row.bin"
dedicated_row:
    .binary "../build/dedicated_row.bin"
.include "../build/tracks.inc"
.include "../build/m7_tables.inc"

* = $00ffc0
    .text "MODE5 INTERLACE TEST "
    .byte MAPMODE_PLACEHOLDER,$00,ROMSZ_PLACEHOLDER,$00,$01,$33,$00
    .word $0000,$0000
    .word $0000,$0000
    .word $0000,$0000,$0000,nmi,$0000,irq
    .word $0000,$0000
    .word $0000,$0000,$0000,nmi,reset,irq

