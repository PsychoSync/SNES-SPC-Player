        .cpu "65816"
        .enc "none"
        .al
        .xl

        .weak
RUNNER_EMBEDDED = 0
        .endweak

TICK        = $20
PAD         = $22
PREV_PAD    = $24
PRESSED     = $26
GAME_STATE  = $28               ; 0 ready, 1 running, 2 crashed, 3 paused
RUN_T       = $2a
JUMP_POS    = $2c               ; signed 8.8 displacement from the ground
VELOCITY    = $2e
DUCKING     = $30
SCORE       = $32
BEST        = $34
SPEED       = $36               ; 8.8 horizontal speed, hi-res pixels
DISTANCE    = $38
GROUND_X    = $3a
OBSTACLE_X  = $3c
OBSTACLE_ID = $3e
OBSTACLE_Y  = $40
GAP_TIMER   = $42
RANDOM      = $44
CLOUD_X     = $46
CLOUD_PHASE = $48
CRASH_T     = $4a
FRAME_COUNT = $4c
DRAW_X      = $50
DRAW_Y      = $52
DRAW_ID     = $54
SRC         = $56               ; 24-bit artwork pointer
STRIDE      = $5a
ROW_COUNT   = $5c
COPY_BYTES  = $5e
DEST        = $60
SKIP_BYTES  = $62
TEMP        = $64
DINO_Y      = $66
NUMBER      = $68
DIGIT_X     = $6a
DIVISOR     = $6c
DIGIT       = $6e
BLIT_ROW    = $70
SCROLL_STEP = $72
        .if RUNNER_EMBEDDED
FRAMEBUF    = $7f6000
FRAME_SIZE  = 4928
        .else
FRAMEBUF    = $7e2000
FRAME_SIZE  = 4480
        .endif

        .if !RUNNER_EMBEDDED
        * = $8000
reset:
        sei
        clc
        xce
        rep #$38
        ldx #$1fff
        txs
        lda #0
        tcd
        phk
        plb
        ldx #$1ffe
clear_state:
        sta $0000,x
        dex
        dex
        bpl clear_state
        sep #$20
        .as
        lda #$8f
        sta $2100
        stz $4200
        stz $420b
        stz $420c
        stz $420d
        stz $2106
        stz $2133
        stz $2130
        stz $2131
        stz $2124
        stz $2125
        stz $212a
        stz $212b
        lda #$03                    ; clip ground only; BG2 includes the outer border
        sta $2123
        lda #16
        sta $2126
        lda #239
        sta $2127
        lda #3
        sta $212c
        sta $212d
        sta $212e
        sta $212f
        lda #5
        sta $2105
        lda #$34
        sta $2107
        lda #$38
        sta $2108
        lda #$20
        sta $210b
        stz $210c
        stz $210d
        stz $210d
        stz $210f
        stz $210f
        lda #$ff
        sta $210e
        lda #3
        sta $210e
        lda #$ff
        sta $2110
        lda #3
        sta $2110
        lda #$80
        sta $2115
        ldx #0
        stx $2116
        ldx #$8000
clear_vram:
        stz $2118
        stz $2119
        dex
        bne clear_vram
        stz $2121
        ldx #256
clear_palette:
        stz $2122
        stz $2122
        dex
        bne clear_palette
        lda #1
        sta $2121
        lda #$b5
        sta $2122
        lda #$56
        sta $2122
        lda #1
        sta $4300
        lda #$18
        sta $4301
        stz $4304
        ldx #ground_tiles
        stx $4302
        ldx #ground_tiles_end-ground_tiles
        stx $4305
        ldx #0
        stx $2116
        lda #1
        sta $420b
        ldx #ground_map
        stx $4302
        ldx #2048
        stx $4305
        ldx #$3400
        stx $2116
        sta $420b
        ldx #actor_map
        stx $4302
        ldx #2048
        stx $4305
        ldx #$3800
        stx $2116
        sta $420b
        ldx #actor_static
        stx $4302
        ldx #actor_static_end-actor_static
        stx $4305
        ldx #$3180                  ; static patterns follow the 560 dynamic tiles
        stx $2116
        sta $420b
        lda #1
        sta $4200                   ; auto-joypad, no interrupts
        rep #$20
        .al
        lda #$ace1
        sta RANDOM
        jsr new_game
        stz GAME_STATE
        jsr render
        jsr wait_vblank
        jsr upload
        sep #$20
        .as
        lda #$0f
        sta $2100
        rep #$20
        .al
