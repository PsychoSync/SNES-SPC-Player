; Mode 7 game/song tree: sprite text in the sky above the horizon.
; Records live in bank $FF (see make_m7_tree). Every routine sets its own register widths on entry.

tr_ytab:
    .byte 8, 19, 30, 41, 52

; A = row (0..4) -> A = sprite y for that row.
tr_rowy:
    sep #$20
    .as
    rep #$30
    .al
    .xl
    and #$00ff
    tax
    sep #$20
    .as
    lda tr_ytab,x
    rts

; A = game index -> TBP = game record.
tb_game:
    sep #$20
    .as
    rep #$20
    .al
    and #$00ff
    asl a
    asl a
    asl a
    asl a
    clc
    adc #M7_TREE_GAMES
    sta TBP
    sep #$20
    .as
    lda #M7_BANK
    sta TBP+2
    rts

; A = song index -> TBP = song record.
tb_song:
    sep #$20
    .as
    rep #$20
    .al
    and #$00ff
    asl a
    asl a
    asl a
    asl a
    clc
    adc #M7_TREE_SONGS
    sta TBP
    sep #$20
    .as
    lda #M7_BANK
    sta TBP+2
    rts

; Frames per one-character scroll step.
TRSC_PERIOD = 10

; A = song record index -> X = index (16-bit), TBP = its 48-byte scroll entry. Returns .as.
tr_entry:
    rep #$30
    .al
    .xl
    and #$00ff
    tax
    txa
    asl a
    asl a
    asl a
    asl a
    sta TBP
    txa
    asl a
    asl a
    asl a
    asl a
    asl a
    clc
    adc TBP
    clc
    adc #M7_TREE_TITLES
    sta TBP
    sep #$20
    .as
    lda #M7_BANK
    sta TBP+2
    rts

