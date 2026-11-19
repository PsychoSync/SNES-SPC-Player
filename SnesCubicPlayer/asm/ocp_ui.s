; Screen drawing for the experimental player.
;
; The screen is 64x28 characters. Even characters live on BG1 and odd ones on
; BG2 (see tools/ocp_font.py), so a text row is built in LINE_BUF/ATTR_BUF as
; 64 character codes plus 64 styles and render_range turns it into map words.

; ---------------------------------------------------------------------------
; Map rendering
; ---------------------------------------------------------------------------
; Draws characters RR_LO..RR_HI-1 (even indices) of LINE_BUF/ATTR_BUF into the
; tilemap shadows at screen row ROW.
render_range:
        lda     ROW
        asl     a
        asl     a
        asl     a
        asl     a
        asl     a
        asl     a
        clc
        adc     RR_LO
        sta     CELL_OFF
        ldy     RR_LO
rr_loop:
        lda     LINE_BUF,y
        sta     U0
        lda     ATTR_BUF,y
        sta     U1
        and     #$00FF                  ; BG1 draws the even character
        asl     a
        tax
        lda     style_pal1,x
        sta     U2
        lda     U0
        and     #$00FF
        asl     a
        ora     U2
        ldx     CELL_OFF
        sta     MAP1,x
        lda     U1                      ; BG2 draws the odd character
        xba
        and     #$00FF
        asl     a
        tax
        lda     style_pal2,x
        sta     U2
        lda     U0
        xba
        and     #$00FF
        asl     a
        ora     U2
        ldx     CELL_OFF
        sta     MAP2,x
        inc     CELL_OFF
        inc     CELL_OFF
        iny
        iny
        cpy     RR_HI
        bne     rr_loop
        rts

render_full:
        stz     RR_LO
        lda     #64
        sta     RR_HI
        bra     render_range

; Copies fixed row template A (0..7) into LINE_BUF/ATTR_BUF.
ui_load_tpl:
        xba
        lsr     a
        clc
        adc     #tpl_rows
        tax
        ldy     #LINE_BUF
        lda     #127
        mvn     $00,$00
        rts

; A = template index, X = screen row.
ui_tpl_row:
        stx     ROW
        jsr     ui_load_tpl
        bra     render_full

; Builds every row once, before the first frame.
ui_init:
        ldx     #$0000
        lda     #$0040                  ; space
ui_clr:
        sta     MAP1,x
        sta     MAP2,x
        inx
        inx
        cpx     #$0800
        bne     ui_clr
        lda     #0
        ldx     #0
        jsr     ui_tpl_row
        lda     #1
        ldx     #1
        jsr     ui_tpl_row
        lda     #5
        ldx     #5
        jsr     ui_tpl_row
        lda     #6
        ldx     #16
        jsr     ui_tpl_row
        lda     #7
        ldx     #17
        jsr     ui_tpl_row
        jsr     ui_status
        jsr     ui_playing
        lda     #$0003
        sta     LMASK
        jsr     ui_lists
        stz     LIST_BITS
        stz     STAT_DIRTY
        stz     PLAY_DIRTY
        rts

; ---------------------------------------------------------------------------
; Per-frame bookkeeping
; ---------------------------------------------------------------------------
ui_tick:
        jsr     ui_prog_check
        lda     PLAYING
        cmp     #$FFFF
        beq     ut_done
        lda     PAUSE_MODE
        cmp     #1
        beq     ut_marquee
        lda     TIME_F
        clc
        adc     DELTA
        sta     TIME_F
        cmp     #60
        bcc     ut_marquee
        sbc     #60
        sta     TIME_F
        lda     TIME_SEC
        cmp     #5999
        bcs     ut_secs_done
        inc     TIME_SEC
ut_secs_done:
        lda     #1
        sta     PLAY_DIRTY
ut_marquee:
        lda     MQ_LEN
        cmp     #MQ_WINDOW+1
        bcc     ut_done                 ; short text stays put
        lda     MQ_TICK
        sec
        sbc     DELTA
        beq     ut_step
        bpl     ut_wait
ut_step:
        lda     #MQ_SPEED
        sta     MQ_TICK
        lda     MQ_POS
        inc     a
        cmp     MQ_LEN
        bcc     ut_store
        lda     #0
