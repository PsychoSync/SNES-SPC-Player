; Reflections scene: Mode 0 song list on lines 8..63, Mode 7 floor below,
; and four independently paletted, staggered objects with mirrored OBJ reflections.
; Generated art, sprite templates and motion tracks live in bank $FF.
;
; Mode 7 uses VRAM words $0000-$3FFF for its map and characters, so the sprite
; tiles sit above them at word $4000 (OBJSEL name base 2).
; HDMA 0/1 write A/B and C/D, 2 resets CGRAM and 3/4 shade text/floor colors.
; HDMA 5 switches video modes/maps; 6 switches list/floor scroll offsets.
; OBJ palettes 4-7 half-add the floor on the sub screen for reflections.
        .al
        .xl
GX_SCROLL_STEP   = 1             ; texels the floor moves towards the viewer per frame
GX_CAM_BASE      = 512           ; texture row under the camera at the start

gx_cycle:                       ; Select toggles text views, or leaves the scene.
        lda     GX_MODE
        cmp     #GX_SCENE
        bne     gx_toggle_text
        stz     GX_MODE
        jsr     gx_leave
        bra     gx_text_now
gx_toggle_text:
        eor     #1
        sta     GX_MODE
gx_text_now:
        lda     VBL_CNT
        sta     LIST_ANIM_T
        stz     SPECTRUM_ON
        lda     LIST_HEIGHT
        cmp     #LIST_ROWS
        bne     gx_text_done           ; bars stay off until the divider finishes rising
        ldx     #1                      ; spectrum on only in the first text mode
        lda     GX_MODE
        beq     gx_spec_set
        ldx     #0
gx_spec_set:
        stx     SPECTRUM_ON
        jmp     spec_visibility
gx_text_done:
        rts

gx_start_scene:
        lda     #GX_SCENE
        sta     GX_MODE
        jmp     gx_enter

