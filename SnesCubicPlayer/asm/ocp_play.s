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
        stz     BLK_BUSY

ps_block:
        sep     #$20
        .as
        lda     BLK_BUSY
        bne     ps_dispatch             ; a block part way through keeps its source pointer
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

ps_dispatch:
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
        jmp     ps_to_wram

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
        jmp     ps_to_wram

ps_lzss:
        lda     BLK_BUSY
        bne     ps_lzss_go
        rep     #$20
        .al
        lda     BLK_DST
        sta     DST_PTR
        sep     #$20
        .as
        lda     BLK_DST+2
        sta     DST_PTR+2
        jsr     lzss_begin
ps_lzss_go:
        rep     #$20
        .al
        lda     LZ_REMAIN
        sec
        sbc     #BLK_CHUNK
        bcs     ps_lzss_stop
        lda     #0
ps_lzss_stop:
        sta     LZ_STOP
        sep     #$20
        .as
        jsr     lzss_run
        lda     LZ_FIN
        bne     ps_block_done
        lda     #1
        sta     BLK_BUSY
        jmp     ps_yield

ps_exo:
        lda     BLK_BUSY
        bne     ps_exo_go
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
        rep     #$20
        .al
        lda     #LZ_BLOCK_SIZE
        sta     EXO_REM
        sep     #$20
        .as
ps_exo_go:
        rep     #$20
        .al
        lda     EXO_REM
        sec
        sbc     #BLK_CHUNK
        bcs     ps_exo_stop
        lda     #0
ps_exo_stop:
        sta     EXO_STOP
        sep     #$20
        .as
        lda     BLK_BUSY
        bne     ps_exo_more
        jsr     exo_start
        bra     ps_exo_end
ps_exo_more:
        jsr     exo_resume
ps_exo_end:
        lda     EXO_FIN
        bne     ps_block_done
        lda     #1
        sta     BLK_BUSY
        jmp     ps_yield

; The block is complete: move on to the next entry.
ps_block_done:
        stz     BLK_BUSY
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
        lda     NEW_HOOK                ; the song is faded in by spec_volume: start it silent
        and     #$02
        sta     LOAD_MUTE
        jsr     spc_load
        stz     LOAD_MUTE
        lda     APU_TRANSFER_SUCCESS
        beq     ps_fail
        rep     #$30
        .al
        .xl
        lda     PLAY_IDX
        sta     PLAYING
        sta     PF_IDX
        lda     NEW_HOOK
        and     #$0001
        sta     HOOK_LIVE
        lda     NEW_HOOK
        and     #$0002
        lsr     a
        sta     SPECTRUM_CAP
        jsr     spec_song_start
        jsr     pl_mark_played
        jsr     fade_in_start
        stz     TIME_F
        ; Auto-advance length: REC_SECS * 60 frames, computed as secs*64 - secs*4.
        lda     PLAY_IDX
        sta     TMP_A
        jsr     calc_rec_ptr
        ldy     #REC_SECS
        lda     [REC_PTR],y
        sta     TMP_B
        asl     a
        asl     a
        sta     TMP_A
        lda     TMP_B
        asl     a
        asl     a
        asl     a
        asl     a
        asl     a
        asl     a
        sec
        sbc     TMP_A
        sta     PLAY_LIMIT
        lda     #$0000
        sta     PLAY_T
        lda     #$FFFF
        sta     AUTO_NEXT
        jsr     ui_build_playing_text
        jsr     ui_mark_all
        sep     #$20
        .as
        lda     #$01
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
        stz     SPECTRUM_CAP
        stz     FADE_MODE
        lda     #FADE_FULL
        sta     FADE_LVL
        sep     #$20
        .as
        stz     LD_ACTIVE
        rep     #$20
        .al
        jsr     ui_mark_all
        plp
        rts

; A block stopped at its stop mark. Its state stays in the decoder, so the next
; pass resumes the same block.
ps_yield:
        jsr     ps_save_state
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

; Keeps the staging buffer one song ahead. Manual mode stages the cursor song once
; the cursor has rested PF_SETTLE frames (5 s). Auto mode stages the song chosen by
; pick_next as soon as the current song is hooked and playing. A prefetch is
; dropped when a different song becomes the target.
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
        bra     pt_pick
pt_still:
        lda     STILL_T
        cmp     #PF_SETTLE
        bcs     pt_pick
        clc
        adc     DELTA
        sta     STILL_T
pt_pick:
        ; Auto playback is always active; AUTO_MODE only selects ordering.
        lda     HOOK_LIVE
        beq     pt_done
        rep     #$30
        .al
        .xl
        lda     PLAYING
        cmp     #$FFFF
        beq     pt_done
        lda     AUTO_NEXT
        cmp     #$FFFE
        bcs     pt_done