ut_store:
        sta     MQ_POS
        lda     #1
        sta     PLAY_DIRTY
        rts
ut_wait:
        sta     MQ_TICK
ut_done:
        rts

; Rebuilds whatever changed and marks it for upload.
ui_update:
        jsr     ui_expand
        lda     STAT_DIRTY
        beq     uu_play
        stz     STAT_DIRTY
        jsr     ui_status
        lda     VRAM_ROWS
        ora     #$0001
        sta     VRAM_ROWS
uu_play:
        lda     PLAY_DIRTY
        beq     uu_list
        stz     PLAY_DIRTY
        jsr     ui_playing
        lda     VRAM_ROWS
        ora     #$0001
        sta     VRAM_ROWS
uu_list:
        lda     LIST_BITS
        beq     uu_done
        sta     LMASK
        stz     LIST_BITS
        jsr     ui_lists
        lda     VRAM_ROWS
        ora     #$0002
        sta     VRAM_ROWS
uu_done:
        rts

ui_expand:
        lda     TR_STATE
        bne     uex_done
        lda     GX_MODE
        beq     ui_collapse
        cmp     #GX_TEXT
        bne     uex_done
        lda     LIST_HEIGHT
        cmp     #LIST_ROWS_MAX
        bcs     uex_done
        lda     VBL_CNT
        sec
        sbc     LIST_ANIM_T
        cmp     #2
        bcc     uex_done
        lda     VBL_CNT
        sta     LIST_ANIM_T
        lda     LIST_HEIGHT
        sta     LI
        clc
        adc     #ROW_SONGS
        sta     ROW
        inc     LIST_HEIGHT
        jsr     ui_song_row
        jsr     ui_plist_row
        jsr     ui_list_footer
        lda     VRAM_ROWS
        ora     #$0006
        sta     VRAM_ROWS
uex_done:
        rts

ui_collapse:
        lda     LIST_HEIGHT
        cmp     #LIST_ROWS
        beq     uex_done
        lda     VBL_CNT
        sec
        sbc     LIST_ANIM_T
        cmp     #2
        bcc     uex_done
        lda     VBL_CNT
        sta     LIST_ANIM_T
        dec     LIST_HEIGHT
        jsr     ui_cursor_moved
        jsr     ui_pl_moved
        jsr     ui_clear_below
        jsr     ui_list_footer
        lda     VRAM_ROWS
        ora     #6
        sta     VRAM_ROWS
        lda     LIST_HEIGHT
        cmp     #LIST_ROWS
        bne     uex_done
        lda     #1
        sta     SPECTRUM_ON
        jmp     spec_visibility

ui_clear_below:
        lda     LIST_HEIGHT
        clc
        adc     #ROW_SONGS+1
        .rept 6
        asl     a
        .endrept
        tax
        lda     #$0040
ucb_loop:
        sta     MAP1,x
        sta     MAP2,x
        inx
        inx
        cpx     #28*64
        bcc     ucb_loop
        lda     VRAM_ROWS
        ora     #4
        sta     VRAM_ROWS
        rts

ui_list_footer:
        lda     LIST_HEIGHT
        clc
        adc     #ROW_SONGS
        tax
        lda     #6
        jsr     ui_tpl_row
        lda     LIST_HEIGHT
        clc
        adc     #ROW_SONGS+1
        tax
        lda     #7
        jmp     ui_tpl_row

; Called under forced blank when returning from the scene.
ui_compact:
        lda     #LIST_ROWS
        sta     LIST_HEIGHT
        jsr     ui_cursor_moved
        jsr     ui_pl_moved
        ldx     #16*64
        lda     #$0040
uc_clear:
        sta     MAP1,x
        sta     MAP2,x
        inx
        inx
        cpx     #28*64
        bne     uc_clear
        lda     #3
        sta     LMASK
        jsr     ui_lists
        jmp     ui_list_footer

; Marks everything that shows the playing song as stale.
ui_mark_all:
        lda     #$0003
        sta     LIST_BITS
        lda     #1
        sta     STAT_DIRTY
        sta     PLAY_DIRTY
        rts

; ---------------------------------------------------------------------------
; Status rows (volume, shuffle, codec) and the playing line
; ---------------------------------------------------------------------------
ui_status:
        lda     #2
        jsr     ui_load_tpl
        lda     FOCUS
        cmp     #2
        bne     us_novol
        lda     #S_SEL*$0101            ; the label shows the volume has focus
        sta     ATTR_BUF+4
        sta     ATTR_BUF+6
        sta     ATTR_BUF+8
        sta     ATTR_BUF+10