; Switches the screen to the scene: Mode 7, OBJ tiles, palettes, HDMA.
gx_enter:
        sep     #$20
        .as
        lda     #$80
        sta     $2100                   ; forced blank while VRAM changes
        stz     $420C                   ; no HDMA while its tables are rebuilt
        stz     $2105                   ; HDMA switches from the text band to Mode 7
        lda     #$74
        sta     $2107                   ; blank BG1 map above the song list
        lda     #$06
        sta     $210B                   ; Mode 0 2bpp font at VRAM word $6000
        lda     #$11
        sta     $212C                   ; BG1 and OBJ in both modes
        lda     #$62
        sta     $2101                   ; OBJ names at word $4000, 16x16 / 32x32 sprites (size 3)
        lda     #$80
        sta     $2115                   ; VRAM increments after the high byte
        stz     $211A                   ; no flip
        stz     $211B                   ; the matrix is written by HDMA on every line (tables in cubic_scene.json)
        stz     $211B
        stz     $211C
        stz     $211C
        stz     $211D
        stz     $211D
        stz     $211E
        stz     $211E
        stz     $211F
        lda     #$02
        sta     $211F                   ; centre X = 512, the texture centre (low byte, then high)
        stz     $2120
        lda     #$02
        sta     $2120                   ; centre Y = 512
        lda     #$80
        sta     $210D
        lda     #$01
        sta     $210D                   ; HOFS = 384, so screen x = 128 is texture column 512
        lda     #$08
        sta     $210E
        lda     #$02
        sta     $210E                   ; VOFS = 520: line 56 is the vanishing point (see gfx_scene.matrix_line)
        stz     $212D                   ; sub screen is set with the colour math below
        rep     #$30
        .al
        .xl
        stz     GX_SCROLL
        lda     #4
        sta     GX_STEER
        stz     GX_TURN_T
        jsr     gx_floor_vram
        lda     #$4000
        sta     $2116
        lda     #(GFX_OBJ_TILES & $FFFF)
        ldy     #16384
        jsr     gx_dma_vram
        lda     #$6000
        sta     $2116
        lda     #(GFX_TEXT_FONT & $FFFF)
        ldy     #8192
        jsr     gx_dma_vram
        sep     #$20
        .as
        lda     #$80
        sta     $2121                   ; CGRAM 128: OBJ palettes
        rep     #$20
        .al
        lda     #(GFX_PAL_OBJ & $FFFF)
        ldy     #256
        jsr     gx_dma_cgram
        sep     #$20
        .as
        stz     $2121                   ; CGRAM 0: backdrop, floor colours
        rep     #$20
        .al
        lda     #(GFX_PAL_FLOOR & $FFFF)
        ldy     #8
        jsr     gx_dma_cgram
        stz     GX_DX
        stz     GX_DY
        stz     FOCUS
        stz     HOLD16
        stz     REP16
        jsr     gx_list_init
        jsr     gx_wram_buf
        lda     #(GFX_OAM_INIT & $FFFF)
        ldy     #544
        jsr     gx_dma_to_wram
        stz     GX_SOFF
        stz     GX_TRACK_T
        jsr     gx_oam
        sep     #$20
        .as
        lda     #$03
        sta     $4300                   ; ch0: matrix A, two writes to $211B per line (direct table)
        lda     #$1B
        sta     $4301
        lda     #$03
        sta     $4310                   ; ch1: matrix D, two writes to $211E per line
        lda     #$1D
        sta     $4311
        stz     $4320                   ; ch2: CGRAM address, one write to $2121 per line
        lda     #$21
        sta     $4321
        lda     #$02
        sta     $4330                   ; ch3: blue floor colour, two writes to $2122 per line
        lda     #$22
        sta     $4331
        lda     #$02
        sta     $4340                   ; ch4: grey floor colour, two writes to $2122 per line
        lda     #$22
        sta     $4341
        lda     #$04
        sta     $4350                   ; ch5: BGMODE, MOSAIC, BG1SC, BG2SC
        lda     #$05
        sta     $4351
        lda     #$03
        sta     $4360                   ; ch6: BG1/Mode 7 HOFS and VOFS
        lda     #$0D
        sta     $4361
        lda     #(GX_SPLIT_BUF & $FF)
        sta     $4362
        lda     #((GX_SPLIT_BUF >> 8) & $FF)
        sta     $4363
        lda     #$7F
        sta     $4364
        lda     #$FF
        sta     $4304                   ; all tables are in bank $FF
        sta     $4314
        sta     $4324
        sta     $4334
        sta     $4344
        sta     $4354
        lda     #((GFX_ROT_AB + 4*GFX_COUNT_ROTATION_TABLE) & $FF)
        sta     $4302
        lda     #(((GFX_ROT_AB + 4*GFX_COUNT_ROTATION_TABLE) >> 8) & $FF)
        sta     $4303
        lda     #((GFX_ROT_CD + 4*GFX_COUNT_ROTATION_TABLE) & $FF)
        sta     $4312
        lda     #(((GFX_ROT_CD + 4*GFX_COUNT_ROTATION_TABLE) >> 8) & $FF)
        sta     $4313
        lda     #(GFX_CG_ADDR & $FF)
        sta     $4322
        lda     #((GFX_CG_ADDR >> 8) & $FF)
        sta     $4323
        lda     #(GFX_CG_BLUE & $FF)
        sta     $4332
        lda     #((GFX_CG_BLUE >> 8) & $FF)
        sta     $4333
        lda     #(GFX_CG_GREY & $FF)
        sta     $4342
        lda     #((GFX_CG_GREY >> 8) & $FF)
        sta     $4343
        lda     #(GFX_HDMA_MODE & $FF)
        sta     $4352
        lda     #((GFX_HDMA_MODE >> 8) & $FF)
        sta     $4353
        lda     #$02
        sta     $2130                   ; colour math source: the sub screen (BG1 = the floor), never clipped
        lda     #$50
        sta     $2131                   ; half add, OBJ only (palettes 4-7 are the reflection)
        lda     #$01
        sta     $212D                   ; sub screen: BG1, the floor under the reflection
