; Spectrum bars of the experimental player.
;
; BAR_L and BAR_R hold 29 bar heights each (0..72 lines, even). Every bar is
; one character wide; a BG1 map cell holds two neighbouring bars, so each
; (row, left state, right state) combination has its own pair of tiles
; (tools/ocp_ui.py).
;
; The spectrum is a model, not an FFT: the S-DSP output cannot be read, so
; each frame the live state of the 8 voices (envelope, pitch, volume, sample
; number) is read through the driver hook (tools/spc_hook.py). Every sample of
; the song has a band profile (tools/spc_bands.py). A voice shifts its
; sample's profile along the band axis by its pitch, lowers it by its
; envelope and volume, and the loudest voice sets each band. All levels are in
; "steps" (two bar lines, 42 / 36 dB), so only small integers are added.
; A song without a driver hook has no live state to read: its bars follow the
; per-voice envelope timeline stored in ROM (spec_timeline, tools/spc_timeline.py).

ROW_BARS        = 18
BAR_ROWS        = 9
CAP_STATE       = 5

SHIFT_BIAS      = 64            ; band_shift holds shift + SHIFT_BIAS
EXTENT_OFFSET   = 30            ; first and last used band inside a profile
ENV_MIN         = 3             ; envelopes below this are not drawn
MAX_ATT         = 36            ; a voice attenuated this much is not drawn
SPC_WAIT        = 600           ; polls of port 3 before an exchange times out
SP_FALL         = 2             ; lines a bar falls per engine frame (every other frame)

; Called when a song has just been loaded.
spec_song_start:
        lda     SPC_DSP+$0C
        and     #$00FF
        sta     MVOL_L
        lda     SPC_DSP+$1C
        and     #$00FF
        sta     MVOL_R
        stz     VOL_DIRTY
        stz     SONG_PROF
        stz     SONG_PROF+2
        ldx     #62
sss_voices:
        stz     VOICE,x                 ; every voice reads its parameters again
        dex
        dex
        bpl     sss_voices
        lda     PLAY_IDX
        sta     TMP_A
        jsr     calc_rec_ptr
        ldy     #REC_PROF
        lda     [REC_PTR],y
        sta     SONG_PROF
        iny
        iny
        lda     [REC_PTR],y
        and     #$00FF
        sta     SONG_PROF+2
        ldy     #REC_SPEC_N             ; the spectrum timeline, if the song has one
        lda     [REC_PTR],y
        sta     TL_LEN
        ldy     #REC_SPEC_KIND
        lda     [REC_PTR],y
        and     #$00FF
        sta     TL_KIND
        ldy     #REC_SPEC
        lda     [REC_PTR],y
        sta     TL_PTR
        ldy     #REC_SPEC+2
        lda     [REC_PTR],y
        sep     #$20
        .as
        sta     TL_PTR+2
        rep     #$20
        .al
        lda     VBL_CNT
        sta     TL_BASE
        sep     #$20
        .as
        stz     APUIO3                  ; no stale exchange for the new driver
        rep     #$20
        .al
        rts

; Called every frame in the text view while a new song's hook is pending. HOOK_LIVE is set only
; after the driver echoes an exchange: a song whose hook never runs keeps the SPC700 out of the
; IPL, so a skip would time out. After HOOK_TRIES frames without an echo the song counts as
; unhooked: no skip, no spectrum, no DSP fade.
hook_confirm:
        lda     HOOK_PEND
        beq     hc_ret
        sep     #$20                    ; the trampoline answers only when port 0 reads 0 (no command)
        .as
        stz     APUIO0
        rep     #$20
        .al
        lda     #$9C8C                  ; read MVOLL and MVOLR (bit 7 set on both)
        jsr     spc_xchg
        bcc     hc_echo
        dec     HOOK_TRY
        bne     hc_ret
        stz     HOOK_PEND
        stz     SPECTRUM_CAP
        lda     NATIVE_ID
        cmp     #NATIVE_FF4_SERVICE
        beq     hc_service_fail
        cmp     #NATIVE_FF4_GAIN
        bne     hc_ret
hc_service_fail:
        sep     #$20
        .as
        lda     #8
        sta     APU_TIMEOUT_CODE
        rep     #$20
        .al
        lda     #1
        sta     STAT_DIRTY
        rts
hc_echo:
        stz     HOOK_PEND
        lda     #$0001
        sta     HOOK_LIVE
hc_ret:
        rts

; Called every frame.
spec_tick:
        jsr     spec_volume
        lda     SPECTRUM_ON
        bne     st_on
        rts
st_on:
        lda     TL_KIND
        cmp     #1
        bne     st_rate
        lda     TL_IDX
        cmp     TL_LEN
        bcc     st_update
st_rate:
        lda     FRAME_CNT
        and     #$0001
        bne     st_draw
st_update:
        jsr     spec_engine             ; draw new heights before the next vblank, not a frame later
st_draw:
        stz     SP_DIRTY
        stz     SPEC_SIDE
        jsr     spec_draw_panel
        lda     #1
        sta     SPEC_SIDE
        jsr     spec_draw_panel
        lda     SP_DIRTY
        beq     st_done
        lda     VRAM_ROWS
        ora     #$0004
        sta     VRAM_ROWS