us_novol:
        sep     #$20
        .as
        ldx     #0
us_block:
        lda     #1                      ; volume block glyph
        sta     LINE_BUF+11,x
        txa
        cmp     VOLUME_LEVEL
        bcc     us_on
        lda     #S_DIM
        bra     us_set
us_on:
        lda     #S_WHITE
us_set:
        sta     ATTR_BUF+11,x
        inx
        cpx     #16
        bne     us_block
        rep     #$20
        .al
        lda     NATIVE_ID
        cmp     #NATIVE_KART
        beq     us_fixed
        cmp     #NATIVE_FOX
        beq     us_fixed
        cmp     #NATIVE_FF4_SERVICE
        bne     us_codec
us_fixed:
        ldx     #0
us_fixed_loop:
        lda     fixed_volume,x
        sta     LINE_BUF+11,x
        lda     #S_DIM*$0101
        sta     ATTR_BUF+11,x
        inx
        inx
        cpx     #16
        bne     us_fixed_loop
us_codec:
        lda     PF_READY
        and     #$00FF
        beq     us_zip_playing
        lda     PF_IDX                  ; report the image that finished preloading
        cmp     #$FFFF
        bne     us_zip_record
us_zip_playing:
        lda     PLAYING
        cmp     #$FFFF
        beq     us_zip_none
us_zip_record:
        sta     TMP_A
        jsr     calc_rec_ptr
        ldy     #REC_CODEC
        lda     [REC_PTR],y
        and     #$0003
        bra     us_zip
us_zip_none:
        lda     #0
us_zip:
        asl     a
        sta     U0
        asl     a
        clc
        adc     U0                      ; six characters per codec
        tax
        lda     zip_tab,x
        sta     LINE_BUF+54
        lda     zip_tab+2,x
        sta     LINE_BUF+56
        lda     zip_tab+4,x
        sta     LINE_BUF+58
        lda     #S_CYAN*$0101
        sta     ATTR_BUF+54
        sta     ATTR_BUF+56
        sta     ATTR_BUF+58
        jsr     ui_progress
        lda     APU_TIMEOUT_CODE
        and     #$00FF
        beq     us_no_native_error
        clc
        adc     #$0030
        xba
        ora     #$0052                  ; "ERRn": loader/native reset failure
        sta     LINE_BUF+56
        lda     #$5245
        sta     LINE_BUF+54
        lda     #$2020
        sta     LINE_BUF+58
us_no_native_error:
        lda     #2
        sta     ROW
        jsr     render_full

        lda     #3
        jsr     ui_load_tpl
        lda     AUTO_MODE
        and     #$00FF
        beq     us_off
        lda     #$4E4F                  ; "ON  "
        sta     LINE_BUF+14
        lda     #$2020
        sta     LINE_BUF+16
        bra     us_state
us_off:
        lda     #$464F                  ; "OFF "
        sta     LINE_BUF+14
        lda     #$2046
        sta     LINE_BUF+16
us_state:
        lda     #S_WHITE*$0101
        sta     ATTR_BUF+14
        sta     ATTR_BUF+16
        lda     #3
        sta     ROW
        jmp     render_full

zip_tab:
        .text   "NONE  ", "NONE  ", "LZSS  ", "EXOMIZ"
fixed_volume:
        .text   "FIXED VOLUME    "

; Preload progress, drawn over the codec while a load runs. Columns 54..59 show a
; "-" for each sixth made, a spinner in the sixth being made, and nothing after
; it. Each sixth is 1/6 of the song (prog_thresh holds the 65 song entries at
; which each sixth fills). When the load ends, the codec comes back.
prog_thresh:
        .word   11, 22, 33, 44, 55, 65
spin_chars:
        .byte   124, 47, 45, 92, 124, 47, 45, 92

ui_progress:
        rep     #$30
        .al
        .xl
        stz     U3                      ; sixths made
        stz     U4                      ; spinner character
        stz     U5                      ; 1 while a load runs
        lda     LD_ACTIVE
        and     #$00FF
        beq     upr_idle
        lda     LD_ENT                  ; entries staged so far: (offset - $28) / 4
        sec
        sbc     #$0028
        lsr     a
        lsr     a
        sta     U0
        ldx     #$0000
