; SnesCubicPlayer main program (HiROM, 4 MB, mode 1, no effects).
;
; Assemble with: 64tass --m65816 -D SONG_COUNT=n -b asm/main.s
; Code and assets occupy bank $00 $8000-$FFBF. The header and vectors are
; at $FFC0-$FFFF. Song records and blobs are read from banks $C0-$FF.

        .cpu    "65816"
        .include "defs.inc"

LAST_CUR        = $035A         ; 16-bit: cursor seen by prefetch_tick
STILL_T         = $035C         ; 16-bit: frames the cursor has been still
PF_SETTLE       = 30            ; frames the cursor must rest before prefetching

        * = $8000

        .include "spc_transplant.s"
        .include "lzss.s"
        .include "exo_decrunch.s"

; ---------------------------------------------------------------------------
; Reset
; ---------------------------------------------------------------------------
reset:
        sei
        clc
        xce
        rep     #$30
        .al
        .xl
        ldx     #$1FFF
        txs
        lda     #$0000
        tcd
        sep     #$20
        .as
        phk
        plb

        stz     $4200
        stz     $420B
        stz     $420C
        lda     #$8F
        sta     $2100

        jsr     init_state
        jsr     init_ppu
        jsr     clear_shadows
        jsr     build_list
        jsr     init_vram
        jsr     init_sprites

        lda     #$0F
        sta     $2100
        lda     #$01
        sta     $4200

main_loop:
        jsr     wait_vblank
        jsr     update_cursor_sprite
        sep     #$20
        .as
        lda     CGRAM_DIRTY
        beq     ml_no_cgram
        jsr     flush_cgram
ml_no_cgram:
        jsr     update_highlights
        lda     VRAM_DIRTY
        beq     ml_no_flush
        jsr     flush_vram
        stz     VRAM_DIRTY
ml_no_flush:
        jsr     read_pad
        jsr     handle_input
        lda     LIST_DIRTY
        beq     ml_no_list
        jsr     build_list
        stz     LIST_DIRTY
        lda     #$01
        sta     VRAM_DIRTY
ml_no_list:
        sep     #$20
        .as
        lda     LD_ACTIVE
        beq     ml_no_load
        jsr     ps_resume
        sep     #$20
        .as
ml_no_load:
        lda     START_REQ
        beq     ml_no_play
        stz     START_REQ
        jsr     play_song
        lda     #$01
        sta     LIST_DIRTY
ml_no_play:
        jsr     prefetch_tick
        bra     main_loop

; ---------------------------------------------------------------------------
; State and PPU setup
; ---------------------------------------------------------------------------
init_state:
        rep     #$20
        .al
        stz     CURSOR
        stz     TOP
        lda     #$FFFF
        sta     PLAYING
        lda     #SONG_COUNT
        sta     N_SONGS
        stz     PAD
        stz     PAD_PREV
        stz     FIRE
        stz     HOOK_LIVE
        stz     CT_FILL
        stz     CT_SHADOW
        stz     CT_BACK
        stz     FRAME_CNT
        stz     CUR_CYC
        stz     STILL_T
        lda     #$FFFF
        sta     PF_IDX
        sta     LAST_CUR
        sep     #$20
        .as
        stz     REP_CNT
        stz     START_REQ
        stz     LD_ACTIVE
        stz     LD_PREFETCH
        stz     PF_READY
        stz     LIST_DIRTY
        stz     VRAM_DIRTY
        stz     CGRAM_DIRTY
        stz     APU_TIMEOUT_CODE
        stz     APU_TRANSFER_SUCCESS
        rts

init_ppu:
        sep     #$20
        .as
        lda     #$01
        sta     $2105                   ; mode 1
        lda     #$10
        sta     $2107                   ; BG1 map at word $1000
        lda     #$14
        sta     $2108                   ; BG2 map at word $1400
        stz     $210B                   ; BG1/BG2 chars at word $0000
        lda     #$01
        sta     $2101                   ; sprite tiles at word $2000, 8x8 small / 16x16 large
        stz     $210C
        stz     $210D
        stz     $210D
        stz     $210E
        stz     $210E
        stz     $210F
        stz     $210F
        stz     $2110
        stz     $2110
        stz     $2111
        stz     $2111
        stz     $2112
        stz     $2112
        stz     $2113
        stz     $2113
        stz     $2114
        stz     $2114
        stz     $2106
        stz     $2123
        stz     $2124
        stz     $2125
        stz     $2126
        stz     $2127
        stz     $2128
        stz     $2129
        stz     $212A
        stz     $212B
        lda     #$13
        sta     $212C                   ; BG1, BG2 and sprites on the main screen
        stz     $212D
        stz     $212E
        stz     $212F
        stz     $2130
        stz     $2131
        stz     $2133
        lda     #$80
        sta     $2115                   ; VRAM increment after high byte
        rts

; Fills both 2 KB shadows with the blank tile.
clear_shadows:
        php
        sep     #$20
        .as
        rep     #$10
        .xl
        ldx     #$0000
cs_loop:
        lda     left_map+32             ; BG1 blank (left half of space)
        sta     SHADOW1,x
        lda     right_map+32            ; BG2 blank (right half of space)
        sta     SHADOW2,x
        inx
        inx
        cpx     #$0800
        bne     cs_loop
        ldx     #$0000
        lda     #$00
