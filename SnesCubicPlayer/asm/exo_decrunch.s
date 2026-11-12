; Exomizer 3 raw decruncher for the 65816.
;
; Decodes the raw stream produced by `exomizer raw -B -q -C` (MSB-first bit
; reader, implicit first literal, offset reuse).
;
; The algorithm follows Magnus Lind's Exomizer 3 raw decoder (exodec.c).
; This is a 65816 transliteration of that algorithm, not a copy of Lind's
; 6502 decruncher source. Lind's notice is reproduced below.
;
; Copyright (c) 2002 - 2020 Magnus Lind.
;
; This software is provided 'as-is', without any express or implied warranty.
; In no event will the authors be held liable for any damages arising from
; the use of this software.
;
; Permission is granted to anyone to use this software for any purpose,
; including commercial applications, and to alter it and redistribute it
; freely, subject to the following restrictions:
;
;   1. The origin of this software must not be misrepresented; you must not
;   claim that you wrote the original software. If you use this software in a
;   product, an acknowledgment in the product documentation would be
;   appreciated but is not required.
;
;   2. Altered source versions must be plainly marked as such, and must not
;   be misrepresented as being the original software.
;
;   3. This notice may not be removed or altered from any distribution.
;
;   4. The names of this software and/or it's copyright holders may not be
;   used to endorse or promote products derived from this software without
;   specific prior written permission.
;
; Interface:
;   D+$00..$02  in:  24-bit address of the compressed stream (EXO_SRC)
;   D+$03..$05  in:  24-bit output address (EXO_DST)
;                out: address one past the last decoded byte
;   D+$00..$BB, $1E..$1F  workspace, kept between calls (nothing else may use it)
;   EXO_REM in:  bytes the stream must produce (16-bit)
;   EXO_STOP in: exo_start returns at a token boundary once EXO_REM <= EXO_STOP,
;                with EXO_FIN clear; exo_resume continues the same stream.
;   EXO_FIN out: 1 once the end token has been read.
;   JSR exo_decode_block: one whole 1 KB block.
;   JSR exo_start / exo_resume: a block in slices (the caller sets EXO_REM and EXO_STOP).
;   M/X may be anything on entry; P is preserved.
;
; All memory accesses go through 24-bit [dp] pointers and direct-page
; operands, except EXO_STOP (low RAM, absolute addressing with DBR = 0).

        .cpu    "65816"

EXO_BLOCK   = 1024

EXO_SRC     = $00
EXO_DST     = $03
EXO_BB      = $06               ; bit buffer
EXO_CNT     = $07               ; bits left to read in exo_readbits
EXO_RV      = $08               ; 16-bit result of exo_readbits
EXO_BYTES   = $0A               ; whole bytes left to read in exo_readbits
EXO_VAL     = $0B               ; temporary bit
EXO_LEN     = $0C               ; 16-bit copy length
EXO_OFF     = $0E               ; 16-bit match offset
EXO_LIT     = $10               ; previous token was a literal
EXO_RST     = $12               ; reuse state (only bits 0..1 matter)
EXO_STARTED = $13               ; first (implicit) literal done
EXO_REUSE   = $14               ; offset reuse flag
EXO_IDX     = $15               ; token/table index scratch
EXO_PREVB   = $16               ; previous bit-count value (table build)
EXO_ACC     = $17               ; 16-bit running table value
EXO_SH      = $19               ; 16-bit 1 << bits
EXO_CP      = $1B               ; 24-bit match source pointer
EXO_REM     = $1E               ; 16-bit bytes still to make in the block
EXO_FIN     = $11               ; 1 once the end token has been read
EXO_TBL_LO  = $20               ; 52 entries, low byte of table_lo
EXO_TBL_HI  = $54               ; 52 entries, high byte of table_lo
EXO_TBL_BI  = $88               ; 52 entries, table_bi

; Resumes a stream that exo_decrunch stopped early.
exo_resume:
        php
        sep     #$30
        .as
        .xs
        cld
        jmp     exo_token

; Decodes one whole block: EXO_SRC and EXO_DST are set, the stream makes EXO_BLOCK bytes.
exo_decode_block:
        php
        rep     #$20
        .al
        lda     #EXO_BLOCK
        sta     EXO_REM
        stz     EXO_STOP
        sep     #$20
        .as
        jsr     exo_start
        plp
        rts

; Starts a stream. The caller sets EXO_REM and EXO_STOP first.
exo_start:
        php
        sep     #$30
        .as
        .xs
        cld
        stz     EXO_FIN
        jsr     exo_getbyte             ; first byte is loaded raw
        sta     EXO_BB
        jsr     exo_init_tables
        stz     EXO_STARTED
        lda     #1
        sta     EXO_RST
        sta     EXO_LIT