st_done:
        rts

; A = register 0 | register 1 << 8; a register number with bit 7 set is read.
; A register 0 without bit 7 is written with the value in the high byte
; instead. Returns A = value 0 | value 1 << 8, carry set on timeout.
; M and X stay 16 bit. Port 0 stays free: the driver reads it from its own
; timer routine.
spc_xchg:
        sta     APUIO1                  ; ports 1 and 2
        sep     #$20
        .as
        lda     CMD_SEQ
        inc     a
        and     #$3F
        ora     #$C0
        sta     CMD_SEQ
        sta     APUIO3
        ldx     #SPC_WAIT
        lda     HOOK_SLOW
        beq     sx_wait
        ldx     #4096                   ; bounded wait spans a low-frequency scheduler tick
sx_wait:
        lda     APUIO3
        cmp     CMD_SEQ
        beq     sx_ok
        dex
        bne     sx_wait
        stz     APUIO3
        rep     #$30
        .al
        .xl
        sec
        rts
sx_ok:
        rep     #$20
        .al
        lda     APUIO1                  ; both values
        sep     #$20
        .as
        stz     APUIO3                  ; release the driver
        rep     #$30
        .al
        .xl
        clc
        rts

; |signed byte| in A, limited to 127.
sp_abs:
        and     #$00FF
        cmp     #$0080
        bcc     sa_done
        eor     #$00FF
        inc     a
        cmp     #$0080
        bcc     sa_done
        lda     #$007F
sa_done:
        rts

; Sets TGT_L / TGT_R from the song's spectrum timeline (a song without a driver hook). Each
; entry is 4 bytes (15 entries a second): byte j holds voice 2j in its high nibble and voice 2j+1
; in its low nibble, and each band takes the level of one voice (BAND_VOICE). Past the end of the
; timeline the levels are 0.
spec_timeline:
        lda     TL_LEN
        bne     stl_run
        rts
stl_run:
        lda     VBL_CNT
        sec
        sbc     TL_BASE
        lsr     a
        lsr     a
        sta     TL_IDX                  ; 4 frames per entry
        cmp     TL_LEN
        bcc     stl_read
        sep     #$20
        .as
        stz     TL_RAW
        stz     TL_RAW+1
        stz     TL_RAW+2
        stz     TL_RAW+3
        bra     stl_unpack
stl_read:
        asl     a
        asl     a
        tay
        sep     #$20
        .as
        ldx     #0
stl_copy:
        lda     [TL_PTR],y
        sta     TL_RAW,x
        iny
        inx
        cpx     #4
        bne     stl_copy
stl_unpack:
        lda     TL_RAW
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        sta     TL_VOL
        lda     TL_RAW
        and     #$0F
        sta     TL_VOL+1
        lda     TL_RAW+1
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        sta     TL_VOL+2
        lda     TL_RAW+1
        and     #$0F
        sta     TL_VOL+3
        lda     TL_RAW+2
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        sta     TL_VOL+4
        lda     TL_RAW+2
        and     #$0F
        sta     TL_VOL+5
        lda     TL_RAW+3
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        sta     TL_VOL+6
        lda     TL_RAW+3
        and     #$0F
        sta     TL_VOL+7
        rep     #$20
        .al
        ldy     #0
stl_band:
        lda     BAND_VOICE,y
        and     #$00FF
        tax
        lda     TL_VOL,x
        and     #$00FF
        asl     a                       ; levels 0..15 become 0..30 steps
        sta     TL_LVL
        tya
        asl     a
        tax
        lda     TL_LVL
        sta     TGT_L,x
        sta     TGT_R,x
        iny
        cpy     #29
        bne     stl_band
        rts

BAND_VOICE:                             ; the voice whose level drives each of the 29 bands
        .byte   0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 6, 6, 6, 6, 7, 7, 7

; Recorded stereo PCM FFT: one L/R nibble pair per frequency band, 15 entries/s.
spec_pcm:
        stz     SP_VATT
        lda     NATIVE_ID
        cmp     #NATIVE_FF6
        beq     spcm_gain
        cmp     #NATIVE_KART
        beq     spcm_index
        cmp     #NATIVE_FOX
        beq     spcm_index
        cmp     #NATIVE_FF4_SERVICE
        beq     spcm_index
        lda     SPECTRUM_CAP
        beq     spcm_index
spcm_gain:
        lda     #255
        jsr     sp_scale_unsigned
        jsr     sp_fade
        tax
        lda     band_att,x
        and     #$00FF
        sta     SP_VATT
spcm_index:
        lda     VBL_CNT
        sec
        sbc     TL_BASE
        lsr     a
        lsr     a
        sta     TL_IDX
        cmp     TL_LEN
        bcc     spcm_read
        rts