cs_hi:
        sta     SHADOW1+1,x
        sta     SHADOW2+1,x
        inx
        inx
        cpx     #$0800
        bne     cs_hi
        plp
        rts

; One-time VRAM and CGRAM upload during forced blank.
init_vram:
        php
        sep     #$20
        .as
        rep     #$10
        .xl
        lda     #$80
        sta     $2115
        stz     $2116
        stz     $2117
        lda     #$01
        sta     $4300
        lda     #$18
        sta     $4301
        rep     #$20
        .al
        lda     #font_chr
        sta     DMA_SRC
        lda     #font_end-font_chr
        sta     DMA_LEN
        sep     #$20
        .as
        stz     DMA_SRC+2
        jsr     dma0_run

        rep     #$20
        .al
        lda     #$0000
        sta     $2116
        lda     #$4000
        sta     DMA_SRC
        lda     #$0800
        sta     DMA_LEN
        sep     #$20
        .as
        lda     #$7F
        sta     DMA_SRC+2
        lda     #$00
        sta     $2116
        lda     #$10
        sta     $2117
        jsr     dma0_run
        lda     #$00
        sta     $2116
        lda     #$14
        sta     $2117
        rep     #$20
        .al
        lda     #$4800
        sta     DMA_SRC
        sep     #$20
        .as
        lda     #$00
        sta     $2116
        lda     #$14
        sta     $2117
        jsr     dma0_run

        lda     #$00
        sta     $2121
        lda     #$00
        sta     $4300
        lda     #$22
        sta     $4301
        rep     #$20
        .al
        lda     #cgram
        sta     DMA_SRC
        lda     #cgram_end-cgram
        sta     DMA_LEN
        sep     #$20
        .as
        stz     DMA_SRC+2
        jsr     dma0_run
        plp
        rts

; Starts DMA channel 0. DMAP and BBAD must already be set in $4300-$4301.
; Source is DMA_SRC (24-bit), length is DMA_LEN.
dma0_run:
        php
        sep     #$20
        .as
        lda     DMA_SRC
        sta     $4302
        lda     DMA_SRC+1
        sta     $4303
        lda     DMA_SRC+2
        sta     $4304
        lda     DMA_LEN
        sta     $4305
        lda     DMA_LEN+1
        sta     $4306
        lda     #$01
        sta     $420B
        plp
        rts

; Copies the visible part of both shadows to VRAM (rows 2..25).
; Must be called during vblank.
flush_vram:
        php
        sep     #$20
        .as
        rep     #$10
        .xl
        lda     #$80
        sta     $2115
        lda     #$40
        sta     $2116
        lda     #$10
        sta     $2117
        lda     #$01
        sta     $4300
        lda     #$18
        sta     $4301
        rep     #$20
        .al
        lda     #$4080
        sta     DMA_SRC
        lda     #$0700
        sta     DMA_LEN
        sep     #$20
        .as
        lda     #$7F
        sta     DMA_SRC+2
        jsr     dma0_run

        lda     #$40
        sta     $2116
        lda     #$14
        sta     $2117
        rep     #$20
        .al
        lda     #$4880
        sta     DMA_SRC
        sep     #$20
        .as
        lda     #$7F
        sta     DMA_SRC+2
        jsr     dma0_run
        plp
        rts

; ---------------------------------------------------------------------------
; Hand cursor and colour presets
; ---------------------------------------------------------------------------

; Forced blank only. Hides all 128 sprites, then loads the hand tiles and palette.
init_sprites:
        php
        sep     #$20
        .as
        rep     #$10
        .xl
        stz     $2102
        stz     $2103
        ldx     #128
is_hide:
        stz     $2104
        lda     #$F0
        sta     $2104
        stz     $2104
        stz     $2104
        dex
        bne     is_hide
        ldx     #32
is_high:
        stz     $2104
        dex
        bne     is_high

        lda     #$80
        sta     $2115
        lda     #$00
        sta     $2116
        lda     #$20
        sta     $2117
        lda     #$01
        sta     $4300
        lda     #$18
        sta     $4301
        rep     #$20
        .al
        lda     #hand_chr
        sta     DMA_SRC
        lda     #hand_chr_end-hand_chr
        sta     DMA_LEN
        sep     #$20
        .as
        stz     DMA_SRC+2
        jsr     dma0_run

        lda     #$80
        sta     $2121
        lda     #$00
        sta     $4300
        lda     #$22
        sta     $4301
        rep     #$20
        .al
        lda     #obj_cgram
        sta     DMA_SRC
        lda     #obj_cgram_end-obj_cgram
        sta     DMA_LEN
        sep     #$20
        .as
        stz     DMA_SRC+2
        jsr     dma0_run
        plp
        rts

; Sprite 0 is the hand. Its fingertip (sprite pixel 15,4) sits in the
; 16-pixel margin left of the song text and points at the centre of the
; cursor row. Hidden when there are no songs.
update_cursor_sprite:
        php
        rep     #$30
        .al
        .xl
        lda     N_SONGS
        beq     ucs_hide
        lda     CURSOR
        sec
        sbc     TOP
        asl     a
        asl     a
        asl     a
        clc
        adc     #15
        bra     ucs_store
ucs_hide:
        lda     #$00F0