upr_count:
        cpx     #$000C
        beq     upr_counted
        lda     U0
        cmp     prog_thresh,x
        bcc     upr_counted
        inc     U3
        inx
        inx
        bra     upr_count
upr_counted:
        lda     #$0001
        sta     U5
        lda     FRAME_CNT               ; the spinner turns every 4 frames
        lsr     a
        lsr     a
        and     #$0007
        tax
        sep     #$20
        .as
        lda     spin_chars,x
        sta     U4
        ldx     #$0000
upr_cell:
        txa
        cmp     #6
        bcs     upr_empty
        cmp     U3
        bcc     upr_done
        beq     upr_spin
upr_empty:
        lda     #' '
        sta     LINE_BUF+54,x
        lda     #S_NORMAL
        sta     ATTR_BUF+54,x
        bra     upr_next
upr_done:
        lda     #'-'
        sta     LINE_BUF+54,x
        lda     #S_CYAN
        sta     ATTR_BUF+54,x
        bra     upr_next
upr_spin:
        lda     U4
        sta     LINE_BUF+54,x
        lda     #S_WHITE
        sta     ATTR_BUF+54,x
upr_next:
        inx
        cpx     #10
        bne     upr_cell
        rep     #$30
        .al
        .xl
        rts

; No load: the codec stays in columns 54..59, and columns 60..63 are blank.
upr_idle:
        sep     #$20
        .as
        ldx     #$0006
upr_idle_cell:
        lda     #' '
        sta     LINE_BUF+54,x
        lda     #S_NORMAL
        sta     ATTR_BUF+54,x
        inx
        cpx     #$000A
        bne     upr_idle_cell
        rep     #$30
        .al
        .xl
        rts

; Compares the preload state with the one last drawn and asks for a redraw of
; the status rows when it changed (the spinner changes every 4 frames).
ui_prog_check:
        rep     #$30
        .al
        .xl
        lda     LD_ACTIVE
        and     #$00FF
        beq     upc_ready
        lda     LD_ENT
        asl     a
        asl     a
        asl     a
        asl     a
        sta     U0
        lda     FRAME_CNT
        lsr     a
        lsr     a
        and     #$0007
        ora     U0
        bra     upc_key
upc_ready:
        lda     PF_READY
        and     #$00FF
        beq     upc_idle
        lda     #$FFFE
        bra     upc_key
upc_idle:
        lda     #$FFFF
upc_key:
        cmp     PROG_KEY
        beq     upc_done
        sta     PROG_KEY
        lda     #$0001
        sta     STAT_DIRTY
upc_done:
        rts

ui_playing:
        lda     #4
        jsr     ui_load_tpl
        lda     PAUSE_MODE
        beq     up_running
        cmp     #1
        bne     up_muted
        lda     #'pa'
        sta     LINE_BUF+2
        lda     #'us'
        sta     LINE_BUF+4
        lda     #'ed'
        bra     up_state
up_muted:
        lda     #'mu'
        sta     LINE_BUF+2
        lda     #'te'
        sta     LINE_BUF+4
        lda     #'d '
up_state:
        sta     LINE_BUF+6
        lda     #' :'
        sta     LINE_BUF+8
up_running:
        jsr     ui_marquee_copy
        jsr     ui_time_digits
        lda     #4
        sta     ROW
        jmp     render_full

; Copies the visible window of the scrolling text to columns 12..49.
ui_marquee_copy:
        lda     MQ_LEN
        beq     mc_done
        sta     U2
        stz     U3
        lda     MQ_POS
        sta     U4
mc_loop:
        ldx     U4
        ldy     U3
        sep     #$20
        .as
        lda     PLAY_TXT,x
        sta     LINE_BUF+12,y
        lda     PLAY_ATT,x
        sta     ATTR_BUF+12,y
        rep     #$20
        .al
        inc     U4
        lda     U4
        cmp     U2
        bcc     mc_nowrap
        stz     U4
mc_nowrap:
        inc     U3
        lda     U3
        cmp     #MQ_WINDOW
        beq     mc_done
        cmp     U2
        bne     mc_loop
mc_done:
        rts

; Writes the elapsed time as mm:ss at columns 56..60.
ui_time_digits:
        lda     TIME_SEC
        ldx     #0