spcm_read:
        stz     U1
        .rept 5
        asl     a
        rol     U1
        .endrept
        sta     U0                      ; 24-bit index * 32
        lda     TL_IDX
        asl     a
        clc
        adc     TL_IDX
        sta     U2
        lda     U0
        sec
        sbc     U2                      ; index * 29
        sta     U0
        lda     U1
        sbc     #0
        sta     U1
        lda     TL_PTR
        clc
        adc     U0
        sta     PROF_PTR
        lda     TL_PTR+2
        and     #$00FF
        adc     U1
        sta     PROF_PTR+2
        ldy     #0
spcm_band:
        lda     [PROF_PTR],y
        and     #$00FF
        sta     SP_TMP
        and     #$000F
        asl     a
        tax
        lda     timeline_steps,x
        sec
        sbc     SP_VATT
        bcs     spcm_right
        lda     #0
spcm_right:
        sta     SP_CHAN
        lda     SP_TMP
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        asl     a
        tax
        lda     timeline_steps,x
        sec
        sbc     SP_VATT
        bcs     spcm_left
        lda     #0
spcm_left:
        sta     SP_TMP
        tya
        asl     a
        tax
        lda     SP_TMP
        sta     TGT_L,x
        lda     SP_CHAN
        sta     TGT_R,x
        iny
        cpy     #29
        bne     spcm_band
        clc
        rts

; Sends the master volume of the song, scaled by VOLUME_LEVEL and the fade level,
; to the DSP.
spec_volume:
        lda     VOL_DIRTY
        beq     sv_ret
        lda     NATIVE_ID
        cmp     #$0001
        beq     sv_native
        cmp     #NATIVE_FF4_SERVICE
        beq     sv_clear
        cmp     #NATIVE_FF4_GAIN
        bne     sv_generic
        jmp     sv_gain
sv_generic:
        lda     SPECTRUM_CAP
        beq     sv_clear
        lda     PLAYING
        cmp     #$FFFF
        beq     sv_clear
        lda     MVOL_L
        jsr     sp_scale
        jsr     sp_fade
        xba
        ora     #$000C                  ; MVOLL
        jsr     spc_xchg
        bcs     sv_ret                  ; try again next frame
        lda     MVOL_R
        jsr     sp_scale
        jsr     sp_fade
        xba
        ora     #$001C                  ; MVOLR
        jsr     spc_xchg
        bcs     sv_ret
sv_clear:
        stz     VOL_DIRTY
sv_ret:
        rts

sv_native:
        lda     PLAYING
        cmp     #$FFFF
        beq     sv_clear
        lda     NATIVE_VOL
        jsr     sp_scale_unsigned
        jsr     sp_fade_unsigned
        sep     #$20
        .as
        sta     APUIO2                  ; target music volume; echo decays naturally
        stz     APUIO1                  ; immediate, not a driver volume envelope
        lda     #$81
        sta     APUIO0
        ldx     #$FFFF                  ; bounded acknowledgement wait, also works between ticks
sv_native_wait:
        cmp     APUIO0
        beq     sv_native_ok
        dex
        bne     sv_native_wait
        lda     #$04                    ; explicit native-command timeout
        sta     APU_TIMEOUT_CODE
        rep     #$20
        .al
        lda     #$0001
        sta     STAT_DIRTY
        rts                            ; leave VOL_DIRTY set so the request is retried
sv_native_ok:
        stz     APUIO0
        lda     APU_TIMEOUT_CODE
        stz     APU_TIMEOUT_CODE
        rep     #$20
        .al
        and     #$00FF
        beq     sv_native_clean
        lda     #$0001
        sta     STAT_DIRTY
sv_native_clean:
        stz     VOL_DIRTY
        rts

sv_gain:
        lda     HOOK_LIVE
        beq     svg_ret
        lda     VOLUME_LEVEL
        ldx     PAUSE_TARGET
        beq     svg_unmuted
        lda     #0
svg_unmuted:
        jsr     sp_fade
        ora     #$0080
        sep     #$20
        .as
        sta     U0
        lda     APUIO2
        inc     a
        sta     U1
        sta     APUIO1
        lda     U0
        sta     APUIO0
        ldx     #$FFFF
svg_wait:
        lda     APUIO0
        cmp     U0
        bne     svg_next
        lda     APUIO2
        cmp     U1
        beq     svg_ok
svg_next:
        dex
        bne     svg_wait
        stz     APUIO0
        lda     #4
        sta     APU_TIMEOUT_CODE
        rep     #$20
        .al
        lda     #1
        sta     STAT_DIRTY
svg_ret:
        rts
svg_ok:
        stz     APUIO0
        lda     APU_TIMEOUT_CODE
        stz     APU_TIMEOUT_CODE
        rep     #$20
        .al
        and     #$00FF
        beq     svg_clean
        lda     #1
        sta     STAT_DIRTY
svg_clean:
        stz     VOL_DIRTY
        rts

; A = signed volume byte. Returns the byte scaled by VOLUME_LEVEL / 16 in the
; low byte, high byte clear.
sp_scale:
        and     #$00FF
        sta     U0
        cmp     #$0080
        bcc     ss_mag
        eor     #$00FF
        inc     a
ss_mag:
        jsr     sp_scale_unsigned
        sta     U1
        lda     U0
        cmp     #$0080
        bcc     ss_done
        lda     U1
        eor     #$00FF
        inc     a
        and     #$00FF
        rts
