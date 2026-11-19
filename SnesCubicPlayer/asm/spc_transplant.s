; SPC snapshot restore routines adapted from sd2snes:
; snes/spcplay.a65 and snes/spc700.a65.
; Copyright (C) 2009-2020 Maximilian Rehkopf and contributors.
; The included APU upload and SPC700 machine-code sequences originate with
; Shay Green (blargg). See README.md for licence notes.
;
; Interface (all routines expect 8-bit A, 8-bit X/Y unless noted):
;   spc_load        Upload SPC_HEADER/APU_RAM/SPC_DSP and start the SPC.
;                   Result in APU_TRANSFER_SUCCESS (1 = ok).
;   send_apu_command  Send A to the SPC control port and wait for echo.
;                   Result in APU_COMMAND_SUCCESS.
;   wait_vblank     Wait for the start of the next vblank.

.cpu "65816"

send_apu_command:
    .as
    sta APU_COMMAND
    stz APU_TIMEOUT_CODE
    lda APU_COMMAND
    sta APUIO0
    rep #$10
    .xl
    ldx #$003c
    sep #$20
    .as
send_apu_command_wait_echo:
    lda APUIO0
    cmp APU_COMMAND
    bne send_apu_command_retry
    lda APUIO0
    cmp APU_COMMAND
    beq send_apu_command_ack
send_apu_command_retry:
    lda APU_COMMAND
    sta APUIO0
    jsr wait_vblank
    dex
    bne send_apu_command_wait_echo
    stz APU_COMMAND_SUCCESS
    lda #$01
    sta APU_TIMEOUT_CODE
    rts
send_apu_command_ack:
    stz APUIO0
    lda #$01
    sta APU_COMMAND_SUCCESS
    rts

spc_load:
    php
    sep #$20
    .as
    rep #$10
    .xl
    lda #$01
    sta APU_TRANSFER_SUCCESS
    stz APU_TIMEOUT_CODE
    sei
    stz $4200
    jsr upload_dsp_regs
    lda APU_TRANSFER_SUCCESS
    beq spc_load_done
    jsr upload_high_ram
    lda APU_TRANSFER_SUCCESS
    beq spc_load_done
    jsr upload_low_ram
    lda APU_TRANSFER_SUCCESS
    beq spc_load_done
    jsr restore_final
    lda #$01
    sta APU_TRANSFER_SUCCESS
spc_load_done:
    lda #NMI_ENABLE
    sta $4200
    plp
    rts

upload_dsp_regs:
    ldy #$0002
    jsr spc_begin_upload
    lda APU_TRANSFER_SUCCESS
    bne upload_dsp_regs_continue
    rts

upload_dsp_regs_continue:
    ldx #$0000
upload_loader:
    lda spc_loader,x
    jsr spc_upload_byte
    inx
    cpy #31
    bne upload_loader

    lda SPC_HEADER+43
    jsr spc_upload_byte
    lda SPC_HEADER+38
    jsr spc_upload_byte
    lda SPC_HEADER+37
    jsr spc_upload_byte
    lda SPC_HEADER+42
    jsr spc_upload_byte

    ldx #$0000
upload_dsp:
    cpx #$000c
    beq silence_master_volume
    cpx #$001c
    beq silence_master_volume
    cpx #$004c
    beq silence_kon
    cpx #$006c
    beq mute_dsp
    lda SPC_DSP,x
    bra upload_dsp_byte
silence_kon:
    lda #$00
    bra upload_dsp_byte
mute_dsp:
    lda #$e0
    bra upload_dsp_byte
silence_master_volume:
    lda #$00
upload_dsp_byte:
    jsr spc_upload_byte
    inx
    cpx #$0080
    bne upload_dsp

    ldy #$00f1
    jsr spc_next_upload
    lda #$80
    jsr spc_upload_byte
    lda #$6c
    jsr spc_upload_byte
    lda #$60
    jsr spc_upload_byte

    ldy #$00f8
    jsr spc_next_upload
    ldx #$00f8
upload_f8_to_1ff:
    lda APU_RAM,x
    jsr spc_upload_byte
    inx
    cpx #$0200
    bne upload_f8_to_1ff

    ldy #$0002
    jsr spc_execute
    rts

upload_high_ram:
    ldy #$0002
    jsr spc_begin_upload
    lda APU_TRANSFER_SUCCESS
    beq upload_high_ram_done
    ldx #$0000
upload_transfer:
    lda spc_transfer,x
    jsr spc_upload_byte
    inx
    cpy #spc_transfer_end-spc_transfer
    bne upload_transfer

    stz APU_COMMAND
    ldx #$0200
    ldy #$0002
    sty APUIO2
    stz APUIO1
    lda APUIO0
    ina
    ina
    sta APUIO0