gx_vblank_wait:                 ; enabling HDMA mid-frame corrupted CGRAM 0 on the first line, so wait for vblank
        lda     $4212
        bpl     gx_vblank_wait
        lda     #$7F
        sta     $420C                   ; enable ch0-6
        lda     #$0F
        sta     $2100                   ; screen on
        rep     #$30
        .al
        .xl
        lda     VBL_CNT
        sta     GX_START_VBL
        rts

; Back to the text screen: forced blank, text PPU setup, font and palette reload.
gx_leave:
        sep     #$20
        .as
        lda     #$80
        sta     $2100
        stz     $420C
        stz     $2101
        rep     #$30
        .al
        .xl
        jsr     ui_compact
        jsr     init_ppu
        jsr     init_vram
        sep     #$20
        .as
        lda     #$0F
        sta     $2100
        rep     #$30
        .al
        .xl
        rts

; Start of each frame in the scene, after vblank: the floor moves GX_SCROLL_STEP texels towards the
; viewer. The camera row (M7Y) and VOFS (camera row + 8, see gfx_scene.matrix_line) move together,
; so the per-line matrix never changes. GX_SCROLL is the offset from GX_CAM_BASE, 0..1023.
gx_frame:
        rep     #$30
        .al
        .xl
        jsr     gx_oam                  ; the sprites built last frame go out at the start of vblank
        jsr     gx_list_upload
        lda     #0
        ldx     GX_STEER
gx_matrix_offset:
        cpx     #0
        beq     gx_matrix_ready
        clc
        adc     #GFX_COUNT_ROTATION_TABLE
        dex
        bra     gx_matrix_offset
gx_matrix_ready:
        pha
        clc
        adc     #(GFX_ROT_AB & $FFFF)
        sta     $4302
        pla
        clc
        adc     #(GFX_ROT_CD & $FFFF)
        sta     $4312
        lda     GX_SCROLL
        clc
        adc     #GX_SCROLL_STEP
        and     #$03FF
        sta     GX_SCROLL
        clc
        adc     #GX_CAM_BASE
        and     #$03FF
        pha                             ; the camera row
        sep     #$20
        .as
        sta     $2120                   ; M7Y, low byte then high byte
        xba
        sta     $2120
        rep     #$20
        .al
        pla
        clc
        adc     #8                      ; VOFS = camera row + 8 (LOOKAHEAD - VANISH), plus the shake
        adc     GX_DY
        and     #$1FFF                  ; keep the signed camera-relative offset across texture wrap
        sep     #$20
        .as
        sta     $210E
        xba
        sta     $210E
        rep     #$20
        .al
        lda     #384                    ; HOFS = 384 plus the shake
        clc
        adc     GX_DX
        and     #$03FF
        sep     #$20
        .as
        sta     $210D
        xba
        sta     $210D
        rep     #$30
        .al
        .xl
        jsr     gx_split_scroll
        jsr     gx_objects
        jsr     gx_list_tick
        rep     #$30
        .al
        .xl
        rts

gx_objects:
        lda     VBL_CNT
        sec
        sbc     GX_START_VBL
        ldx     GX_TRACK_T
        cpx     #GFX_COUNT_FRAMES-1      ; once settled, do not restart on the NMI counter wrap
        beq     go_time
        cmp     #GFX_COUNT_FRAMES
        bcc     go_time
        lda     #GFX_COUNT_FRAMES-1
go_time:
        cpx     #GFX_COUNT_FRAMES-1
        bne     go_save_time
        txa
go_save_time:
        sta     GX_TRACK_T
        asl     a
        asl     a
        asl     a
        asl     a
        sta     GX_SOFF
        tax
        lda     GFX_OBJ_TRACKS+8,x
        sta     GX_DX
        lda     GFX_OBJ_TRACKS+10,x
        sta     GX_DY
        lda     GFX_OBJ_TRACKS+12,x
        sta     U3                      ; landed-object mask
        lda     GFX_OBJ_TRACKS+14,x
        sta     U4                      ; active-object mask: other impacts cannot reveal waiting sprites
        stz     U0                      ; template offset
        stz     U1                      ; OAM offset
go_sprite:
        ldx     U0
        lda     GFX_OBJ_TEMPLATES+6,x
        and     #$00FF
        beq     go_active
        and     U4
        beq     go_hidden