ss_done:
        lda     U1
        rts

; Native music-volume envelopes are unsigned, unlike DSP mixer registers.
sp_scale_unsigned:
        and     #$00FF
        sta     U1
        lda     VOLUME_LEVEL
        xba
        ora     U1
        sta     $4202
        nop
        nop
        nop
        nop
        lda     $4216
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        rts

; Reads the voices, raises TGT_L / TGT_R (in steps) and moves the bars.
spec_engine:
        ldx     #56
        lda     #0
se_clr:
        sta     TGT_L,x
        sta     TGT_R,x
        dex
        dex
        bpl     se_clr
        lda     PLAYING
        cmp     #$FFFF
        beq     se_idle
        lda     PAUSE_MODE
        bne     se_idle
        lda     TL_KIND
        cmp     #1
        bne     se_source
        jsr     spec_pcm
        bcs     se_pcm_end
        jmp     se_heights
se_pcm_end:
        lda     SPECTRUM_CAP
        bne     se_live                  ; beyond the recorded window, use real live data if supported
        jmp     se_heights
se_source:
        lda     SPECTRUM_CAP
        bne     se_cap
        jsr     spec_timeline           ; no hook: the bars follow the ROM timeline
        jmp     se_heights
se_cap:
        lda     PLAYING
        cmp     #$FFFF
        bne     se_live
se_idle:
        jmp     se_heights
se_live:
        lda     VOLUME_LEVEL            ; the bars follow the volume setting
        beq     se_vzero
        asl     a
        asl     a
        asl     a
        asl     a
        dec     a
        bra     se_vatt
se_vzero:
        lda     #0
se_vatt:
        tax
        lda     band_att,x
        and     #$00FF
        sta     SP_VATT
        ; Read the 8 envelopes, two voices per exchange.
        stz     SPEC_VOICE
se_env:
        lda     SPEC_VOICE
        asl     a
        asl     a
        asl     a
        asl     a
        asl     a
        sta     SP_TMP                  ; DSP register base of the first voice of the pair
        ora     #$0098
        xba                             ; ENVX of the second voice, high byte
        sta     U2
        lda     SP_TMP
        ora     #$0088                  ; ENVX of the first
        ora     U2
        jsr     spc_xchg
        bcs     se_hj
        sta     U3
        lda     SPEC_VOICE
        asl     a
        asl     a
        asl     a
        asl     a
        tax                             ; VOICE offset of the first voice
        lda     U3
        and     #$00FF
        sta     VOICE,x
        cmp     #ENV_MIN
        bcs     se_e1
        stz     VOICE+2,x               ; parameters are read again at the next note
se_e1:
        lda     U3
        xba
        and     #$00FF
        sta     VOICE+8,x
        cmp     #ENV_MIN
        bcs     se_e2
        stz     VOICE+10,x
se_e2:
        inc     SPEC_VOICE
        lda     SPEC_VOICE
        cmp     #4
        bne     se_env
        stz     SPEC_VOICE
se_voice:
        lda     SPEC_VOICE
        asl     a
        asl     a
        asl     a
        sta     SP_REC                  ; VOICE offset
        tax
        lda     VOICE,x
        cmp     #ENV_MIN
        bcs     se_check
        jmp     se_next
se_check:
        lda     VOICE+2,x               ; sample number, high byte set when read
        xba
        and     #$00FF
        beq     se_refresh              ; a new note
        lda     FRAME_CNT               ; else each voice every 4th engine frame
        lsr     a
        and     #$0003
        sta     U2
        lda     SPEC_VOICE
        and     #$0003
        cmp     U2
        bne     se_cached
        bra     se_refresh
se_hj:
        jmp     se_heights
se_refresh:
        lda     SPEC_VOICE
        asl     a
        asl     a
        asl     a
        asl     a
        sta     SP_VOICE_OFF            ; DSP register base of the voice
        ora     #$0082                  ; PITCHL
        sta     U2
        lda     SP_VOICE_OFF
        ora     #$0083                  ; PITCHH
        xba
        ora     U2
        jsr     spc_xchg
        bcs     se_hj
        and     #$3FFF
        ldx     SP_REC
        sta     VOICE+4,x
        lda     SP_VOICE_OFF
        ora     #$0080                  ; VOL L
        xba
        sta     U2
        lda     SP_VOICE_OFF
        ora     #$0084                  ; SRCN
        ora     U2
        jsr     spc_xchg
        bcs     se_hj
        sta     U3
        and     #$00FF
        ora     #$0100
        ldx     SP_REC
        sta     VOICE+2,x
        lda     U3
        xba
        jsr     sp_abs
        sta     U4
        lda     SP_VOICE_OFF
        ora     #$0081                  ; VOL R, read twice
        sta     U2
        xba
        ora     U2
        jsr     spc_xchg
        bcs     se_hj
        jsr     sp_abs
        xba
        ora     U4
        ldx     SP_REC
        sta     VOICE+6,x