ucs_store:
        sta     TMP_A
        sep     #$20
        .as
        stz     $2102
        stz     $2103
        stz     $2104
        lda     TMP_A
        sta     $2104
        stz     $2104
        lda     #$30
        sta     $2104
        stz     $2102
        lda     #$01
        sta     $2103
        lda     #$02
        sta     $2104
        plp
        rts

; Writes CT_BACK to CGRAM 0, CT_FILL to CGRAM 1 and CT_SHADOW to CGRAM 2.
; CGRAM 17-34 (the highlight palettes) are written by update_highlights. Vblank only.
flush_cgram:
        php
        rep     #$30
        .al
        .xl
        lda     CT_BACK
        asl     a
        tax
        sep     #$20
        .as
        stz     $2121
        lda     ct_back_tab,x
        sta     $2122
        lda     ct_back_tab+1,x
        sta     $2122

        rep     #$20
        .al
        lda     CT_FILL
        asl     a
        tax
        sep     #$20
        .as
        lda     #$01
        sta     $2121
        lda     ct_fill_tab,x
        sta     $2122
        lda     ct_fill_tab+1,x
        sta     $2122

        rep     #$20
        .al
        lda     CT_SHADOW
        asl     a
        tax
        sep     #$20
        .as
        lda     #$02
        sta     $2121
        lda     ct_shadow_tab,x
        sta     $2122
        lda     ct_shadow_tab+1,x
        sta     $2122

        stz     CGRAM_DIRTY
        plp
        rts

; Vblank highlight update, run every frame. The cursor row (CGRAM 33/34) steps to
; the next preset every 4 frames, skipping any preset that clashes with the backdrop.
; The playing row (CGRAM 17/18) shows its live fill and shadow for 16 frames, then
; the backdrop colour, which makes it transparent, for 16 frames.
update_highlights:
        php
        rep     #$30
        .al
        .xl
        inc     FRAME_CNT
        lda     FRAME_CNT
        and     #$0003
        bne     uh_cursor_write
        lda     CUR_CYC
        sta     TMP_B
        lda     CT_BACK
        asl     a
        tax
        lda     ct_back_tab,x
        sta     CS_REF
        stz     CS_IDX
uh_next:
        lda     CUR_CYC
        jsr     next_preset
        sta     CUR_CYC
        asl     a
        tax
        lda     ct_fill_tab,x
        cmp     CS_REF
        beq     uh_skip
        lda     ct_shadow_tab,x
        cmp     CS_REF
        bne     uh_cursor_write
uh_skip:
        inc     CS_IDX
        lda     CS_IDX
        cmp     #COLOR_PRESET_COUNT
        bcc     uh_next
        lda     TMP_B
        sta     CUR_CYC
uh_cursor_write:
        lda     CUR_CYC
        asl     a
        tax
        sep     #$20
        .as
        lda     #$21
        sta     $2121
        lda     ct_fill_tab,x
        sta     $2122
        lda     ct_fill_tab+1,x
        sta     $2122
        lda     #$22
        sta     $2121
        lda     ct_shadow_tab,x
        sta     $2122
        lda     ct_shadow_tab+1,x
        sta     $2122

        rep     #$30
        .al
        .xl
        lda     FRAME_CNT
        and     #BLINK_BIT
        bne     uh_hidden
        lda     CT_FILL
        asl     a
        tax
        sep     #$20
        .as
        lda     #$11
        sta     $2121
        lda     ct_fill_tab,x
        sta     $2122
        lda     ct_fill_tab+1,x
        sta     $2122
        rep     #$20
        .al
        lda     CT_SHADOW
        asl     a
        tax
        sep     #$20
        .as
        lda     #$12
        sta     $2121
        lda     ct_shadow_tab,x
        sta     $2122
        lda     ct_shadow_tab+1,x
        sta     $2122
        bra     uh_done
uh_hidden:
        rep     #$20
        .al
        lda     CT_BACK
        asl     a
        tax
        sep     #$20
        .as
        lda     #$11
        sta     $2121
        lda     ct_back_tab,x
        sta     $2122
        lda     ct_back_tab+1,x
        sta     $2122
        lda     #$12
        sta     $2121
        lda     ct_back_tab,x
        sta     $2122
        lda     ct_back_tab+1,x
        sta     $2122
uh_done:
        plp
        rts

; While X is held: Left steps the fill, Right the shadow, Up the backdrop.
; Each rising edge advances one preset and wraps.
colour_step:
        php
        rep     #$30
        .al
        .xl
        lda     PAD_PREV
        eor     #$FFFF
        and     PAD
        sta     TMP_A

        and     #$0200
        beq     cs_no_left
        jsr     step_fill
        sep     #$20
        .as
        lda     #$01
        sta     CGRAM_DIRTY
        rep     #$20
        .al
cs_no_left:
        lda     TMP_A
        and     #$0100
        beq     cs_no_right
        jsr     step_shadow
        sep     #$20
        .as
        lda     #$01
        sta     CGRAM_DIRTY
        rep     #$20
        .al
cs_no_right:
        lda     TMP_A
        and     #$0800
        beq     cs_done
        jsr     step_back
        sep     #$20
        .as
        lda     #$01
        sta     CGRAM_DIRTY
        rep     #$20
        .al
cs_done:
        plp
        rts

; A = (A + 1) mod COLOR_PRESET_COUNT. Forces 16-bit A so the immediates assemble as 16-bit.
next_preset:
        rep     #$20
        .al
        inc     a
        cmp     #COLOR_PRESET_COUNT
        bcc     np_done
        lda     #$0000