go_active:
        lda     GFX_OBJ_TEMPLATES+4,x
        and     #$00FF
        cmp     #$00FF
        beq     go_static
        clc
        adc     GX_SOFF
        tax
        lda     GFX_OBJ_TRACKS,x
        sta     U2
        ldx     U0
        lda     GFX_OBJ_TEMPLATES+5,x
        and     #$00FF
        beq     go_position
        and     U3
        beq     go_hidden
        lda     U2
        eor     #$FFFF
        inc     a
        sta     U2
        bra     go_position
go_static:
        stz     U2
go_position:
        lda     GFX_OBJ_TEMPLATES+1,x
        and     #$00FF
        clc
        adc     U2
        clc
        adc     GX_DY
        bmi     go_above
        cmp     #224
        bcc     go_y
        bra     go_hidden
go_above:
        cmp     #$FFF1                  ; partially visible 16x16 sprites wrap at -15..-1
        bcs     go_y
go_hidden:
        lda     #224
go_y:
        sta     U6
        lda     GFX_OBJ_TEMPLATES+2,x
        sta     U7
        sep     #$20
        .as
        lda     GFX_OBJ_TEMPLATES,x
        clc
        adc     GX_DX
        sta     U5
        ldx     U1
        lda     U6
        sta     OAM_BUF+1,x
        lda     U5
        sta     OAM_BUF,x
        rep     #$20
        .al
        lda     U7
        sta     OAM_BUF+2,x
        lda     U1
        clc
        adc     #4
        sta     U1
        lda     U0
        clc
        adc     #8
        sta     U0
        cmp     #(GFX_COUNT_OBJECTS * 8)
        beq     go_done
        jmp     go_sprite
go_done:
        rts

; HDMA switches the shared BG1/Mode 7 scroll registers at the text/floor boundary.
gx_split_scroll:
        lda     GX_DX
        sta     GX_SPLIT_BUF+1
        lda     #$FFF7                  ; map row 0 starts at screen y=8 (BG scroll adds one)
        clc
        adc     GX_DY
        sta     GX_SPLIT_BUF+3
        lda     #384
        clc
        adc     GX_DX
        sta     GX_SPLIT_BUF+6
        sta     GX_SPLIT_BUF+11
        lda     GX_SCROLL
        clc
        adc     #GX_CAM_BASE
        and     #$03FF
        clc
        adc     #8
        clc
        adc     GX_DY
        and     #$1FFF
        sta     GX_SPLIT_BUF+8
        sta     GX_SPLIT_BUF+13
        rts

gx_list_init:
        stz     GX_LIST_TOP
        lda     #$FFFF
        sta     GX_LIST_SEL
        lda     #0
        ldx     #2046
gli_clear:
        sta     GX_TEXT_MAP,x
        dex
        dex
        bpl     gli_clear
        lda     #$7400
        sta     $2116
        lda     #(GX_TEXT_MAP & $FFFF)
        ldy     #2048
        jsr     gx_text_dma
        jsr     gx_list_tick
        lda     #$7800
        sta     $2116
        lda     #(GX_TEXT_MAP & $FFFF)
        ldy     #2048
        jsr     gx_text_dma
        lda     #$FFFF
        sta     GX_LIST_DMA
        sep     #$20
        .as
        lda     #64
        sta     GX_SPLIT_BUF
        lda     #127
        sta     GX_SPLIT_BUF+5
        lda     #33
        sta     GX_SPLIT_BUF+10
        lda     #0
        sta     GX_SPLIT_BUF+15
        rep     #$20
        .al
        jmp     gx_split_scroll

gx_list_tick:
        lda     CURSOR
        cmp     GX_LIST_SEL
        beq     glt_done
        sta     GX_LIST_SEL
        cmp     GX_LIST_TOP
        bcc     glt_top
        sec
        sbc     GX_LIST_TOP
        cmp     #4
        bcc     glt_render
        lda     CURSOR
        sec
        sbc     #3
glt_top:
        sta     GX_LIST_TOP