; Token boundary. Stops here once EXO_REM has dropped to EXO_STOP or below (the
; end token is still read when every byte is made).
exo_token:
        lda     EXO_REM
        ora     EXO_REM+1
        beq     exo_token_go
        lda     EXO_STOP+1
        cmp     EXO_REM+1
        bcc     exo_token_go            ; more than EXO_STOP bytes still to make
        bne     exo_yield
        lda     EXO_STOP
        cmp     EXO_REM
        bcc     exo_token_go
exo_yield:
        plp
        rts

exo_token_go:
        lda     EXO_STARTED
        bne     exo_token_main
        lda     #1                      ; implicit first literal
        sta     EXO_STARTED
        sta     EXO_LIT
        sta     EXO_LEN
        stz     EXO_LEN+1
        jmp     exo_do_literal

exo_token_main:
        lda     EXO_RST                 ; reuse_state = (reuse_state << 1) | lit
        asl     a
        ora     EXO_LIT
        and     #3
        sta     EXO_RST
        stz     EXO_LIT
        jsr     exo_getbit
        beq     exo_zero_path
        lda     #1                      ; 1-bit token: 1-byte literal
        sta     EXO_LEN
        stz     EXO_LEN+1
        sta     EXO_LIT
        jmp     exo_do_literal

exo_zero_path:
        stz     EXO_IDX                 ; count zeros until a 1 bit
exo_zc_loop:
        asl     EXO_BB                  ; C = next bit (inline exo_getbit)
        bne     exo_zc_have
        jsr     exo_reload
exo_zc_have:
        bcs     exo_zc_done
        inc     EXO_IDX
        bra     exo_zc_loop

exo_zc_done:
        lda     EXO_IDX
        cmp     #16
        bne     exo_not_end
        jmp     exo_done                ; end of stream

exo_not_end:
        cmp     #17
        bne     exo_match_len
        lda     #16                     ; 16-bit literal length
        jsr     exo_readbits
        lda     EXO_RV
        sta     EXO_LEN
        lda     EXO_RV+1
        sta     EXO_LEN+1
        lda     #1
        sta     EXO_LIT
        jmp     exo_do_literal

exo_match_len:
        ldx     EXO_IDX
        lda     EXO_TBL_BI,x
        jsr     exo_readbits
        clc
        lda     EXO_RV
        adc     EXO_TBL_LO,x
        sta     EXO_LEN
        lda     EXO_RV+1
        adc     EXO_TBL_HI,x
        sta     EXO_LEN+1

        stz     EXO_REUSE               ; reuse bit only read when (rst & 3) == 1
        lda     EXO_RST
        cmp     #1
        bne     exo_no_reuse_bit
        jsr     exo_getbit
        sta     EXO_REUSE
exo_no_reuse_bit:
        lda     EXO_REUSE
        bne     exo_do_match

        lda     EXO_LEN+1               ; idx = length > 3 ? 2 : length - 1
        bne     exo_idx2
        lda     EXO_LEN
        cmp     #4
        bcs     exo_idx2
        dec     a
        bra     exo_idx_set
exo_idx2:
        lda     #2
exo_idx_set:
        sta     EXO_IDX
        lda     EXO_IDX                 ; bits: idx 0 reads 2, others read 4
        bne     exo_offbits4
        lda     #2
        bra     exo_offbits
exo_offbits4:
        lda     #4
exo_offbits:
        jsr     exo_readbits
        lda     EXO_IDX                 ; base = 48 - 16 * idx
        asl     a
        asl     a
        asl     a
        asl     a
        eor     #$FF
        clc
        adc     #49
        clc
        adc     EXO_RV
        tax                             ; X = v
        lda     EXO_TBL_BI,x
        jsr     exo_readbits
        clc
        lda     EXO_RV
        adc     EXO_TBL_LO,x
        sta     EXO_OFF
        lda     EXO_RV+1
        adc     EXO_TBL_HI,x
        sta     EXO_OFF+1

exo_do_match:
        jsr     exo_take
        sec                             ; CP = DST - OFF
        lda     EXO_DST
        sbc     EXO_OFF
        sta     EXO_CP
        lda     EXO_DST+1
        sbc     EXO_OFF+1
        sta     EXO_CP+1
        lda     EXO_DST+2
        sbc     #0
        sta     EXO_CP+2
        lda     EXO_LEN
        ora     EXO_LEN+1
        bne     exo_mcopy
        jmp     exo_token
exo_mcopy:
        lda     [EXO_CP]
        sta     [EXO_DST]
        inc     EXO_CP
        bne     exo_mc_cp_done
        inc     EXO_CP+1
        bne     exo_mc_cp_done
        inc     EXO_CP+2
exo_mc_cp_done:
        inc     EXO_DST
        bne     exo_mc_dst_done
        inc     EXO_DST+1
        bne     exo_mc_dst_done
        inc     EXO_DST+2
exo_mc_dst_done:
        lda     EXO_LEN
        bne     exo_mc_dec
        dec     EXO_LEN+1