; A = song record index -> TBP = its scroll window (entry + that song's position). Returns .as.
tr_scroll_ptr:
    jsr tr_entry
    lda TRSPOS,x
    rep #$20
    .al
    and #$00ff
    clc
    adc TBP
    sta TBP
    sep #$20
    .as
    rts

; A = song record index -> A = its loop length (0 = the title fits the window and never scrolls).
tr_entry_len:
    jsr tr_entry
    ldy #$002f
    lda [TBP],y
    rts

; Every visible song title advances one character each TRSC_PERIOD frames, on its own loop.
; A position wraps at its loop length, so the entry repeats seamlessly.
tr_scroll_tick:
    sep #$20
    .as
    rep #$10
    .xl
    inc TRSCT
    lda TRSCT
    cmp #TRSC_PERIOD
    bcc tst_done
    stz TRSCT
    lda SN
    beq tst_done
    stz TRSCI
tst_row:
    lda TRSCI
    cmp #$05
    bcs tst_done
    clc
    adc STOP
    cmp SN
    bcs tst_next
    clc
    adc SF
    cmp TRPJ
    bne tst_idle
    jsr tr_entry_len
    beq tst_next
    sta TRSCW
    lda TRSPOS,x
    inc a
    cmp TRSCW
    bcc tst_store
    lda #$00
tst_store:
    sta TRSPOS,x
    lda #$01
    sta TRDIRTY
tst_idle:
    rep #$20
    .al
    and #$00ff
    tax
    sep #$20
    .as
    stz TRSPOS,x
tst_next:
    inc TRSCI
    bra tst_row
tst_done:
    rts

; Sprites for the 12 name tiles at TBP, starting at TRCX on row TRNY.
tb_name:
    sep #$20
    .as
    rep #$10
    .xl
    ldy #$0000
tbn_loop:
    lda [TBP],y
    phy
    jsr oam_put
    ply
    lda TRNX
    clc
    adc #8
    sta TRNX
    iny
    cpy #M7_NAME_CHARS
    bne tbn_loop
    rts

; A = tile. Writes one OAM entry at TRNI (x = TRNX, y = TRNY, attr = TRNA).
oam_put:
    sep #$20
    .as
    rep #$10
    .xl
    pha
    rep #$20
    .al
    lda TRNI
    and #$00ff
    asl a
    asl a
    tax
    sep #$20
    .as
    lda TRNX
    sta OAMBUF,x
    lda TRNY
    sta OAMBUF+1,x
    pla
    sta OAMBUF+2,x
    lda TRNA
    sta OAMBUF+3,x
    inc TRNI
    rts

; Hides all 128 sprites and clears the high table.
tr_clear:
    sep #$20
    .as
    rep #$10
    .xl
    ldx #$0000
trc_lp:
    stz OAMBUF,x
    lda #$f0
    sta OAMBUF+1,x
    stz OAMBUF+2,x
    stz OAMBUF+3,x
    inx
    inx
    inx
    inx
    cpx #512
    bne trc_lp
    ldx #$0000
trc_hi:
    stz OAMHI,x
    inx
    cpx #32
    bne trc_hi
    rts

; TRW = min(TMOV_N, 5): rows visible in one column.
tr_rows:
    sep #$20
    .as
    lda TMOV_N
    cmp #$05
    bcc trr_n
    lda #$05
trr_n:
    sta TRW
    rts

; Moves a cursor (TMOV_CUR/TMOV_TOP) over TMOV_N entries. TMOV_DIR 0 = down, 1 = up. Wraps at both ends.
tr_mv:
    sep #$20
    .as
    lda TMOV_N
    bne tm_go
    rts
tm_go:
    jsr tr_rows
    lda TMOV_DIR
    bne tm_up
    lda TMOV_CUR
    inc a
    cmp TMOV_N
    bcc tm_set
    stz TMOV_CUR
    stz TMOV_TOP
    rts
tm_set:
    sta TMOV_CUR
    lda TMOV_TOP
    clc
    adc TRW
    cmp TMOV_CUR
    beq tm_scroll
    bcs tm_done
tm_scroll:
    lda TMOV_CUR
    sec
    sbc TRW
    inc a
    sta TMOV_TOP
tm_done:
    rts
tm_up:
    lda TMOV_CUR
    bne tm_dec
    lda TMOV_N
    dec a
    sta TMOV_CUR
    lda TMOV_N
    sec
    sbc TRW
    sta TMOV_TOP
    rts
tm_dec:
    dec a
    sta TMOV_CUR
    cmp TMOV_TOP
    bcs tm_done
    sta TMOV_TOP
    rts

; TMOV_TOP for TMOV_CUR, so the cursor sits on the bottom visible row when it is past the first page.
tr_fit:
    sep #$20
    .as
    jsr tr_rows
    lda TMOV_CUR
    cmp TRW
    bcc tf_zero
    sec
    sbc TRW
    inc a
    sta TMOV_TOP
    rts
tf_zero:
    stz TMOV_TOP
    rts

; Song column follows the game cursor: its first record and count from the game record.
tr_reset_songs:
    sep #$20
    .as
    rep #$10
    .xl
    stz SCUR
    stz STOP
    lda TRN
    bne trs_has
    stz SF
    stz SN
    rts
trs_has:
    lda GCUR
    jsr tb_game
    ldy #$000c
    lda [TBP],y
    sta SF
    ldy #$000d
    lda [TBP],y
    sta SN
    rts

; A = dir (0 down, 1 up): moves the game cursor.
tr_gmove:
    sep #$20
    .as
    rep #$10
    .xl
    sta TMOV_DIR
    lda TRN
    sta TMOV_N
    lda GCUR
    sta TMOV_CUR
    lda GTOP
    sta TMOV_TOP
    jsr tr_mv
    lda TMOV_CUR
    sta GCUR
    lda TMOV_TOP
    sta GTOP
    jsr tr_reset_songs
    lda #$01
    sta TRDIRTY
    rts

; A = dir (0 down, 1 up): moves the song cursor.
tr_smove:
    sep #$20
    .as
    rep #$10
    .xl
    sta TMOV_DIR
    lda SN
    sta TMOV_N
    lda SCUR
    sta TMOV_CUR
    lda STOP
    sta TMOV_TOP
    jsr tr_mv
    lda TMOV_CUR
    sta SCUR
    lda TMOV_TOP
    sta STOP
    lda #$01
    sta TRDIRTY
    rts

; Horizon view: song names use the navy sprite palette (5), and the playing song the crimson one (6),
; so they read on the sky. Exits .as .xl.
tr_attr:
    lda ST_PERSP
    beq tra_done
    lda TRNA
    cmp #$32
    bne tra_playing
    lda #$3a
    sta TRNA
    rts
tra_playing:
    cmp #$36
    bne tra_done
    lda #$3c
    sta TRNA
tra_done:
    rts

; One column: TRCN entries from TRCTOP, TRCX on screen. Games when TRCSONG = 0, songs otherwise.
tr_col:
    sep #$20
    .as
    rep #$10
    .xl
    lda TRCN
    cmp #$05
    bcc trc_n
    lda #$05
trc_n:
    sta TRCROWS
    stz TRCR
trc_row:
    lda TRCR
    jsr tr_rowy
    sta TRNY
    lda TRCTOP
    clc
    adc TRCR
    cmp TRCN
    bcc trc_idx
    sec
    sbc TRCN
trc_idx:
    clc
    adc TRCBASE
    sta TRCJ
    lda TRCX
    sta TRNX
    lda TRCSONG
    bne trc_song
    lda TRCJ
    jsr tb_game
    lda #$30
    sta TRNA
    lda TRCJ
    cmp TRPG
    bne trc_name
    lda #$36
    sta TRNA
    bra trc_name
trc_song:
    lda #$32
    sta TRNA
    lda TRCJ
    cmp TRPJ
    bne trc_scroll
    lda #$36
    sta TRNA
trc_scroll:
    jsr tr_attr
    lda TRCJ
    cmp TRPJ
    bne trc_plain
    lda TRCJ
    jsr tr_entry_len
    beq trc_plain
    lda TRCJ
    jsr tr_scroll_ptr
    bra trc_name
trc_plain:
    lda TRCJ
    jsr tb_song
trc_name:
    jsr tb_name
    inc TRCR
    lda TRCR
    cmp TRCROWS
    bcs trc_end
    jmp trc_row
trc_end:
    rts

; Cursor sprite ('>', tile 30): at the game column's left edge, or just left of the songs column.
tr_cursor:
    sep #$20
    .as
    rep #$10
    .xl
    lda TRFOC
    bne trk_song
    lda TRN
    beq trk_done
    lda GCUR
    sec
    sbc GTOP
    jsr tr_rowy
    sta TRNY
    stz TRNX
    bra trk_put
trk_song:
    lda SN
    beq trk_done
    lda SCUR
    sec
    sbc STOP
    jsr tr_rowy
    sta TRNY
    lda #112
    sta TRNX
trk_put:
    lda #$34
    sta TRNA
    lda #30
    jsr oam_put
trk_done:
    rts

; Rebuilds the sprite table from the tree state (main loop, when TRDIRTY).
tr_build_oam:
    sep #$20
    .as
    rep #$10
    .xl
    jsr tr_clear
    stz TRNI
    lda TRN
    beq tbo_songs
    stz TRCSONG
    lda #$08
    sta TRCX
    stz TRCBASE
    lda TRN
    sta TRCN
    lda GTOP
    sta TRCTOP
    jsr tr_col
tbo_songs:
    lda SN
    beq tbo_cursor
    lda #$01
    sta TRCSONG
    lda #120
    sta TRCX
    lda SF
    sta TRCBASE
    lda SN
    sta TRCN
    lda STOP
    sta TRCTOP
    jsr tr_col
tbo_cursor:
    jsr tr_cursor
    rts

; Copies the OAM table ($0A00-$0C1F, 544 bytes) to the PPU. Runs in the NMI.
tr_oam_dma:
    sep #$20
    .as
    rep #$10
    .xl
    stz $2102
    stz $2103
    stz $4360
    lda #$04
    sta $4361
    lda #$00
    sta $4362
    lda #$0a
    sta $4363
    stz $4364
    lda #$20
    sta $4365
    lda #$02
    sta $4366
    lda #$40
    sta $420b
    rts

; Enter Mode 7: starts from the playing song (if any), or from the first game.
tr_init:
    sep #$20
    .as
    rep #$10
    .xl
    stz TRFOC
    lda #$ff
    sta TRPJ
    sta TRPG
    stz TRSCT
    ldx #$00ff
tri_clr:
    stz TRSPOS,x
    dex
    bpl tri_clr
    stz GCUR
    stz GTOP
    lda #20
    sta CLDBASE
    lda #150
    sta CLDBASE+1
    lda #70
    sta CLDBASE+2
    lda #200
    sta CLDBASE+3
    rep #$20
    .al
    lda #M7_TREE
    sta TBP
    sep #$20
    .as
    lda #M7_BANK
    sta TBP+2
    ldy #$0000
    lda [TBP],y
    sta TRN
    iny
    lda [TBP],y
    sta TRSS
    lda TRSS
    beq ti_none
    lda PSTATE
    cmp #$01
    beq ti_has
    cmp #$02
    beq ti_has
    jmp ti_none
ti_has:
    rep #$30
    .al
    .xl
    lda PLAYBANK
    and #$00ff
    tax
    sep #$20
    .as
    lda bank_base,x
    clc
    adc PLAYHERE
    sta TRG
    stz TRCR
ti_loop:
    lda TRCR
    jsr tb_song
    ldy #$000c
    lda [TBP],y
    cmp TRG
    beq ti_found
    inc TRCR
    lda TRCR
    cmp TRSS
    bcc ti_loop
ti_none:
    stz GCUR
    stz GTOP
    jsr tr_reset_songs
    jsr tr_build_oam
    stz TRDIRTY
    rts
ti_found:
    lda TRCR
    sta TRPJ
    ldy #$000f
    lda [TBP],y
    sta TRPG
    sta GCUR
    sta TMOV_CUR
    lda TRN
    sta TMOV_N
    jsr tr_fit
    lda TMOV_TOP
    sta GTOP
    jsr tr_reset_songs
    lda TRPJ
    sec
    sbc SF
    sta SCUR
    sta TMOV_CUR
    lda SN
    sta TMOV_N
    jsr tr_fit
    lda TMOV_TOP
    sta STOP
    jsr tr_build_oam
    stz TRDIRTY
    rts

; A = song record: plays it and points the box, the bank and the highlight at it.
tr_play_rec:
    sep #$20
    .as
    rep #$10
    .xl
    sta TRPJ
    jsr tb_song
    ldy #$000c
    lda [TBP],y
    sta UI_SELECTED
    ldy #$000d
    lda [TBP],y
    sta TGTBANK
    sta BANKSEL
    ldy #$000e
    lda [TBP],y
    sta TARGET
    sta CURSOR
    stz TARGET+1
    ldy #$000f
    lda [TBP],y
    sta TRPG
    sta GCUR
    jsr tr_reset_songs
    lda TRPJ
    sec
    sbc SF
    sta SCUR
    sta TMOV_CUR
    lda SN
    sta TMOV_N
    jsr tr_fit
    lda TMOV_TOP
    sta STOP
    jsr tr_build_oam
    jsr fix_lstart
    jmp dc_play_go

; A: plays the first song of the game in the game column, or the selected song.
tr_play_sel:
    sep #$20
    .as
    rep #$10
    .xl
    lda SN
    bne tps_go
    rts
tps_go:
    lda TRFOC
    bne tps_song
    lda SF
    jmp tr_play_rec
tps_song:
    lda SF
    clc
    adc SCUR
    jmp tr_play_rec

; A = 0 next, 1 previous: steps through the playing game's songs, wrapping inside the game.
tr_step:
    sep #$20
    .as
    rep #$10
    .xl
    sta TMOV_DIR
    lda TRPG
    cmp #$ff
    bne ts_go
    rts
ts_go:
    lda TRPG
    jsr tb_game
    ldy #$000c
    lda [TBP],y
    sta TRCF
    ldy #$000d
    lda [TBP],y
    sta TRCC
    lda TRPJ
    sec
    sbc TRCF
    sta TRCR
    lda TMOV_DIR
    bne ts_prev
    lda TRCR
    inc a
    cmp TRCC
    bcc ts_set
    lda #$00
    bra ts_set
ts_prev:
    lda TRCR
    bne ts_dec
    lda TRCC
ts_dec:
    dec a
ts_set:
    clc
    adc TRCF
    jmp tr_play_rec

; Button events in Mode 7 (X is the chord key for the mode toggles, so X-held input is ignored).
tree_events:
    sep #$20
    .as
    rep #$10
    .xl
    lda M7FLY
    beq te_xgate
    jmp fly_events
te_xgate:
    lda JOYPREV
    and #$40
    beq te_y
    rts
; Y toggles flying mode (the tree is replaced by NOW FLYING).
te_y:
    lda TMP+1
    and #$40
    beq te_b
    lda #$01
    sta M7FLY
    rts
; B hides the tree and shows the sky with clouds.
te_b:
    lda TMP+1
    and #$80
    beq te_hide_gate
    lda M7HIDE
    eor #$01
    sta M7HIDE
    lda #$01
    sta TRDIRTY
    rts
; While hidden, only Start and L/R work.
te_hide_gate:
    lda M7HIDE
    beq te_left
    jmp te_start
te_left:
    lda TMP+1
    and #$02
    beq te_right
    stz TRFOC
    lda #$01
    sta TRDIRTY
te_right:
    lda TMP+1
    and #$01
    beq te_up
    lda SN
    beq te_up
    lda #$01
    sta TRFOC
    sta TRDIRTY
te_up:
    lda TMP+1
    and #$08
    beq te_down
    lda #$01
    jsr te_move
te_down:
    lda TMP+1
    and #$04
    beq te_a
    lda #$00
    jsr te_move
te_a:
    lda TMP
    and #$80
    beq te_start
    jmp tr_play_sel
te_start:
    lda TMP+1
    and #$10
    beq te_l
    lda PSTATE
    cmp #$01
    beq te_pause
    cmp #$02
    beq te_pause
    jmp tr_play_sel
te_pause:
    lda #$04
    sta CMD
    rts
te_l:
    lda TMP
    and #$20
    beq te_r
    lda #$01
    jmp tr_step
te_r:
    lda TMP
    and #$10
    beq te_done
    lda #$00
    jmp tr_step
te_done:
    rts

; A = dir: moves whichever column has focus.
te_move:
    sep #$20
    .as
    pha
    lda TRFOC
    bne te_m_song
    pla
    jmp tr_gmove
te_m_song:
    pla
    jmp tr_smove

; Flying mode: Y leaves flying, SELECT cycles to transform, Start plays/pauses.
; Other buttons are not used yet (L/R/Left/Right/A are no-ops).
fly_events:
    sep #$20
    .as
    rep #$10
    .xl
    lda TMP+1
    and #$40
    beq fe_select
    stz M7FLY
    lda #$01
    sta TRDIRTY
    rts
fe_select:
    lda TMP+1
    and #$20
    beq fe_start
    stz M7FLY
    jmp do_m7_transform
fe_start:
    lda TMP+1
    and #$10
    beq fe_done
    lda PSTATE
    cmp #$01
    beq fe_pause
    cmp #$02
    beq fe_pause
    jmp tr_play_sel
fe_pause:
    lda #$04
    sta CMD
fe_done:
    rts

; Per frame: M7FSTEP = roll step. Flying: base 1, Up/B +3, X +4 more, Down reverses.
m7_fly_step:
    sep #$20
    .as
    rep #$10
    .xl
    rep #$20
    .al
    lda #$0001
    sta M7FSTEP
    sep #$20
    .as
    lda M7FLY
    beq mfs_done
    lda JOYPREV+1
    and #$88
    beq mfs_x
    rep #$20
    .al
    lda M7FSTEP
    clc
    adc #$0003
    sta M7FSTEP
    sep #$20
    .as
mfs_x:
    lda JOYPREV
    and #$40
    beq mfs_down
    rep #$20
    .al
    lda M7FSTEP
    clc
    adc #$0004
    sta M7FSTEP
    sep #$20
    .as
mfs_down:
    lda JOYPREV+1
    and #$04
    beq mfs_done
    rep #$20
    .al
    lda #$fffd
    sta M7FSTEP
    sep #$20
    .as
mfs_done:
    rts

; Sky screen (B hidden, or flying): clouds drift, and NOW FLYING blinks in the song zone.
; Text is drawn first so the clouds (higher OAM index) sit behind it.
sky_build_oam:
    sep #$20
    .as
    rep #$10
    .xl
    lda FRAME
    and #$03
    bne sbo_clear
    ldx #$0003
sbo_drift:
    lda CLDBASE,x
    inc a
    cmp #$f0
    bcc sbo_store
    lda #$00
sbo_store:
    sta CLDBASE,x
    dex
    bpl sbo_drift
sbo_clear:
    jsr tr_clear
    stz TRNI
    lda M7FLY
    beq sbo_clouds
    lda FRAME
    and #$20
    bne sbo_clouds
    lda #$36
    sta TRNA
    lda #144
    sta TRNX
    lda #30
    sta TRNY
    ldy #$0000
sbo_fly:
    lda now_flying,y
    phy
    jsr oam_put
    ply
    lda TRNX
    clc
    adc #8
    sta TRNX
    iny
    cpy #10
    bne sbo_fly
sbo_clouds:
    lda #$38
    sta TRNA
    ldx #$0000
sbo_cloud:
    phx
    lda CLDBASE,x
    sta SKYX
    lda tr_cloud_y,x
    sta SKYY
    ldy #$0000
sbo_part:
    lda sky_dx,y
    clc
    adc SKYX
    sta TRNX
    lda sky_dy,y
    clc
    adc SKYY
    sta TRNY
    tya
    clc
    adc #95
    jsr oam_put
    iny
    cpy #6
    bne sbo_part
    plx
    inx
    cpx #4
    bne sbo_cloud
    rts

; NOW FLYING tile codes (ASCII - 32).
now_flying:
    .byte 46, 47, 55, 0, 38, 44, 57, 41, 46, 39
; Cloud sprite layout: 6 tiles, 3 across by 2 down.
sky_dx:
    .byte 0, 8, 16, 0, 8, 16
sky_dy:
    .byte 0, 0, 0, 8, 8, 8
tr_cloud_y:
    .byte 10, 28, 6, 40