glt_render:
        lda     GX_LIST_TOP
        sta     GX_LIST_NEXT
        stz     U4
glt_row:
        jsr     gx_list_render
        lda     U4
        clc
        adc     #128
        sta     U4
        cmp     #512
        bne     glt_row
        stz     GX_LIST_DMA
glt_done:
        rts

; Render a numbered title into row offset U4, clipped to columns 2..29 (224 pixels).
gx_list_render:
        stz     U5
        lda     #$2020
        ldx     #26
glr_blank:
        sta     LINE_BUF,x
        dex
        dex
        bpl     glr_blank
        lda     GX_LIST_NEXT
        cmp     N_SONGS
        bcs     glr_ready
        cmp     CURSOR
        bne     glr_normal
        ldx     #$0100                  ; second glyph bank uses the blue text color
        stx     U5
glr_normal:
        sta     TMP_A
        asl     a
        asl     a
        tax
        lda     numtext,x
        sta     LINE_BUF
        lda     numtext+2,x
        sta     LINE_BUF+2
        jsr     calc_rec_ptr
        ldy     #8
        ldx     #4
glr_title:
        lda     [REC_PTR],y
        sta     LINE_BUF,x
        iny
        iny
        inx
        inx
        cpx     #28
        bne     glr_title
glr_ready:
        lda     U4
        clc
        adc     #4
        tax
        ldy     #0
glr_copy:
        lda     LINE_BUF,y
        and     #$00FF
        ora     U5
        sta     GX_TEXT_MAP,x
        inx
        inx
        iny
        cpy     #28
        bne     glr_copy
        inc     GX_LIST_NEXT
        rts

gx_list_upload:
        lda     GX_LIST_DMA
        cmp     #$FFFF
        beq     glu_done
        lda     #$7800
        sta     $2116
        lda     #(GX_TEXT_MAP & $FFFF)
        ldy     #448
        jsr     gx_text_dma
        lda     #$FFFF
        sta     GX_LIST_DMA
glu_done:
        rts

; Channel 7 is shared synchronously by scene OAM, text-map and song-staging DMA.
gx_text_dma:
        sta     $4372
        sty     $4375
        sep     #$20
        .as
        lda     #$7F
        sta     $4374
        lda     #$01
        sta     $4370
        lda     #$18
        sta     $4371
        lda     #$80
        sta     $420B
        rep     #$20
        .al
        rts

; Up/Down browse songs, A plays; Left/Right steer. Global player controls remain.
gx_input:
        lda     PAD
        eor     PAD_PREV
        and     PAD
        ora     EDGES
        sta     NEWP
        lda     PAD
        and     #$2040
        cmp     #$2040
        bne     gx_no_runner_chord
        lda     NEWP
        and     #$dfbf
        sta     NEWP
gx_no_runner_chord:
        lda     PAD
        and     #$1040
        cmp     #$1040
        bne     gx_no_scene_chord
        lda     NEWP
        and     #$efbf
        sta     NEWP
gx_no_scene_chord:
        jsr     hi_read_direction
        lda     FIRE
        and     #$0C00
        beq     gx_song_done
        cmp     #$0C00
        beq     gx_song_done
        cmp     #$0800
        bne     gx_song_down
        lda     CURSOR
        sec
        sbc     STEP16
        bcs     gx_song_store
        lda     #0
        bra     gx_song_store
gx_song_down:
        lda     N_SONGS
        beq     gx_song_done
        lda     CURSOR
        clc
        adc     STEP16
        cmp     N_SONGS
        bcc     gx_song_store
        lda     N_SONGS
        dec     a
gx_song_store:
        cmp     CURSOR
        beq     gx_song_done
        sta     CURSOR
        jsr     ui_cursor_moved
gx_song_done:
        lda     NEWP
        and     #$0080
        beq     gx_song_not_a
        lda     N_SONGS
        beq     gx_song_not_a
        lda     CURSOR
        sta     PLAY_IDX
        jsr     start_request