pt_want:
        sta     TMP_B
        cmp     N_SONGS
        bcs     pt_done
        cmp     PLAYING
        beq     pt_done
        lda     PF_IDX
        cmp     TMP_B
        beq     pt_done                 ; already staged (or failed) for this song
        sep     #$20
        .as
        lda     LD_ACTIVE
        beq     pt_start
        lda     LD_PREFETCH
        beq     pt_done                 ; a normal load is in progress
        stz     LD_ACTIVE               ; a different prefetch is running: cancel it
        stz     LD_PREFETCH
        stz     PF_READY
pt_start:
        rep     #$30
        .al
        .xl
        lda     TMP_B
        sta     TMP_A
        jsr     calc_rec_ptr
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
        lda     TMP_B
        sta     PF_IDX
        sep     #$20
        .as
        stz     PF_READY
        lda     #$01
        sta     LD_PREFETCH
        sta     LD_ACTIVE
        stz     BLK_BUSY
pt_done:
        plp
        rts

; Auto-advance. Runs while the current song is hooked (so the driver can be
; re-entered) and no load is running. Counts PLAY_T up to PLAY_LIMIT. From
; PRELOAD_T before the end the next song is chosen (AUTO_NEXT) and staged. The
; fade-out starts FADE_OUT_T before the end, and at the end AUTO_NEXT starts.
auto_tick:
        php
        sep     #$20
        .as
        lda     HOOK_LIVE
        bne     at_hooked
        plp
        rts
at_hooked:
        lda     LD_ACTIVE               ; a preload keeps the song timer going, a load does not
        beq     at_ld_idle
        lda     LD_PREFETCH
        beq     at_busy
at_ld_idle:
        lda     START_REQ
        beq     at_req_idle
at_busy:
        plp
        rts
at_req_idle:
        rep     #$30
        .al
        .xl
        lda     PLAYING
        cmp     #$FFFF
        beq     at_exit
        lda     AUTO_NEXT
        cmp     #$FFFE
        beq     at_exit                 ; nothing else to play
        cmp     #$FFFF
        bne     at_count
        lda     PLAY_LIMIT              ; not chosen yet: choose once the preload window opens
        sec
        sbc     PRELOAD_T
        bcs     at_pre_ok
        lda     #$0000
at_pre_ok:
        cmp     PLAY_T
        bne     at_pre_check
        bra     at_pick
at_pre_check:
        bcs     at_count                ; the window opens later: keep counting
at_pick:
        jsr     pick_next
        lda     AUTO_NEXT
        cmp     #$FFFE
        beq     at_exit
at_count:
        lda     PLAY_T
        clc
        adc     DELTA
        sta     PLAY_T
        lda     FADE_MODE               ; start the fade-out once
        bne     at_fade_done
        lda     SPECTRUM_CAP
        beq     at_fade_done            ; no DSP volume control for this song
        lda     PLAY_LIMIT
        sec
        sbc     FADE_OUT_T
        bcs     at_fo_ok
        lda     #$0000
at_fo_ok:
        sta     U0                      ; fade-out start
        cmp     PLAY_T
        beq     at_fade_start
        bcs     at_fade_done            ; still before the fade-out start
at_fade_start:
        jsr     fade_out_start
at_fade_done:
        lda     PLAY_T
        cmp     PLAY_LIMIT
        bcc     at_exit
        lda     AUTO_NEXT
        cmp     #$FFFF
        beq     at_exit                 ; never start "not chosen"
        sta     PLAY_IDX
        sep     #$20
        .as
        lda     #$01
        sta     START_REQ
at_exit:
        plp
        rts

; Chooses the next playlist entry: the first unplayed one in order, or a uniformly
; random one among the unplayed when shuffling. Entries that cannot be replaced
; afterwards (no driver hook, or the playing song) count as played for this round.
; Carry set if AUTO_NEXT now holds the entry. Entries are marked played when they
; start (pl_mark_played), so a pick that is replaced costs nothing.
pn_playlist:
        rep     #$30
        .al
        .xl
        lda     PL_COUNT
        bne     pnp_have
        jmp     pnp_none
pnp_have:
        stz     U6                      ; entry being examined
        stz     U7                      ; entries still to play
pnp_pass1:
        lda     U6
        cmp     PL_COUNT
        bcs     pnp_pass1_done
        tax
        sep     #$20
        .as
        lda     PL_FLAGS,x
        rep     #$20
        .al
        and     #$00FF
        bne     pnp_p1_next
        lda     U6
        asl     a
        tax
        lda     PL_LIST,x
        sta     TMP_B
        cmp     PLAYING
        beq     pnp_p1_skip
        jsr     pn_hooked
        bcs     pnp_p1_count
pnp_p1_skip:
        lda     U6
        tax
        sep     #$20
        .as
        lda     #$01
        sta     PL_FLAGS,x
        rep     #$20
        .al
        bra     pnp_p1_next
