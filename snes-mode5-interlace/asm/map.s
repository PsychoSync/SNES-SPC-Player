; Mode 7 map: a 4096x4096 picture of 8x8 cells (512x512 cells), streamed into a 128x128 VRAM window
; that follows the camera. Each column and each row is stored as run-length pairs (count, cell id),
; and MAP_COL_TBL / MAP_ROW_TBL hold the 24-bit address of each line. VRAM map entry (cx&127, cy&127)
; holds that tile id.

COLBUF_L = $7e7800
ROWBUF_L = $7e7880
COLBUF_OFF = $7800
ROWBUF_OFF = $7880
LINEBUF_L = $7e7000
LINEBUF_OFF = $7000

ST = $7e6e00
ST_SX = ST+0      ; window left column, 0..511
ST_SY = ST+2      ; window top row, 0..511
ST_CX = ST+4      ; camera, world pixels 0..4095
ST_CY = ST+6
ST_TX = ST+8      ; wanted window left column
ST_TY = ST+10     ; wanted window top row
ST_BUSY = ST+12   ; set while the main loop is building a column or row
ST_KC = ST+14     ; column waiting for its VRAM DMA
ST_KCA = ST+16    ; that column's VRAM column, 0..127
ST_KR = ST+18     ; row waiting for its VRAM DMA
ST_KRA = ST+20    ; that row's VRAM word address
ST_AV = ST+22     ; turn rate, signed, 1/256 heading step per frame, multiple of 4
ST_FR = ST+24     ; heading fraction (low byte); M7ANG is the high byte
ST_ALTV = ST+26   ; altitude rate, signed, M7SCL units per frame

MPTR = $e0        ; 24-bit pointer to a cell byte
BX = $e8          ; column 0..255
BY = $ea          ; row 0..255
MK = $f4          ; loop counter
MIDX = $f6        ; column counter in map_enter
MTMP = $f8        ; scratch word
MTMP2 = $fa       ; camera scratch word
MSTEP = $fc       ; camera step: 1, or 3 with Y held

; Expands the RLE line at MPTR (24-bit; pairs of run length and cell id) into LINEBUF_L: 512 cells.
; Exits .al .xl.
map_decode:
    rep #$30
    .al
    .xl
    ldx #$0000
    ldy #$0000
mdc_run:
    sep #$20
    .as
    lda [MPTR],y
    sta MK
    iny
    lda [MPTR],y
    iny
mdc_fill:
    sta LINEBUF_L,x
    inx
    dec MK
    bne mdc_fill
    cpx #$0200
    bne mdc_run
    rep #$30
    .al
    .xl
    rts

; Copies 128 cells from LINEBUF_L, starting at cell A (0..511, wrapping), to the buffer at offset X in
; bank $7e, indexed by cell & 127. Exits .al .xl.
map_copy_win:
    .al
    .xl
    stx MTMP2
    tay
    lda #LINEBUF_OFF
    sta MPTR
    sep #$20
    .as
    lda #$7e
    sta MPTR+2
    rep #$20
    .al
    lda #$0080
    sta MK
mcw_loop:
    tya
    and #$007f
    clc
    adc MTMP2
    tax
    sep #$20
    .as
    lda [MPTR],y
    sta $7e0000,x
    rep #$20
    .al
    iny
    tya
    and #$01ff
    tay
    dec MK
    bne mcw_loop
    rts

; Fills COLBUF with column BX for rows ST_SY..ST_SY+127, indexed by VRAM row. Keeps the caller's widths.
map_build_col:
    php
    rep #$30
    .al
    .xl
    lda BX
    asl a
    clc
    adc BX
    tax
    lda MAP_COL_TBL,x
    sta MPTR
    sep #$20
    .as
    lda MAP_COL_TBL+2,x
    sta MPTR+2
    jsr map_decode
    lda ST_SY
    ldx #COLBUF_OFF
    jsr map_copy_win
    plp
    rts