np_done:
        rts

; Colour rule: no glyph colour may equal the backdrop, and the backdrop may not
; equal a glyph colour. Each step below advances its preset until the rule holds.
; After COLOR_PRESET_COUNT tries it restores the old preset. The highlight
; blink in update_highlights is the only place a glyph colour may equal the
; backdrop, and that is deliberate. Compares BGR555 words, since those are what the screen shows.

; Advances CT_FILL to the next preset that differs from the backdrop.
step_fill:
        php
        rep     #$30
        .al
        .xl
        lda     CT_FILL
        sta     TMP_B
        lda     CT_BACK
        asl     a
        tax
        lda     ct_back_tab,x
        sta     CS_REF
        stz     CS_IDX
sf_loop:
        lda     CT_FILL
        jsr     next_preset
        sta     CT_FILL
        asl     a
        tax
        lda     ct_fill_tab,x
        cmp     CS_REF
        bne     sf_done
        inc     CS_IDX
        lda     CS_IDX
        cmp     #COLOR_PRESET_COUNT
        bcc     sf_loop
        lda     TMP_B
        sta     CT_FILL
sf_done:
        plp
        rts

; Advances CT_SHADOW to the next preset that differs from the backdrop.
step_shadow:
        php
        rep     #$30
        .al
        .xl
        lda     CT_SHADOW
        sta     TMP_B
        lda     CT_BACK
        asl     a
        tax
        lda     ct_back_tab,x
        sta     CS_REF
        stz     CS_IDX
ss_loop:
        lda     CT_SHADOW
        jsr     next_preset
        sta     CT_SHADOW
        asl     a
        tax
        lda     ct_shadow_tab,x
        cmp     CS_REF
        bne     ss_done
        inc     CS_IDX
        lda     CS_IDX
        cmp     #COLOR_PRESET_COUNT
        bcc     ss_loop
        lda     TMP_B
        sta     CT_SHADOW
ss_done:
        plp
        rts

; Advances CT_BACK to the next preset that differs from the fill and the shadow.
step_back:
        php
        rep     #$30
        .al
        .xl
        lda     CT_BACK
        sta     TMP_B
        stz     CS_IDX
sb_loop:
        lda     CT_BACK
        jsr     next_preset
        sta     CT_BACK
        asl     a
        tax
        lda     ct_back_tab,x
        sta     CS_REF

        lda     CT_FILL
        asl     a
        tax
        lda     ct_fill_tab,x
        cmp     CS_REF
        beq     sb_next
        lda     CT_SHADOW
        asl     a
        tax
        lda     ct_shadow_tab,x
        cmp     CS_REF
        beq     sb_next
        bra     sb_done
sb_next:
        inc     CS_IDX
        lda     CS_IDX
        cmp     #COLOR_PRESET_COUNT
        bcc     sb_loop
        lda     TMP_B
        sta     CT_BACK
sb_done:
        plp
        rts

; ---------------------------------------------------------------------------
; Input
; ---------------------------------------------------------------------------
read_pad:
        php
        sep     #$20
        .as
rp_wait:
        lda     $4212
        and     #$01
        bne     rp_wait
        rep     #$20
        .al
        lda     $4218
        sta     PAD
        plp
        rts

; Up/Down move by one, Left/Right move by a page (24 rows).
; A starts the cursor song on its rising edge.
handle_input:
        php
        rep     #$30
        .al
        .xl
        stz     FIRE
        lda     PAD
        and     #$0040
        beq     hi_dpad
        jsr     colour_step
        jmp     hi_no_move
hi_dpad:
        lda     PAD
        and     #$0F00
        sta     TMP_A
        beq     hi_idle
        lda     PAD_PREV
        and     #$0F00
        cmp     TMP_A
        bne     hi_edge
        sep     #$20
        .as
        lda     HOLD_T
        cmp     #$FF
        beq     hi_hold_sat
        inc     a
        sta     HOLD_T
hi_hold_sat:
        lda     REP_CNT
        beq     hi_repeat
        dec     a
        sta     REP_CNT
        rep     #$20
        .al
        bra     hi_dpad_done
hi_repeat:
        sep     #$20
        .as
        lda     HOLD_T
        cmp     #HOLD_FAST
        lda     #$04
        bcc     hi_repeat_store
        lda     #$01
hi_repeat_store:
        sta     REP_CNT
        rep     #$20
        .al
        lda     TMP_A
        sta     FIRE
        bra     hi_dpad_done
hi_edge:
        sep     #$20
        .as
        lda     #$14
        sta     REP_CNT
        stz     HOLD_T
        rep     #$20
        .al
        lda     TMP_A
        sta     FIRE
        bra     hi_dpad_done
hi_idle:
        sep     #$20
        .as
        lda     #$14
        sta     REP_CNT
        stz     HOLD_T
        rep     #$20
        .al
hi_dpad_done:
        lda     N_SONGS
        bne     hi_has_songs
        jmp     hi_no_move
hi_has_songs:

        lda     FIRE
        and     #$0800
        beq     hi_not_up
        lda     CURSOR
        beq     hi_not_up
        dec     a
        sta     CURSOR
hi_not_up:
        lda     FIRE
        and     #$0400
        beq     hi_not_down
        lda     CURSOR
        inc     a
        cmp     N_SONGS
        bcs     hi_not_down
        sta     CURSOR
