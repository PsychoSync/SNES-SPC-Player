; LZSS block decoder for the 65816. Matches the stream written by
; tools/build_rom.py, which mirrors SPCBankCore/LZSS.swift without the size
; header. Each block decodes to exactly LZ_BLOCK_SIZE bytes.
;
; Interface:
;   SRC_PTR  in:  24-bit ROM address of the block's compressed stream
;            out: advanced past the consumed stream
;   DST_PTR  in:  24-bit WRAM address of the 1 KB output
;            out: advanced by LZ_BLOCK_SIZE
;   JSR lzss_decode_block. Uses DP $C6-$CF, DP must be $0000.
;   Expects 8-bit A on entry. Preserves P.
;
; Pointer increments carry into the bank byte, so the output may cross from
; bank $7E into $7F.

        .cpu    "65816"

LZ_BLOCK_SIZE = 1024


; Decodes a whole block in one call.
lzss_decode_block:
        jsr     lzss_begin
        rep     #$20
        .al
        stz     LZ_STOP
        sep     #$20
        .as
        jmp     lzss_run

; Starts a block: LZ_REMAIN bytes are still to be made.
lzss_begin:
        rep     #$20
        .al
        lda     #LZ_BLOCK_SIZE
        sta     LZ_REMAIN
        sep     #$20
        .as
        stz     LZ_BITS
        stz     LZ_FIN
        rts

; Decodes until the block is done (LZ_FIN set) or until LZ_REMAIN has dropped to
; LZ_STOP or below. Then it returns at a token boundary with LZ_FIN clear, and
; the state stays in place for the next call.
lzss_run:
        php
        sep     #$20
        .as
        rep     #$10
        .xl

lzss_token:
        rep     #$20
        .al
        lda     LZ_REMAIN
        beq     lzss_done
        lda     LZ_STOP
        cmp     LZ_REMAIN
        bcc     lzss_go
        sep     #$20
        .as
        plp
        rts

lzss_go:
        sep     #$20
        .as
        lda     LZ_BITS
        bne     lzss_have_bits
        lda     [SRC_PTR]
        jsr     lzss_inc_src
        sta     LZ_FLAGS
        lda     #8
        sta     LZ_BITS

lzss_have_bits:
        lsr     LZ_FLAGS                ; carry = this token's flag bit
        dec     LZ_BITS
        bcs     lzss_literal

        lda     [SRC_PTR]               ; match byte 0: (distance - 1) low
        jsr     lzss_inc_src
        sta     LZ_DIST
        lda     [SRC_PTR]               ; match byte 1: dist high | len - 3
        jsr     lzss_inc_src
        sta     LZ_LEN
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        sta     LZ_DIST+1
        lda     LZ_LEN
        and     #$0f
        clc
        adc     #3
        sta     LZ_LEN

        ; MATCH_PTR = DST_PTR - distance, where distance = LZ_DIST + 1
        rep     #$20
        .al
        inc     LZ_DIST
        lda     DST_PTR
        sec
        sbc     LZ_DIST
        sta     MATCH_PTR
        sep     #$20
        .as
        lda     DST_PTR+2
        sbc     #$00
        sta     MATCH_PTR+2

lzss_copy:
        lda     [MATCH_PTR]
        sta     [DST_PTR]
        jsr     lzss_inc_match
        jsr     lzss_inc_dst
        jsr     lzss_dec_remaining
        dec     LZ_LEN
        bne     lzss_copy
        jmp     lzss_token

lzss_literal:
        lda     [SRC_PTR]
        jsr     lzss_inc_src
        sta     [DST_PTR]
        jsr     lzss_inc_dst
        jsr     lzss_dec_remaining
        jmp     lzss_token

lzss_done:
        sep     #$20
        .as
        lda     #1
        sta     LZ_FIN
        plp
        rts

; Each increment helper preserves A and leaves the processor in 8-bit A.
lzss_inc_src:
        rep     #$20
        .al
        inc     SRC_PTR
        sep     #$20
        .as
        bne     lzss_inc_src_done
        inc     SRC_PTR+2
lzss_inc_src_done:
        rts

lzss_inc_dst:
        rep     #$20
        .al
        inc     DST_PTR
        sep     #$20
        .as
        bne     lzss_inc_dst_done
        inc     DST_PTR+2
lzss_inc_dst_done:
        rts

lzss_inc_match:
        rep     #$20
        .al
        inc     MATCH_PTR
        sep     #$20
        .as
        bne     lzss_inc_match_done
        inc     MATCH_PTR+2
lzss_inc_match_done:
        rts

lzss_dec_remaining:
        rep     #$20
        .al
        dec     LZ_REMAIN
        sep     #$20
        .as
        rts