se_cached:
        ldx     SP_REC
        lda     VOICE+2,x
        and     #$00FF
        sta     U5
        lda     VOICE+6,x
        and     #$00FF
        sta     SP_VL
        lda     VOICE+6,x
        xba
        and     #$00FF
        sta     SP_VR
        lda     VOICE,x
        sta     SP_ENVX
        lda     VOICE+4,x
        sta     SP_PITCH
        jsr     sp_add_voice
se_next:
        inc     SPEC_VOICE
        lda     SPEC_VOICE
        cmp     #8
        beq     se_heights
        jmp     se_voice
se_heights:
        stz     U2                      ; natural silence releases; explicit idle/mute clears
        lda     PLAYING
        cmp     #$FFFF
        beq     se_hard_silence
        lda     NATIVE_ID
        cmp     #NATIVE_FF4_SERVICE
        beq     se_release_ready
        cmp     #NATIVE_FF6
        beq     se_check_mute
        lda     SPECTRUM_CAP
        beq     se_release_ready
se_check_mute:
        lda     VOLUME_LEVEL
        beq     se_hard_silence
        lda     FADE_MODE
        beq     se_release_ready
        lda     FADE_LVL
        bne     se_release_ready
se_hard_silence:
        inc     U2
se_release_ready:
        ldy     #0
sh_bar:
        tya
        asl     a
        tax
        lda     TGT_R,x
        sta     SP_CHAN
        lda     TGT_L,x
        tyx                             ; X = left bar
        jsr     sh_chan
        tya
        clc
        adc     #32
        tax                             ; X = right bar
        lda     SP_CHAN
        jsr     sh_chan
        iny
        cpy     #29
        bne     sh_bar
        rts

; Raises TGT_L / TGT_R with the voice read into SP_* / U5.
sp_add_voice:
        lda     SONG_PROF
        ora     SONG_PROF+2
        beq     av_generic
        lda     SONG_PROF
        sta     PROF_PTR
        lda     SONG_PROF+1
        sta     PROF_PTR+1
        ldy     U5
        lda     [PROF_PTR],y
        and     #$00FF
        beq     av_generic
        asl     a
        asl     a
        asl     a
        asl     a
        asl     a
        clc
        adc     #224                    ; 256 + (number - 1) * 32
        clc
        adc     PROF_PTR
        sta     PROF_PTR
        bcc     av_ptr
        sep     #$20
        .as
        inc     PROF_PTR+2
        rep     #$20
        .al
        bra     av_ptr
av_generic:
        lda     #band_generic
        sta     PROF_PTR
        sep     #$20
        .as
        stz     PROF_PTR+2
        rep     #$20
        .al
av_ptr:
        ; Attenuation in steps: envelope + user volume + the voice's volume.
        lda     SP_ENVX
        asl     a
        tax
        lda     band_att,x
        and     #$00FF
        clc
        adc     SP_VATT
        sta     U2
        lda     SP_VL
        asl     a
        tax
        lda     band_att,x
        and     #$00FF
        clc
        adc     U2
        sta     SP_WL
        lda     SP_VR
        asl     a
        tax
        lda     band_att,x
        and     #$00FF
        clc
        adc     U2
        sta     SP_WR
        cmp     SP_WL
        bcc     av_min
        lda     SP_WL
av_min:
        cmp     #MAX_ATT
        bcc     av_pitch
        rts                             ; too quiet on both sides
av_pitch:
        lda     SP_PITCH
        and     #$3FFF
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        tax
        lda     band_shift,x
        and     #$00FF
        sec
        sbc     #SHIFT_BIAS
        sta     SP_SHIFT                ; signed
        ldy     #EXTENT_OFFSET
        lda     [PROF_PTR],y
        pha
        and     #$00FF
        sta     SP_LO                   ; first profile band in use
        pla
        xba
        and     #$00FF
        sta     SP_HI                   ; last one
        lda     SP_SHIFT
        bmi     av_down
        clc
        adc     SP_HI                   ; the last band must land inside 0..28
        cmp     #29
        bcc     av_range
        lda     #28
        sec
        sbc     SP_SHIFT
        bmi     av_none
        sta     SP_HI
        bra     av_range
av_down:
        eor     #$FFFF
        inc     a                       ; -shift: the first band that lands on band 0
        cmp     SP_LO
        bcc     av_range
        beq     av_range
        sta     SP_LO
av_range:
        lda     SP_HI
        cmp     SP_LO
        bcc     av_none
        ldy     SP_LO                   ; first profile band
        lda     SP_LO
        clc
        adc     SP_SHIFT
        asl     a
        tax                             ; its accumulator offset
        lda     SP_HI
        clc
        adc     SP_SHIFT
        asl     a
        inc     a
        inc     a
        sta     SP_CNT                  ; offset after the last band
av_band:
        lda     [PROF_PTR],y
        and     #$00FF
        beq     av_skip
        sta     SP_TMP
        sec
        sbc     SP_WL
        bcc     av_right
        beq     av_right
        cmp     TGT_L,x
        bcc     av_right
        sta     TGT_L,x
av_right:
        lda     SP_TMP
        sec
        sbc     SP_WR
        bcc     av_skip
        beq     av_skip
        cmp     TGT_R,x
        bcc     av_skip
        sta     TGT_R,x