gx_song_not_a:
        lda     PAD
        and     #$0300
        beq     gx_turn_idle
        cmp     #$0300
        beq     gx_turn_idle
        lda     GX_TURN_T
        clc
        adc     DELTA
        cmp     #6
        bcc     gx_turn_wait
        stz     GX_TURN_T
        lda     PAD
        and     #$0100
        beq     gx_turn_left
        lda     GX_STEER
        cmp     #8
        bcs     gx_turn_done
        inc     GX_STEER
        bra     gx_turn_done
gx_turn_left:
        lda     GX_STEER
        beq     gx_turn_done
        dec     GX_STEER
        bra     gx_turn_done
gx_turn_wait:
        sta     GX_TURN_T
        bra     gx_turn_done
gx_turn_idle:
        stz     GX_TURN_T
gx_turn_done:
        jmp     hi_global

; Uploads the 128 Mode 7 map rows. The map is the low byte of each VRAM word and the
; characters are the high bytes of the same words, so each row is one 256-byte template
; (128 words) written at word r*128. The template comes from GFX_FLOOR_IDX.
gx_floor_vram:
        ldx     #0
gx_floor_row:
        txa
        .rept 7
        asl     a
        .endrept
        sta     $2116
        lda     GFX_FLOOR_IDX,x
        and     #$00FF
        xba
        clc
        adc     #(GFX_FLOOR_TPL & $FFFF)
        ldy     #256
        jsr     gx_dma_vram
        inx
        cpx     #128
        bne     gx_floor_row
        rts

; Entry-only DMA channel 0 from bank $FF to VRAM ($2118/$2119). A = source, Y = bytes.
; The caller sets the VRAM address.
gx_dma_vram:
        sta     $4302
        sty     $4305
        sep     #$20
        .as
        lda     #$FF
        sta     $4304
        lda     #$01
        sta     $4300
        lda     #$18
        sta     $4301
        lda     #$01
        sta     $420B
        rep     #$20
        .al
        rts

; DMA channel 0 from bank $FF to CGRAM ($2122). A = source, Y = bytes.
gx_dma_cgram:
        sta     $4302
        sty     $4305
        sep     #$20
        .as
        lda     #$FF
        sta     $4304
        stz     $4300
        lda     #$22
        sta     $4301
        lda     #$01
        sta     $420B
        rep     #$20
        .al
        rts

; DMA channel 0 from bank $FF to OAM data ($2104). A = source, Y = bytes.
gx_dma_oam:
        sta     $4302
        sty     $4305
        sep     #$20
        .as
        lda     #$FF
        sta     $4304
        stz     $4300
        lda     #$04
        sta     $4301
        lda     #$01
        sta     $420B
        rep     #$20
        .al
        rts

; OAM: DMA the buffer (OAM_BUF, built by gx_frame) to the OAM. Vblank only.
gx_oam:
        sep     #$20
        .as
        stz     $2102
        stz     $2103
        rep     #$20
        .al
        lda     #(OAM_BUF & $FFFF)
        ldy     #544
        sta     $4372                   ; channel 7: channels 0-6 hold the HDMA tables
        sty     $4375
        sep     #$20
        .as
        lda     #(OAM_BUF >> 16)
        sta     $4374
        stz     $4370                   ; one register, from WRAM to OAMDATA
        lda     #$04
        sta     $4371
        lda     #$80
        sta     $420B
        rep     #$30
        .al
        .xl
        rts

; WRAM write address ($2181-$2183) of the OAM buffer, and of the dice entries inside it.
gx_wram_buf:
        sep     #$20
        .as
        lda     #(OAM_BUF & $FF)
        sta     $2181
        lda     #((OAM_BUF >> 8) & $FF)
        sta     $2182
        lda     #((OAM_BUF >> 16) & $01)
        sta     $2183
        rep     #$30
        .al
        .xl
        rts

; DMA from ROM (bank $FF) to WRAM through $2180. A = source (low 16 bits), Y = bytes.
gx_dma_to_wram:                 ; channel 7 (see gx_oam)
        sta     $4372
        sty     $4375
        sep     #$20
        .as
        lda     #$FF
        sta     $4374
        stz     $4370
        lda     #$80
        sta     $4371
        sta     $420B
        rep     #$30
        .al
        .xl
        rts