; Fills ROWBUF with row BY for columns ST_SX..ST_SX+127, indexed by VRAM column. Keeps the caller's widths.
map_build_row:
    php
    rep #$30
    .al
    .xl
    lda BY
    asl a
    clc
    adc BY
    tax
    lda MAP_ROW_TBL,x
    sta MPTR
    sep #$20
    .as
    lda MAP_ROW_TBL+2,x
    sta MPTR+2
    jsr map_decode
    lda ST_SX
    ldx #ROWBUF_OFF
    jsr map_copy_win
    plp
    rts

; Copies 128 bytes from bank $7e at X to VRAM low bytes ($2118). Expects .as .xl, returns .as.
map_dma_cells:
    .as
    .xl
    stz $4300
    lda #$18
    sta $4301
    stx $4302
    lda #$7e
    sta $4304
    rep #$20
    .al
    lda #$0080
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    rts

; Flying camera. L/R turn and A/X climb or descend, both with inertia. Up/B forward, Down back,
; Y triples the step. The step follows the heading from the sine table. Wraps at 4096. Exits .al .xl.
map_camera:
    .al
    .xl
    jsr map_turn
    jsr map_alt
mcam_step:
    lda #$0001
    sta MSTEP
    lda JOYPREV
    bit #$4000
    beq mcam_dir
    lda #$0003
    sta MSTEP
mcam_dir:
    lda JOYPREV
    and #$8800
    bne mcam_fwd
    lda JOYPREV
    and #$0400
    beq mcam_end
    jsr mcam_sin
    clc
    adc ST_CX
    and #$0fff
    sta ST_CX
    jsr mcam_cos
    clc
    adc ST_CY
    and #$0fff
    sta ST_CY
    rts
mcam_fwd:
    jsr mcam_sin
    eor #$ffff
    inc a
    clc
    adc ST_CX
    and #$0fff
    sta ST_CX
    jsr mcam_cos
    eor #$ffff
    inc a
    clc
    adc ST_CY
    and #$0fff
    sta ST_CY
mcam_end:
    rts

; Turn rate builds while L or R is held and decays to zero when neither is held (or both).
; Adds the rate to the 16-bit heading (M7ANG:ST_FR). Exits .al .xl.
map_turn:
    .al
    .xl
    lda JOYPREV
    and #$0030
    cmp #$0020
    beq mt_left
    cmp #$0010
    beq mt_right
    lda ST_AV
    beq mt_move
    bmi mt_rise
    sec
    sbc #$0004
    bra mt_store
mt_rise:
    clc
    adc #$0004
    bra mt_store
mt_left:
    lda ST_AV
    cmp #$ffb0
    beq mt_move
    sec
    sbc #$0004
    bra mt_store
mt_right:
    lda ST_AV
    cmp #$0050
    beq mt_move
    clc
    adc #$0004
mt_store:
    sta ST_AV
mt_move:
    lda M7ANG
    and #$00ff
    xba
    sta MTMP
    lda ST_FR
    and #$00ff
    ora MTMP
    clc
    adc ST_AV
    sta MTMP
    and #$00ff
    sta ST_FR
    lda MTMP
    xba
    and #$00ff
    sep #$20
    .as
    sta M7ANG
    rep #$20
    .al
    rts

; Altitude rate builds with A (climb, zoom out) or X (descend, zoom in), decays when neither
; or both are held. M7SCL is the altitude: 64 = ground, 160 = highest. Exits .al .xl.
map_alt:
    .al
    .xl
    lda JOYPREV
    and #$00c0
    cmp #$0080
    beq ma_up
    cmp #$0040
    beq ma_down
    lda ST_ALTV
    beq ma_apply
    bmi ma_rise
    dec a
    bra ma_setv
ma_rise:
    inc a
    bra ma_setv
ma_down:
    lda ST_ALTV
    cmp #$fffe
    beq ma_apply
    dec a
    bra ma_setv
ma_up:
    lda ST_ALTV
    cmp #$0002
    beq ma_apply
    inc a
ma_setv:
    sta ST_ALTV
ma_apply:
    lda M7SCL
    and #$00ff
    clc
    adc ST_ALTV
    cmp #$0040
    bcs ma_hi
    lda #$0040
    bra ma_clamp
ma_hi:
    cmp #$00a1
    bcc ma_store
    lda #$00a0