hi_not_down:
        lda     FIRE
        and     #$0200
        beq     hi_not_left
        lda     CURSOR
        cmp     #24
        bcc     hi_left_zero
        sec
        sbc     #24
        bra     hi_left_store
hi_left_zero:
        lda     #$0000
hi_left_store:
        sta     CURSOR
hi_not_left:
        lda     FIRE
        and     #$0100
        beq     hi_not_right
        lda     CURSOR
        clc
        adc     #24
        cmp     N_SONGS
        bcc     hi_right_store
        lda     N_SONGS
        dec     a
hi_right_store:
        sta     CURSOR
hi_not_right:

        ; Keep the cursor inside the 24-row window.
        lda     CURSOR
        cmp     TOP
        bcs     hi_top_ok
        sta     TOP
hi_top_ok:
        lda     CURSOR
        sec
        sbc     TOP
        cmp     #24
        bcc     hi_scroll_ok
        lda     CURSOR
        sec
        sbc     #23
        sta     TOP
hi_scroll_ok:

        lda     FIRE
        beq     hi_no_list
        sep     #$20
        .as
        lda     #$01
        sta     LIST_DIRTY
        rep     #$20
        .al
hi_no_list:
hi_no_move:
        lda     PAD
        and     #$0080
        sta     TMP_A
        lda     PAD_PREV
        and     #$0080
        eor     #$0080
        and     TMP_A
        beq     hi_no_start
        lda     N_SONGS
        beq     hi_no_start
        ; A song whose driver has no hook keeps the SPC700 out of the IPL
        ; for good, so a second upload would time out. Only a hooked driver
        ; can be replaced on the fly.
        lda     PLAYING
        cmp     #$FFFF
        beq     hi_start_ok
        lda     HOOK_LIVE
        beq     hi_no_start
hi_start_ok:
        lda     CURSOR
        sta     PLAY_IDX
        sep     #$20
        .as
        lda     #$01
        sta     START_REQ
        rep     #$20
        .al
hi_no_start:
        lda     PAD
        sta     PAD_PREV
        plp
        rts

; ---------------------------------------------------------------------------
; List building (writes shadows only; VRAM is updated in vblank)
; ---------------------------------------------------------------------------
build_list:
        php
        rep     #$30
        .al
        .xl
        jsr     clear_shadows
        stz     ROW
bl_row:
        lda     TOP
        clc
        adc     ROW
        sta     ROW_IDX
        cmp     N_SONGS
        bcs     bl_next
        jsr     build_row
bl_next:
        inc     ROW
        lda     ROW
        cmp     #24
        bne     bl_row
        jsr     draw_status
        plp
        rts

; Builds one visible row. ROW (0..23) and ROW_IDX (< N_SONGS) are set.
build_row:
        php
        rep     #$30
        .al
        .xl
        lda     ROW_IDX
        asl     a
        asl     a
        tax
        ldy     #$0000
br_num:
        sep     #$20
        .as
        lda     numtext,x
        sta     LINE_BUF,y
        rep     #$30
        .al
        .xl
        inx
        iny
        cpy     #$0004
        bne     br_num

        lda     ROW_IDX
        sta     TMP_A
        jsr     calc_rec_ptr
        ldy     #$0008
        ldx     #$0004
br_title:
        sep     #$20
        .as
        lda     [REC_PTR],y
        sta     LINE_BUF,x
        rep     #$30
        .al
        .xl
        iny
        inx
        cpx     #$0024
        bne     br_title

        sep     #$20
        .as
        lda     #' '
        ldx     #$0024
br_pad:
        sta     LINE_BUF,x
        inx
        cpx     #$0038
        bne     br_pad

        ; Palette: 0 grey, 1 green (playing), 2 blue (cursor).
        stz     PALHI
        rep     #$30
        .al
        .xl
        lda     ROW_IDX
        cmp     CURSOR
        sep     #$20
        .as
        bne     br_not_cursor
        lda     #$08
        sta     PALHI
br_not_cursor:
        rep     #$20
        .al
        lda     ROW_IDX
        cmp     PLAYING
        sep     #$20
        .as
        bne     br_palette_done
        lda     #$04
        sta     PALHI
br_palette_done:

        rep     #$30
        .al
        .xl
        jsr     render_line
        plp
        rts

; Draws LINE_BUF (56 characters) on tilemap row ROW using palette PALHI.
render_line:
        php
        rep     #$30
        .al
        .xl
        ; CELL_OFF = shadow offset of the first cell in this row.
        lda     ROW
        asl     a
        asl     a
        asl     a
        asl     a
        asl     a
        asl     a
        clc
        adc     #$0084
        sta     CELL_OFF

        ldy     #$0000
br_cell:
        ; Two characters per 8-pixel cell: even on BG1, odd on BG2.
        rep     #$20
        .al
        lda     LINE_BUF,y
        sta     TMP_A
        and     #$007F
        tax
        sep     #$20
        .as
        lda     left_map,x
        sta     TMP_B
        rep     #$20
        .al
        lda     TMP_A
        xba
        and     #$007F
        tax
        sep     #$20
        .as
        lda     right_map,x
        sta     TMP_A
        rep     #$20
        .al
        tya
        clc
        adc     CELL_OFF
        tax
        sep     #$20
        .as
        lda     TMP_B
        sta     SHADOW1,x
        lda     PALHI
        sta     SHADOW1+1,x
        lda     TMP_A
        sta     SHADOW2,x
        lda     PALHI
        sta     SHADOW2+1,x
        rep     #$30
        .al
        .xl
        iny
        iny
        cpy     #$0038
        bne     br_cell
        plp
        rts