main_loop:
        jsr wait_vblank
        jsr upload
        jsr read_pad
        inc FRAME_COUNT
        inc TICK
        jsr update
        jsr render
        jmp main_loop

wait_vblank:
        sep #$20
        .as
vb_end:
        lda $4212
        bmi vb_end
vb_start:
        lda $4212
        bpl vb_start
        rep #$20
        .al
        rts

upload:
        sep #$20
        .as
        stz $2115                   ; increment on low byte; plane 1 stays zero
        ldx #$2000
        stx $2116
        stz $4300
        lda #$18
        sta $4301
        ldx #$2000
        stx $4302
        lda #$7e
        sta $4304
        ldx #FRAME_SIZE
        stx $4305
        lda #1
        sta $420b
        lda GROUND_X
        sta $210d
        lda GROUND_X+1
        sta $210d
        rep #$20
        .al
        rts

read_pad:
        sep #$20
        .as
joy_wait:
        lda $4212
        and #1
        bne joy_wait
        rep #$20
        .al
        lda $4218
        sta PAD
        eor PREV_PAD
        and PAD
        sta PRESSED
        lda PAD
        sta PREV_PAD
        rts

        .endif

new_game:
        lda #1
        sta GAME_STATE
        stz RUN_T
        stz JUMP_POS
        stz VELOCITY
        stz DUCKING
        stz SCORE
        stz DISTANCE
        stz GROUND_X
        stz CLOUD_PHASE
        stz CRASH_T
        lda #$0300
        sta SPEED
        lda #$8000
        sta OBSTACLE_X
        lda #100
        sta GAP_TIMER
        lda #300
        sta CLOUD_X
        rts

update:
        lda GAME_STATE
        cmp #1
        beq running
        cmp #2
        bne not_crashed
        inc CRASH_T
        lda CRASH_T
        cmp #30
        bcc update_return
not_crashed:
        lda PRESSED
        and #$9880                  ; B, A, Up, Start
        beq update_return
        lda GAME_STATE
        cmp #3
        beq resume
        jsr new_game
        bra jump_start
resume:
        lda #1
        sta GAME_STATE
update_return:
        rts
running:
        lda PRESSED
        and #$1000
        beq not_pausing
        lda #3
        sta GAME_STATE
        rts
not_pausing:
        inc RUN_T
        lda RUN_T
        and #3
        bne speed_ready
        lda SPEED
        cmp #$0600
        bcs speed_ready
        inc SPEED
speed_ready:
        lda DISTANCE
        clc
        adc SPEED
        sta DISTANCE
        and #$ff00
        xba
        sta SCROLL_STEP
        clc
        adc GROUND_X
        and #511
        sta GROUND_X
        lda DISTANCE
        and #$00ff
        sta DISTANCE
        lda RUN_T
        and #7
        bne no_score
        lda SCORE
        cmp #9999
        bcs no_score
        inc SCORE
        lda SCORE
        cmp BEST
        bcc no_score
        sta BEST
no_score:
        stz DUCKING
        lda JUMP_POS
        bne airborne
        lda PRESSED
        and #$8880
        beq check_duck
jump_start:
        lda #$fb80                  ; -4.5 px/frame, gravity 0.25
        sta VELOCITY
        lda #$ffff
        sta JUMP_POS
        bra airborne
check_duck:
        lda PAD
        and #$0400
        beq jump_done
        lda #1
        sta DUCKING
        bra jump_done
