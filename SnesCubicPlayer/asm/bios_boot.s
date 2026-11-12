; Simulated POST screen. Mode 5 BG2 uses pairs of 8x8 tiles for each
; 16-pixel-wide map cell; each pair of characters occupies four tiles.
bios_boot:
        sep     #$20
        .as
        rep     #$10
        .xl
        lda     #$05
        sta     $2105
        lda     #$34
        sta     $2107
        lda     #$30
        sta     $2108
        lda     #$02
        sta     $210B                   ; BG1 art at $2000, BG2 text at $0000
        stz     $210D
        stz     $210D
        lda     #$FF
        sta     $210E
        lda     #$03
        sta     $210E                   ; align image row 0 with the first scanline
        stz     $210F
        stz     $210F
        stz     $2110
        stz     $2110
        stz     $2123
        stz     $2124
        stz     $2125
        stz     $212E
        stz     $212F
        stz     $2130
        stz     $2131
        stz     $2133
        lda     #$03
        sta     $212C
        sta     $212D
        stz     $2121
        stz     $2122
        stz     $2122
        lda     #$FF
        sta     $2122
        lda     #$7F
        sta     $2122
        lda     #$11
        sta     $2121
        lda     #$73                    ; grey, yellow, green in BG1 palette 1
        sta     $2122
        lda     #$4E
        sta     $2122
        lda     #$FF
        sta     $2122
        lda     #$03
        sta     $2122
        lda     #$E0
        sta     $2122
        lda     #$03
        sta     $2122
        lda     #$80
        sta     $2115
        jsr     bios_init_art
        stz     $2116
        stz     $2117

        rep     #$20
        .al
        stz     TMP_A                   ; byte offset into the pair table
bios_pair:
        stz     TMP_B                   ; top left, top right, bottom left, bottom right
bios_tile:
        lda     TMP_B
        and     #$0001
        clc
        adc     TMP_A
        tax
        sep     #$20
        .as
        lda     bios_pairs,x
        rep     #$20
        .al
        and     #$00FF
        asl     a
        asl     a
        asl     a
        asl     a
        ldx     TMP_B
        cpx     #$0002
        bcc     bios_top
        clc
        adc     #$0008
bios_top:
        tax
        ldy     #$0008
        sep     #$20
        .as
bios_row:
        lda     bios_font,x
        sta     $2118
        stz     $2119
        inx
        dey
        bne     bios_row
        rep     #$20
        .al
        inc     TMP_B
        lda     TMP_B
        cmp     #$0004
        bne     bios_tile
        inc     TMP_A
        inc     TMP_A
        lda     TMP_A
        cmp     #bios_pairs_end-bios_pairs
        bcc     bios_pair

        lda     #$3000
        sta     $2116
        stz     TMP_A                   ; screen row's offset
        stz     CS_IDX                  ; tilemap row
bios_map_row:
        ldy     TMP_A
        ldx     #$0020
bios_map_cell:
        lda     bios_screen,y
        and     #$00FF
        asl     a
        asl     a
        sta     TMP_B
        lda     CS_IDX
        and     #$0001
        beq     bios_map_top
        lda     TMP_B
        ora     #$0002
        bra     bios_map_write
bios_map_top:
        lda     TMP_B
bios_map_write:
        ora     #$2000                  ; text in front of BG1 artwork
        sta     $2118
        iny
        dex
        bne     bios_map_cell
        lda     CS_IDX
        and     #$0001
        beq     bios_map_next
        tya
        sta     TMP_A
bios_map_next:
        inc     CS_IDX
        lda     CS_IDX
        cmp     #$001C
        bne     bios_map_row

        ldx     #$0080
        lda     #$0000
bios_map_clear:
        sta     $2118
        dex
        bne     bios_map_clear

        lda     #bios_animation
        sta     SRC_PTR
        lda     #$4800
        sta     DST_PTR
        sep     #$20
        .as
        stz     SRC_PTR+2
        lda     #$7E
        sta     DST_PTR+2
        jsr     lzss_decode_block
        jsr     lzss_decode_block
        rep     #$20
        .al
        lda     #$4800
        sta     SRC_PTR
        sep     #$20
        .as
        lda     #$7E
        sta     SRC_PTR+2
        lda     #$01
        sta     $4200
        lda     #$0F
        sta     $2100

bios_animate:
        lda     [SRC_PTR]
        jsr     lzss_inc_src
        cmp     #$00
        beq     bios_complete
        rep     #$20
        .al
        and     #$00FF
        tax
        sep     #$20
        .as
        jsr     bios_delay
        bcs     bios_done
        rep     #$20
        .al
        lda     [SRC_PTR]
        sta     TMP_A
        inc     SRC_PTR
        inc     SRC_PTR
        sep     #$20
        .as
        lda     [SRC_PTR]
        jsr     lzss_inc_src
        rep     #$20
        .al
        and     #$00FF
        sta     TMP_B
        stz     CS_IDX
bios_patch_row:
        lda     TMP_A
        sta     $2116
        ldy     #$0000
        ldx     TMP_B
bios_patch_cell:
        sep     #$20
        .as
        lda     [SRC_PTR],y
        rep     #$20
        .al
        and     #$00FF
        asl     a
        asl     a
        ora     #$2000
        ora     CS_IDX
        sta     $2118
        iny
        dex
        bne     bios_patch_cell
        lda     CS_IDX
        bne     bios_patch_done
        lda     #$0002
        sta     CS_IDX
        lda     TMP_A
        clc
        adc     #$0020
        sta     TMP_A
        bra     bios_patch_row
bios_patch_done:
        tya
        clc
        adc     SRC_PTR
        sta     SRC_PTR
        sep     #$20
        .as
        bra     bios_animate
bios_complete:
        ldx     #90
        jsr     bios_delay
bios_done:
        sep     #$20
        .as
        lda     #$8F
        sta     $2100
        rts

; Wait X frames, returning carry set if a button skips the sequence.
bios_delay:
        sep     #$20
        .as
        jsr     wait_vblank
        jsr     read_pad
        rep     #$20
        .al
        lda     PAD
        and     #$FFF0
        bne     bios_skip
        dex
        bne     bios_delay
        sep     #$20
        .as
        clc
        rts
bios_skip:
        sep     #$20
        .as
        sec
        rts

; Decode the 8 KB graphics and 2 KB map into unused staging RAM while blank.
bios_init_art:
        rep     #$20
        .al
        lda     #bios_art
        sta     SRC_PTR
        lda     #$2000
        sta     DST_PTR
        lda     #$000A
        sta     CS_IDX
        sep     #$20
        .as
        stz     SRC_PTR+2
        lda     #$7E
        sta     DST_PTR+2
bios_art_decode:
        jsr     lzss_decode_block
        rep     #$20
        .al
        dec     CS_IDX
        sep     #$20
        .as
        bne     bios_art_decode

        lda     #$01
        sta     $4300
        lda     #$18
        sta     $4301
        lda     #$7E
        sta     DMA_SRC+2
        rep     #$20
        .al
        lda     #$2000
        sta     $2116
        sta     DMA_SRC
        sta     DMA_LEN
        sep     #$20
        .as
        jsr     dma0_run
        rep     #$20
        .al
        lda     #$3400
        sta     $2116
        lda     #$4000
        sta     DMA_SRC
        lda     #$0800
        sta     DMA_LEN
        sep     #$20
        .as
        jsr     dma0_run
        rts