; Bottom margin rows. ROW 24 (screen row 26) shows the compression label of the
; active song (the one loading, else the one playing), right-aligned. ROW 25
; (screen row 27) shows the load progress bar while LD_ACTIVE is set, otherwise
; the playing song's SPC RAM usage text, right-aligned.
; Uses REC_PTR, so callers that still need it must reload it (ps_resume does).
draw_status:
        php
        rep     #$30
        .al
        .xl
        jsr     blank_line
        sep     #$20
        .as
        lda     LD_ACTIVE
        rep     #$20
        .al
        bne     ds_loading
        lda     PLAYING
        bra     ds_pick
ds_loading:
        sep     #$20
        .as
        lda     LD_PREFETCH
        rep     #$20
        .al
        beq     ds_play_idx
        lda     PF_IDX
        bra     ds_pick
ds_play_idx:
        lda     PLAY_IDX
ds_pick:
        cmp     #$FFFF
        beq     ds_label_done
        sta     TMP_A
        jsr     calc_rec_ptr
        ldy     #REC_LABEL
        ldx     #$0018
ds_copy:
        sep     #$20
        .as
        lda     [REC_PTR],y
        sta     LINE_BUF,x
        rep     #$30
        .al
        .xl
        iny
        inx
        cpx     #$0038
        bne     ds_copy
ds_label_done:
        sep     #$20
        .as
        stz     PALHI
        rep     #$30
        .al
        .xl
        lda     #$0018
        sta     ROW
        jsr     render_line

        jsr     blank_line
        sep     #$20
        .as
        lda     LD_ACTIVE
        bne     ds_bar_start
        rep     #$20
        .al
        lda     PLAYING
        cmp     #$FFFF
        beq     ds_no_bar
        sta     TMP_A
        jsr     calc_rec_ptr
        ldy     #REC_RAM
        ldx     #$0018
ds_ram_copy:
        sep     #$20
        .as
        lda     [REC_PTR],y
        sta     LINE_BUF,x
        rep     #$30
        .al
        .xl
        iny
        inx
        cpx     #$0038
        bne     ds_ram_copy
        bra     ds_no_bar
ds_bar_start:
        rep     #$30
        .al
        .xl
        ; Blocks done = (ENT_OFF - 40) / 4, so 0..64; filled cells = done * 54 / 64.
        lda     ENT_OFF
        sec
        sbc     #$0028
        lsr     a
        lsr     a
        sta     TMP_A
        stz     TMP_B
        ldx     #$0000
ds_mul:
        cpx     TMP_A
        bcs     ds_mul_done
        lda     TMP_B
        clc
        adc     #$0036
        sta     TMP_B
        inx
        bra     ds_mul
ds_mul_done:
        lda     TMP_B
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        sta     TMP_B
        sep     #$20
        .as
        lda     #'['
        sta     LINE_BUF
        lda     #']'
        sta     LINE_BUF+55
        rep     #$30
        .al
        .xl
        ldx     #$0000
ds_bar:
        cpx     TMP_B
        sep     #$20
        .as
        lda     #'.'
        bcs     ds_bar_put
        lda     #'#'
ds_bar_put:
        sta     LINE_BUF+1,x
        rep     #$30
        .al
        .xl
        inx
        cpx     #$0036
        bne     ds_bar
ds_no_bar:
        sep     #$20
        .as
        stz     PALHI
        rep     #$30
        .al
        .xl
        lda     #$0019
        sta     ROW
        jsr     render_line

        sep     #$20
        .as
        lda     #$01
        sta     VRAM_DIRTY
        plp
        rts

; LINE_BUF = 56 spaces.
blank_line:
        php
        rep     #$30
        .al
        .xl
        sep     #$20
        .as
        lda     #' '
        ldx     #$0000
bln_loop:
        sta     LINE_BUF,x
        inx
        cpx     #$0038
        bne     bln_loop
        plp
        rts

; ---------------------------------------------------------------------------
; Song record access
; ---------------------------------------------------------------------------
; TMP_A = song index in. REC_PTR = 24-bit record address out.
; Records start at ROM offset $10000 (bank $C1), 512 bytes each.
calc_rec_ptr:
        php
        rep     #$30
        .al
        .xl
        lda     TMP_A
        and     #$007F
        xba
        asl     a
        sta     REC_PTR
        lda     TMP_A
        asl     a
        xba
        and     #$00FF
        clc
        adc     #$00C1
        sep     #$20
        .as
        sta     REC_PTR+2
        plp
        rts

; ---------------------------------------------------------------------------
; Song playback
; ---------------------------------------------------------------------------
; Loads the song at PLAY_IDX. On success PLAYING = PLAY_IDX, else $FFFF.
play_song:
        php
        rep     #$30
        .al
        .xl
        lda     PLAY_IDX
        sta     TMP_A
        jsr     calc_rec_ptr

        sep     #$20
        .as
        ldy     #$0007
        lda     [REC_PTR],y
        sta     NEW_HOOK
        lda     #$00
        sta     NEW_HOOK+1
        ldy     #$0000
