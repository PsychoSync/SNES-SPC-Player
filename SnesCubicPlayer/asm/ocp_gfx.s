; CUBIC scene (graphics mode 2): a Mode 7 floor, the CUBIC logo as three 64x64
; sprites and a spinning dice. The art lives in bank $FF (tools/gfx_scene.py);
; build_rom.py passes the CPU address of each part as a GFX_* define.
;
; Mode 7 uses VRAM words $0000-$3FFF for its map and characters, so the sprite
; tiles sit above them at word $4000 (OBJSEL name base 2). The dice frame is
; streamed in as 8 rows of 8 tiles, 16 tiles apart, at word $5000 (name table 1).
; Every vblank the CPU rewrites the per-line vertical offset table in WRAM (the
; floor scrolls); the HDMA channels read it from there. HDMA channel 4 writes a
; fixed colour per line (colour math on the floor), so the floor fades to black at the horizon.

; Mode 7 floor: texel rows scroll by GX_SCROLL_STEP per frame.
        .al
        .xl
GX_SCROLL_STEP  = 2
GX_DICE_TICKS   = 4             ; vblanks per dice frame
GX_VTAB         = $7F2200       ; WRAM bank $7F: HDMA table for the vertical offset (673 bytes, free area after SPC_DSP)

gx_cycle:                       ; Select: text + spectrum, text, scene, back to the start
        lda     GX_MODE
        inc     a
        cmp     #3
        bcc     gx_cycle_set
        lda     #GX_TEXT_SPEC
gx_cycle_set:
        tax
        lda     GX_MODE
        stx     GX_MODE
        cpx     #GX_SCENE
        beq     gx_to_scene
        cmp     #GX_SCENE
        bne     gx_text_now
        jsr     gx_leave
gx_text_now:
        ldx     #1                      ; spectrum on only in the first text mode
        lda     GX_MODE
        beq     gx_spec_set
        ldx     #0
gx_spec_set:
        stx     SPECTRUM_ON
        jmp     spec_visibility
gx_to_scene:
        jmp     gx_enter

; Switches the screen to the scene: Mode 7, OBJ tiles, palettes, HDMA.
gx_enter:
        sep     #$20
        .as
        lda     #$80
        sta     $2100                   ; forced blank while VRAM changes
        stz     $420C                   ; no HDMA while its tables are rebuilt
        lda     #$07
        sta     $2105                   ; Mode 7
        lda     #$A2
        sta     $2101                   ; OBJ names at word $4000, 32x32 / 64x64 sprites
        lda     #$80
        sta     $2115                   ; VRAM increments after the high byte
        stz     $211A                   ; no flip
        stz     $211B
        lda     #$01
        sta     $211B                   ; A = 1.0 (HDMA rewrites it on every line)
        stz     $211C
        stz     $211C                   ; B = 0
        stz     $211D
        stz     $211D                   ; C = 0
        stz     $211E
        lda     #$01
        sta     $211E                   ; D = 1.0 (low byte written first)
        stz     $211F
        stz     $211F                   ; centre X = 0
        stz     $2120
        stz     $2120                   ; centre Y = 0
        lda     #$80
        sta     $210D
        lda     #$1F
        sta     $210D                   ; HOFS = -128, so screen x = 128 is texel column 0
        stz     $210E
        stz     $210E                   ; VOFS: HDMA sets it per line
        stz     $212D                   ; no sub screen
        rep     #$30
        .al
        .xl
        stz     GX_SCROLL
        stz     GX_DICE_NO
        jsr     gx_vtab_copy
        jsr     gx_vtab_scroll
        jsr     gx_floor_vram
        lda     #$4000
        sta     $2116
        lda     #(GFX_LOGO_OBJ & $FFFF)
        ldy     #8192
        jsr     gx_dma_vram
        sep     #$20
        .as
        lda     #$80
        sta     $2121                   ; CGRAM 128: OBJ palettes
        rep     #$20
        .al
        lda     #(GFX_PAL_OBJ & $FFFF)
        ldy     #64
        jsr     gx_dma_cgram
        sep     #$20
        .as
        stz     $2121                   ; CGRAM 0: backdrop, floor colours
        rep     #$20
        .al
        lda     #(GFX_PAL_FLOOR & $FFFF)
        ldy     #6
        jsr     gx_dma_cgram
        jsr     gx_oam
        jsr     gx_dice_upload
        lda     #GX_DICE_TICKS-1
        sta     GX_TICK
        sep     #$20
        .as
        lda     #$02
        sta     $4350                   ; ch5: 2 registers written twice, direct table
        lda     #$0E
        sta     $4351                   ; $210E (VOFS)
        lda     #(GX_VTAB & $FF)
        sta     $4352
        lda     #((GX_VTAB >> 8) & $FF)
        sta     $4353
        lda     #((GX_VTAB >> 16) & $FF)
        sta     $4354                   ; table in WRAM bank $7F
        lda     #$02
        sta     $4360                   ; ch6: matrix A
        lda     #$1B
        sta     $4361                   ; $211B
        lda     #(GFX_HDMA_A & $FF)
        sta     $4362
        lda     #((GFX_HDMA_A >> 8) & $FF)
        sta     $4363
        lda     #$FF
        sta     $4364
        stz     $4370                   ; ch7: TM, one register
        lda     #$2C
        sta     $4371                   ; $212C
        lda     #(GFX_HDMA_TM & $FF)
        sta     $4372
        lda     #((GFX_HDMA_TM >> 8) & $FF)
        sta     $4373
        lda     #$FF
        sta     $4374
        stz     $4340                   ; ch4: COLDATA, one register, direct table
        lda     #$32
        sta     $4341                   ; $2132
        lda     #(GFX_HDMA_FADE & $FF)
        sta     $4342
        lda     #((GFX_HDMA_FADE >> 8) & $FF)
        sta     $4343
        lda     #$FF
        sta     $4344
        stz     $2130                   ; colour math: fixed colour, never clipped
        lda     #$81
        sta     $2131                   ; subtract the fixed colour from BG1 only (sprites keep their colour)
        lda     #$F0
        sta     $420C                   ; enable ch4-7
        lda     #$0F
        sta     $2100                   ; screen on
        rep     #$30
        .al
        .xl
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

