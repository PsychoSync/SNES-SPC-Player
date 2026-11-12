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

ROW_BARS        = 18
BAR_ROWS        = 9
CAP_STATE       = 5

SHIFT_BIAS      = 64            ; band_shift holds shift + SHIFT_BIAS
EXTENT_OFFSET   = 30            ; first and last used band inside a profile
ENV_MIN         = 3             ; envelopes below this are not drawn
MAX_ATT         = 36            ; a voice attenuated this much is not drawn
SPC_WAIT        = 600           ; polls of port 3 before an exchange times out
SP_FALL         = 4             ; lines a bar falls per engine frame (every other frame)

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
        sep     #$20
        .as
        stz     APUIO3                  ; no stale exchange for the new driver
        rep     #$20
        .al
        rts

; Called every frame.
spec_tick:
        jsr     spec_volume
        lda     SPECTRUM_ON
        bne     st_on
        rts
st_on:
        lda     FRAME_CNT
        and     #$0001
        bne     st_draw
        jsr     spec_engine             ; even frames: read the DSP, move the bars
        rts
st_draw:
        stz     SP_DIRTY                ; odd frames: draw them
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

; Sends the master volume of the song, scaled by VOLUME_LEVEL and the fade level,
; to the DSP.
spec_volume:
        lda     VOL_DIRTY
        beq     sv_ret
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
        lda     SPECTRUM_CAP
        beq     se_idle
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
        beq     sc_target
        jsr     sc_jitter
sc_target:
        lda     BAR_L,x
        and     #$00FF
        sta     U1                      ; current height
        cmp     U0
        bcc     sc_rise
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
        lda     SPECTRUM_CAP
        beq     fis_none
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
        lda     FADE_MODE
        beq     ft_done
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
        lda     SP_HL
        jsr     sp_state
        sta     SP_SL
        lda     SP_HR
        jsr     sp_state
        sta     SP_SR
        lda     SP_R
        bne     sdp_calc
        lda     SP_HL                   ; full-height bars get a red cap
        cmp     #72
        bne     sdp_cap_r
        lda     #CAP_STATE
        sta     SP_SL
sdp_cap_r:
        lda     SP_HR
        cmp     #72
        bne     sdp_calc
        lda     #CAP_STATE
        sta     SP_SR
sdp_calc:
        lda     SP_SL
        asl     a
        tax
        lda     SP_R
        beq     sdp_mul6
        lda     bar_mul5,x
        bra     sdp_mul
sdp_mul6:
        lda     bar_mul6,x
sdp_mul:
        clc
        adc     SP_SR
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