exo_mc_dec:
        dec     EXO_LEN
        lda     EXO_LEN
        ora     EXO_LEN+1
        bne     exo_mcopy
        jmp     exo_token

exo_do_literal:
        jsr     exo_take
        lda     EXO_LEN
        ora     EXO_LEN+1
        bne     exo_lcopy
        jmp     exo_token
exo_lcopy:
        jsr     exo_getbyte
        sta     [EXO_DST]
        inc     EXO_DST
        bne     exo_lc_dst_done
        inc     EXO_DST+1
        bne     exo_lc_dst_done
        inc     EXO_DST+2
exo_lc_dst_done:
        lda     EXO_LEN
        bne     exo_lc_dec
        dec     EXO_LEN+1
exo_lc_dec:
        dec     EXO_LEN
        lda     EXO_LEN
        ora     EXO_LEN+1
        bne     exo_lcopy
        jmp     exo_token

exo_done:
        lda     #1
        sta     EXO_FIN
        plp
        rts

; Counts the EXO_LEN bytes of a token off the bytes the block still has to make.
exo_take:
        sec
        lda     EXO_REM
        sbc     EXO_LEN
        sta     EXO_REM
        lda     EXO_REM+1
        sbc     EXO_LEN+1
        sta     EXO_REM+1
        rts

; A = next input byte, source pointer advanced (24-bit).
exo_getbyte:
        lda     [EXO_SRC]
        inc     EXO_SRC
        bne     exo_gb_ret
        inc     EXO_SRC+1
        bne     exo_gb_ret
        inc     EXO_SRC+2
exo_gb_ret:
        rts

; Refill the bit buffer. Leaves carry = next bit.
exo_reload:
        jsr     exo_getbyte
        asl     a                       ; C = bit 7, A = (byte << 1) & $FF
        ora     #1
        sta     EXO_BB
        rts

; A = next bit (0 or 1), MSB-first.
exo_getbit:
        asl     EXO_BB
        bne     exo_gbit_have
        jsr     exo_reload
exo_gbit_have:
        lda     #0
        rol     a
        rts

; A = number of bits (0..16). Result in EXO_RV (16-bit).
; Reads n & 7 bits MSB-first, then n >> 3 whole bytes (high byte first).
exo_readbits:
        pha
        and     #7
        sta     EXO_CNT
        pla
        lsr     a
        lsr     a
        lsr     a
        sta     EXO_BYTES
        stz     EXO_RV
        stz     EXO_RV+1
        lda     EXO_CNT
        beq     exo_rb_bytes
exo_rb_bit_loop:
        asl     EXO_BB                  ; C = next bit (inline exo_getbit)
        bne     exo_rb_have
        jsr     exo_reload
exo_rb_have:
        rol     EXO_RV                  ; RV = RV << 1 | bit
        rol     EXO_RV+1
        dec     EXO_CNT
        bne     exo_rb_bit_loop
exo_rb_bytes:
        lda     EXO_BYTES
        beq     exo_rb_done
exo_rb_byte_loop:
        jsr     exo_getbyte
        pha
        lda     EXO_RV
        sta     EXO_RV+1
        pla
        sta     EXO_RV
        dec     EXO_BYTES
        bne     exo_rb_byte_loop
exo_rb_done:
        rts

; Build table_lo (EXO_TBL_LO/HI) and table_bi (EXO_TBL_BI) for 52 entries.
exo_init_tables:
        stz     EXO_ACC
        stz     EXO_ACC+1
        stz     EXO_PREVB
        ldx     #0
exo_it_loop:
        txa
        and     #15
        bne     exo_it_add
        lda     #1                      ; entry starts a new group
        sta     EXO_ACC
        stz     EXO_ACC+1
        bra     exo_it_store
exo_it_add:
        lda     #1                      ; SH = 1 << previous bit count
        sta     EXO_SH
        stz     EXO_SH+1
        ldy     EXO_PREVB
        beq     exo_it_shdone
exo_it_shl:
        asl     EXO_SH
        rol     EXO_SH+1
        dey
        bne     exo_it_shl
exo_it_shdone:
        clc
        lda     EXO_ACC
        adc     EXO_SH
        sta     EXO_ACC
        lda     EXO_ACC+1
        adc     EXO_SH+1
        sta     EXO_ACC+1
exo_it_store:
        lda     EXO_ACC
        sta     EXO_TBL_LO,x
        lda     EXO_ACC+1
        sta     EXO_TBL_HI,x
        lda     #3
        jsr     exo_readbits
        lda     EXO_RV
        sta     EXO_IDX                 ; low 3 bits of bit count
        lda     #1
        jsr     exo_readbits
        lda     EXO_RV
        asl     a
        asl     a
        asl     a
        ora     EXO_IDX
        sta     EXO_TBL_BI,x
        sta     EXO_PREVB
        inx
        cpx     #52
        beq     exo_it_end
        jmp     exo_it_loop
exo_it_end:
        rts