ma_clamp:
    pha
    lda #$0000
    sta ST_ALTV
    pla
ma_store:
    sep #$20
    .as
    sta M7SCL
    rep #$20
    .al
    rts

; Heading sine (A = sample) and cosine, each turned into a signed step.
mcam_sin:
    lda M7ANG
    and #$00ff
    asl a
    tax
    lda m7_sine,x
    jmp map_stepval

mcam_cos:
    lda M7ANG
    and #$00ff
    clc
    adc #64
    and #$00ff
    asl a
    tax
    lda m7_sine,x
    jmp map_stepval

; In: A = signed sine sample (about -128..128). Out: A = signed step, |step| <= 2 (×MSTEP).
map_stepval:
    .al
    sta MTMP2
    cmp #$0000
    bpl msv_pos
    eor #$ffff
    inc a
msv_pos:
    sta MTMP
    lda MSTEP
    cmp #$0003
    bne msv_shift
    lda MTMP
    asl a
    clc
    adc MTMP
    sta MTMP
msv_shift:
    lda MTMP
    lsr a
    lsr a
    lsr a
    lsr a
    lsr a
    lsr a
    sta MTMP
    lda MTMP2
    cmp #$0000
    bpl msv_out
    lda MTMP
    eor #$ffff
    inc a
    rts
msv_out:
    lda MTMP
    rts

; Map buttons, called from handle_events with .as. Select leaves the map through
; the X+Start cycle. Start pauses or resumes a playing track. X+Start never reaches
; here: main.s strips Start from the event word while X is held.
map_events:
    .as
    lda TMP+1
    and #$20
    beq me_start
    lda #$01
    sta M7TREQ
    rts
me_start:
    lda TMP+1
    and #$10
    beq me_done
    lda PSTATE
    cmp #$01
    beq me_pause
    cmp #$02
    bne me_done
me_pause:
    lda #$04
    sta CMD
me_done:
    rts

; The rotation pivot (M7X/M7Y) is the camera, and HOFS/VOFS are camera minus screen centre. The
; screen centre then samples the camera at any angle or zoom. Values are 13-bit, not masked to the
; 1024 map size: the hardware multiplies the unmasked offsets by the matrix. Returns .as.
map_scroll:
    rep #$20
    .al
    lda ST_CX
    sta MTMP
    sep #$20
    .as
    lda MTMP
    sta $211f
    lda MTMP+1
    sta $211f
    rep #$20
    .al
    lda ST_CY
    sta MTMP
    sep #$20
    .as
    lda MTMP
    sta $2120
    lda MTMP+1
    sta $2120
    rep #$20
    .al
    lda ST_CX
    sec
    sbc #128
    and #$1fff
    sta MTMP
    sep #$20
    .as
    lda MTMP
    sta $210d
    lda MTMP+1
    sta $210d
    rep #$20
    .al
    lda ST_CY
    sec
    sbc #112
    and #$1fff
    sta MTMP
    sep #$20
    .as
    lda MTMP
    sta $210e
    lda MTMP+1
    sta $210e
    rts

; Main loop step while on the map: moves the window at most one column and one row toward the
; camera. Exits .as .xl.
map_frame:
    rep #$30
    .al
    .xl
    lda #$0001
    sta ST_BUSY
    jsr map_camera
    lda ST_CX
    lsr a
    lsr a
    lsr a
    sec
    sbc #64
    and #$01ff
    sta ST_TX
    lda ST_CY
    lsr a
    lsr a
    lsr a
    sec
    sbc #64
    and #$01ff
    sta ST_TY
    lda ST_KC
    bne mf_row
    lda ST_TX
    sec
    sbc ST_SX
    and #$01ff
    beq mf_row
    cmp #$0100
    bcs mf_left
    lda ST_SX
    inc a
    and #$01ff
    sta ST_SX
    clc
    adc #127
    and #$01ff
    sta BX
    bra mf_col
mf_left:
    lda ST_SX
    dec a
    and #$01ff
    sta ST_SX
    sta BX
mf_col:
    jsr map_build_col
    lda BX
    and #$007f
    sta ST_KCA
    lda #$0001
    sta ST_KC
