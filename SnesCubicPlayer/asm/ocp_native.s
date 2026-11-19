; Revision-locked Kart/Fox native uploader escape. No code runs during playback.
; A is 8-bit and X/Y are 16-bit on entry/return. Carry set reports ERR5/6/7.

        .as
        .xl
native_reset:
        php
        phx
        phy
        stz     APUIO0
        stz     APUIO1
        stz     APUIO2
        stz     APUIO3
        ldx     #4
nr_release:
        jsr     wait_vblank
        dex
        bne     nr_release
        lda     #$1F
        ldx     NATIVE_ID
        cpx     #NATIVE_KART
        beq     nr_request
        lda     #$FF
nr_request:
        sta     APUIO0
        lda     #5
        sta     NR_PHASE
        jsr     nr_ready
        bcs     nr_fail
        lda     #6
        sta     NR_PHASE
        lda     #$CC
        sta     NR_TOKEN
        jsr     nr_mute
        bcs     nr_fail
        jsr     nr_stub
        bcs     nr_fail
        jsr     nr_stack
        bcs     nr_fail
        ldy     #$0202
        sty     APUIO2
        stz     APUIO1
        lda     NR_TOKEN
        sta     APUIO0
        jsr     nr_echo
        bcs     nr_fail
        lda     #7
        sta     NR_PHASE
        jsr     nr_ready
        bcs     nr_fail
        stz     APU_TIMEOUT_CODE
        ply
        plx
        plp
        clc
        rts
nr_fail:
        lda     NR_PHASE
        sta     APU_TIMEOUT_CODE
        stz     APU_TRANSFER_SUCCESS
        ply
        plx
        plp
        sec
        rts

nr_ready:
        ldx     #60
nr_ready_poll:
        lda     APUIO0
        cmp     #$AA
        bne     nr_ready_next
        lda     APUIO1
        cmp     #$BB
        beq     nr_ok
nr_ready_next:
        jsr     wait_vblank
        dex
        bne     nr_ready_poll
        sec
        rts
nr_ok:
        clc
        rts

nr_echo:
        ldx     #$FFFF
nr_echo_poll:
        cmp     APUIO0
        beq     nr_ok
        dex
        bne     nr_echo_poll
        sec
        rts

nr_begin:
        sty     APUIO2
        lda     #1
        sta     APUIO1
        lda     NR_TOKEN
        sta     APUIO0
        jsr     nr_echo
        ldy     #0
        rts

nr_byte:
        sta     APUIO1
        tya
        sta     APUIO0
        jsr     nr_echo
        iny
        rts

nr_next:
        tya
        inc     a
        bne     nr_token_set
        inc     a
nr_token_set:
        sta     NR_TOKEN
        clc
        rts

nr_mute:
        ldy     #$00F2
        jsr     nr_begin
        bcs     nr_mute_done
        lda     #$6C
        jsr     nr_byte
        bcs     nr_mute_done
        lda     #$60
        jsr     nr_byte
        bcs     nr_mute_done
        jmp     nr_next
nr_mute_done:
        rts

nr_stub:
        ldy     #$0202
        jsr     nr_begin
        bcs     nr_stub_done
nr_stub_loop:
        lda     nr_code,y
        jsr     nr_byte
        bcs     nr_stub_done
        cpy     #nr_code_end-nr_code
        bne     nr_stub_loop
        jmp     nr_next
nr_stub_done:
        rts

nr_stack:
        ldy     #$0100
        jsr     nr_begin
        bcs     nr_stack_done
nr_stack_loop:
        lda     #$02
        jsr     nr_byte
        bcs     nr_stack_done
        cpy     #$0100
        bne     nr_stack_loop
        jmp     nr_next
nr_stack_done:
        rts

nr_code:
        .byte   $20,$8F,$6C,$F2,$8F,$60,$F3,$8F,$80,$F1,$5F,$C0,$FF
nr_code_end:
