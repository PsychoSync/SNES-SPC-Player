; The top nine tile rows use spare BG2 patterns; the last uses BG1's
; spectrum patterns. Fonts, song staging and the upper player stay untouched.
        .al
        .xl

tr_vblank:
        lda     TR_STATE
        bne     trv_check
        rts
trv_check:
        lda     VRAM_ROWS
        bne     trv_done
        lda     TR_STATE
        cmp     #2
        bne     trv_not_running
        rts
trv_not_running:
        cmp     #3
        bne     trv_not_exiting
        jmp     tr_restore
trv_not_exiting:
        cmp     #4
        beq     tr_prepare_bg2
        cmp     #5
        beq     tr_prepare_bg1
        cmp     #6
        bne     trv_done
        lda     TR_READY
        bne     trv_done
        ; Publish maps after this frame's flush, not after its full game DMA.
        lda     #7
        sta     TR_STATE
trv_done:
        rts

tr_prepare_bg2:
        sep     #$20
        .as
        lda     #$80
        sta     $2115
        lda     #$19
        sta     $4371
        lda     #$08
        sta     $4370
        stz     $4374
        ldx     #zero_byte
        stx     $4372
        ldx     #$5000
        stx     $2116
        ldy     #4096
        jsr     tr_dma
        .al
        inc     TR_STATE
        rts

tr_prepare_bg1:
        sep     #$20
        .as
        lda     #$80
        sta     $2115
        lda     #$18
        sta     $4371
        lda     #$09
        sta     $4370
        stz     $4374
        ldx     #zero_byte
        stx     $4372
        ldx     #$2000
        stx     $2116
        ldy     #4096
        jsr     tr_dma
        .al
        sep     #$20
        .as
        lda     #$01
        sta     $4370
        lda     #$fe
        sta     $4374
        ldx     #$4000
        stx     $4372
        ldx     #$2700
        stx     $2116
        ldy     #448
        jsr     tr_dma
        .al
        sep     #$20
        .as
        stz     $2115
        lda     #$08
        sta     $4370
        stz     $4374
        ldx     #zero_byte
        stx     $4372
        ldx     #$5fc0
        stx     $2116
        ldy     #64
        jsr     tr_dma
        .al
        inc     TR_STATE
        rts

tr_upload:
        sep     #$20
        .as
        stz     $2115
        stz     $4370
        lda     #$18
        sta     $4371
        lda     #$7f
        sta     $4374
        ldx     #$6000
        stx     $4372
        ldx     #$5000
        stx     $2116
        ldy     #4032
        jsr     tr_dma
        .al
        sep     #$20
        .as
        ; Remap bits 0..4 to 3..7, increment by 32: each DMA writes the
        ; eight plane-0 rows of every sixteenth 4bpp tile, skipping planes 2/3.
        lda     #$05
        sta     $2115
        ldx     #$7400
        stx     $4372
        ldx     #$2000
        ldy     #32
tru_column:
        stx     $2116
        sty     $4375
        lda     #$80
        sta     $420b
        inx
        inx
        cpx     #$2010
        bne     tru_count
        ldy     #24
tru_count:
        cpx     #$2020
        bne     tru_column
        lda     #$80
        sta     $2115
        rep     #$20
        .al
        rts

; A is 8-bit on entry; Y is the DMA byte count.
tr_dma:
        .as
        sty     $4375
        lda     #$80
        sta     $420b
        rep     #$20
        .al
        rts

tr_restore:
        sep     #$20
        .as
        lda     #$80
        sta     $2115
        lda     #$01
        sta     $4370
        lda     #$18
        sta     $4371
        lda     #$fe
        sta     $4374
        ldx     #0
        stx     $4372
        ldx     #$2000
        stx     $2116
        ldy     #4096
        jsr     tr_dma
        .al
        lda     #8
        sta     TR_STATE
        rts

tr_finish_exit:
        stz     TR_STATE
        lda     TR_PREV_MODE
        sta     GX_MODE
        jmp     gx_text_now