pnp_p1_count:
        inc     U7
pnp_p1_next:
        inc     U6
        bra     pnp_pass1
pnp_pass1_done:
        lda     U7
        beq     pnp_none
        stz     U5                      ; the k-th remaining entry: 0 = the first
        lda     AUTO_MODE
        and     #$00FF
        beq     pnp_pass2
        lda     U7
        jsr     pn_random_below
        sta     U5
pnp_pass2:
        stz     U6
pnp_scan:
        lda     U6
        tax
        sep     #$20
        .as
        lda     PL_FLAGS,x
        rep     #$20
        .al
        and     #$00FF
        bne     pnp_s_next
        lda     U5
        beq     pnp_chosen
        dec     U5
pnp_s_next:
        inc     U6
        bra     pnp_scan
pnp_chosen:
        lda     U6
        asl     a
        tax
        lda     PL_LIST,x
        sta     AUTO_NEXT
        sec
        rts
pnp_none:
        clc
        rts

; A = n (1..255) in, A = a random number 0..n-1 out. Uses the shuffle generator,
; a 16-bit xorshift (period 65535; the seed is never zero).
pn_random_below:
        sta     U3
        lda     RNG
        sta     U4
        asl     U4                      ; x ^= x << 7
        asl     U4
        asl     U4
        asl     U4
        asl     U4
        asl     U4
        asl     U4
        lda     RNG
        eor     U4
        sta     RNG
        lda     RNG
        sta     U4
        lsr     U4                      ; x ^= x >> 9
        lsr     U4
        lsr     U4
        lsr     U4
        lsr     U4
        lsr     U4
        lsr     U4
        lsr     U4
        lsr     U4
        lda     RNG
        eor     U4
        sta     RNG
        xba                             ; x ^= x << 8
        and     #$FF00
        eor     RNG
        sta     RNG
        xba
        and     #$00FF
        sep     #$20
        .as
        sta     $4202
        lda     U3
        sta     $4203
        nop
        nop
        nop
        nop
        lda     $4217                   ; high byte of hi * n: 0..n-1
        rep     #$20
        .al
        and     #$00FF
        rts

pick_next:
        php
        rep     #$30
        .al
        .xl
        lda     N_SONGS
        cmp     #$0002
        bcc     pn_none
        jsr     pn_playlist
        bcs     pn_exit
        sep     #$20
        .as
        lda     AUTO_MODE
        rep     #$30
        .al
        .xl
        and     #$00FF
        cmp     #$0001
        beq     pn_shuffle
        lda     N_SONGS
        sta     PN_CNT
        lda     PLAYING
        sta     TMP_B
pn_lin:
        lda     TMP_B
        inc     a
        cmp     N_SONGS
        bcc     pn_lin_ok
        lda     #$0000
pn_lin_ok:
        sta     TMP_B
        cmp     PLAYING
        beq     pn_lin_next
        jsr     pn_hooked
        bcs     pn_found
pn_lin_next:
        dec     PN_CNT
        bne     pn_lin
        bra     pn_none
pn_shuffle:
        lda     #$0040
        sta     PN_CNT
pn_rand:
        lda     N_SONGS
        jsr     pn_random_below
        sta     TMP_B
        cmp     PLAYING
        beq     pn_rand_next
        jsr     pn_hooked
        bcs     pn_found
pn_rand_next:
        dec     PN_CNT
        bne     pn_rand
pn_none:
        lda     #$FFFE
        sta     AUTO_NEXT
        bra     pn_exit
pn_found:
        lda     TMP_B
        sta     AUTO_NEXT
pn_exit:
        plp
        rts

; Carry set if song TMP_B has the hook flag (record byte 7). TMP_A is preserved.
pn_hooked:
        rep     #$30
        .al
        .xl
        lda     TMP_A
        pha
        lda     TMP_B
        sta     TMP_A
        jsr     calc_rec_ptr
        pla
        sta     TMP_A
        sep     #$20
        .as
        ldy     #$0007
        lda     [REC_PTR],y
        rep     #$30
        .al
        .xl
        and     #$00FF
        beq     pn_plain
        sec
        rts
pn_plain:
        clc
        rts

; Marks the playlist entry of the song that has just started as played.
pl_mark_played:
        lda     PL_COUNT
        beq     plm_done
        stz     U6
plm_loop:
        lda     U6
        cmp     PL_COUNT
        bcs     plm_done
        asl     a
        tax
        lda     PL_LIST,x
        cmp     PLAY_IDX
        beq     plm_hit
        inc     U6
        bra     plm_loop
plm_hit:
        lda     U6
        tax
        sep     #$20
        .as
        lda     #$01
        sta     PL_FLAGS,x
        rep     #$20
        .al
plm_done:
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