; Start of each frame in the scene, after vblank: scroll, then the dice frame.
gx_frame:
        lda     GX_SCROLL
        clc
        adc     #GX_SCROLL_STEP
        and     #$03FF
        sta     GX_SCROLL
        jsr     gx_vtab_scroll
        lda     GX_TICK
        beq     gx_frame_dice
        dec     GX_TICK
        rts
gx_frame_dice:
        lda     #GX_DICE_TICKS-1
        sta     GX_TICK
        lda     GX_DICE_NO
        inc     a
        and     #$000F
        sta     GX_DICE_NO
        jmp     gx_dice_upload

; The scene has the same input as the text player for Select, X, L and R.
gx_input:
        lda     PAD
        eor     PAD_PREV
        and     PAD
        ora     EDGES
        sta     NEWP
        jmp     hi_global

; Copies the HDMA table (count bytes included) from ROM into WRAM.
gx_vtab_copy:
        lda     #(GFX_VOFS_BASE & $FFFF)
        sta     $4302
        ldy     #673
        sty     $4305
        sep     #$20
        .as
        lda     #$FF
        sta     $4304
        stz     $4300                   ; A -> B, one register
        lda     #$80
        sta     $4301                   ; $2180, the WRAM data port
        lda     #(GX_VTAB & $FF)
        sta     $2181
        lda     #((GX_VTAB >> 8) & $FF)
        sta     $2182
        lda     #((GX_VTAB >> 16) & $FF)
        sta     $2183
        lda     #$01
        sta     $420B
        rep     #$20
        .al
        rts

; Adds the scroll to each entry's offset (13 bits) in WRAM. Entries are 3 bytes
; (count, low, high), so X steps through the offset bytes: 1, 4, 7, ...
gx_vtab_scroll:
        ldx     #1
gx_vtab_loop:
        lda     GFX_VOFS_BASE,x
        clc
        adc     GX_SCROLL
        and     #$1FFF
        sta     GX_VTAB,x
        inx
        inx
        inx
        cpx     #673
        bne     gx_vtab_loop
        rts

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

; Dice frame GX_DICE_NO: 8 rows of 256 bytes (8 tiles each) into names 256+r*16.
gx_dice_upload:
        lda     GX_DICE_NO
        .rept 11
        asl     a
        .endrept
        clc
        adc     #(GFX_DICE & $FFFF)
        sta     GX_SRC
        ldx     #0
gx_dice_row:
        txa
        xba
        clc
        adc     #$5000
        sta     $2116
        txa
        xba
        clc
        adc     GX_SRC
        ldy     #256
        jsr     gx_dma_vram
        inx
        cpx     #8
        bne     gx_dice_row
        rts

; DMA channel 0 from bank $FF to VRAM ($2118/$2119). A = source, Y = bytes.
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

; OAM: sprites 0-2 are the logo, sprite 3 is the dice. Sprites 4-127 are hidden
; (y = $E0: a 32-pixel sprite there ends at line 255, so it never wraps onto the screen). The
; high table marks sprites 0-3 as 64x64.
gx_oam:
        sep     #$20
        .as
        stz     $2102
        stz     $2103
        lda     #32
        sta     $2104
        lda     #116
        sta     $2104
        lda     #0
        sta     $2104
        lda     #$32
        sta     $2104                   ; logo part 0: name 0, OBJ palette 1
        lda     #96
        sta     $2104
        lda     #116
        sta     $2104
        lda     #8
        sta     $2104
        lda     #$32
        sta     $2104                   ; logo part 1: name 8
        lda     #160
        sta     $2104
        lda     #116
        sta     $2104
        lda     #128
        sta     $2104
        lda     #$32
        sta     $2104                   ; logo part 2: name 128
        lda     #96
        sta     $2104
        lda     #36
        sta     $2104
        lda     #0
        sta     $2104
        lda     #$31
        sta     $2104                   ; dice: names 256+, OBJ palette 0
        rep     #$10
        .xl
        ldx     #124
gx_oam_hide:
        lda     #0
        sta     $2104
        lda     #$E0
        sta     $2104
        lda     #0
        sta     $2104
        sta     $2104
        dex
        bne     gx_oam_hide
        lda     #$AA
        sta     $2104
        ldx     #31
gx_oam_high:
        lda     #0
        sta     $2104
        dex
        bne     gx_oam_high
        rep     #$30
        .al
        .xl
        rts
