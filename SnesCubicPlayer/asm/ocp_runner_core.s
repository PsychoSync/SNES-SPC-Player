        .cpu "65816"
        .databank 0
        .al
        .xl
        * = $FE8000

        jmp embedded_init
        jmp embedded_tick

RUNNER_EMBEDDED = 1
RENDER_DIRTY = $74
        .include "../../TRexRunner/asm/main.s"
        .include "../assets/runner/assets.inc"

embedded_init:
        phd
        pea $1c00
        pld
        lda #$ace1
        sta RANDOM
        jsr new_game
        stz GAME_STATE
        stz PREV_PAD
        stz FRAME_COUNT
        stz TICK
        stz RENDER_DIRTY
        jsr render
        lda #1
        sta $07ea
        pld
        rtl

embedded_tick:
        phd
        pea $1c00
        pld
        lda $0328
        and #$9c80
        sta PAD
        eor PREV_PAD
        and PAD
        ora $0374
        and #$9c80
        sta PRESSED
        lda PAD
        sta PREV_PAD
        inc FRAME_COUNT
        inc TICK
        lda GAME_STATE
        pha
        jsr update
        pla
        cmp GAME_STATE
        bne embedded_changed
        cmp #1
        bne embedded_draw_check
embedded_changed:
        lda #1
        sta RENDER_DIRTY
embedded_draw_check:
        lda RENDER_DIRTY
        beq embedded_tick_done
        lda $07ea
        bne embedded_tick_done
        jsr render
        stz RENDER_DIRTY
        lda #1
        sta $07ea
embedded_tick_done:
        pld
        rtl

embedded_clear:
        sep #$20
        .as
        ldx #$6000
        stx $2181
        lda #1
        sta $2183
        lda #$08
        sta $4370
        lda #$80
        sta $4371
        ldx #zero_byte & $ffff
        stx $4372
        lda #zero_byte >> 16
        sta $4374
        ldx #4480
        stx $4375
        lda #$80
        sta $420b
        rep #$20
        .al
        rts

embedded_ground:
        lda GROUND_X
        clc
        adc #32
        and #511
        eor #$ffff
        inc a
        sta DRAW_X
        lda #68
        sta DRAW_Y
        lda #IMG_GROUND
        sta DRAW_ID
        jsr blit
        lda DRAW_X
        clc
        adc #512
        sta DRAW_X
        jmp blit

embedded_finish:
        sep #$20
        .as
        ldx #0
ef_border:
        lda #$ff
        sta FRAMEBUF+3,x
        rep #$20
        .al
        txa
        clc
        adc #8
        tax
        sep #$20
        .as
        cpx #448
        bne ef_border
        rep #$20
        .al
        ldy #0
        stz NUMBER
        lda #$7400
        sta DEST
        sep #$20
        .as
        lda #$7f
        sta DEST+2
        rep #$20
        .al
ef_column:
        ldx NUMBER
        lda #3
        cpx #64
        bcs ef_count
        inc a
ef_count:
        sta DIGIT
ef_tile:
        .rept 4
        lda FRAMEBUF+4032,x
        sta [DEST],y
        inx
        inx
        iny
        iny
        .endrept
        txa
        clc
        adc #120
        tax
        dec DIGIT
        bne ef_tile
        lda NUMBER
        clc
        adc #8
        sta NUMBER
        cmp #128
        bne ef_column
        rts

        .cerror * < $FE8000 || * > $FF0000, "Runner needs bank FE and 24-bit assembly (-X)"