mf_row:
    lda ST_KR
    bne mf_end
    lda ST_TY
    sec
    sbc ST_SY
    and #$01ff
    beq mf_end
    cmp #$0100
    bcs mf_up
    lda ST_SY
    inc a
    and #$01ff
    sta ST_SY
    clc
    adc #127
    and #$01ff
    sta BY
    bra mf_rw
mf_up:
    lda ST_SY
    dec a
    and #$01ff
    sta ST_SY
    sta BY
mf_rw:
    jsr map_build_row
    lda BY
    and #$007f
    .rept 7
    asl a
    .endrept
    sta ST_KRA
    lda #$0001
    sta ST_KR
mf_end:
    lda #$0000
    sta ST_BUSY
    sep #$20
    .as
    rep #$10
    .xl
    rts

; NMI: sends the pending column and row DMAs unless the main loop is building, then scrolls.
; Exits .as .xl.
map_nmi:
    sep #$20
    .as
    rep #$10
    .xl
    lda ST_BUSY
    bne mn_scroll
    lda ST_KC
    beq mn_row
    rep #$20
    .al
    lda #$0000
    sta ST_KC
    lda ST_KCA
    sta $2116
    sep #$20
    .as
    lda #$02
    sta $2115
    ldx #COLBUF_OFF
    jsr map_dma_cells
mn_row:
    lda ST_KR
    beq mn_scroll
    rep #$20
    .al
    lda #$0000
    sta ST_KR
    lda ST_KRA
    sta $2116
    sep #$20
    .as
    lda #$00
    sta $2115
    ldx #ROWBUF_OFF
    jsr map_dma_cells
mn_scroll:
    jsr m7_tr_nmi
    jsr map_scroll
    rts

; Enters the map: uploads the palette and tiles, builds the whole 128-column window with the display
; off, then turns the display back on. Exits .as .xl.
map_enter:
    rep #$30
    .al
    .xl
    sep #$20
    .as
    stz $4200
    lda #$80
    sta $2100
    stz $420c
    lda #$01
    sta $212c
    lda #$80
    sta $211f
    stz $211f
    lda #$70
    sta $2120
    stz $2120
    lda #$00
    sta $211b
    lda #$01
    sta $211b
    stz $211c
    stz $211c
    stz $211d
    stz $211d
    lda #$00
    sta $211e
    lda #$01
    sta $211e
    stz M7ANG
    lda #64
    sta M7SCL
    lda #$01
    sta MAPON
    rep #$30
    .al
    .xl
    lda #$0000
    sta ST_KC
    sta ST_KR
    sta ST_BUSY
    sta ST_AV
    sta ST_FR
    sta ST_ALTV
    lda #2048
    sta ST_CX
    sta ST_CY
    lda #192
    sta ST_SX
    sta ST_SY
    sep #$20
    .as
    lda #$01
    sta $2121
    rep #$10
    .xl
    ldx #MAP_PAL+2
    ldy #254
    lda #MAP_META_BANK
    jsr dma_to_cgram
    sep #$20
    .as
    lda #$80
    sta $2115
    rep #$20
    .al
    lda #$0000
    sta $2116
    sep #$20
    .as
    stz $4300
    lda #$19
    sta $4301
    lda #MAP_META_BANK
    sta $4304
    rep #$20
    .al
    lda #MAP_TILE_OFF
    sta $4302
    lda #MAP_TILE_BYTES
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    rep #$30
    .al
    .xl
    lda #$0000
    sta MIDX
me_col:
    lda ST_SX
    clc
    adc MIDX
    and #$01ff
    sta BX
    jsr map_build_col
    lda BX
    and #$007f
    sta $2116
    sep #$20
    .as
    lda #$02
    sta $2115
    ldx #COLBUF_OFF
    jsr map_dma_cells
    rep #$30
    .al
    .xl
    lda MIDX
    inc a
    sta MIDX
    cmp #$0080
    bne me_col
    jsr map_scroll
    sep #$20
    .as
    lda #$0f
    sta $2100
    lda #$81
    sta $4200
    rep #$10
    .xl
    rts