tr_enter:
        lda     GX_MODE
        sta     TR_PREV_MODE
        stz     SPECTRUM_ON
        lda     #1
        sta     TR_STATE
        stz     TR_READY
        jsr     ui_clear_below
        lda     LIST_HEIGHT
        cmp     #LIST_ROWS
        bne     tre_done
        jsr     spec_visibility
tre_done:
        rts

tr_exit:
        lda     #3
        sta     TR_STATE
        jsr     ui_clear_below
        jsr     ui_list_footer
        lda     VRAM_ROWS
        ora     #4
        sta     VRAM_ROWS
        rts

tr_input:
        lda     PAD
        eor     PAD_PREV
        and     PAD
        ora     EDGES
        sta     NEWP
        and     #$2000
        beq     tri_skip
        lda     TR_STATE
        cmp     #3
        beq     tri_done
        jsr     tr_exit
        bra     tri_done
tri_skip:
        lda     NEWP
        and     #$0030
        beq     tri_done
        jsr     request_skip
tri_done:
        lda     PAD
        sta     PAD_PREV
        rts

tr_tick:
        lda     TR_STATE
        cmp     #2
        bne     tr_contract
        jsl     $fe8003
        rts
tr_contract:
        cmp     #7
        beq     tr_show
        cmp     #8
        bne     tr_contract_check
        jmp     tr_finish_exit
tr_contract_check:
        cmp     #1
        bne     trt_done
        lda     LIST_HEIGHT
        cmp     #LIST_ROWS
        beq     tr_initialize
        lda     VBL_CNT
        sec
        sbc     LIST_ANIM_T
        cmp     #2
        bcc     trt_done
        lda     VBL_CNT
        sta     LIST_ANIM_T
        dec     LIST_HEIGHT
        jsr     ui_cursor_moved
        jsr     ui_pl_moved
        jsr     ui_clear_below
        lda     LIST_HEIGHT
        clc
        adc     #ROW_SONGS
        tax
        lda     #6
        jsr     ui_tpl_row
        lda     VRAM_ROWS
        ora     #6
        sta     VRAM_ROWS
trt_done:
        rts
tr_show:
        jsr     tr_map
        lda     #2
        sta     TR_STATE
        rts
tr_initialize:
        jsl     $fe8000
        lda     #4
        sta     TR_STATE
        rts

tr_map:
        ldx     #17*64
        lda     #638
trm_clear:
        sta     MAP1,x
        pha
        lda     #1016
        sta     MAP2,x
        pla
        inx
        inx
        cpx     #28*64
        bne     trm_clear
        ldx     #17*64+4
        lda     #512
        ldy     #9
trm_row2:
        pha
        jsr     tr_map_row2
        pla
        clc
        adc     #56
        dey
        bne     trm_row2
        lda     #512
        ldy     #1
trm_row1:
        pha
        jsr     tr_map_row1
        pla
        clc
        adc     #56
        dey
        bne     trm_row1
        ldy     #28
        lda     #636
trm_bottom:
        sta     MAP1,x
        inx
        inx
        dey
        bne     trm_bottom
        ldx     #17*64+2
        lda     #624
        jsr     tr_border_row
        ldy     #9
trm_side:
        lda     #626
        jsr     tr_border_row
        dey
        bne     trm_side
        lda     #628
        jsr     tr_border_row
        lda     VRAM_ROWS
        ora     #4
        sta     VRAM_ROWS
        rts

tr_map_row2:
        phx
        phy
        ldy     #28
trmr2_cell:
        sta     MAP2,x
        inc     a
        inc     a
        inx
        inx
        dey
        bne     trmr2_cell
        ply
        plx
        pha
        txa
        clc
        adc     #64
        tax
        pla
        rts

tr_map_row1:
        phx
        phy
        ldy     #28
trmr1_cell:
        sta     MAP1,x
        inc     a
        inc     a
        inx
        inx
        dey
        bne     trmr1_cell
        ply
        plx
        pha
        txa
        clc
        adc     #64
        tax
        pla
        rts

tr_border_row:
        sta     MAP1,x
        clc
        adc     #6
        sta     MAP1+58,x
        txa
        clc
        adc     #64
        tax
        rts