ps_regs:
        lda     [REC_PTR],y
        tyx
        sta     SPC_HEADER+37,x
        iny
        cpy     #$0007
        bne     ps_regs

        lda     PF_READY
        beq     ps_decode
        rep     #$20
        .al
        lda     PF_IDX
        cmp     PLAY_IDX
        sep     #$20
        .as
        bne     ps_decode
        jmp     ps_commit               ; prefetch_tick already staged this song

ps_decode:
        stz     LD_PREFETCH
        stz     PF_READY
        rep     #$20
        .al
        lda     PLAY_IDX
        sta     PF_IDX
        sep     #$20
        .as
        rep     #$30
        .al
        .xl
        lda     #$0028
        sta     ENT_OFF
        lda     #APU_RAM & $FFFF
        sta     BLK_DST
        sep     #$20
        .as
        lda     #$7E
        sta     BLK_DST+2
        lda     #$01
        sta     LD_ACTIVE

ps_block:
        rep     #$30
        .al
        .xl
        ldy     ENT_OFF
        sep     #$20
        .as
        lda     [REC_PTR],y
        sta     SRC_PTR
        iny
        lda     [REC_PTR],y
        sta     SRC_PTR+1
        iny
        lda     [REC_PTR],y
        sta     SRC_PTR+2
        iny
        lda     [REC_PTR],y
        sta     BLK_MODE

        lda     BLK_MODE
        beq     ps_zero
        cmp     #$01
        beq     ps_raw
        cmp     #$02
        beq     ps_lzss
        cmp     #$03
        beq     ps_exo
        jmp     ps_fail

ps_zero:
        lda     #$08
        sta     $4300
        lda     #$80
        sta     $4301
        rep     #$20
        .al
        lda     #zero_byte
        sta     DMA_SRC
        sep     #$20
        .as
        stz     DMA_SRC+2
        bra     ps_to_wram

ps_raw:
        lda     #$00
        sta     $4300
        lda     #$80
        sta     $4301
        rep     #$20
        .al
        lda     SRC_PTR
        sta     DMA_SRC
        sep     #$20
        .as
        lda     SRC_PTR+2
        sta     DMA_SRC+2
        bra     ps_to_wram

ps_lzss:
        rep     #$20
        .al
        lda     BLK_DST
        sta     DST_PTR
        sep     #$20
        .as
        lda     BLK_DST+2
        sta     DST_PTR+2
        jsr     lzss_decode_block
        jmp     ps_advance

ps_exo:
        lda     SRC_PTR
        sta     EXO_SRC
        lda     SRC_PTR+1
        sta     EXO_SRC+1
        lda     SRC_PTR+2
        sta     EXO_SRC+2
        lda     BLK_DST
        sta     EXO_DST
        lda     BLK_DST+1
        sta     EXO_DST+1
        lda     BLK_DST+2
        sta     EXO_DST+2
        jsr     exo_decode_block
        jmp     ps_advance

ps_to_wram:
        rep     #$20
        .al
        lda     BLK_DST
        sta     WRAM_ADDR
        lda     #$0400
        sta     DMA_LEN
        sep     #$20
        .as
        lda     BLK_DST+2
        sta     WRAM_ADDR+2
        jsr     wram_dma

ps_advance:
        rep     #$20
        .al
        lda     BLK_DST
        clc
        adc     #$0400
        sta     BLK_DST
        sep     #$20
        .as
        lda     BLK_DST+2
        adc     #$00
        sta     BLK_DST+2

        rep     #$30
        .al
        .xl
        lda     ENT_OFF
        clc
        adc     #$0004
        sta     ENT_OFF
        cmp     #$012C                  ; 40 + 4*65 = 300
        beq     ps_done
        ; Not the last block: keep the state and return so the main loop
        ; runs (and samples the pad) before the next block.
        jsr     ps_save_state
        jsr     draw_status
        plp
        rts

; The last block is staged. A prefetch only marks the image ready; a normal
; load continues into the burst upload.
ps_done:
        sep     #$20
        .as
        lda     LD_PREFETCH
        beq     ps_commit
        stz     LD_ACTIVE
        stz     LD_PREFETCH
        lda     #$01
        sta     PF_READY
        plp
        rts

ps_commit:
        sep     #$20
        .as
        stz     LD_ACTIVE
        lda     HOOK_LIVE
        beq     ps_no_poke
        ; Tell the hooked driver to re-enter the IPL (see the trampoline in
        ; tools/build_rom.py). spc_load then waits for AA BB as usual.
        lda     #HOOK_MAGIC
        sta     APUIO0
ps_no_poke:
        jsr     spc_load
        lda     APU_TRANSFER_SUCCESS
        beq     ps_fail
        rep     #$30
        .al
        .xl
        lda     PLAY_IDX
        sta     PLAYING
        sta     PF_IDX
        lda     NEW_HOOK
        and     #$0001                  ; bit 1 (DSP exchange) is only used by the experimental player
        sta     HOOK_LIVE
        sep     #$20
        .as
        lda     #$01
        sta     LIST_DIRTY
        sta     PF_READY
        plp
        rts