airborne:
        lda PAD
        and #$0400
        beq variable_jump
        lda VELOCITY
        bpl integrate_jump
        lda #$0200
        sta VELOCITY
variable_jump:
        lda PAD
        and #$8880
        bne integrate_jump
        lda VELOCITY
        cmp #$fdc0
        bcs integrate_jump
        bpl integrate_jump
        lda #$fdc0                  ; early release shortens the jump
        sta VELOCITY
integrate_jump:
        lda VELOCITY
        clc
        adc #$0040
        sta VELOCITY
        clc
        adc JUMP_POS
        bmi still_jumping
        lda #0
        sta VELOCITY
still_jumping:
        sta JUMP_POS
jump_done:
        lda RUN_T
        and #3
        bne cloud_done
        dec CLOUD_X
        lda CLOUD_X
        cmp #$ffcf
        bne cloud_done
        lda #448
        sta CLOUD_X
cloud_done:
        lda OBSTACLE_X
        cmp #$8000
        bne move_obstacle
        dec GAP_TIMER
        bne tick_done
        jsr next_random
        and #3
        tax
        lda obstacle_ids,x           ; byte table indexed at any byte
        and #$ff
        sta OBSTACLE_ID
        lda #52
        ldx OBSTACLE_ID
        cpx #IMG_SMALL
        beq obstacle_height
        lda #45
        cpx #IMG_LARGE
        beq obstacle_height
        lda #34                     ; a standing rex must jump or duck
obstacle_height:
        sta OBSTACLE_Y
        lda #448
        sta OBSTACLE_X
        rts
move_obstacle:
        lda OBSTACLE_X
        sec
        sbc SCROLL_STEP
        sta OBSTACLE_X
        bmi obstacle_negative
        bra collision
obstacle_negative:
        cmp #$ffc0
        bcs collision
        lda #$8000
        sta OBSTACLE_X
        jsr next_random
        and #31
        clc
        adc #30
        sta GAP_TIMER
tick_done:
        rts

collision:
        lda OBSTACLE_X
        bmi tick_done
        cmp #84
        bcs tick_done
        ldx OBSTACLE_ID
        lda #18
        cpx #IMG_SMALL
        beq collision_width
        lda #26
        cpx #IMG_LARGE
        beq collision_width
        lda #42
collision_width:
        clc
        adc OBSTACLE_X
        cmp #50
        bcc tick_done
        lda JUMP_POS
        xba
        and #$ff
        cmp #$80
        bcc collision_positive
        ora #$ff00
collision_positive:
        clc
        adc #46
        sta DINO_Y
collision_y:
        lda DUCKING
        beq standing_collision
        lda #59
        sta DINO_Y
standing_collision:
        lda DINO_Y
        cmp #54
        bcc check_bottom
        lda OBSTACLE_ID
        cmp #IMG_BIRD1
        bcs tick_done
check_bottom:
        lda DINO_Y
        clc
        adc #20
        cmp OBSTACLE_Y
        bcc tick_done
        lda #2
        sta GAME_STATE
        stz CRASH_T
        rts

next_random:
        lda RANDOM
        lsr a
        bcc rng_store
        eor #$b400
rng_store:
        sta RANDOM
        rts

render:
        .if RUNNER_EMBEDDED
        jsr embedded_clear
        jsr embedded_ground
        .else
        sep #$20
        .as
        ldx #$2000
        stx $2181
        stz $2183
        lda #$08
        sta $4310
        lda #$80
        sta $4311
        ldx #zero_byte
        stx $4312
        stz $4314
        ldx #FRAME_SIZE
        stx $4315
        lda #2
        sta $420b
        rep #$20
        .al
        .endif
        lda CLOUD_X
        sta DRAW_X
        lda #13
        sta DRAW_Y
        lda #IMG_CLOUD
        sta DRAW_ID
        jsr blit
        lda OBSTACLE_X
        cmp #$8000
        beq draw_rex
        sta DRAW_X
        lda OBSTACLE_Y
        sta DRAW_Y
        lda OBSTACLE_ID
        cmp #IMG_BIRD1
        bne obstacle_frame
        lda RUN_T
        lsr a
        lsr a
        lsr a
        and #1
        clc
        adc #IMG_BIRD1