wait_transfer_start:
    cmp APUIO0
    bne wait_transfer_start

inner_transfer_loop:
    lda APU_RAM,x
    sta APUIO0
    inx
    lda APU_RAM,x
    sta APUIO1
    inx
    inc APU_COMMAND
    lda APU_COMMAND
    sta APUIO3
    ldy #$ffff
wait_transfer_byte:
    cmp APUIO3
    beq transfer_byte_ok
    dey
    bne wait_transfer_byte
    stz APU_TRANSFER_SUCCESS
    lda #$05
    sta APU_TIMEOUT_CODE
    rts
transfer_byte_ok:
    cpx #$0000
    bne inner_transfer_loop
    inc a
    sta APUIO3
upload_high_ram_done:
    rts

upload_low_ram:
    ldy #$0002
    jsr spc_begin_upload
    lda APU_TRANSFER_SUCCESS
    beq upload_low_ram_done
    ldx #$0002
upload_low:
    lda APU_RAM,x
    jsr spc_upload_byte
    inx
    cpx #$00f0
    bne upload_low
upload_low_ram_done:
    rts

restore_final:
    jsr start_exec_io
    stz $420d

    lda APU_RAM
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$00c4
    jsr exec_instr

    lda APU_RAM+1
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$01c4
    jsr exec_instr

    lda SPC_HEADER+43
    sec
    sbc #3
    xba
    lda #$cd
    tax
    jsr exec_instr
    ldx #$00bd
    jsr exec_instr

    lda SPC_HEADER+40
    xba
    lda #$cd
    tax
    jsr exec_instr

    lda SPC_HEADER+41
    xba
    lda #$8d
    tax
    jsr exec_instr

    lda #$6c
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f2c4
    jsr exec_instr
    lda SPC_DSP+$6c
    ora #$60
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f3c4
    jsr exec_instr

    lda #$4c
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f2c4
    jsr exec_instr
    lda SPC_DSP+$4c
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f3c4
    jsr exec_instr

    jsr restore_dsp_master_volume

    lda APU_RAM+$fa
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$fac4
    jsr exec_instr

    lda APU_RAM+$fb
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$fbc4
    jsr exec_instr

    lda APU_RAM+$fc
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$fcc4
    jsr exec_instr

    lda #$6c
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f2c4
    jsr exec_instr
    lda SPC_DSP+$6c
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f3c4
    jsr exec_instr

    lda APU_RAM+$f2
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f2c4
    jsr exec_instr

    lda APU_RAM+$f1
    and #$cf
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f1c4
    jsr exec_instr

    lda SPC_HEADER+39
    xba
    lda #$e8
    tax
    jsr exec_instr

    ldx #$7f00
    stx APUIO0
    lda #$fc
    sta APUIO3

    rep #$20
    .al
    lda APU_RAM+$f4
    tax
    lda APU_RAM+$f6
    sta APUIO2
    stx APUIO0
    sep #$20
    .as
    lda #$01
    sta $420d
    rts

wait_vblank:
wait_vblank_start:
    lda $4212
    and #$80
    bne wait_vblank_start
wait_vblank_end:
    lda $4212
    and #$80
    beq wait_vblank_end
    rts

spc_begin_upload:
    sty APUIO2
    rep #$10
    .xl
    ldx #$003c
    sep #$20
    .as
wait_ipl_ready:
    lda APUIO0
    cmp #$aa
    bne wait_ipl_retry
    lda APUIO1
    cmp #$bb
    beq wait_ipl_start