av_skip:
        iny
        inx
        inx
        cpx     SP_CNT
        bne     av_band
av_none:
        rts

; A = target level in steps, X = bar offset (0..28 left, 32..60 right). Moves
; the bar towards it: up at once, down slowly.
sh_chan:
        cmp     #37
        bcc     sc_ok
        lda     #36
sc_ok:
        asl     a
        sta     U0                      ; target height in lines
sc_target:
        lda     BAR_L,x
        and     #$00FF
        sta     U1                      ; current height
        lda     U2
        beq     sc_decay
        stz     U0
        bra     sc_rise
sc_decay:
        lda     U1
        cmp     U0
        bcc     sc_rise
        lda     FRAME_CNT
        and     #1
        bne     sc_same                 ; keep the slower release while FFT attacks update every pass
        lda     U1
        sec
        sbc     #SP_FALL
        bmi     sc_rise
        cmp     U0
        bcs     sc_set
sc_rise:
        lda     U0
sc_set:
        cmp     U1
        beq     sc_same
        sep     #$20
        .as
        sta     BAR_L,x
        rep     #$20
        .al
sc_same:
        rts

; Moves the target U0 of a sounding bar by one step (two lines), about one time in
; eight each way, so bars that play the same note do not all draw the same height.
; Silent bars are never moved, and a bar never drops below one step.
sc_jitter:
        lda     SPEC_RNG
        asl     a
        asl     a
        clc
        adc     SPEC_RNG
        inc     a
        sta     SPEC_RNG                ; 5x + 1 has full period; the top bits decide
        and     #$E000
        beq     scj_down
        cmp     #$E000
        bne     scj_none
        lda     U0
        cmp     #72
        bcs     scj_none
        clc
        adc     #2
        sta     U0
        rts
scj_down:
        lda     U0
        cmp     #4
        bcc     scj_none
        sec
        sbc     #2
        sta     U0
scj_none:
        rts

; Volume fades: spec_volume scales the song's master volume by FADE_LVL (through
; sp_fade). FADE_FULL is full volume in 8.8 fixed point.
; The step for a fade of A frames is FADE_FULL / A. In: A = frames (16-bit).
div_fade:
        cmp     #$0000
        bne     df_go
        lda     #$0001
df_go:
        sta     U1
        lda     #FADE_FULL
        sta     U0
        stz     U2
        stz     U3
        ldx     #$0010
df_loop:
        asl     U0
        rol     U3
        asl     U2
        lda     U3
        cmp     U1
        bcc     df_next
        sec
        sbc     U1
        sta     U3
        inc     U2
df_next:
        dex
        bne     df_loop
        lda     U2
        sta     FADE_STEP
        rts

; Starts the fade-out of the playing song from its current level.
fade_out_start:
        lda     FADE_OUT_T
        jsr     div_fade
        lda     #$0001
        sta     FADE_MODE
        rts

; Starts a new song silent and fades it in. A song without DSP volume control
; plays at full volume straight away.
fade_in_start:
        jsr     volume_capable
        bcc     fis_none
        stz     FADE_LVL
        lda     FADE_IN_T
        jsr     div_fade
        lda     #$0002
        sta     FADE_MODE
        lda     #$0001
        sta     VOL_DIRTY
        rts
fis_none:
        stz     FADE_MODE
        lda     #FADE_FULL
        sta     FADE_LVL
        rts

; Moves the fade level on by DELTA frames and asks spec_volume to write it when
; it changed.
fade_tick:
        lda     PAUSE_MODE
        cmp     #1
        beq     ft_done
        lda     FADE_MODE
        beq     ft_done
        cmp     #1
        bne     ft_ready
        lda     SKIP_PENDING
        cmp     #1
        beq     ft_done
ft_ready:
        lda     FADE_LVL
        sta     U1                      ; level before, to see whether it changed
        lda     DELTA
        sta     U0                      ; frames to apply
ft_loop:
        lda     FADE_MODE
        beq     ft_changed
        cmp     #$0001
        beq     ft_out
        lda     FADE_LVL
        clc
        adc     FADE_STEP
        bcs     ft_full
        cmp     #FADE_FULL
        bcc     ft_store
ft_full:
        lda     #FADE_FULL
        sta     FADE_LVL
        stz     FADE_MODE               ; fully faded in: no more scaling
        bra     ft_changed
ft_store:
        sta     FADE_LVL
        bra     ft_next
ft_out:
        lda     FADE_LVL
        beq     ft_next
        sec
        sbc     FADE_STEP
        bcs     ft_out_store
        lda     #$0000
ft_out_store:
        sta     FADE_LVL
ft_next:
        dec     U0
        bne     ft_loop
ft_changed:
        lda     FADE_LVL
        cmp     U1
        beq     ft_done
        lda     #$0001
        sta     VOL_DIRTY
ft_done:
        rts

; A = signed volume byte in the low byte (M = 16). Returns it scaled by the fade
; level, unchanged when no fade is running.
sp_fade:
        and     #$00FF
        sta     U0
        lda     FADE_MODE
        bne     sf_scale
        lda     U0
        rts