td_min:
        cmp     #60
        bcc     td_secs
        sec
        sbc     #60
        inx
        bra     td_min
td_secs:
        sta     U2                      ; seconds
        stx     U3                      ; minutes
        lda     U3
        ldx     #0
td_m10:
        cmp     #10
        bcc     td_m1
        sec
        sbc     #10
        inx
        bra     td_m10
td_m1:
        clc
        adc     #'0'
        sta     U4                      ; minutes, ones
        txa
        clc
        adc     #'0'
        sta     U5                      ; minutes, tens
        lda     U2
        ldx     #0
td_s10:
        cmp     #10
        bcc     td_s1
        sec
        sbc     #10
        inx
        bra     td_s10
td_s1:
        clc
        adc     #'0'
        sta     U6                      ; seconds, ones
        txa
        clc
        adc     #'0'
        sta     U7                      ; seconds, tens
        lda     U4
        xba
        ora     U5
        sta     LINE_BUF+55
        lda     U7
        xba
        ora     #':'
        sta     LINE_BUF+57
        lda     U6
        ora     #$2000
        sta     LINE_BUF+59
        lda     #S_WHITE*$0101
        sta     ATTR_BUF+55
        sta     ATTR_BUF+57
        sta     ATTR_BUF+59
        rts

; ---------------------------------------------------------------------------
; The scrolling "playing" text: game, title and artist of the playing song
; ---------------------------------------------------------------------------
; Appends the 32-byte record field at offset Y (style A) to PLAY_TXT, with its
; trailing blanks trimmed. REC_PTR must address the song record.
mq_field:
        sta     U2                      ; style
        sty     U3                      ; first record offset
        tya
        clc
        adc     #31
        tay                             ; Y = last character of the field
        ldx     #32                     ; X = characters left to test
        sep     #$20
        .as
mf_trim:
        lda     [REC_PTR],y
        cmp     #' '
        beq     mf_blank
        cmp     #0
        bne     mf_trimmed
mf_blank:
        dey
        dex
        bne     mf_trim
mf_trimmed:
        rep     #$20
        .al
        stx     U5                      ; trimmed length
        lda     U5
        beq     mf_done
        ldy     U3
        ldx     MQ_LEN
        sep     #$20
        .as
mf_copy:
        lda     [REC_PTR],y
        sta     PLAY_TXT,x
        lda     U2
        sta     PLAY_ATT,x
        iny
        inx
        rep     #$20
        .al
        dec     U5
        sep     #$20
        .as
        bne     mf_copy
        rep     #$20
        .al
        stx     MQ_LEN
mf_done:
        rts

; Appends the middle dot that separates the fields.
mq_dot:
        ldx     MQ_LEN
        sep     #$20
        .as
        lda     #250
        sta     PLAY_TXT,x
        lda     #S_NORMAL
        sta     PLAY_ATT,x
        rep     #$20
        .al
        inc     MQ_LEN
        rts

; Rebuilds the scrolling text for the song in PLAYING.
ui_build_playing_text:
        stz     MQ_LEN
        stz     MQ_POS
        lda     #MQ_SPEED
        sta     MQ_TICK
        lda     PLAYING
        cmp     #$FFFF
        beq     bp_done
        sta     TMP_A
        jsr     calc_rec_ptr
        ldy     #REC_GAME
        lda     #S_WHITE
        jsr     mq_field
        lda     MQ_LEN
        beq     bp_title
        jsr     mq_dot
bp_title:
        ldy     #8
        lda     #S_NORMAL
        jsr     mq_field
        lda     MQ_LEN
        sta     U6
        jsr     mq_dot
        ldy     #REC_ARTIST
        lda     #S_NORMAL
        jsr     mq_field
        lda     MQ_LEN
        dec     a
        cmp     U6
        bne     bp_gap
        lda     U6
        sta     MQ_LEN                  ; no artist: drop the dot
bp_gap:
        lda     MQ_LEN
        cmp     #MQ_WINDOW+1
        bcc     bp_done
        ldx     MQ_LEN                  ; scrolling text: blanks between repeats
        sep     #$20
        .as
        ldy     #4
bp_blank:
        lda     #' '
        sta     PLAY_TXT,x
        lda     #S_NORMAL
        sta     PLAY_ATT,x
        inx
        dey
        bne     bp_blank
        rep     #$20
        .al
        stx     MQ_LEN
bp_done:
        rts

; ---------------------------------------------------------------------------
; Song and playlist rows
; ---------------------------------------------------------------------------
; Rebuilds the rows of the sides named in LMASK (bit0 songs, bit1 playlist).
ui_lists:
        stz     LI
ul_row:
        lda     LI
        clc
        adc     #ROW_SONGS
        sta     ROW
        lda     LMASK
        and     #$0001
        beq     ul_pl
        jsr     ui_song_row
ul_pl:
        lda     LMASK
        and     #$0002
        beq     ul_next
        jsr     ui_plist_row
ul_next:
        inc     LI
        lda     LI
        cmp     LIST_HEIGHT
        bne     ul_row
        rts

ROW_SONGS       = 6

; Left half: number, title and style of song TOP+LI.
ui_song_row:
        ldx     #30
usr_blank:
        lda     #$2020
        sta     LINE_BUF,x
        lda     #$0000
        sta     ATTR_BUF,x
        dex
        dex
        bpl     usr_blank
        lda     TOP
        clc
        adc     LI
        sta     LIDX
        cmp     N_SONGS
        bcs     usr_render
        stz     LSTY
        lda     LIDX
        cmp     PLAYING
        bne     usr_cursor
        lda     #S_TEAL
        sta     LSTY
usr_cursor:
        lda     FOCUS
        bne     usr_text
        lda     LIDX
        cmp     CURSOR
        bne     usr_text
        lda     #S_SEL
        sta     LSTY
usr_text:
        lda     LIDX
        asl     a
        asl     a
        tax
        lda     numtext,x
        sta     LINE_BUF+2
        lda     numtext+2,x
        sta     LINE_BUF+4
        lda     LIDX
        sta     TMP_A
        jsr     calc_rec_ptr
        ldy     #8
        ldx     #0
usr_title:
        lda     [REC_PTR],y
        sta     LINE_BUF+6,x
        iny
        iny
        inx
        inx
        cpx     #26
        bne     usr_title
        lda     LSTY
        xba
        ora     LSTY
        ldx     #2
usr_attr:
        sta     ATTR_BUF,x
        inx
        inx
        cpx     #32
        bne     usr_attr
usr_render:
        stz     RR_LO
        lda     #32
        sta     RR_HI
        jmp     render_range

; Right half: slot number, title and style of playlist slot PL_TOP+LI.
ui_plist_row:
        ldx     #62
upr_blank:
        lda     #$2020
        sta     LINE_BUF,x
        lda     #$0000
        sta     ATTR_BUF,x
        dex
        dex
        cpx     #30
        bne     upr_blank
        lda     PL_TOP
        clc
        adc     LI
        sta     LIDX
        cmp     #PLAYLIST_MAX
        bcs     upr_render
        stz     LSTY
        cmp     PL_COUNT
        bcs     upr_cursor              ; empty slot: only its number
        asl     a
        tax
        lda     PL_LIST,x
        cmp     PLAYING
        bne     upr_cursor
        lda     #S_TEAL
        sta     LSTY
upr_cursor:
        lda     FOCUS
        cmp     #1
        bne     upr_text
        lda     LIDX
        cmp     PL_CUR
        bne     upr_text
        lda     #S_SEL
        sta     LSTY
upr_text:
        lda     LIDX
        asl     a
        asl     a
        tax
        lda     numtext,x
        sta     LINE_BUF+32
        lda     numtext+2,x
        sta     LINE_BUF+34
        lda     LIDX
        cmp     PL_COUNT
        bcs     upr_attr
        asl     a
        tax
        lda     PL_LIST,x
        sta     TMP_A
        jsr     calc_rec_ptr
        ldy     #8
        ldx     #0
upr_title:
        lda     [REC_PTR],y
        sta     LINE_BUF+36,x
        iny
        iny
        inx
        inx
        cpx     #26
        bne     upr_title
upr_attr:
        lda     LSTY
        xba
        ora     LSTY
        ldx     #32
upr_attr_loop:
        sta     ATTR_BUF,x
        inx
        inx
        cpx     #62
        bne     upr_attr_loop
upr_render:
        lda     #32
        sta     RR_LO
        lda     #64
        sta     RR_HI
        jmp     render_range