ps_fail:
        sep     #$20
        .as
        lda     LD_PREFETCH
        beq     ps_fail_play
        ; A failed prefetch leaves the current song playing. PF_IDX stays on
        ; the failed song, so it is not retried until the cursor moves.
        stz     LD_ACTIVE
        stz     LD_PREFETCH
        stz     PF_READY
        plp
        rts
ps_fail_play:
        rep     #$30
        .al
        .xl
        lda     #$FFFF
        sta     PLAYING
        stz     HOOK_LIVE
        sep     #$20
        .as
        stz     LD_ACTIVE
        lda     #$01
        sta     LIST_DIRTY
        plp
        rts

; Saves the loader state so that ps_resume can continue at the next block.
ps_save_state:
        rep     #$30
        .al
        .xl
        lda     REC_PTR
        sta     LD_REC
        lda     BLK_DST
        sta     LD_DST
        lda     ENT_OFF
        sta     LD_ENT
        sep     #$20
        .as
        lda     REC_PTR+2
        sta     LD_REC+2
        lda     BLK_DST+2
        sta     LD_DST+2
        rts

; Stages the next block of the song started by play_song (called every frame
; while LD_ACTIVE is set, so the main loop keeps sampling the pad).
ps_resume:
        php
        rep     #$30
        .al
        .xl
        lda     LD_REC
        sta     REC_PTR
        lda     LD_DST
        sta     BLK_DST
        lda     LD_ENT
        sta     ENT_OFF
        sep     #$20
        .as
        lda     LD_REC+2
        sta     REC_PTR+2
        lda     LD_DST+2
        sta     BLK_DST+2
        jmp     ps_block

; Keeps the staging buffer one song ahead. While nothing else is loading, the
; song under the cursor is decoded into APU_RAM one block per frame, so START
; only needs the burst upload (play_song jumps straight to ps_commit). A
; prefetch is dropped as soon as the cursor moves to another song.
prefetch_tick:
        php
        rep     #$30
        .al
        .xl
        lda     CURSOR
        cmp     LAST_CUR
        beq     pt_still
        sta     LAST_CUR
        stz     STILL_T
        plp
        rts
pt_still:
        lda     STILL_T
        cmp     #PF_SETTLE
        bcs     pt_settled
        inc     a
        sta     STILL_T
        plp
        rts
pt_settled:
        sep     #$20
        .as
        lda     LD_ACTIVE
        beq     pt_idle
        lda     LD_PREFETCH
        beq     pt_done                 ; a normal load is in progress
        rep     #$20
        .al
        lda     PF_IDX
        cmp     CURSOR
        sep     #$20
        .as
        beq     pt_done                 ; still staging the song under the cursor
        stz     LD_ACTIVE
        stz     LD_PREFETCH
        stz     PF_READY
        rep     #$20
        .al
        lda     #$FFFF
        sta     PF_IDX
pt_idle:
        sep     #$20
        .as
        rep     #$20
        .al
        lda     PF_IDX
        cmp     CURSOR
        sep     #$20
        .as
        beq     pt_done                 ; already staged, or failed, for this song
        rep     #$20
        .al
        lda     CURSOR
        sta     TMP_A
        jsr     calc_rec_ptr
        rep     #$30
        .al
        .xl
        lda     #$0028
        sta     ENT_OFF
        lda     #APU_RAM & $FFFF
        sta     BLK_DST
        sep     #$20
        .as
        lda     #$7E
        sta     BLK_DST+2
        jsr     ps_save_state
        rep     #$20
        .al
        lda     CURSOR
        sta     PF_IDX
        sep     #$20
        .as
        stz     PF_READY
        lda     #$01
        sta     LD_PREFETCH
        sta     LD_ACTIVE
pt_done:
        plp
        rts

; Sets WMADD from WRAM_ADDR and runs DMA channel 0 into WRAM ($2180).
wram_dma:
        php
        sep     #$20
        .as
        lda     #$80
        sta     $4301
        lda     WRAM_ADDR
        sta     $2181
        lda     WRAM_ADDR+1
        sta     $2182
        lda     WRAM_ADDR+2
        and     #$01
        sta     $2183
        jsr     dma0_run
        plp
        rts

; ---------------------------------------------------------------------------
; Interrupt stubs
; ---------------------------------------------------------------------------
native_stub:
        rti

; ---------------------------------------------------------------------------
; Assets
; ---------------------------------------------------------------------------
        .include "../build/assets.s"

; ---------------------------------------------------------------------------
; Header and vectors
; ---------------------------------------------------------------------------
        * = $FFC0
        .text   "SNES CUBIC PLAYER    "
        .byte   $21                     ; map mode (build_rom.py sets $25 for ExHiROM)
        .byte   $00                     ; ROM only
        .byte   $0C                     ; size (build_rom.py sets $0D for 8 MB)
        .byte   $00                     ; no SRAM
        .byte   $01                     ; North America
        .byte   $00
        .byte   $00
        .word   $FFFF                   ; checksum complement (patched)
        .word   $0000                   ; checksum (patched)

        * = $FFE4
        .word   native_stub             ; COP
        .word   native_stub             ; BRK
        .word   native_stub             ; ABORT
        .word   native_stub             ; NMI
        .word   $0000
        .word   native_stub             ; IRQ

        * = $FFF4
        .word   native_stub             ; COP
        .word   $0000
        .word   native_stub             ; ABORT
        .word   native_stub             ; NMI
        .word   reset                   ; RESET
        .word   native_stub             ; IRQ/BRK