sf_scale:
        lda     U0
        cmp     #$0080
        bcc     sf_pos
        eor     #$00FF
        inc     a
sf_pos:
        and     #$00FF
        sta     U1                      ; magnitude
        lda     FADE_LVL
        xba
        and     #$00FF
        sta     U2                      ; fade level 0..255
        sep     #$20
        .as
        lda     U1
        sta     $4202
        lda     U2
        sta     $4203
        nop
        nop
        nop
        nop
        lda     $4217                   ; (magnitude * level) >> 8
        rep     #$20
        .al
        and     #$00FF
        sta     U1
        lda     U0
        cmp     #$0080
        bcc     sf_done
        lda     U1
        eor     #$00FF
        inc     a
        and     #$00FF
        rts
sf_done:
        lda     U1
        rts

sp_fade_unsigned:
        and     #$00FF
        ldx     FADE_MODE
        beq     sfu_done
        sep     #$20
        .as
        sta     $4202
        lda     FADE_LVL+1
        sta     $4203
        nop
        nop
        nop
        nop
        lda     $4217
        rep     #$20
        .al
        and     #$00FF
sfu_done:
        rts

volume_capable:
        lda     NATIVE_ID
        cmp     #NATIVE_FF6
        beq     vc_yes
        cmp     #NATIVE_FF4_GAIN
        beq     vc_yes
        cmp     #NATIVE_FF4_SERVICE
        beq     vc_no
        lda     SPECTRUM_CAP
        beq     vc_no
vc_yes:
        sec
        rts
vc_no:
        clc
        rts

pause_tick:
        lda     PAUSE_MODE
        cmp     #1
        bne     pau_request
        lda     TL_BASE
        clc
        adc     DELTA
        sta     TL_BASE
pau_request:
        lda     PAUSE_DIRTY
        beq     pau_done
        sep     #$20
        .as
        lda     LD_ACTIVE
        beq     pau_load_idle
        lda     LD_PREFETCH
        bne     pau_load_idle
        rep     #$20
        .al
        rts
pau_load_idle:
        rep     #$20
        .al
        lda     NATIVE_ID
        cmp     #NATIVE_FF6
        beq     pau_native
        cmp     #NATIVE_FF4_GAIN
        bne     pau_unsupported
        lda     #1
        sta     VOL_DIRTY
        jsr     spec_volume
        lda     VOL_DIRTY
        bne     pau_done
        lda     PAUSE_TARGET
        asl     a
        bra     pau_applied
pau_native:
        sep     #$20
        .as
        lda     PAUSE_TARGET
        sta     APUIO1
        lda     #$F5
        sta     APUIO0
        ldx     #$FFFF
pau_wait:
        cmp     APUIO0
        beq     pau_ack
        dex
        bne     pau_wait
        stz     APUIO0
        lda     #4
        sta     APU_TIMEOUT_CODE
        rep     #$20
        .al
        lda     #1
        sta     STAT_DIRTY
        rts
pau_ack:
        stz     APUIO0
        stz     APU_TIMEOUT_CODE
        rep     #$20
        .al
        lda     #1
        sta     VOL_DIRTY
        lda     PAUSE_TARGET
pau_applied:
        sta     PAUSE_MODE
        stz     PAUSE_DIRTY
        lda     #1
        sta     PLAY_DIRTY
        sta     STAT_DIRTY
pau_done:
        rts
pau_unsupported:
        stz     PAUSE_DIRTY
        stz     PAUSE_TARGET
        sep     #$20
        .as
        lda     #8
        sta     APU_TIMEOUT_CODE
        rep     #$20
        .al
        lda     #1
        sta     STAT_DIRTY
        rts

; Select: show the bars, or blank them.
spec_visibility:
        lda     SPECTRUM_ON
        bne     sv_show
        ldx     #ROW_BARS*64
        lda     #$0040
sv_clr:
        sta     MAP1,x
        inx
        inx
        cpx     #(ROW_BARS+BAR_ROWS)*64
        bne     sv_clr
        bra     sv_upload
sv_show:
        lda     #1
        sta     SP_FORCE                ; redraw every row, whatever was drawn before
        stz     SPEC_SIDE
        jsr     spec_draw_panel
        lda     #1
        sta     SPEC_SIDE
        jsr     spec_draw_panel
        stz     SP_FORCE
sv_upload:
        lda     VRAM_ROWS
        ora     #$0004
        sta     VRAM_ROWS
        rts

; Fill state (0..4, or CAP_STATE) of a bar in the tile row whose bottom is
; SP_OFF lines above the bar baseline. A = bar height in lines.
sp_state:
        sec
        sbc     SP_OFF
        beq     ss_zero
        bmi     ss_zero
        cmp     #8
        bcc     ss_part
        lda     #4
        rts
ss_part:
        lsr     a
        rts
ss_zero:
        lda     #0
        rts

; Updates U6 (largest) and U7 (smallest) with A.
sp_minmax:
        cmp     U6
        bcc     mm_low
        sta     U6
mm_low:
        cmp     U7
        bcs     mm_done
        sta     U7
mm_done:
        rts

; Redraws the BG1 cells of one panel (SPEC_SIDE 0 = left, 1 = right). Only the
; tile rows between the old and the new heights of a cell are rewritten.
spec_draw_panel:
        lda     SPEC_SIDE
        beq     sdp_left
        lda     #32
        bra     sdp_base
sdp_left:
        lda     #0
sdp_base:
        sta     SP_BASE                 ; BAR_R = BAR_L + 32
        stz     SP_J
sdp_cell:
        lda     SPEC_SIDE
        bne     sdp_right
        lda     SP_J                    ; left panel: bars 2j and 2j+1, cell j+1
        asl     a
        sta     U0
        inc     a
        sta     U1
        lda     SP_J
        inc     a
        bra     sdp_have
sdp_right:
        lda     SP_J                    ; right panel: bars 2j-1 and 2j, cell j+16
        asl     a
        sta     U1
        dec     a
        sta     U0
        lda     SP_J
        clc
        adc     #16
sdp_have:
        asl     a
        sta     SP_COL                  ; byte offset of the cell inside a map row
        stz     SP_HL
        stz     U3
        lda     U0
        bmi     sdp_hr                  ; no bar left of the first right-panel cell
        clc
        adc     SP_BASE
        tax
        lda     BAR_L,x
        and     #$00FF
        sta     SP_HL
        lda     DRAWN_L,x
        and     #$00FF
        sta     U3
sdp_hr:
        stz     SP_HR
        stz     U4
        lda     U1
        cmp     #29
        bcs     sdp_rows                ; no bar right of the last left-panel cell
        clc
        adc     SP_BASE
        tax
        lda     BAR_L,x
        and     #$00FF
        sta     SP_HR
        lda     DRAWN_L,x
        and     #$00FF
        sta     U4
sdp_rows:
        stz     SP_R
        lda     #9
        sta     U5                      ; one past the last row to draw
        lda     SP_FORCE
        bne     sdp_start
        lda     SP_HL
        cmp     U3
        bne     sdp_diff
        lda     SP_HR
        cmp     U4
        bne     sdp_diff
        jmp     sdp_next                ; the cell looks the same as before
sdp_diff:
        lda     SP_HL
        sta     U6
        sta     U7
        lda     SP_HR
        jsr     sp_minmax
        lda     U3
        jsr     sp_minmax
        lda     U4
        jsr     sp_minmax
        lda     #72                     ; rows above the highest bar are empty
        sec
        sbc     U6
        lsr     a
        lsr     a
        lsr     a
        sta     SP_R
        lda     #79                     ; rows below the lowest bar are full
        sec
        sbc     U7
        lsr     a
        lsr     a
        lsr     a
        sta     U5
        lda     SP_R
        cmp     U5
        bcc     sdp_start
        jmp     sdp_next
sdp_start:
        lda     SP_HL
        lsr     a
        sta     SP_SL
        asl     a
        asl     a
        asl     a
        clc
        adc     SP_SL
        adc     SP_R
        sta     SP_SL                  ; nine precomputed row contributions per height
        lda     SP_HR
        lsr     a
        sta     SP_SR
        asl     a
        asl     a
        asl     a
        clc
        adc     SP_SR
        adc     SP_R
        sta     SP_SR
        lda     SP_R
        asl     a
        asl     a
        asl     a
        sta     SP_OFF
        lda     #64
        sec
        sbc     SP_OFF
        sta     SP_OFF                  ; lines below the first row to draw
        lda     SP_R
        asl     a
        asl     a
        asl     a
        asl     a
        asl     a
        asl     a
        clc
        adc     #ROW_BARS*64
        clc
        adc     SP_COL
        sta     SP_MAP
sdp_row:
        ldx     SP_SL
        lda     GFX_BAR_LEFT,x
        and     #$00FF
        sta     U2
        ldx     SP_SR
        lda     GFX_BAR_RIGHT,x
        and     #$00FF
        clc
        adc     U2
        asl     a
        sta     U2
        lda     SP_R
        asl     a
        tax
        lda     bar_tile_base,x
        clc
        adc     U2
        ldx     SP_MAP
        sta     MAP1,x
        lda     SP_MAP
        clc
        adc     #64
        sta     SP_MAP
        lda     SP_OFF
        sec
        sbc     #8
        sta     SP_OFF
        inc     SP_SL
        inc     SP_SR
        inc     SP_R
        lda     SP_R
        cmp     U5
        bne     sdp_row
        lda     #1
        sta     SP_DIRTY
        lda     U0                      ; remember what was drawn
        bmi     sdp_mem_r
        clc
        adc     SP_BASE
        tax
        lda     SP_HL
        sep     #$20
        .as
        sta     DRAWN_L,x
        rep     #$20
        .al
sdp_mem_r:
        lda     U1
        cmp     #29
        bcs     sdp_next
        clc
        adc     SP_BASE
        tax
        lda     SP_HR
        sep     #$20
        .as
        sta     DRAWN_L,x
        rep     #$20
        .al
sdp_next:
        inc     SP_J
        lda     SP_J
        cmp     #15
        beq     sdp_done
        jmp     sdp_cell
sdp_done:
        rts