wait_ipl_retry:
    ; The driver can clear the CPU->SPC port latches (MOV $F1,#$10/$20),
    ; so re-present the hook magic every vblank until the IPL answers.
    lda HOOK_LIVE
    beq wait_ipl_retry_wait
    lda #HOOK_MAGIC
    sta APUIO0
wait_ipl_retry_wait:
    jsr wait_vblank
    dex
    bne wait_ipl_ready
    stz APU_TRANSFER_SUCCESS
    lda #$03
    sta APU_TIMEOUT_CODE
    rts
wait_ipl_start:
    lda #$cc
    sta APUIO1
    sta APUIO0
    rep #$10
    .xl
    ldx #$003c
    sep #$20
    .as
wait_ipl_start_ack:
    lda APUIO0
    cmp #$cc
    beq wait_ipl_ready_complete
    jsr wait_vblank
    dex
    bne wait_ipl_start_ack
    stz APU_TRANSFER_SUCCESS
    lda #$04
    sta APU_TIMEOUT_CODE
    rts
wait_ipl_ready_complete:
    ldy #$0000
    rts

spc_upload_byte:
    sta APUIO1
    tya
    sta APUIO0
wait_ipl_byte_ack:
    cmp APUIO0
    bne wait_ipl_byte_ack
    iny
    rts

spc_next_upload:
    sty APUIO2
    lda APUIO0
    ina
    ina
    bne next_upload_command
    ina
next_upload_command:
    sta APUIO1
    sta APUIO0
wait_next_upload_ack:
    cmp APUIO0
    bne wait_next_upload_ack
    ldy #$0000
    rts

spc_execute:
    sty APUIO2
    stz APUIO1
    lda APUIO0
    ina
    ina
    sta APUIO0
wait_execute_ack:
    cmp APUIO0
    bne wait_execute_ack
    rts

start_exec_io:
    ldx #$00f5
    stx APUIO2
    stz APUIO1
    ldx #$fe2f
    lda APUIO0
    ina
    ina
    sta APUIO0
wait_start_exec_ack:
    cmp APUIO0
    bne wait_start_exec_ack
    stx APUIO2
    rts

exec_instr:
    stx APUIO0
    lda #$fc
    sta APUIO3
    ora #$00
    ora #$00
    ora #$00
    nop
    nop
    nop
    phd
    pld
    phd
    pld
    phd
    pld
    lda #$fe
    sta APUIO3
    phd
    pld
    phd
    pld
    phd
    pld
    rts

restore_dsp_master_volume:
    .as
    lda SPC_DSP+$0c
.if VOL_SCALE
    jsr scale_dsp_target
.endif
    sta DSP_RAMP_LEFT_TARGET
    lda SPC_DSP+$1c
.if VOL_SCALE
    jsr scale_dsp_target
.endif
    sta DSP_RAMP_RIGHT_TARGET
    lda #$0c
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f2c4
    jsr exec_instr
    lda DSP_RAMP_LEFT_TARGET
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f3c4
    jsr exec_instr
    lda #$1c
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f2c4
    jsr exec_instr
    lda DSP_RAMP_RIGHT_TARGET
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f3c4
    jsr exec_instr
    rts

; Scale a signed DSP master-volume byte by the player's 0..16 volume setting.
; A (8-bit) in and out.
.if VOL_SCALE
scale_dsp_target:
    .as
    jsr scale_dsp_target_inner
    pha
    lda LOAD_MUTE
    beq sdt_keep
    pla
    lda #0
    rts
sdt_keep:
    pla
    rts

scale_dsp_target_inner:
    .as
    ; Native gain owns the music envelope; reset-only adapters keep fixed volume.
    pha
    lda NEW_NATIVE
    cmp #NATIVE_FF6
    beq scale_target_fixed
    cmp #NATIVE_KART
    beq scale_target_fixed
    cmp #NATIVE_FOX
    beq scale_target_fixed
    cmp #NATIVE_FF4_SERVICE
    beq scale_target_fixed
    pla
    pha
    bpl scale_target_mag
    eor #$ff
    ina
scale_target_mag:
    sta $4202
    lda VOLUME_LEVEL
    sta $4203
    nop
    nop
    nop
    nop
    rep #$20
    .al
    lda $4216
    lsr
    lsr
    lsr
    lsr
    sep #$20
    .as
    sta TMP_A
    pla
    bpl scale_target_done
    lda TMP_A
    eor #$ff
    ina
    rts
scale_target_done:
    lda TMP_A
    rts
scale_target_fixed:
    pla
    rts
.endif

; SPC700 loader at SPC RAM $0002. Restores the saved PC/PSW using RTI.
spc_loader:
    .byte $f8,$21,$bd,$cd,$22,$bf,$2d,$bf,$2d,$bf,$2d
    .byte $e8,$60,$d4,$6c,$8d,$00,$bf,$cb,$f2,$c4,$f3
    .byte $fc,$10,$f8,$8f,$6c,$f2,$5f,$c0,$ff

; Two data ports plus a sequence token: HDMA can stall any host write without
; letting the SPC consume an incomplete packet. Ack follows both RAM stores.
spc_transfer:
    .byte $8f,$00,$e0,$8f,$02,$e1,$cd,$00,$8d,$00
    .byte $3e,$f7,$f0,$fc,$f8,$f7,$e4,$f4,$d7,$e0
    .byte $3a,$e0,$e4,$f5,$d7,$e0,$3a,$e0,$d8,$f7
    .byte $d0,$ea,$3e,$f7,$f0,$fc,$5f,$c0,$ff
spc_transfer_end:
