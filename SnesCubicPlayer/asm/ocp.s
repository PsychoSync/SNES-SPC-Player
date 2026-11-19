; Experimental Snes SPC Player (HiROM, mode 5, 512x224).
;
; Assemble with: 64tass --m65816 -D SONG_COUNT=n -b asm/ocp.s
; Code and assets occupy bank $00 $8000-$FFBF. The header and vectors are
; at $FFC0-$FFFF. Song records and blobs are read from banks $C0-$FF.
;
; Unless a routine says otherwise it expects and leaves 16-bit A, X and Y.

        .cpu    "65816"
        .include "defs.inc"
VOL_SCALE := 1
NMI_ENABLE := $81

AUTO_MODE       = $0354         ; 8-bit: 0 = in order, 1 = shuffle
LAST_CUR        = $035A         ; 16-bit: cursor seen by prefetch_tick
STILL_T         = $035C         ; 16-bit: frames the cursor has been still
PLAY_T          = $0360         ; 16-bit: frames the current song has been playing
PLAY_LIMIT      = $0362         ; 16-bit: frames before auto-advance (length in seconds * 60)
AUTO_NEXT       = $0364         ; 16-bit: song chosen for auto-advance, $FFFF = not chosen
RNG             = $0366         ; 16-bit: LCG state for shuffle
PN_CNT          = $0370         ; 16-bit: candidate counter for pick_next
VBL_CNT         = $0368         ; 16-bit: vertical blanks since the player started (NMI)
LAST_VBL        = $036A         ; 16-bit: VBL_CNT at the previous loop iteration
DELTA           = $036C         ; 16-bit: vertical blanks since the previous iteration (1..DELTA_MAX)
DELTA_MAX       = 40            ; a loop iteration can be long while a song is staged
NMI_PREV        = $036E         ; 16-bit: joypad as the NMI handler last saw it
NMI_EDGES       = $0372         ; 16-bit: buttons pressed since the loop last looked (set by the NMI)
EDGES           = $0374         ; 16-bit: those buttons, taken at the start of this iteration

; Song changes. The next song is chosen PRELOAD_SEC before the end and staged
; then; the playing song fades out over its last FADE_OUT_SEC seconds and the
; next one fades in over FADE_IN_SEC. The *_T words are settings (frames).
FADE_OUT_SEC    = 3
FADE_IN_SEC     = 2
PRELOAD_SEC     = 10
FADE_FULL       = $FF00         ; FADE_LVL at full volume (8.8 fixed point, 0..255)
FADE_LVL        = $078A         ; 16-bit: current fade level, 0..FADE_FULL
FADE_STEP       = $078C         ; 16-bit: fade change per frame
FADE_MODE       = $078E         ; 16-bit: 0 none, 1 fading out, 2 fading in
FADE_OUT_T      = $0790         ; 16-bit: fade-out length in frames
FADE_IN_T       = $0792         ; 16-bit: fade-in length in frames
PRELOAD_T       = $0794         ; 16-bit: frames before the end that the next song is chosen
PROG_KEY        = $0796         ; 16-bit: preload bar state last drawn
LOAD_MUTE       = $0798         ; 16-bit (byte used): 1 while spc_load runs, so the song starts silent

; Select toggles text views; X+Start enters the scene (ocp_gfx.s).
GX_TEXT_SPEC    = 0             ; text screen with the spectrum bars
GX_TEXT         = 1             ; text screen, bars hidden
GX_SCENE        = 2             ; CUBIC scene (Mode 7)
GX_MODE         = $07A6         ; 16-bit: one of the graphics modes above
GX_SCROLL       = $07A8         ; 16-bit: floor scroll, texels from the start row (0..1023)
GX_SOFF         = $07AA         ; 16-bit: animation track byte offset (16 bytes/frame)
GX_TRACK_T      = $07AC         ; 16-bit: current animation frame (saturates)
GX_DX           = $07AE         ; 16-bit: this frame's screen shake, x
GX_DY           = $07B0         ; 16-bit: this frame's screen shake, y
PAUSE_MODE      = $07B2         ; 0 playing, 1 native pause, 2 mute-only
PAUSE_TARGET    = $07B4         ; requested Start-button state
PAUSE_DIRTY     = $07B6         ; request pending acknowledgement
GX_STEER        = $07B8         ; steering table index 0..8, centre 4
GX_TURN_T       = $07BA         ; held steering repeat delay
SKIP_PENDING    = $07BC         ; L/R target in AUTO_NEXT: 1 staging, 2 fading to acknowledged zero
LIST_HEIGHT     = $07E2         ; current visible song/playlist rows, 10..20
LIST_ANIM_T     = $07E4         ; NMI timestamp of the last expanding-list step
TR_STATE        = $07E6         ; 0 off, 1 contracting, 2 playing, 3 exiting, 4..8 preparing/restoring
TR_PREV_MODE    = $07E8         ; text view restored when leaving the hidden runner
TR_READY        = $07EA         ; complete game framebuffer published for the next NMI
GX_LIST_SEL     = $07EE         ; last rendered scene song selection
GX_LIST_TOP     = $07F0         ; first song in the four-row scene viewport
GX_LIST_NEXT    = $07F2         ; next song to put in the circular text map
GX_LIST_DMA     = $07F4         ; pending scene viewport upload, $FFFF = none
GX_START_VBL    = $07F6         ; scene entry timestamp
GX_SPLIT_BUF    = $7F5240       ; 16-byte Mode 0/7 scroll HDMA table
GX_TEXT_MAP     = $7F5800       ; 2 KB song-list map, before runner framebuffer
OAM_BUF         = $7F5000       ; 544-byte OAM built each scene frame and DMA'd in vblank (after the shadows)

PLAYLIST_MAX    = 64
LIST_ROWS       = 10            ; songs and playlist entries visible at once
LIST_ROWS_MAX   = 20
FIRST_REPEAT    = 18            ; frames before a held D-pad direction repeats
PF_SETTLE       = 300           ; frames the cursor must rest before prefetching
MQ_WINDOW       = 38            ; characters of the "playing" line
MQ_SPEED        = 5             ; frames per scroll step

S_NORMAL        = 0
S_TEAL          = 1
S_SEL           = 2
S_TITLE         = 3
S_BLUE          = 4
S_WHITE         = 5
S_CYAN          = 6
S_DIM           = 7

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

        jsr     bios_boot
        rep     #$30
        .al
        .xl
        jsr     init_state
        jsr     init_ppu
        jsr     ui_init
        jsr     init_vram

        jsr     read_pad
        lda     PAD
        sta     PAD_PREV
        sta     NMI_PREV                ; a button still held from the BIOS is not a new press
        sep     #$20
        .as
        lda     #$0F
        sta     $2100
        lda     #$81                    ; NMI at vblank counts frames, plus auto-joypad
        sta     $4200
        rep     #$30
        .al
        .xl
        lda     VBL_CNT
        sta     LAST_VBL

main_loop:
        jsr     wait_vb
        inc     FRAME_CNT
        lda     VBL_CNT                 ; the loop can take several frames while a song
        sec                             ; is being staged; timers count real frames
        sbc     LAST_VBL
        bne     ml_delta
        lda     #1
ml_delta:
        cmp     #DELTA_MAX+1
        bcc     ml_delta_ok
        lda     #DELTA_MAX
ml_delta_ok:
        sta     DELTA
        lda     VBL_CNT
        sta     LAST_VBL
        lda     GX_MODE
        cmp     #GX_SCENE
        beq     ml_scene
        jsr     tr_vblank
        jsr     flush_vram
        lda     TR_STATE
        beq     ml_player
        jsr     spec_volume
        jsr     read_pad
        jsr     tr_input
        jsr     tr_tick
        jsr     ui_update
        bra     ml_common
ml_player:
        jsr     spec_tick
        jsr     read_pad
        jsr     handle_input
        jsr     ui_update
        bra     ml_common
ml_scene:
        jsr     read_pad
        jsr     gx_input
        rep     #$30                    ; gx_input may have left the scene: then no floor update
        .al
        .xl
        lda     GX_MODE
        cmp     #GX_SCENE
        bne     ml_scene_left
        jsr     gx_frame
ml_scene_left:
        jsr     spec_volume
ml_common:
        rep     #$30
        .al
        .xl
        jsr     ui_tick
        sep     #$20
        .as
        lda     LD_ACTIVE
        beq     ml_no_load
        jsr     ps_resume
ml_no_load:
        lda     START_REQ
        beq     ml_no_play
        stz     START_REQ
        jsr     play_song
ml_no_play:
        rep     #$30
        .al
        .xl
        jsr     auto_tick
        jsr     prefetch_tick
        jsr     fade_tick
        jsr     skip_tick
        jsr     hook_confirm
        jsr     pause_tick
ml_loop:
        jmp     main_loop

; Waits for the start of vblank.
wait_vb:
        sep     #$20
        .as
        jsr     wait_vblank
        rep     #$30
        .al
        .xl
        rts

; ---------------------------------------------------------------------------
; State and PPU setup
; ---------------------------------------------------------------------------
init_state:
        rep     #$30
        .al
        .xl
        lda     #$0000
        sta     CURSOR
        sta     TOP
        sta     PAD
        sta     PAD_PREV
        sta     FIRE
        sta     HOOK_LIVE
        sta     HOOK_PEND
        sta     NATIVE_ID
        sta     NEW_NATIVE
        sta     NATIVE_VOL
        sta     NEW_NVOL
        sta     HOOK_SLOW
        sta     FRAME_CNT
        sta     STILL_T
        sta     PLAY_T
        sta     PLAY_LIMIT
        sta     HOLD16
        sta     REP16
        sta     NEWP
        sta     PL_CUR
        sta     PL_TOP
        sta     TIME_SEC
        sta     FOCUS
        sta     SPECTRUM_CAP
        sta     PL_COUNT
        sta     MQ_LEN
        sta     MQ_POS
        sta     TIME_F
        sta     CMD_SEQ
        sta     SPEC_VOICE
        sta     GX_MODE
        sta     TR_STATE
        sta     TR_PREV_MODE
        sta     TR_READY
        sta     $1c34                  ; runner session best survives closing the panel, not reset
        sta     PAUSE_MODE
        sta     PAUSE_TARGET
        sta     PAUSE_DIRTY
        sta     GX_TURN_T
        sta     SKIP_PENDING
        sta     LIST_ANIM_T
        sta     SPEC_SIDE
        sta     VOL_DIRTY
        sta     SP_DIRTY
        sta     VBL_CNT
        sta     LAST_VBL
        sta     NMI_PREV
        sta     NMI_EDGES
        sta     EDGES
        sta     SONG_PROF
        sta     SONG_PROF+2
        sta     TL_BASE
        sta     TL_LEN
        sta     TL_IDX
        sta     TL_KIND
        lda     #FADE_OUT_SEC*60
        sta     FADE_OUT_T
        lda     #FADE_IN_SEC*60
        sta     FADE_IN_T
        lda     #PRELOAD_SEC*60
        sta     PRELOAD_T
        stz     FADE_MODE
        lda     #FADE_FULL
        sta     FADE_LVL
        stz     LOAD_MUTE
        lda     #$FFFF
        sta     PROG_KEY
        lda     #$FFFF
        sta     PLAYING
        sta     AUTO_NEXT
        sta     PF_IDX
        sta     LAST_CUR
        lda     #SONG_COUNT
        sta     N_SONGS
        lda     #$0001
        sta     RNG
        sta     SPEC_RNG
        sta     DELTA
        sta     SPECTRUM_ON
        sta     STAT_DIRTY
        sta     PLAY_DIRTY
        lda     #LIST_ROWS
        sta     LIST_HEIGHT
        lda     #MQ_SPEED
        sta     MQ_TICK
        lda     #16
        sta     VOLUME_LEVEL
        lda     #$0003
        sta     LIST_BITS
        lda     #$0007
        sta     VRAM_ROWS
        ; Playlist, voice state and bar heights are one contiguous block.
        ldx     #$0000
        lda     #$0000
is_clear:
        sta     PL_LIST,x
        inx
        inx
        cpx     #$0208
        bne     is_clear
        sep     #$20
        .as
        stz     AUTO_MODE
        stz     REP_CNT
        stz     START_REQ
        stz     LD_ACTIVE
        stz     LD_PREFETCH
        stz     BLK_BUSY
        stz     PF_READY
        stz     APU_TIMEOUT_CODE
        stz     APU_TRANSFER_SUCCESS
        rep     #$30
        .al
        .xl
        rts

init_ppu:
        sep     #$20
        .as
        lda     #$05
        sta     $2105                   ; true hi-res, non-interlaced
        lda     #$60
        sta     $2107                   ; BG1 map at word $6000
        lda     #$64
        sta     $2108                   ; BG2 map at word $6400
        lda     #$40
        sta     $210B                   ; BG1 4bpp at $0000, BG2 2bpp at $4000
        stz     $210C
        stz     $210D
        stz     $210D
        lda     #$FF
        sta     $210E
        lda     #$03
        sta     $210E
        stz     $210F
        stz     $210F
        lda     #$FF
        sta     $2110
        lda     #$03
        sta     $2110                   ; both layers aligned to visible scanline 0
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
        lda     #$03
        sta     $212C
        sta     $212D                   ; both text layers on both hi-res screens
        stz     $212E
        stz     $212F
        stz     $2130
        stz     $2131
        lda     #$20
        sta     $2132                   ; fixed colour (sub backdrop) = black
        lda     #$40
        sta     $2132
        lda     #$80
        sta     $2132
        stz     $2133
        lda     #$80
        sta     $2115
        rep     #$30
        .al
        .xl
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
        sta     SRC_PTR
        lda     #40
        sta     CS_IDX
        sep     #$20
        .as
        stz     SRC_PTR+2
iv_font_block:
        rep     #$20
        .al
        lda     #$5000
        sta     DST_PTR
        sta     DMA_SRC
        lda     #$0400
        sta     DMA_LEN
        sep     #$20
        .as
        lda     #$7E
        sta     DST_PTR+2
        sta     DMA_SRC+2
        jsr     lzss_decode_block
        jsr     dma0_run
        rep     #$20
        .al
        dec     CS_IDX
        sep     #$20
        .as
        bne     iv_font_block

        rep     #$30
        .al
        .xl
        lda     #$0007
        sta     VRAM_ROWS
        jsr     flush_vram

        sep     #$20
        .as
        stz     $2121
        rep     #$20
        .al
        lda     #$2200                  ; DMAP = 0 (one register), BBAD = $22
        sta     $4300
        lda     #cgram
        sta     DMA_SRC
        lda     #$0200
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

; Uploads the tilemap row groups named in VRAM_ROWS (bit0 rows 0-4, bit1 rows
; 5-16, bit2 rows 17-27) to both layers. Call right after vblank starts.
flush_vram:
        lda     VRAM_ROWS
        and     #$0007
        bne     fv_go
        rts
fv_go:
        sta     U0
        stz     VRAM_ROWS
        sep     #$20
        .as
        lda     #$80
        sta     $2115
        stz     $4304                   ; source bank 0
        rep     #$20
        .al
        lda     #$1801                  ; DMAP = 1 (two registers), BBAD = $18
        sta     $4300
        ldx     #$0000
fv_group:
        lsr     U0
        bcc     fv_next
        lda     fv_tab,x                ; tilemap byte offset of the group
        sta     U1
        lsr     a
        clc
        adc     #$6000
        sta     $2116
        lda     U1
        clc
        adc     #MAP1
        sta     $4302
        lda     fv_tab+2,x
        sta     $4305
        sep     #$20
        .as
        lda     #$01
        sta     $420B
        rep     #$20
        .al
        lda     U1
        lsr     a
        clc
        adc     #$6400
        sta     $2116
        lda     U1
        clc
        adc     #MAP2
        sta     $4302
        lda     fv_tab+2,x
        sta     $4305
        sep     #$20
        .as
        lda     #$01
        sta     $420B
        rep     #$20
        .al
fv_next:
        inx
        inx
        inx
        inx
        cpx     #12
        bne     fv_group
        rts

fv_tab:
        .word   0, 320                  ; rows 0-4
        .word   320, 768                ; rows 5-16
        .word   1088, 704               ; rows 17-27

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
        lda     NMI_EDGES               ; presses the NMI handler saw since the last look;
        sta     EDGES                   ; TRB is one instruction, so none is lost
        trb     NMI_EDGES
        lda     $4218
        sta     PAD
        plp
        rts

; Buttons: Up/Down move the cursor (Up from the first song selects the volume
; control), Right enters the playlist, Left leaves it, A plays, Y queues a
; song, B drops a playlist entry, X toggles shuffle, L/R skip and Select toggles
; spectrum/expanded lists. X+Start enters Mode 7; X+Select enters the runner.
; A press shorter than a loop iteration (the loop is
; slow while a song is staged) still counts once, through EDGES.
handle_input:
        lda     PAD
        eor     PAD_PREV
        and     PAD
        ora     EDGES
        sta     NEWP                    ; buttons pressed this frame
        lda     PAD
        and     #$2040
        cmp     #$2040
        bne     hi_no_runner
        lda     NEWP
        and     #$2040
        beq     hi_no_runner
        jsr     tr_enter
        lda     PAD
        sta     PAD_PREV
        rts
hi_no_runner:
        lda     PAD
        and     #$1040
        cmp     #$1040
        bne     hi_no_scene
        lda     NEWP
        and     #$1040
        beq     hi_no_scene
        jsr     gx_start_scene
        lda     PAD
        sta     PAD_PREV
        rts
hi_no_scene:
        jsr     hi_read_direction
        lda     FOCUS
        beq     hi_songs
        cmp     #1
        bne     hi_vol_j
        jmp     hi_playlist
hi_vol_j:
        jmp     hi_volume

hi_songs:
        lda     FIRE
        and     #$0800                  ; up
        beq     hs_not_up
        lda     CURSOR
        bne     hs_up_move
        lda     NEWP                    ; at the top a fresh press selects the volume
        and     #$0800
        beq     hs_not_up
        lda     #2
        sta     FOCUS
        jsr     ui_mark_focus
        bra     hs_not_up
hs_up_move:
        sec
        sbc     STEP16
        bcs     hs_up_ok
        lda     #0
hs_up_ok:
        sta     CURSOR
        jsr     ui_cursor_moved
hs_not_up:
        lda     FOCUS
        bne     hs_done                 ; the up press moved the focus
        lda     FIRE
        and     #$0400                  ; down
        beq     hs_not_down
        lda     N_SONGS
        beq     hs_not_down
        lda     CURSOR
        clc
        adc     STEP16
        cmp     N_SONGS
        bcc     hs_down_ok
        lda     N_SONGS
        dec     a
hs_down_ok:
        sta     CURSOR
        jsr     ui_cursor_moved
hs_not_down:
        lda     NEWP
        and     #$0100                  ; right
        beq     hs_not_right
        lda     #1
        sta     FOCUS
        jsr     ui_mark_focus
        bra     hs_done
hs_not_right:
        lda     NEWP
        and     #$0080                  ; A
        beq     hs_not_a
        lda     N_SONGS
        beq     hs_not_a
        lda     CURSOR
        sta     PLAY_IDX
        jsr     start_request
hs_not_a:
        lda     NEWP
        and     #$4000                  ; Y
        beq     hs_done
        jsr     playlist_add
hs_done:
        jmp     hi_global

hi_playlist:
        lda     FIRE
        and     #$0800                  ; up
        beq     hp_not_up
        lda     PL_CUR
        sec
        sbc     STEP16
        bcs     hp_up_ok
        lda     #0
hp_up_ok:
        sta     PL_CUR
        jsr     ui_pl_moved
hp_not_up:
        lda     FIRE
        and     #$0400                  ; down
        beq     hp_not_down
        lda     PL_COUNT
        beq     hp_not_down
        lda     PL_CUR
        clc
        adc     STEP16
        cmp     PL_COUNT
        bcc     hp_down_ok
        lda     PL_COUNT
        dec     a
hp_down_ok:
        sta     PL_CUR
        jsr     ui_pl_moved
hp_not_down:
        lda     NEWP
        and     #$0200                  ; left
        beq     hp_not_left
        stz     FOCUS
        jsr     ui_mark_focus
        bra     hp_done
hp_not_left:
        lda     NEWP
        and     #$0080                  ; A
        beq     hp_not_a
        lda     PL_COUNT
        beq     hp_not_a
        lda     PL_CUR
        asl     a
        tax
        lda     PL_LIST,x
        sta     PLAY_IDX
        lda     PL_CUR
        tax
        sep     #$20
        .as
        lda     #$01
        sta     PL_FLAGS,x
        rep     #$20
        .al
        jsr     start_request
hp_not_a:
        lda     NEWP
        and     #$8000                  ; B
        beq     hp_done
        jsr     playlist_remove
hp_done:
        jmp     hi_global

hi_volume:
        lda     NATIVE_ID
        cmp     #NATIVE_KART
        beq     hv_not_right
        cmp     #NATIVE_FOX
        beq     hv_not_right
        cmp     #NATIVE_FF4_SERVICE
        beq     hv_not_right
        lda     FIRE
        and     #$0200                  ; left
        beq     hv_not_left
        lda     VOLUME_LEVEL
        beq     hv_not_left
        dec     a
        sta     VOLUME_LEVEL
        jsr     ui_volume_changed
hv_not_left:
        lda     FIRE
        and     #$0100                  ; right
        beq     hv_not_right
        lda     VOLUME_LEVEL
        cmp     #16
        bcs     hv_not_right
        inc     a
        sta     VOLUME_LEVEL
        jsr     ui_volume_changed
hv_not_right:
        lda     NEWP
        and     #$0400                  ; down leaves the volume control
        beq     hi_global
        stz     FOCUS
        jsr     ui_mark_focus

hi_global:
        lda     NEWP
        and     #$1000                  ; Start: native pause, otherwise mute-only
        beq     hg_not_start
        lda     PLAYING
        cmp     #$FFFF
        beq     hg_not_start
        lda     PAUSE_TARGET
        eor     #1
        sta     PAUSE_TARGET
        lda     #1
        sta     PAUSE_DIRTY
hg_not_start:
        lda     NEWP
        and     #$0040                  ; X
        beq     hg_not_x
        sep     #$20
        .as
        lda     AUTO_MODE
        eor     #$01
        sta     AUTO_MODE
        rep     #$20
        .al
        lda     FRAME_CNT               ; a new seed, so each session shuffles differently
        eor     #$5A5A
        ora     #$0001
        sta     RNG
        lda     #$FFFF
        sta     AUTO_NEXT
        lda     #1
        sta     STAT_DIRTY
hg_not_x:
        lda     NEWP
        and     #$2000                  ; Select toggles text views or leaves Mode 7
        beq     hg_not_sel
        jsr     gx_cycle
hg_not_sel:
        lda     NEWP
        and     #$0030                  ; L or R
        beq     hg_not_skip
        jsr     request_skip
hg_not_skip:
        lda     PAD
        sta     PAD_PREV
        rts

; Shared D-pad edge/repeat handling for the player and scene song browser.
hi_read_direction:
        stz     FIRE
        lda     PAD
        and     #$0F00
        bne     hi_dir
        lda     EDGES
        and     #$0F00
        beq     hi_nodir
        sta     FIRE
        lda     #1
        sta     STEP16
hi_nodir:
        stz     HOLD16
        stz     REP16
        rts
hi_dir:
        sta     U0
        lda     PAD_PREV
        and     #$0F00
        cmp     U0
        beq     hi_held
        lda     U0
        sta     FIRE
        lda     #1
        sta     HOLD16
        sta     STEP16
        lda     #FIRST_REPEAT
        sta     REP16
        rts
hi_held:
        lda     HOLD16
        cmp     #$7F00
        bcs     hi_held_max
        clc
        adc     DELTA
        sta     HOLD16
hi_held_max:
        lda     REP16
        sec
        sbc     DELTA
        sta     REP16
        beq     hi_fire
        bpl     hi_direction_done
hi_fire:
        lda     U0
        sta     FIRE
        stz     U7                      ; catch up repeats after a long staging iteration
hf_next:
        lda     REP16
        sta     U6
        jsr     hi_interval
        lda     U7
        clc
        adc     STEP16
        sta     U7
        lda     REP16
        clc
        adc     U6
        sta     REP16
        beq     hf_again
        bpl     hf_done
hf_again:
        lda     U7
        cmp     #40
        bcc     hf_next
hf_done:
        lda     U7
        cmp     #41
        bcc     hf_store
        lda     #40
hf_store:
        sta     STEP16
hi_direction_done:
        rts

; Sets REP16 and STEP16 for the next repeat of a held direction: a steady
; ten steps a second for three seconds, then ever faster, then several rows
; per step.
hi_interval:
        lda     HOLD16
        cmp     #180
        bcs     hiv_fast
        lda     #6
        sta     REP16
        lda     #1
        sta     STEP16
        rts
hiv_fast:
        sec
        sbc     #180
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        sta     U1
        lda     #6
        sec
        sbc     U1
        beq     hiv_min
        bpl     hiv_store
hiv_min:
        lda     #1
hiv_store:
        sta     REP16
        lda     U1
        sec
        sbc     #5
        bcs     hiv_step
        lda     #0
hiv_step:
        inc     a
        cmp     #17
        bcc     hiv_step_ok
        lda     #16
hiv_step_ok:
        sta     STEP16
        rts

; Keeps the songs cursor inside the visible window.
ui_cursor_moved:
        lda     CURSOR
        cmp     TOP
        bcs     cm_not_above
        sta     TOP
        bra     cm_mark
cm_not_above:
        sec
        sbc     TOP
        cmp     LIST_HEIGHT
        bcc     cm_mark
        lda     CURSOR
        sec
        sbc     LIST_HEIGHT
        inc     a
        sta     TOP
cm_mark:
        lda     LIST_BITS
        ora     #$0001
        sta     LIST_BITS
        rts

; Keeps the playlist cursor inside the visible window.
ui_pl_moved:
        lda     PL_CUR
        cmp     PL_TOP
        bcs     pm_not_above
        sta     PL_TOP
        bra     pm_mark
pm_not_above:
        sec
        sbc     PL_TOP
        cmp     LIST_HEIGHT
        bcc     pm_mark
        lda     PL_CUR
        sec
        sbc     LIST_HEIGHT
        inc     a
        sta     PL_TOP
pm_mark:
        lda     LIST_BITS
        ora     #$0002
        sta     LIST_BITS
        rts

ui_mark_focus:
        lda     #$0003
        sta     LIST_BITS
        lda     #1
        sta     STAT_DIRTY
        rts

ui_volume_changed:
        lda     #1
        sta     STAT_DIRTY
        sta     VOL_DIRTY
        rts

; PLAY_IDX is set. Starts it unless a driver that cannot be replaced is playing.
start_request:
        lda     PLAYING
        cmp     #$FFFF
        beq     sr_ok
        lda     NATIVE_ID
        cmp     #NATIVE_FF4_SERVICE
        beq     sr_service
        cmp     #NATIVE_FF4_GAIN
        bne     sr_control
sr_service:
        lda     HOOK_LIVE
        beq     sr_no
        bra     sr_ok
sr_control:
        lda     HOOK_LIVE
        ora     NATIVE_ID
        beq     sr_no
sr_ok:
        stz     SKIP_PENDING
        sep     #$20
        .as
        lda     #$01
        sta     START_REQ
        rep     #$20
        .al
sr_no:
        rts

; L/R: play whatever would follow the current song.
request_skip:
        lda     SKIP_PENDING
        bne     rs_done
        sep     #$20
        .as
        lda     LD_ACTIVE
        beq     rs_idle
        lda     LD_PREFETCH
        bne     rs_idle
        rep     #$20
        .al
        rts
rs_idle:
        rep     #$20
        .al
        jsr     pick_next
        lda     AUTO_NEXT
        cmp     #$FFFE
        bcs     rs_done
        sta     PLAY_IDX
        lda     PAUSE_MODE
        ora     PAUSE_TARGET
        bne     rs_immediate
        lda     HOOK_LIVE
        bne     rs_gain_check
        lda     NATIVE_ID
        cmp     #NATIVE_FF6
        bne     rs_immediate
rs_gain_check:
        jsr     volume_capable
        bcc     rs_immediate
        sep     #$20
        .as
        lda     LD_ACTIVE
        ora     PF_READY
        rep     #$20
        .al
        and     #$00FF
        bne     rs_queue
        lda     #$FFFF                  ; an explicit skip may retry a failed prefetch
        sta     PF_IDX
rs_queue:
        lda     #1
        sta     SKIP_PENDING
        rts
rs_immediate:
        jmp     start_request
rs_done:
        rts

skip_tick:
        lda     SKIP_PENDING
        beq     sk_done
        cmp     #1
        bne     sk_fading
        sep     #$20
        .as
        lda     PF_READY
        rep     #$20
        .al
        and     #$00FF
        beq     sk_done
        lda     PF_IDX
        cmp     AUTO_NEXT
        bne     sk_done
        lda     #2
        sta     SKIP_PENDING
        jsr     fade_out_start
sk_fading:
        lda     PAUSE_DIRTY
        bne     sk_done
        lda     PAUSE_MODE
        ora     PAUSE_TARGET
        bne     sk_start
        lda     FADE_LVL
        ora     VOL_DIRTY
        bne     sk_done
sk_start:
        lda     AUTO_NEXT
        sta     PLAY_IDX
        stz     SKIP_PENDING
        jmp     start_request
sk_done:
        rts

; Appends the cursor song to the playlist unless it is full or already there.
playlist_add:
        lda     PL_COUNT
        cmp     #PLAYLIST_MAX
        bcs     pa_done
        asl     a
        sta     U0                      ; byte offset of the new slot
        ldx     #$0000
pa_dup:
        cpx     U0
        bcs     pa_store
        lda     PL_LIST,x
        cmp     CURSOR
        beq     pa_done
        inx
        inx
        bra     pa_dup
pa_store:
        lda     CURSOR
        sta     PL_LIST,x
        lda     PL_COUNT
        tax
        sep     #$20
        .as
        lda     #$00
        sta     PL_FLAGS,x
        rep     #$20
        .al
        inc     PL_COUNT
        lda     LIST_BITS
        ora     #$0002
        sta     LIST_BITS
        lda     #$FFFF
        sta     AUTO_NEXT
pa_done:
        rts

; Removes the playlist entry under the playlist cursor.
playlist_remove:
        lda     PL_COUNT
        beq     pr_done
        lda     PL_CUR
        cmp     PL_COUNT
        bcs     pr_done
        asl     a
        tax
        lda     PL_COUNT
        dec     a
        asl     a
        sta     U0                      ; byte offset of the last entry
pr_shift:
        cpx     U0
        bcs     pr_shift_done
        lda     PL_LIST+2,x
        sta     PL_LIST,x
        inx
        inx
        bra     pr_shift
pr_shift_done:
        lda     PL_COUNT
        dec     a
        sta     U0                      ; index of the last entry
        ldx     PL_CUR
pf_shift:
        cpx     U0
        bcs     pf_done
        sep     #$20
        .as
        lda     PL_FLAGS+1,x
        sta     PL_FLAGS,x
        rep     #$20
        .al
        inx
        bra     pf_shift
pf_done:
        dec     PL_COUNT
        beq     pr_empty
        lda     PL_CUR
        cmp     PL_COUNT
        bcc     pr_cur_ok
        lda     PL_COUNT
        dec     a
        sta     PL_CUR
pr_cur_ok:
        jsr     ui_pl_moved
        bra     pr_mark
pr_empty:
        stz     PL_CUR
        stz     PL_TOP
pr_mark:
        lda     LIST_BITS
        ora     #$0002
        sta     LIST_BITS
        lda     #$FFFF
        sta     AUTO_NEXT
pr_done:
        rts

; ---------------------------------------------------------------------------
; Interrupt stubs
; ---------------------------------------------------------------------------
native_stub:
        rti

nmi_count:
        rep     #$30
        pha
        phx
        phy
        inc     VBL_CNT
        lda     TR_STATE
        cmp     #2
        beq     nmi_runner
        cmp     #6
        bne     nmi_joy
nmi_runner:
        lda     VRAM_ROWS
        bne     nmi_joy
        lda     TR_READY
        beq     nmi_joy
        jsr     tr_upload               ; use vblank before waiting for automatic joypad reads
        stz     TR_READY
        sep     #$20
        .as
        bra     nmi_busy                ; the automatic read has finished during the DMA
nmi_joy:
        sep     #$20
        .as
        ldx     #$0400                  ; the auto-joypad read starts a few cycles after
nmi_start:                              ; vblank and takes a few lines: wait for both
        lda     $4212
        and     #$01
        bne     nmi_busy
        dex
        bne     nmi_start
        bra     nmi_read
nmi_busy:
        lda     $4212
        and     #$01
        bne     nmi_busy
nmi_read:
        rep     #$30
        .al
        .xl
        lda     NMI_PREV
        eor     #$FFFF
        and     $4218                   ; buttons that went down since the last frame
        ora     NMI_EDGES
        sta     NMI_EDGES
        lda     $4218
        sta     NMI_PREV
        ply
        plx
        pla
        bit     $4210                   ; acknowledge the NMI
        rti

        .include "ocp_ui.s"
        .include "ocp_spec.s"
        .include "ocp_native.s"
        .include "ocp_play.s"
        .include "ocp_gfx.s"
        .include "ocp_runner.s"
        .include "bios_boot.s"

; ---------------------------------------------------------------------------
; Assets
; ---------------------------------------------------------------------------
        .include "../build/assets.s"
        .cerror * < $8000 || * > $FFC0, "OCP code/assets overlap the header or wrap the bank"

; ---------------------------------------------------------------------------
; Header and vectors
; ---------------------------------------------------------------------------
        * = $FFC0
        .text   "SNES OCP PLAYER      "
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
        .word   nmi_count               ; NMI
        .word   $0000
        .word   native_stub             ; IRQ

        * = $FFF4
        .word   native_stub             ; COP
        .word   $0000
        .word   native_stub             ; ABORT
        .word   native_stub             ; NMI
        .word   reset                   ; RESET
        .word   native_stub             ; IRQ/BRK