obstacle_frame:
        sta DRAW_ID
        jsr blit
draw_rex:
        lda #40
        sta DRAW_X
        lda JUMP_POS
        xba
        and #$ff
        cmp #$80
        bcc rex_positive
        ora #$ff00
rex_positive:
        clc
        adc #46
        sta DRAW_Y
        lda #IMG_IDLE
        sta DRAW_ID
        lda GAME_STATE
        cmp #2
        bne rex_not_crashed
        lda #IMG_CRASH
        sta DRAW_ID
        bra rex_blit
rex_not_crashed:
        lda JUMP_POS
        bne rex_blit
        lda GAME_STATE
        beq rex_blit
        lda RUN_T
        lsr a
        lsr a
        lsr a
        and #1
        clc
        adc #IMG_RUN1
        sta DRAW_ID
        lda DUCKING
        beq rex_blit
        lda DRAW_ID
        clc
        adc #IMG_DUCK1-IMG_RUN1
        sta DRAW_ID
        lda #57
        sta DRAW_Y
rex_blit:
        jsr blit
        lda SCORE
        sta NUMBER
        lda #388
        sta DIGIT_X
        jsr draw_number
        lda BEST
        sta NUMBER
        lda #300
        sta DIGIT_X
        jsr draw_number
        lda #274
        sta DRAW_X
        stz DRAW_Y
        lda #IMG_HI
        sta DRAW_ID
        jsr blit
        lda GAME_STATE
        cmp #1
        beq render_done
        cmp #2
        beq draw_over
        cmp #3
        beq draw_pause
        lda #IMG_PROMPT
        sta DRAW_ID
        lda #174
        sta DRAW_X
        bra draw_message
draw_pause:
        lda #IMG_PAUSED
        sta DRAW_ID
        lda #180
        sta DRAW_X
        bra draw_message
draw_over:
        lda #IMG_OVER
        sta DRAW_ID
        lda #128
        sta DRAW_X
draw_message:
        lda #22
        sta DRAW_Y
        jsr blit
        lda GAME_STATE
        cmp #2
        bne draw_help
        lda #IMG_RESTART
        sta DRAW_ID
        lda #208
        sta DRAW_X
        lda #38
        sta DRAW_Y
        jsr blit
        bra render_done
draw_help:
        lda #IMG_HELP
        sta DRAW_ID
        lda #136
        sta DRAW_X
        lda #34
        sta DRAW_Y
        jsr blit
render_done:
        .if RUNNER_EMBEDDED
        jsr embedded_finish
        .endif
        rts

draw_number:
        ldx #0
        stx DIVISOR
number_loop:
        ldx DIVISOR
        lda divisors,x
        sta TEMP
        stz DIGIT
        lda NUMBER
divide_digit:
        cmp TEMP
        bcc digit_ready
        sec
        sbc TEMP
        inc DIGIT
        bra divide_digit
digit_ready:
        sta NUMBER
        lda DIGIT
        clc
        adc #IMG_DIGIT0
        sta DRAW_ID
        lda DIGIT_X
        sta DRAW_X
        stz DRAW_Y
        jsr blit
        lda DIGIT_X
        clc
        adc #12
        sta DIGIT_X
        inc DIVISOR
        inc DIVISOR
        lda DIVISOR
        cmp #8
        bne number_loop
        rts

; Pre-shifted 1bpp masks share the BG2 tile layout. Clip whole edge tiles;
; the shifted masks contain transparent padding at the sub-tile boundaries.
blit:
        lda DRAW_Y
        cmp #80
        bcs blit_return
        .if RUNNER_EMBEDDED
        clc
        adc #4
        .endif
        and #7
        asl a
        asl a
        asl a
        sta TEMP
        lda DRAW_X
        and #7
        clc
        adc TEMP
        asl a
        asl a
        asl a
        sta TEMP
        lda DRAW_ID
        xba
        asl a
        clc
        adc TEMP
        tax
        lda actor_table,x
        sta SRC
        lda actor_table+2,x
        sta SRC+2
        lda actor_table+4,x
        sta STRIDE
        sta COPY_BYTES
        lda actor_table+6,x
        sta ROW_COUNT
        stz SKIP_BYTES
        lda DRAW_X
        and #$fff8
        bpl clip_right
        eor #$ffff
        inc a
        sta SKIP_BYTES
        cmp COPY_BYTES
        bcs blit_return
        lda COPY_BYTES
        sec
        sbc SKIP_BYTES
        sta COPY_BYTES
        lda #0
clip_right:
        cmp #448
        bcs blit_return
        sta DEST
        clc
        adc COPY_BYTES
        cmp #449
        bcc clip_vertical
        lda #448
        sec
        sbc DEST
        sta COPY_BYTES
clip_vertical:
        lda DRAW_Y
        .if RUNNER_EMBEDDED
        clc
        adc #4
        .endif
        and #$fff8
        lsr a
        lsr a
        tax
        lda row_offsets,x
        clc
        adc DEST
        sta DEST
        lda DRAW_Y
        .if RUNNER_EMBEDDED
        clc
        adc #4
        .endif
        lsr a
        lsr a
        lsr a
        clc
        adc ROW_COUNT
        cmp #(FRAME_SIZE / 448)+1
        bcc blit_rows
        sec
        sbc #FRAME_SIZE / 448
        sta TEMP
        lda ROW_COUNT
        sec
        sbc TEMP
        sta ROW_COUNT
blit_rows:
        lda SRC
        clc
        adc SKIP_BYTES
        sta SRC
        stz BLIT_ROW
blit_row_loop:
        ldx DEST
        ldy #0
        .if RUNNER_EMBEDDED
; Clipping leaves whole tiles, so every row is a multiple of eight bytes.
blit_byte:
        .rept 4
        lda [SRC],y
        ora FRAMEBUF,x
        sta FRAMEBUF,x
        inx
        inx
        iny
        iny
        .endrept
        cpy COPY_BYTES
        bne blit_byte
        .else
        sep #$20
        .as
blit_byte:
        lda [SRC],y
        ora FRAMEBUF,x
        sta FRAMEBUF,x
        inx
        iny
        cpy COPY_BYTES
        bne blit_byte
        rep #$20
        .al
        .endif
        lda SRC
        clc
        adc STRIDE
        sta SRC
        lda DEST
        clc
        adc #448
        sta DEST
        inc BLIT_ROW
        lda BLIT_ROW
        cmp ROW_COUNT
        bne blit_row_loop
blit_return:
        rts

zero_byte: .byte 0
obstacle_ids: .byte IMG_SMALL, IMG_LARGE, IMG_SMALL, IMG_BIRD1, 0
divisors: .word 1000, 100, 10, 1
row_offsets: .word 0,448,896,1344,1792,2240,2688,3136,3584,4032
        .if RUNNER_EMBEDDED
        .word 4480
        .endif

        .if !RUNNER_EMBEDDED
        .include "../build/assets.inc"

        .cerror * > $ffc0, "Code/tables overlap the cartridge header"
        .fill $ffc0-*, $ff
        .text "T-REX RUNNER MODE5   "
        .byte $21, $00, $09, $00, $01, $00, $00
        .word $ffff, $0000
        .fill $ffe4-*, 0
        .word interrupt, interrupt, interrupt, interrupt, interrupt, interrupt
        .fill $fff4-*, 0
        .word interrupt, interrupt, interrupt, interrupt, reset, interrupt

interrupt = reset
        .endif
