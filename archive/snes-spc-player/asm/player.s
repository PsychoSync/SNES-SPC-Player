.cpu "65816"
.enc "none"
.as
.xs

; SPC snapshot restore routines adapted from sd2snes:
; snes/spcplay.a65 and snes/spc700.a65.
; Copyright (C) 2009-2020 Maximilian Rehkopf and contributors.
; The included APU upload and SPC700 machine-code sequences originate with
; Shay Green (blargg). See COPYING and README.md.

APUIO0 = $2140
APUIO1 = $2141
APUIO2 = $2142
APUIO3 = $2143
APU_DISPATCH_84 = $14ba
APU_DISPATCH_85 = $14bc
APU_CONTROL_DISPATCH = $fa00
; Keep the snapshot clear of bank-$00's stack mirror at $0000-$1fff.
SPC_BUFFER = $7e2000
SPC_HEADER = SPC_BUFFER
APU_RAM = SPC_BUFFER+$0100
SPC_DSP = SPC_BUFFER+$10100
UI_SELECTED = $7f8000
UI_VISIBLE = $7f8001
UI_ROW = $7f8002
UI_COL = $7f8003
PAD_PREVIOUS = $7f8004
PAD_CURRENT = $7f8006
PAD_PRESSED = $7f8008
TRACK_INDEX = $7f800a
PLAYING_INDEX = $7f800b
PLAYBACK_ACTIVE = $7f800c
PLAYBACK_PAUSED = $7f800e
PLAYING_HOOK_SUPPORTED = $7f800f
CURRENT_HOOK_SUPPORTED = $7f8010
UI_SCREEN = $7f8011
RELOAD_SUCCESS = $7f8012
APU_COMMAND = $7f8013
APU_COMMAND_SUCCESS = $7f8014
APU_TRANSFER_SUCCESS = $7f8015
APU_TIMEOUT_CODE = $7f8016
APU_RESPONSE = $7f8017
APU_DEBUG_PORT0 = $7f8018
APU_DEBUG_PORT1 = $7f8019
APU_DEBUG_TEXT = $7f8020
TEXT_TILE_ALLOC = $7f8034
TEXT_TILE_ADDR = $7f8036
TEXT_TILE_ID = $7f8038
TEXT_CHAR_LEFT = $7f803a
TEXT_CHAR_RIGHT = $7f803b
TEXT_START_COL = $7f803c
TEXT_PENDING = $7f803d
TEXT_LAYOUT_FULL = $7f803e
UI_PREVIOUS_SELECTED = $7f803f
PORTAL_FRAME = $7f8040
PORTAL_COLOR_TEMP = $7f8041
PORTAL_FADE_STEP = $7f8043
PORTAL_FADE_ACTIVE = $7f8044
DSP_RAMP_LEFT_TARGET = $7f8045
DSP_RAMP_RIGHT_TARGET = $7f8046
DSP_RAMP_LEFT_STEP = $7f8047
DSP_RAMP_RIGHT_STEP = $7f8048
DSP_RAMP_LEFT_VALUE = $7f8049
DSP_RAMP_RIGHT_VALUE = $7f804a
DSP_RAMP_COUNT = $7f804b
PORTAL_SCROLL_X = $7f804c
PORTAL_SCROLL_Y = $7f804d
PORTAL_PATTERN = $7f804e
PORTAL_DIRECTION = $7f804f
PORTAL_RANDOM = $7f8050
PORTAL_TICK = $7f8051
PORTAL_SCROLL_TICK = $7f8052
PORTAL_SHAPE_INDEX = $7f8053
INFO_RETURN_STATE = $7f8054
INFO_FRAME_TICK = $7f8055
INFO_REVEAL_INDEX = $7f8056
PORTAL_PATTERN_COUNT = 4
PORTAL_SHAPE_COUNT = 4
PORTAL_PALETTE_SPEED_DIVISOR = 12
PORTAL_SCROLL_SPEED_DIVISOR = 4

; Mode 5 BG2 uses 16x8 cells, each displaying two adjacent 8x8 glyph tiles.
TEXT_SCREEN_WIDTH_PIXELS = 512
TEXT_SCREEN_HEIGHT_PIXELS = 224
TEXT_GLYPH_WIDTH_PIXELS = 8
TEXT_GLYPH_HEIGHT_PIXELS = 8
TEXT_MAP_COLUMNS = TEXT_SCREEN_WIDTH_PIXELS/(TEXT_GLYPH_WIDTH_PIXELS*2)
TEXT_MAP_ROWS = TEXT_SCREEN_HEIGHT_PIXELS/TEXT_GLYPH_HEIGHT_PIXELS
TEXT_CHARS_PER_LINE = TEXT_MAP_COLUMNS*2
TEXT_PAIR_CAPACITY = 384
MENU_TRACK_ROWS = 15
MENU_TRACK_ROW_START = 5
TEXT_TITLE_COLUMN = ((TEXT_SCREEN_WIDTH_PIXELS-(15*TEXT_GLYPH_WIDTH_PIXELS))/2)/(TEXT_GLYPH_WIDTH_PIXELS*2)
CURSOR_TILE_ID = $0100
BLANK_CURSOR_TILE_ID = $0102

* = $008000
reset:
    sei
    clc
    xce
    rep #$30
    .al
    .xl
    ldx #$1fff
    txs
    sep #$20
    .as
    phk
    plb
    rep #$10
    .xl
    lda #$00
    sta $4200
    sta $2100
    lda #$00
    sta UI_SELECTED
    sta PLAYBACK_ACTIVE
    sta PLAYBACK_PAUSED
    sta PLAYING_HOOK_SUPPORTED
    sta CURRENT_HOOK_SUPPORTED
    rep #$20
    .al
    lda #$0000
    sta PAD_PREVIOUS
    sta PAD_CURRENT
    sta PAD_PRESSED
    sep #$20
    .as
    jsr init_splash_video
    jsr draw_splash
    jsr init_video
    jsr draw_menu
    jsr fade_in_portal
    lda #$01
    sta $4200
menu_loop:
    .as
    jsr wait_controller
    jsr animate_portal
    rep #$20
    .al
    lda PAD_CURRENT
    eor PAD_PREVIOUS
    and PAD_CURRENT
    sta PAD_PRESSED
    lda PAD_CURRENT
    sta PAD_PREVIOUS
    jsr handle_portal_controls
    jsr is_info_combo_pressed
    bcc menu_check_up
    sep #$20
    .as
    lda #$00
    sta INFO_RETURN_STATE
    jsr show_controller_info
    jsr restore_ui_after_info
    jmp menu_loop
menu_check_up:
    rep #$20
    .al
    lda PAD_PRESSED
    and #$0800
    bne menu_up
    lda PAD_PRESSED
    and #$0400
    bne menu_down
    lda PAD_PRESSED
    and #$8080
    bne play_selected
    sep #$20
    .as
    bra menu_loop

menu_up:
    lda PAD_CURRENT
    and #$0040
    bne menu_loop
    sep #$20
    .as
    lda UI_SELECTED
    bne menu_up_decrement
    lda #track_count-1
    sta UI_SELECTED
    bra menu_changed
menu_up_decrement:
    lda UI_SELECTED
    dea
    sta UI_SELECTED
    bra menu_changed

menu_down:
    sep #$20
    .as
    lda UI_SELECTED
    ina
    sta UI_SELECTED
    lda UI_SELECTED
    cmp #track_count
    bcc menu_changed
    lda #$00
    sta UI_SELECTED

menu_changed:
    .as
    jsr update_menu_selection
    jmp menu_loop

update_menu_selection:
    jsr get_visible_page_start
    cmp UI_VISIBLE
    bne update_menu_selection_page
    jsr update_menu_cursor
    lda UI_SELECTED
    sta UI_PREVIOUS_SELECTED
    rts
update_menu_selection_page:
    jsr draw_menu
    rts

play_selected:
    sep #$20
    .as
    jsr draw_loading
    jsr copy_selected_track
    jsr patch_track_hooks
    jsr draw_uploading
    jsr spc_load
    lda APU_TRANSFER_SUCCESS
    beq play_selected_load_failed
    lda UI_SELECTED
    sta PLAYING_INDEX
    lda CURRENT_HOOK_SUPPORTED
    sta PLAYING_HOOK_SUPPORTED
    lda #$01
    sta PLAYBACK_ACTIVE
    sta $4200
    jsr draw_playing
    jmp playing_loop
play_selected_load_failed:
    jsr draw_apu_timeout
    jmp menu_loop
playing_loop:
    jsr wait_controller
    jsr animate_portal
    rep #$20
    .al
    lda PAD_CURRENT
    eor PAD_PREVIOUS
    and PAD_CURRENT
    sta PAD_PRESSED
    lda PAD_CURRENT
    sta PAD_PREVIOUS
    jsr handle_portal_controls
    jsr is_info_combo_pressed
    bcc playing_check_select
    sep #$20
    .as
    lda #$01
    sta INFO_RETURN_STATE
    jsr show_controller_info
    jsr restore_ui_after_info
    jmp playing_loop
playing_check_select:
    rep #$20
    .al
    lda PAD_PRESSED
    and #$2000
    beq playing_check_start
    sep #$20
    .as
    jmp playing_show_browser
playing_check_start:
    rep #$20
    .al
    lda PAD_PRESSED
    and #$1000
    beq playing_check_next
    sep #$20
    .as
    jsr toggle_pause
    jmp playing_loop
playing_check_next:
    rep #$20
    .al
    lda PAD_PRESSED
    and #$0010
    beq playing_check_previous
    sep #$20
    .as
    jsr select_next_track
    jsr reload_selected_track
    jmp playing_loop
playing_check_previous:
    rep #$20
    .al
    lda PAD_PRESSED
    and #$0020
    beq playing_no_control
    sep #$20
    .as
    jsr select_previous_track
    jsr reload_selected_track
    jmp playing_loop
playing_no_control:
    sep #$20
    .as
    jmp playing_loop

playing_show_browser:
    sep #$20
    .as
    jsr draw_menu
active_browser_loop:
    jsr wait_controller
    jsr animate_portal
    rep #$20
    .al
    lda PAD_CURRENT
    eor PAD_PREVIOUS
    and PAD_CURRENT
    sta PAD_PRESSED
    lda PAD_CURRENT
    sta PAD_PREVIOUS
    jsr handle_portal_controls
    jsr is_info_combo_pressed
    bcc browser_check_select
    sep #$20
    .as
    lda #$02
    sta INFO_RETURN_STATE
    jsr show_controller_info
    jsr restore_ui_after_info
    jmp active_browser_loop
browser_check_select:
    rep #$20
    .al
    lda PAD_PRESSED
    and #$2000
    beq browser_check_up
    sep #$20
    .as
    jmp browser_return_to_player
browser_check_up:
    rep #$20
    .al
    lda PAD_PRESSED
    and #$1000
    beq browser_check_up_direction
    sep #$20
    .as
    jsr toggle_pause
    jmp active_browser_loop
browser_check_up_direction:
    rep #$20
    .al
    lda PAD_PRESSED
    and #$0800
    bne active_browser_up
    lda PAD_PRESSED
    and #$0400
    bne active_browser_down
    lda PAD_PRESSED
    and #$8080
    bne active_browser_try_play
    sep #$20
    .as
    bra active_browser_loop

active_browser_up:
    lda PAD_CURRENT
    and #$0040
    beq active_browser_up_select
    jmp active_browser_loop
active_browser_up_select:
    sep #$20
    .as
    lda UI_SELECTED
    bne active_browser_up_decrement
    lda #track_count-1
    sta UI_SELECTED
    bra active_browser_changed
active_browser_up_decrement:
    lda UI_SELECTED
    dea
    sta UI_SELECTED
    bra active_browser_changed

active_browser_down:
    sep #$20
    .as
    lda UI_SELECTED
    ina
    sta UI_SELECTED
    cmp #track_count
    bcc active_browser_changed
    lda #$00
    sta UI_SELECTED

active_browser_changed:
    jsr update_menu_selection
    jmp active_browser_loop

active_browser_try_play:
    sep #$20
    .as
    lda UI_SELECTED
    cmp PLAYING_INDEX
    bne active_browser_try_other
    jmp browser_return_to_player
active_browser_try_other:
    jsr reload_selected_track
    lda RELOAD_SUCCESS
    bne active_browser_track_started
    jmp active_browser_loop
active_browser_track_started:
    jmp playing_loop

browser_return_to_player:
    sep #$20
    .as
    jsr draw_playing
    jmp playing_loop

select_next_track:
    .as
    lda PLAYING_INDEX
    ina
    cmp #track_count
    bcc select_next_track_store
    lda #$00
select_next_track_store:
    sta UI_SELECTED
    rts

select_previous_track:
    .as
    lda PLAYING_INDEX
    bne select_previous_track_decrement
    lda #track_count-1
    sta UI_SELECTED
    rts
select_previous_track_decrement:
    dea
    sta UI_SELECTED
    rts

reload_selected_track:
    .as
    lda #$00
    sta RELOAD_SUCCESS
    lda PLAYING_HOOK_SUPPORTED
    beq reload_track_unavailable
    rep #$30
    .al
    .xl
    lda UI_SELECTED
    and #$00ff
    tax
    sep #$20
    .as
    lda track_control_hooks,x
    beq reload_track_unavailable
    jsr draw_loading
    jsr copy_selected_track
    jsr patch_track_hooks
    jsr draw_uploading
    lda #$84
    jsr send_apu_command
    lda APU_COMMAND_SUCCESS
    beq reload_track_command_failed
    jsr spc_load
    lda APU_TRANSFER_SUCCESS
    beq reload_track_command_failed
    lda UI_SELECTED
    sta PLAYING_INDEX
    lda CURRENT_HOOK_SUPPORTED
    sta PLAYING_HOOK_SUPPORTED
    lda #$00
    sta PLAYBACK_PAUSED
    lda #$01
    sta $4200
    sta RELOAD_SUCCESS
    jsr draw_playing
    rts
reload_track_command_failed:
    jsr draw_apu_timeout
    rts
reload_track_unavailable:
    .as
    jsr draw_track_switch_unavailable
    rts

toggle_pause:
    .as
    lda PLAYING_HOOK_SUPPORTED
    beq toggle_pause_unavailable
    lda PLAYBACK_PAUSED
    beq toggle_pause_expect_paused
    lda #$5a
    bra toggle_pause_store_response
toggle_pause_expect_paused:
    lda #$a5
toggle_pause_store_response:
    sta APU_RESPONSE
    lda #$85
    jsr send_apu_command
    lda APU_COMMAND_SUCCESS
    beq toggle_pause_failed
    rep #$10
    .xl
    ldx #$003c
    sep #$20
    .as
toggle_pause_wait_complete:
    lda APUIO0
    sta APU_DEBUG_PORT0
    cmp APU_RESPONSE
    beq toggle_pause_complete
    jsr wait_vblank
    dex
    bne toggle_pause_wait_complete
    lda #$00
    sta APU_COMMAND_SUCCESS
    lda #$02
    sta APU_TIMEOUT_CODE
    bra toggle_pause_failed
toggle_pause_complete:
    lda PLAYBACK_PAUSED
    eor #$01
    sta PLAYBACK_PAUSED
    lda UI_SCREEN
    beq toggle_pause_redraw_browser
    jsr draw_playing
    rts
toggle_pause_redraw_browser:
    jsr draw_menu
    rts
toggle_pause_failed:
    jsr draw_apu_timeout
    rts
toggle_pause_unavailable:
    jsr draw_pause_unavailable
    rts

handle_portal_controls:
    .al
    lda PAD_PRESSED
    and #$0800
    beq portal_controls_check_left
    lda PAD_CURRENT
    and #$0040
    beq portal_controls_check_left
    sep #$20
    .as
    jsr generate_portal_shape
    rep #$20
    .al
portal_controls_check_left:
    lda PAD_PRESSED
    and #$0200
    beq portal_controls_check_right
    sep #$20
    .as
    lda PORTAL_PATTERN
    ina
    cmp #PORTAL_PATTERN_COUNT
    bcc portal_pattern_ready
    lda #$00
portal_pattern_ready:
    sta PORTAL_PATTERN
    jsr upload_portal_palette
    rep #$20
    .al
portal_controls_check_right:
    lda PAD_PRESSED
    and #$0100
    beq portal_controls_done
    sep #$20
    .as
    lda PORTAL_RANDOM
    lsr
    bcc portal_random_ready
    eor #$b8
portal_random_ready:
    sta PORTAL_RANDOM
    and #$03
    cmp PORTAL_DIRECTION
    bne portal_direction_ready
    ina
    and #$03
portal_direction_ready:
    sta PORTAL_DIRECTION
    rep #$20
    .al
portal_controls_done:
    rts

is_info_combo_pressed:
    .al
    lda PAD_CURRENT
    and #$2040
    cmp #$2040
    bne info_combo_not_pressed
    lda PAD_PRESSED
    and #$2000
    beq info_combo_not_pressed
    sec
    rts
info_combo_not_pressed:
    clc
    rts

generate_portal_shape:
    .as
    lda PORTAL_RANDOM
    lsr
    bcc portal_shape_random_ready
    eor #$b8
portal_shape_random_ready:
    sta PORTAL_RANDOM
    and #$03
    bne portal_shape_nonzero
    lda #$01
portal_shape_nonzero:
    cmp PORTAL_SHAPE_INDEX
    bne portal_shape_store
    ina
    cmp #PORTAL_SHAPE_COUNT
    bcc portal_shape_store
    lda #$01
portal_shape_store:
    sta PORTAL_SHAPE_INDEX
    jmp upload_portal_shape_map

send_apu_command:
    .as
    sta APU_COMMAND
    lda #$00
    sta APU_TIMEOUT_CODE
    lda APU_COMMAND
    sta APUIO0
    rep #$10
    .xl
    ldx #$003c
    sep #$20
    .as
send_apu_command_wait_echo:
    lda APUIO0
    sta APU_DEBUG_PORT0
    lda APUIO1
    sta APU_DEBUG_PORT1
    lda APU_DEBUG_PORT0
    cmp APU_COMMAND
    bne send_apu_command_retry
send_apu_command_verify_echo:
    lda APUIO0
    sta APU_DEBUG_PORT0
    cmp APU_COMMAND
    beq send_apu_command_ack
send_apu_command_retry:
    lda APU_COMMAND
    sta APUIO0
    jsr wait_vblank
    dex
    bne send_apu_command_wait_echo
send_apu_command_timeout:
    lda #$00
    sta APU_COMMAND_SUCCESS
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
    lda #$00
    sta APU_TIMEOUT_CODE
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
    lda #$01
    sta $4200
    plp
    rts

init_splash_video:
    .as
    sei
    lda #$80
    sta $2100
    lda #$03
    sta $2105
    lda #$38
    sta $2107
    stz $210b
    stz $210d
    stz $210d
    stz $210e
    stz $210e
    stz $212c
    stz $212d
    lda #$80
    sta $2115
    stz $2116
    stz $2117
    jsr upload_splash_tiles
    lda #$80
    sta $2115
    stz $2116
    lda #$38
    sta $2117
    jsr upload_splash_map
    stz $2121
    jsr upload_splash_palette
    lda #$01
    sta $212c
    cli
    rts

upload_splash_tiles:
    .as
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    lda #<splash_tiles_addr
    sta $4302
    lda #>splash_tiles_addr
    sta $4303
    lda #splash_asset_bank
    sta $4304
    rep #$20
    .al
    lda #splash_tiles_size
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    rts

upload_splash_map:
    .as
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    lda #<splash_map_addr
    sta $4302
    lda #>splash_map_addr
    sta $4303
    lda #splash_asset_bank
    sta $4304
    rep #$20
    .al
    lda #splash_map_size
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    rts

upload_splash_palette:
    .as
    stz $4300
    lda #$22
    sta $4301
    lda #<splash_palette_addr
    sta $4302
    lda #>splash_palette_addr
    sta $4303
    lda #splash_asset_bank
    sta $4304
    rep #$20
    .al
    lda #splash_palette_size
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    rts

upload_portal_shape_map:
    .as
    lda #$80
    sta $2115
    stz $2116
    lda #$24
    sta $2117
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    rep #$20
    .al
    lda PORTAL_SHAPE_INDEX
    and #$00ff
    sec
    sbc #$0001
    asl
    asl
    asl
    asl
    asl
    asl
    asl
    asl
    asl
    asl
    asl
    clc
    adc #portal_shape_maps_addr
    sta $4302
    sep #$20
    .as
    lda #splash_asset_bank
    sta $4304
    rep #$20
    .al
    lda #portal_shape_map_size
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    rts

init_info_video:
    .as
    sei
    lda #$80
    sta $2100
    lda #$03
    sta $2105
    lda #$70
    sta $2107
    stz $210b
    stz $210d
    stz $210d
    stz $210e
    stz $210e
    stz $212c
    stz $212d
    lda #$80
    sta $2115
    stz $2116
    stz $2117
    jsr upload_info_tiles
    lda #$80
    sta $2115
    stz $2116
    lda #$70
    sta $2117
    jsr upload_info_map
    stz $2121
    jsr upload_info_palette
    lda #$01
    sta $212c
    lda #$0f
    sta $2100
    cli
    rts

upload_info_tiles:
    .as
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    lda #<info_tiles_addr
    sta $4302
    lda #>info_tiles_addr
    sta $4303
    lda #splash_asset_bank
    sta $4304
    rep #$20
    .al
    lda #info_tiles_size
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    rts

upload_info_map:
    .as
    lda #$01
    sta $4300
    lda #$18
    sta $4301
    lda #<info_map_addr
    sta $4302
    lda #>info_map_addr
    sta $4303
    lda #splash_asset_bank
    sta $4304
    rep #$20
    .al
    lda #info_map_size
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    rts

upload_info_palette:
    .as
    stz $4300
    lda #$22
    sta $4301
    lda #<info_palette_addr
    sta $4302
    lda #>info_palette_addr
    sta $4303
    lda #splash_asset_bank
    sta $4304
    rep #$20
    .al
    lda #info_palette_size
    sta $4305
    sep #$20
    .as
    lda #$01
    sta $420b
    rts

show_controller_info:
    .as
    jsr init_info_video
    lda #$00
    sta INFO_FRAME_TICK
    sta INFO_REVEAL_INDEX
info_screen_loop:
    jsr wait_controller
    rep #$20
    .al
    lda PAD_CURRENT
    eor PAD_PREVIOUS
    and PAD_CURRENT
    sta PAD_PRESSED
    lda PAD_CURRENT
    sta PAD_PREVIOUS
    lda PAD_PRESSED
    and #$8000
    bne info_screen_exit
    jsr is_info_combo_pressed
    bcs info_screen_exit
    sep #$20
    .as
    lda INFO_FRAME_TICK
    ina
    cmp #$06
    bcc info_screen_tick_wait
    lda #$00
    sta INFO_FRAME_TICK
    lda INFO_REVEAL_INDEX
    cmp #info_reveal_count
    bcs info_screen_loop
    ina
    sta INFO_REVEAL_INDEX
    sta $2121
    lda #$ff
    sta $2122
    lda #$7f
    sta $2122
    bra info_screen_loop
info_screen_tick_wait:
    sta INFO_FRAME_TICK
    bra info_screen_loop
info_screen_exit:
    sep #$20
    .as
    lda #$80
    sta $2100
    rts

restore_ui_after_info:
    .as
    jsr init_video
    lda INFO_RETURN_STATE
    cmp #$01
    beq restore_info_playing
    jsr draw_menu
    bra restore_info_fade
restore_info_playing:
    jsr draw_playing
restore_info_fade:
    jsr fade_in_portal
    rts

init_video:
    .as
    sei
    lda #$80
    sta $2100
    ; Mode 5: BG2 is the hi-res text layer; BG1 remains available for art.
    lda #$05
    sta $2105
    lda #$20
    sta $2108
    lda #$24
    sta $2107
    lda #$03
    sta $210b
    stz $210d
    stz $210d
    stz $210e
    stz $210e
    stz $210f
    stz $210f
    stz $2110
    stz $2110
    lda #$80
    sta $2115
    stz $2121
    stz $2122
    stz $2122
    lda #$ff
    sta $2122
    lda #$7f
    sta $2122

    jsr clear_screen
    lda #$00
    sta PORTAL_FRAME
    sta PORTAL_TICK
    sta PORTAL_SCROLL_TICK
    sta PORTAL_SCROLL_X
    sta PORTAL_SCROLL_Y
    sta PORTAL_PATTERN
    sta PORTAL_SHAPE_INDEX
    sta PORTAL_FADE_STEP
    lda #$03
    sta PORTAL_DIRECTION
    lda #$a7
    sta PORTAL_RANDOM
    lda #$01
    sta PORTAL_FADE_ACTIVE
    jsr upload_portal_tiles
    jsr upload_portal_map
    jsr upload_portal_palette
    lda #$02
    sta $212c
    lda #$03
    sta $212d
    cli
    rts

clear_screen:
    .as
    lda #$80
    sta $2115
    stz $2116
    lda #$20
    sta $2117
    rep #$20
    .al
    lda #$0000
    sta TEXT_TILE_ALLOC
    sta TEXT_LAYOUT_FULL
    lda #$0800
    sta TEXT_TILE_ADDR
    ldx #$0400
    sep #$20
    .as
clear_screen_loop:
    stz $2118
    stz $2119
    dex
    bne clear_screen_loop
    rts

upload_portal_tiles:
    .as
    lda #$80
    sta $2115
    stz $2116
    lda #$30
    sta $2117
    rep #$10
    .xl
    ldx #$0000
upload_portal_tiles_loop:
    lda portal_tiles,x
    sta $2118
    inx
    lda portal_tiles,x
    sta $2119
    inx
    cpx #portal_tiles_end-portal_tiles
    bne upload_portal_tiles_loop
    sep #$20
    .as
    rts

ramp_dsp_master_volume:
    .as
    lda SPC_DSP+$0c
    sta DSP_RAMP_LEFT_TARGET
    and #$80
    beq ramp_left_step_positive
    lda DSP_RAMP_LEFT_TARGET
    eor #$ff
    ina
    bra ramp_left_step_magnitude
ramp_left_step_positive:
    lda DSP_RAMP_LEFT_TARGET
ramp_left_step_magnitude:
    lsr
    lsr
    lsr
    sta DSP_RAMP_LEFT_STEP
    lda DSP_RAMP_LEFT_TARGET
    bpl ramp_left_step_ready
    lda DSP_RAMP_LEFT_STEP
    eor #$ff
    ina
    sta DSP_RAMP_LEFT_STEP
ramp_left_step_ready:
    lda SPC_DSP+$1c
    sta DSP_RAMP_RIGHT_TARGET
    and #$80
    beq ramp_right_step_positive
    lda DSP_RAMP_RIGHT_TARGET
    eor #$ff
    ina
    bra ramp_right_step_magnitude
ramp_right_step_positive:
    lda DSP_RAMP_RIGHT_TARGET
ramp_right_step_magnitude:
    lsr
    lsr
    lsr
    sta DSP_RAMP_RIGHT_STEP
    lda DSP_RAMP_RIGHT_TARGET
    bpl ramp_right_step_ready
    lda DSP_RAMP_RIGHT_STEP
    eor #$ff
    ina
    sta DSP_RAMP_RIGHT_STEP
ramp_right_step_ready:
    lda #$00
    sta DSP_RAMP_LEFT_VALUE
    sta DSP_RAMP_RIGHT_VALUE
    lda #$01
    sta DSP_RAMP_COUNT
ramp_dsp_volume_loop:
    lda DSP_RAMP_COUNT
    cmp #$08
    beq ramp_dsp_volume_last
    lda DSP_RAMP_LEFT_VALUE
    clc
    adc DSP_RAMP_LEFT_STEP
    sta DSP_RAMP_LEFT_VALUE
    lda DSP_RAMP_RIGHT_VALUE
    clc
    adc DSP_RAMP_RIGHT_STEP
    sta DSP_RAMP_RIGHT_VALUE
    bra ramp_dsp_volume_write
ramp_dsp_volume_last:
    lda DSP_RAMP_LEFT_TARGET
    sta DSP_RAMP_LEFT_VALUE
    lda DSP_RAMP_RIGHT_TARGET
    sta DSP_RAMP_RIGHT_VALUE
ramp_dsp_volume_write:
    lda #$0c
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f2c4
    jsr exec_instr
    lda DSP_RAMP_LEFT_VALUE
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
    lda DSP_RAMP_RIGHT_VALUE
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f3c4
    jsr exec_instr
    jsr wait_vblank
    lda DSP_RAMP_COUNT
    ina
    sta DSP_RAMP_COUNT
    cmp #$09
    beq ramp_dsp_volume_done
    jmp ramp_dsp_volume_loop
ramp_dsp_volume_done:
    rts

upload_portal_map:
    .as
    lda #$80
    sta $2115
    stz $2116
    lda #$24
    sta $2117
    rep #$10
    .xl
    ldx #$0000
upload_portal_map_loop:
    lda portal_map,x
    sta $2118
    inx
    lda portal_map,x
    sta $2119
    inx
    cpx #portal_map_end-portal_map
    bne upload_portal_map_loop
    sep #$20
    .as
    rts

upload_portal_palette:
    .as
    lda PORTAL_FADE_ACTIVE
    beq upload_portal_palette_animated
    jmp upload_portal_fade_palette
upload_portal_palette_animated:
    rep #$30
    .al
    .xl
    lda PORTAL_PATTERN
    and #$00ff
    asl
    asl
    xba
    sta PORTAL_COLOR_TEMP
    lda PORTAL_FRAME
    and #$00ff
    asl
    asl
    asl
    asl
    asl
    ora PORTAL_COLOR_TEMP
    tax
    sep #$20
    .as
    lda #$10
    sta $2121
    ldy #$0010
upload_portal_palette_loop:
    rep #$20
    .al
    lda portal_palette,x
    sta PORTAL_COLOR_TEMP
    sep #$20
    .as
    lda PORTAL_COLOR_TEMP
    sta $2122
    lda PORTAL_COLOR_TEMP+1
    sta $2122
    rep #$20
    .al
    inx
    inx
    dey
    bne upload_portal_palette_loop
    sep #$20
    .as
    rts

upload_portal_fade_palette:
    .as
    rep #$30
    .al
    .xl
    lda PORTAL_FADE_STEP
    and #$00ff
    asl
    asl
    asl
    asl
    asl
    tax
    sep #$20
    .as
    lda #$10
    sta $2121
    ldy #$0010
upload_portal_fade_palette_loop:
    rep #$20
    .al
    lda portal_fade_palette,x
    sta PORTAL_COLOR_TEMP
    sep #$20
    .as
    lda PORTAL_COLOR_TEMP
    sta $2122
    lda PORTAL_COLOR_TEMP+1
    sta $2122
    rep #$20
    .al
    inx
    inx
    dey
    bne upload_portal_fade_palette_loop
    sep #$20
    .as
    rts

animate_portal:
    .as
    sep #$20
    .as
    lda PORTAL_TICK
    ina
    cmp #PORTAL_PALETTE_SPEED_DIVISOR
    bcc portal_palette_tick_wait
    lda #$00
    sta PORTAL_TICK
    lda PORTAL_FRAME
    ina
    and #$1f
    sta PORTAL_FRAME
    bra portal_scroll_tick_start
portal_palette_tick_wait:
    sta PORTAL_TICK
portal_scroll_tick_start:
    lda PORTAL_SCROLL_TICK
    ina
    cmp #PORTAL_SCROLL_SPEED_DIVISOR
    bcc portal_scroll_tick_wait
    lda #$00
    sta PORTAL_SCROLL_TICK
    lda PORTAL_DIRECTION
    and #$01
    beq portal_scroll_x_reverse
    lda PORTAL_SCROLL_X
    ina
    and #$1f
    bra portal_scroll_x_store
portal_scroll_x_reverse:
    lda PORTAL_SCROLL_X
    dea
    and #$1f
portal_scroll_x_store:
    sta PORTAL_SCROLL_X
    sta $210d
    stz $210d
    lda PORTAL_SCROLL_X
    and #$01
    bne portal_scroll_y_write
    lda PORTAL_DIRECTION
    and #$02
    beq portal_scroll_y_reverse
    lda PORTAL_SCROLL_Y
    ina
    and #$1f
    bra portal_scroll_y_store
portal_scroll_y_reverse:
    lda PORTAL_SCROLL_Y
    dea
    and #$1f
portal_scroll_y_store:
    sta PORTAL_SCROLL_Y
portal_scroll_y_write:
    lda PORTAL_SCROLL_Y
    sta $210e
    stz $210e
    jmp upload_portal_palette
portal_scroll_tick_wait:
    sta PORTAL_SCROLL_TICK
    jmp upload_portal_palette

fade_in_portal:
    .as
    lda #$01
    sta PORTAL_FADE_ACTIVE
    lda #$00
    sta PORTAL_FADE_STEP
    sta PORTAL_FRAME
    sta PORTAL_TICK
    sta PORTAL_SCROLL_TICK
    sta PORTAL_SCROLL_X
    sta PORTAL_SCROLL_Y
    jsr upload_portal_fade_palette
    lda #$03
    sta $212c
fade_in_portal_loop:
    jsr wait_vblank
    lda PORTAL_FADE_STEP
    ina
    sta PORTAL_FADE_STEP
    jsr animate_portal
    lda PORTAL_FADE_STEP
    cmp #$08
    bne fade_in_portal_loop
    lda #$00
    sta PORTAL_FADE_ACTIVE
    rts

draw_splash:
    .as
    lda #$01
    sta $4200
    lda #$0f
    sta $2100
    ldx #$00b4
splash_hold:
    jsr wait_splash_frame
    bcs splash_finish
    dex
    bne splash_hold
splash_finish:
    lda #$80
    sta $2100
    rep #$20
    .al
    lda PAD_CURRENT
    sta PAD_PREVIOUS
    sep #$20
    .as
    rts

wait_splash_frame:
    .as
    jsr wait_controller
    rep #$20
    .al
    lda PAD_CURRENT
    beq splash_frame_no_input
    sep #$20
    .as
    sec
    rts
splash_frame_no_input:
    sep #$20
    .as
    clc
    rts

wait_controller:
    .as
wait_not_vblank:
    lda $4212
    and #$80
    bne wait_not_vblank
wait_in_vblank:
    lda $4212
    and #$80
    beq wait_in_vblank
wait_auto_joypad:
    lda $4212
    and #$01
    bne wait_auto_joypad
    rep #$20
    .al
    lda $4218
    sta PAD_CURRENT
    rts

draw_menu:
    .as
    lda #$80
    sta $2100
    lda #$00
    sta UI_SCREEN
    jsr clear_screen
    jsr reserve_cursor_tiles
    lda #<label_title
    sta $00
    lda #>label_title
    sta $01
    stz $02
    lda #$01
    sta UI_ROW
    lda #TEXT_TITLE_COLUMN
    sta UI_COL
    jsr draw_text

    lda #<label_tracks
    sta $00
    lda #>label_tracks
    sta $01
    stz $02
    lda #$03
    sta UI_ROW
    lda #$00
    sta UI_COL
    jsr draw_text

    lda #<label_controls
    sta $00
    lda #>label_controls
    sta $01
    stz $02
    lda #$18
    sta UI_ROW
    lda #$18
    sta UI_COL
    jsr draw_text

    lda #<label_play_control
    sta $00
    lda #>label_play_control
    sta $01
    stz $02
    lda #$19
    sta UI_ROW
    lda #$17
    sta UI_COL
    jsr draw_text
    lda PLAYBACK_ACTIVE
    beq draw_menu_tracks
    lda #<label_return_to_player
    sta $00
    lda #>label_return_to_player
    sta $01
    stz $02
    lda #$1a
    sta UI_ROW
    lda #$15
    sta UI_COL
    jsr draw_text

draw_menu_tracks:
    jsr draw_track_list
    lda UI_SELECTED
    sta UI_PREVIOUS_SELECTED
    jsr draw_portal_control_prompt
    lda #$0f
    sta $2100
    rts

draw_portal_control_prompt:
    .as
    lda #<label_portal_controls
    sta $00
    lda #>label_portal_controls
    sta $01
    stz $02
    lda #$1b
    sta UI_ROW
    lda #$13
    sta UI_COL
    jsr draw_text
    rts

reserve_cursor_tiles:
    .as
    lda #$00
    sta UI_ROW
    sta UI_COL
    lda #$3e
    sta TEXT_CHAR_LEFT
    lda #$20
    sta TEXT_CHAR_RIGHT
    jsr draw_text_pair
    lda #$00
    sta UI_COL
    lda #$20
    sta TEXT_CHAR_LEFT
    sta TEXT_CHAR_RIGHT
    jsr draw_text_pair
    rts

get_visible_page_start:
    .as
    lda UI_SELECTED
    cmp #MENU_TRACK_ROWS
    bcc visible_page_start_zero
    cmp #MENU_TRACK_ROWS*2
    bcc visible_page_start_one
    lda #MENU_TRACK_ROWS*2
    rts
visible_page_start_one:
    lda #MENU_TRACK_ROWS
    rts
visible_page_start_zero:
    lda #$00
    rts

draw_track_list:
    .as
    jsr get_visible_page_start
    sta UI_VISIBLE
    ldx #$0000
draw_track_row:
    txa
    clc
    adc #MENU_TRACK_ROW_START
    sta UI_ROW
    lda #$01
    sta UI_COL

    lda UI_VISIBLE
    clc
    txa
    adc UI_VISIBLE
    cmp #track_count
    bcs draw_empty_track
    sta TRACK_INDEX

    rep #$20
    .al
    lda TRACK_INDEX
    and #$00ff
    sta $04
    asl
    asl
    asl
    sta $06
    asl
    asl
    clc
    adc $06
    sta $06
    lda $04
    asl
    clc
    adc $04
    asl
    sec
    sbc $04
    clc
    adc $06
    sta $06
    lda #track_titles
    sta $00
    sep #$20
    .as
    stz $02
    ldy $06
    jsr draw_text_from_y
    bra draw_track_cursor

draw_empty_track:
    lda #<blank_line
    sta $00
    lda #>blank_line
    sta $01
    stz $02
    jsr draw_text

draw_track_cursor:
    lda UI_VISIBLE
    clc
    txa
    adc UI_VISIBLE
    cmp UI_SELECTED
    bne cursor_blank
    rep #$20
    .al
    lda #CURSOR_TILE_ID
    sta TEXT_TILE_ID
    sep #$20
    .as
    bra cursor_tile_ready
cursor_blank:
    rep #$20
    .al
    lda #BLANK_CURSOR_TILE_ID
    sta TEXT_TILE_ID
    sep #$20
    .as
cursor_tile_ready:
    lda #$00
    sta UI_COL
    jsr write_tilemap_entry
    inx
    cpx #MENU_TRACK_ROWS
    beq track_list_done
    jmp draw_track_row
track_list_done:
    rts

update_menu_cursor:
    .as
    rep #$20
    .al
    lda #BLANK_CURSOR_TILE_ID
    sta TEXT_TILE_ID
    sep #$20
    .as
    lda UI_PREVIOUS_SELECTED
    sec
    sbc UI_VISIBLE
    clc
    adc #MENU_TRACK_ROW_START
    sta UI_ROW
    lda #$00
    sta UI_COL
    jsr write_tilemap_entry

    rep #$20
    .al
    lda #CURSOR_TILE_ID
    sta TEXT_TILE_ID
    sep #$20
    .as
    lda UI_SELECTED
    sec
    sbc UI_VISIBLE
    clc
    adc #MENU_TRACK_ROW_START
    sta UI_ROW
    lda #$00
    sta UI_COL
    jsr write_tilemap_entry
    rts

write_tilemap_entry:
    .as
    jsr set_tilemap_address
    rep #$20
    .al
    lda TEXT_TILE_ID
    ora #$2000
    sta $04
    sep #$20
    .as
    lda $04
    sta $2118
    lda $05
    sta $2119
    rts

set_tilemap_address:
    rep #$20
    .al
    lda UI_ROW
    and #$00ff
    asl
    asl
    asl
    asl
    asl
    sta $04
    lda UI_COL
    and #$00ff
    clc
    adc $04
    clc
    adc #$2000
    sta $2116
    sep #$20
    .as
    rts

draw_text:
    .as
    rep #$10
    .xl
    ldy #$0000
    bra draw_text_parser

draw_text_from_y:
    .as
    rep #$10
    .xl
draw_text_parser:
    lda UI_COL
    sta TEXT_START_COL
    lda #$00
    sta TEXT_PENDING
draw_text_parser_next:
    lda UI_ROW
    cmp #TEXT_MAP_ROWS
    bcs draw_text_done
    lda UI_COL
    cmp #TEXT_MAP_COLUMNS
    bcs draw_text_done
    lda TEXT_LAYOUT_FULL
    bne draw_text_done
    lda [$00],y
    beq draw_text_done
    iny
    cmp #$0d
    beq draw_text_parser_next
    cmp #$0a
    beq draw_text_parser_newline
    cmp #$20
    bcc draw_text_parser_space
    cmp #$80
    bcs draw_text_parser_space
    bra draw_text_parser_character
draw_text_parser_space:
    lda #$20
draw_text_parser_character:
    sta TEXT_CHAR_RIGHT
    lda TEXT_PENDING
    beq draw_text_parser_first_character
    lda TEXT_CHAR_LEFT
    jsr draw_text_pair
    lda #$00
    sta TEXT_PENDING
    bra draw_text_parser_next
draw_text_parser_first_character:
    lda TEXT_CHAR_RIGHT
    sta TEXT_CHAR_LEFT
    lda #$01
    sta TEXT_PENDING
    bra draw_text_parser_next
draw_text_parser_newline:
    lda TEXT_PENDING
    beq draw_text_parser_next_line
    lda #$20
    sta TEXT_CHAR_RIGHT
    lda TEXT_CHAR_LEFT
    jsr draw_text_pair
    lda #$00
    sta TEXT_PENDING
draw_text_parser_next_line:
    lda UI_ROW
    ina
    sta UI_ROW
    lda TEXT_START_COL
    sta UI_COL
    jmp draw_text_parser_next
draw_text_done:
    lda TEXT_PENDING
    beq draw_text_parser_return
    lda #$20
    sta TEXT_CHAR_RIGHT
    lda TEXT_CHAR_LEFT
    jsr draw_text_pair
    lda #$00
    sta TEXT_PENDING
draw_text_parser_return:
    rts

draw_text_pair:
    rep #$10
    .xl
    sep #$20
    .as
    rep #$20
    .al
    lda TEXT_TILE_ALLOC
    cmp #TEXT_PAIR_CAPACITY
    bcc draw_text_pair_has_capacity
    sep #$20
    .as
    lda #$01
    sta TEXT_LAYOUT_FULL
    rts
draw_text_pair_has_capacity:
    sep #$20
    .as
    phx
    phy
    lda #$80
    sta $2115
    rep #$20
    .al
    lda TEXT_TILE_ADDR
    sta $2116
    lda TEXT_CHAR_LEFT
    and #$00ff
    sec
    sbc #$0020
    asl
    asl
    asl
    asl
    tax
    sep #$20
    .as
    ldy #$0008
draw_text_pair_left:
    lda font_data,x
    sta $2118
    inx
    lda font_data,x
    sta $2119
    inx
    dey
    bne draw_text_pair_left

    rep #$20
    .al
    lda TEXT_CHAR_RIGHT
    and #$00ff
    sec
    sbc #$0020
    asl
    asl
    asl
    asl
    tax
    sep #$20
    .as
    ldy #$0008
draw_text_pair_right:
    lda font_data,x
    sta $2118
    inx
    lda font_data,x
    sta $2119
    inx
    dey
    bne draw_text_pair_right
    ply

    rep #$20
    .al
    lda TEXT_TILE_ALLOC
    asl
    clc
    adc #$0100
    sta TEXT_TILE_ID
    lda TEXT_TILE_ALLOC
    ina
    sta TEXT_TILE_ALLOC
    lda TEXT_TILE_ADDR
    clc
    adc #$0010
    sta TEXT_TILE_ADDR
    sep #$20
    .as
    jsr write_tilemap_entry
    lda UI_COL
    ina
    sta UI_COL
    plx
    rts

draw_playing:
    .as
    lda #$80
    sta $2100
    lda #$01
    sta UI_SCREEN
    jsr clear_screen
    lda #<label_now_playing
    sta $00
    lda #>label_now_playing
    sta $01
    stz $02
    lda #$01
    sta UI_ROW
    lda #$0a
    sta UI_COL
    jsr draw_text

    lda #<label_title_field
    sta $00
    lda #>label_title_field
    sta $01
    stz $02
    lda #$04
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text
    lda #<label_game_field
    sta $00
    lda #>label_game_field
    sta $01
    stz $02
    lda #$07
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text
    lda #<label_artist_field
    sta $00
    lda #>label_artist_field
    sta $01
    stz $02
    lda #$0a
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text

    rep #$20
    .al
    lda PLAYING_INDEX
    and #$00ff
    sta $04
    asl
    asl
    asl
    sta $06
    asl
    asl
    clc
    adc $06
    sta $06
    lda $04
    asl
    clc
    adc $04
    asl
    sec
    sbc $04
    clc
    adc $06
    sta $06
    sep #$20
    .as
    rep #$20
    .al
    lda #track_titles
    clc
    adc $06
    sta $00
    sep #$20
    .as
    stz $02
    lda #$05
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text

    rep #$20
    .al
    lda #track_games
    clc
    adc $06
    sta $00
    sep #$20
    .as
    stz $02
    lda #$08
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text

    rep #$20
    .al
    lda #track_artists
    clc
    adc $06
    sta $00
    sep #$20
    .as
    stz $02
    lda #$0b
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text

    lda #<label_browser_prompt
    sta $00
    lda #>label_browser_prompt
    sta $01
    stz $02
    lda #$16
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text
    lda PLAYING_HOOK_SUPPORTED
    beq draw_pause_not_supported
    lda #<label_start_pause
    sta $00
    lda #>label_start_pause
    sta $01
    bra draw_pause_label_ready
draw_pause_not_supported:
    lda #<label_pause_unavailable
    sta $00
    lda #>label_pause_unavailable
    sta $01
draw_pause_label_ready:
    stz $02
    lda #$17
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text
    lda #<label_volume_unavailable
    sta $00
    lda #>label_volume_unavailable
    sta $01
    stz $02
    lda #$1a
    sta UI_ROW
    lda #$01
    sta UI_COL
    jsr draw_text
    lda PLAYBACK_PAUSED
    beq draw_playing_state
    lda #<label_paused_state
    sta $00
    lda #>label_paused_state
    sta $01
    bra draw_playback_state_ready
draw_playing_state:
    lda #<label_playing_state
    sta $00
    lda #>label_playing_state
    sta $01
draw_playback_state_ready:
    stz $02
    lda #$1a
    sta UI_ROW
    lda #$17
    sta UI_COL
    jsr draw_text
    jsr draw_portal_control_prompt
    lda #$0f
    sta $2100
    rts

draw_track_switch_unavailable:
    .as
    lda #$80
    sta $2100
    jsr clear_screen
    lda #<label_track_switch_unavailable
    sta $00
    lda #>label_track_switch_unavailable
    sta $01
    stz $02
    lda #$16
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text
    lda #$0f
    sta $2100
    rts

draw_pause_unavailable:
    .as
    lda #$80
    sta $2100
    jsr clear_screen
    lda #<label_pause_unavailable
    sta $00
    lda #>label_pause_unavailable
    sta $01
    stz $02
    lda #$17
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text
    lda #$0f
    sta $2100
    rts

draw_apu_timeout:
    .as
    lda #$80
    sta $2100
    jsr clear_screen
    lda APU_TIMEOUT_CODE
    cmp #$01
    beq draw_apu_command_timeout
    cmp #$02
    beq draw_apu_response_timeout
    cmp #$03
    beq draw_ipl_ready_timeout
    cmp #$04
    beq draw_ipl_ack_timeout
    lda #<label_apu_timeout
    sta $00
    lda #>label_apu_timeout
    sta $01
    bra draw_apu_timeout_message_ready
draw_apu_command_timeout:
    lda #<label_apu_command_timeout
    sta $00
    lda #>label_apu_command_timeout
    sta $01
    bra draw_apu_timeout_message_ready
draw_apu_response_timeout:
    lda #<label_apu_response_timeout
    sta $00
    lda #>label_apu_response_timeout
    sta $01
    bra draw_apu_timeout_message_ready
draw_ipl_ready_timeout:
    lda #<label_ipl_ready_timeout
    sta $00
    lda #>label_ipl_ready_timeout
    sta $01
    bra draw_apu_timeout_message_ready
draw_ipl_ack_timeout:
    lda #<label_ipl_ack_timeout
    sta $00
    lda #>label_ipl_ack_timeout
    sta $01
draw_apu_timeout_message_ready:
    stz $02
    lda #$14
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text
    jsr draw_apu_debug
    lda #$0f
    sta $2100
    rts

draw_apu_debug:
    rep #$10
    .xl
    sep #$20
    .as
    lda #$50
    sta APU_DEBUG_TEXT
    lda #$30
    sta APU_DEBUG_TEXT+1
    lda #$3a
    sta APU_DEBUG_TEXT+2
    lda #$30
    sta APU_DEBUG_TEXT+3
    sta APU_DEBUG_TEXT+4
    lda #$20
    sta APU_DEBUG_TEXT+5
    lda #$50
    sta APU_DEBUG_TEXT+6
    lda #$31
    sta APU_DEBUG_TEXT+7
    lda #$3a
    sta APU_DEBUG_TEXT+8
    lda #$30
    sta APU_DEBUG_TEXT+9
    sta APU_DEBUG_TEXT+10
    lda #$20
    sta APU_DEBUG_TEXT+11
    lda #$43
    sta APU_DEBUG_TEXT+12
    lda #$4d
    sta APU_DEBUG_TEXT+13
    lda #$44
    sta APU_DEBUG_TEXT+14
    lda #$3a
    sta APU_DEBUG_TEXT+15
    lda #$30
    sta APU_DEBUG_TEXT+16
    sta APU_DEBUG_TEXT+17
    lda #$00
    sta APU_DEBUG_TEXT+18
    lda APU_DEBUG_PORT0
    lsr
    lsr
    lsr
    lsr
    and #$0f
    jsr debug_nibble_to_ascii
    sta APU_DEBUG_TEXT+3
    lda APU_DEBUG_PORT0
    and #$0f
    jsr debug_nibble_to_ascii
    sta APU_DEBUG_TEXT+4

    lda APU_DEBUG_PORT1
    lsr
    lsr
    lsr
    lsr
    and #$0f
    jsr debug_nibble_to_ascii
    sta APU_DEBUG_TEXT+9
    lda APU_DEBUG_PORT1
    and #$0f
    jsr debug_nibble_to_ascii
    sta APU_DEBUG_TEXT+10

    lda APU_COMMAND
    lsr
    lsr
    lsr
    lsr
    and #$0f
    jsr debug_nibble_to_ascii
    sta APU_DEBUG_TEXT+16
    lda APU_COMMAND
    and #$0f
    jsr debug_nibble_to_ascii
    sta APU_DEBUG_TEXT+17

    lda #<APU_DEBUG_TEXT
    sta $00
    lda #>APU_DEBUG_TEXT
    sta $01
    lda #$7f
    sta $02
    lda #$15
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text
    rts

debug_nibble_to_ascii:
    cmp #$0a
    bcc debug_nibble_numeric
    clc
    adc #$37
    rts
debug_nibble_numeric:
    clc
    adc #$30
    rts

draw_loading:
    .as
    lda #$80
    sta $2100
    lda #<label_loading
    sta $00
    lda #>label_loading
    sta $01
    stz $02
    lda #$14
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text
    lda #$0f
    sta $2100
    rts

draw_uploading:
    .as
    lda #$80
    sta $2100
    lda #<label_uploading
    sta $00
    lda #>label_uploading
    sta $01
    stz $02
    lda #$14
    sta UI_ROW
    lda #$04
    sta UI_COL
    jsr draw_text
    lda #$0f
    sta $2100
    rts

copy_selected_track:
    rep #$30
    .al
    .xl
    lda UI_SELECTED
    and #$00ff
    tax
    sep #$20
    .as
    lda track_banks,x
    sta $02
    stz $00
    stz $01
    stz $2181
    lda #$20
    sta $2182
    stz $2183
    ldy #$0000
copy_track_page:
    lda [$00],y
    sta $2180
    iny
    bne copy_track_page
    inc $02
    rep #$10
    .xl
    ldy #$0000
    ldx #$0210
copy_track_tail:
    lda [$00],y
    sta $2180
    iny
    dex
    bne copy_track_tail
    rts

patch_track_hooks:
    rep #$30
    .al
    .xl
    lda UI_SELECTED
    and #$00ff
    tax
    sep #$20
    .as
    lda track_control_hooks,x
    sta CURRENT_HOOK_SUPPORTED
    bne patch_track_hooks_supported
    rts

patch_track_hooks_supported:
    lda #<APU_CONTROL_DISPATCH
    sta APU_RAM+APU_DISPATCH_84
    sta APU_RAM+APU_DISPATCH_85
    lda #>APU_CONTROL_DISPATCH
    sta APU_RAM+APU_DISPATCH_84+1
    sta APU_RAM+APU_DISPATCH_85+1

    rep #$10
    .xl
    ldx #$0000
patch_dispatch_hook_loop:
    sep #$20
    .as
    lda dispatch_hook_code,x
    sta APU_RAM+$fa00,x
    rep #$10
    .xl
    inx
    cpx #dispatch_hook_code_end-dispatch_hook_code
    bne patch_dispatch_hook_loop

    ldx #$0000
patch_pause_hook_loop:
    sep #$20
    .as
    lda pause_hook_code,x
    sta APU_RAM+$fa20,x
    rep #$10
    .xl
    inx
    cpx #pause_hook_code_end-pause_hook_code
    bne patch_pause_hook_loop

    ldx #$0000
patch_reset_hook_loop:
    sep #$20
    .as
    lda reset_hook_code,x
    sta APU_RAM+$fae8,x
    rep #$10
    .xl
    inx
    cpx #reset_hook_code_end-reset_hook_code
    bne patch_reset_hook_loop

    ldx #$0000
patch_reset_payload_loop:
    sep #$20
    .as
    lda reset_payload_code,x
    sta APU_RAM+$fac2,x
    rep #$10
    .xl
    inx
    cpx #reset_payload_code_end-reset_payload_code
    bne patch_reset_payload_loop

    sep #$20
    .as
    lda #$00
    sta APU_RAM+$faf6
    sta APU_RAM+$faf7
    sta APU_RAM+$faf8
    sta APU_RAM+$faf9
    sta APU_RAM+$fafa
    sta APU_RAM+$fafb
    lda APU_RAM+$f1
    and #$07
    sta APU_RAM+$fafc
patch_track_hooks_done:
    .as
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
upload_dsp_regs_done:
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
    cpy #44
    bne upload_transfer

    ldx #$023f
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

outer_transfer_loop:
    ldy #$003f
inner_transfer_loop:
    lda APU_RAM,x
    sta APUIO0
    lda APU_RAM+$40,x
    sta APUIO1
    lda APU_RAM+$80,x
    sta APUIO2
    lda APU_RAM+$c0,x
    sta APUIO3
    tya
wait_transfer_byte:
    cmp APUIO3
    bne wait_transfer_byte
    dex
    dey
    bpl inner_transfer_loop

    rep #$21
    .al
    txa
    adc #$0140
    tax
    sep #$20
    .as
    cpx #$003f
    bne outer_transfer_loop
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

    lda SPC_DSP+$6c
    xba
    lda #$e8
    tax
    jsr exec_instr
    ldx #$f3c4
    jsr exec_instr

    lda #$10
wait_dsp_ramp:
    pha
    jsr wait_vblank
    pla
    dea
    bne wait_dsp_ramp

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

    jsr ramp_dsp_master_volume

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
    lda APUIO1
    sta APU_DEBUG_PORT1
    lda APUIO0
    sta APU_DEBUG_PORT0
    cmp #$aa
    bne wait_ipl_retry
    lda APU_DEBUG_PORT1
    cmp #$bb
    beq wait_ipl_start
wait_ipl_retry:
    jsr wait_vblank
    dex
    bne wait_ipl_ready
    lda #$00
    sta APU_TRANSFER_SUCCESS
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
    sta APU_DEBUG_PORT0
    lda APUIO1
    sta APU_DEBUG_PORT1
    lda APU_DEBUG_PORT0
    cmp #$cc
    beq wait_ipl_ready_complete
    jsr wait_vblank
    dex
    bne wait_ipl_start_ack
    lda #$00
    sta APU_TRANSFER_SUCCESS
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

; SPC700 loader at SPC RAM $0002. This restores the saved PC/PSW using RTI.
spc_loader:
    .byte $f8,$21,$bd,$cd,$22,$bf,$2d,$bf,$2d,$bf,$2d
    .byte $e8,$60,$d4,$6c,$8d,$00,$bf,$cb,$f2,$c4,$f3
    .byte $fc,$10,$f8,$8f,$6c,$f2,$5f,$c0,$ff

; SPC700 burst receiver at SPC RAM $0002.
spc_transfer:
    .byte $cd,$fe,$8d,$3f,$e4,$f4,$d6,$00,$02,$e4,$f5
    .byte $d6,$40,$02,$e4,$f6,$d6,$80,$02,$e4,$f7,$cb
    .byte $f7,$d6,$c0,$02,$00,$dc,$10,$e6,$ab,$0a,$ab
    .byte $0f,$ab,$14,$ab,$1b,$1d,$d0,$d9,$5f,$c0,$ff

.include "../build/tracks.inc"

label_title:
    .byte $53,$4e,$45,$53,$20,$53,$50,$43,$20,$50,$4c,$41,$59,$45,$52,$00
label_tracks:
    .byte $54,$52,$41,$43,$4b,$20,$4c,$49,$53,$54,$00
label_controls:
    .byte $55,$50,$2f,$44,$4f,$57,$4e,$3a,$20,$53,$45,$4c,$45,$43,$54,$00
label_play_control:
    .byte $41,$2f,$42,$3a,$20,$50,$4c,$41,$59,$20,$53,$45,$4c,$45,$43,$54,$45,$44,$00
label_portal_controls:
    .byte $44,$2d,$50,$41,$44,$20,$4c,$3a,$20,$43,$4f,$4c,$4f,$52,$53
    .byte $20,$52,$3a,$20,$53,$43,$52,$4f,$4c,$4c,$00
label_now_playing:
    .byte $4e,$4f,$57,$20,$50,$4c,$41,$59,$49,$4e,$47,$00
label_title_field:
    .byte $54,$49,$54,$4c,$45,$3a,$00
label_game_field:
    .byte $47,$41,$4d,$45,$3a,$00
label_artist_field:
    .byte $41,$52,$54,$49,$53,$54,$3a,$00
label_browser_prompt:
    .byte $53,$45,$4c,$45,$43,$54,$3a,$20,$46,$49,$4c,$45,$20
    .byte $42,$52,$4f,$57,$53,$45,$52,$00
label_pause_unavailable:
    .byte $50,$41,$55,$53,$45,$3a,$20,$4e,$2f,$41,$00
label_start_pause:
    .byte $53,$54,$41,$52,$54,$3a,$20,$50,$41,$55,$53,$45,$00
label_volume_unavailable:
    .byte $56,$4f,$4c,$20,$4e,$2f,$41,$00
label_playing_state:
    .byte $50,$4c,$41,$59,$49,$4e,$47,$00
label_paused_state:
    .byte $50,$41,$55,$53,$45,$44,$00
label_track_switch_unavailable:
    .byte $54,$52,$41,$43,$4b,$20,$53,$57,$49,$54,$43,$48,$20
    .byte $4e,$2f,$41,$00
label_apu_timeout:
    .byte $41,$50,$55,$20,$45,$52,$52,$4f,$52,$20,$2d,$20,$52,$45
    .byte $53,$45,$54,$20,$52,$4f,$4d,$00
label_apu_command_timeout:
    .byte $41,$50,$55,$20,$43,$4d,$44,$20,$54,$49,$4d,$45,$4f,$55
    .byte $54,$00
label_apu_response_timeout:
    .byte $41,$50,$55,$20,$52,$45,$53,$50,$20,$54,$49,$4d,$45,$4f
    .byte $55,$54,$00
label_ipl_ready_timeout:
    .byte $49,$50,$4c,$20,$52,$45,$41,$44,$59,$20,$54,$49,$4d,$45
    .byte $4f,$55,$54,$00
label_ipl_ack_timeout:
    .byte $49,$50,$4c,$20,$41,$43,$4b,$20,$54,$49,$4d,$45,$4f,$55
    .byte $54,$00
label_return_to_player:
    .byte $53,$45,$4c,$45,$43,$54,$3a,$20,$50,$4c,$41,$59,$45,$52
    .byte $20,$53,$43,$52,$45,$45,$4e,$00
label_loading:
    .byte $4c,$4f,$41,$44,$49,$4e,$47,$2e,$2e,$2e,$00
label_uploading:
    .byte $55,$50,$4c,$4f,$41,$44,$49,$4e,$47,$2e,$2e,$2e,$00
dispatch_hook_code:
    .byte $e4,$b4,$68,$84,$d0,$06,$8f,$d1,$f4,$5f,$e8,$fa
    .byte $68,$85,$d0,$06,$8f,$d1,$f4,$5f,$20,$fa,$5f,$2c,$11
dispatch_hook_code_end:
pause_hook_code:
    .byte $e5,$f6,$fa,$d0,$5d
    .byte $e8,$0c,$c4,$f2,$e4,$f3,$c5,$f7,$fa
    .byte $e8,$1c,$c4,$f2,$e4,$f3,$c5,$f8,$fa
    .byte $e8,$2c,$c4,$f2,$e4,$f3,$c5,$fa,$fa
    .byte $e8,$3c,$c4,$f2,$e4,$f3,$c5,$fb,$fa
    .byte $e8,$6c,$c4,$f2,$e4,$f3,$c5,$f9,$fa,$08,$40,$c4,$f3
    .byte $e8,$0c,$c4,$f2,$e8,$00,$c4,$f3
    .byte $e8,$1c,$c4,$f2,$e8,$00,$c4,$f3
    .byte $e8,$2c,$c4,$f2,$e8,$00,$c4,$f3
    .byte $e8,$3c,$c4,$f2,$e8,$00,$c4,$f3
    .byte $8f,$00,$f1
    .byte $e8,$01,$c5,$f6,$fa,$8f,$a5,$f4,$6f
    .byte $e8,$0c,$c4,$f2,$e5,$f7,$fa,$c4,$f3
    .byte $e8,$1c,$c4,$f2,$e5,$f8,$fa,$c4,$f3
    .byte $e8,$2c,$c4,$f2,$e5,$fa,$fa,$c4,$f3
    .byte $e8,$3c,$c4,$f2,$e5,$fb,$fa,$c4,$f3
    .byte $e8,$6c,$c4,$f2,$e5,$f9,$fa,$c4,$f3
    .byte $e5,$fc,$fa,$c4,$f1
    .byte $e8,$00,$c5,$f6,$fa,$8f,$5a,$f4,$6f
pause_hook_code_end:
reset_hook_code:
    .byte $cd,$25,$f5,$c2,$fa,$d4,$80,$1d,$10,$f8,$5f,$80,$00
reset_hook_code_end:
reset_payload_code:
    .byte $e8,$aa,$8d,$00,$cd,$03,$d6,$00,$01,$fc,$d0,$fa,$ab,$88,$1d
    .byte $d0,$f5,$e8,$00,$cd,$fc,$d6,$00,$04,$fc,$d0,$fa,$ab,$97,$1d
    .byte $d0,$f5,$8f,$80,$f1,$5f,$c0,$ff
reset_payload_code_end:
cursor_mark:
    .byte $3e,$00
blank_mark:
    .byte $20,$00
blank_line:
    .byte $20,$20,$20,$20,$20,$20,$20,$20,$20,$20,$20
    .byte $20,$20,$20,$20,$20,$20,$20,$20,$20,$20,$20,$00
font_data:
    .binary "../build/font.bin"
portal_tiles:
    .binary "../build/portal_tiles.bin"
portal_tiles_end:
portal_map:
    .binary "../build/portal_map.bin"
portal_map_end:
portal_palette:
    .binary "../build/portal_palette.bin"
portal_fade_palette:
    .binary "../build/portal_fade_palette.bin"
font_data_end:

* = $00ffc0
    .byte $53,$4e,$45,$53,$20,$53,$50,$43,$20,$50,$4c,$41
    .byte $59,$4c,$49,$53,$54,$20,$20,$20,$20
    .byte $21,$00,$08,$00,$00,$00,$00
    .word $0000,$0000
    .word $0000,$0000,menu_loop,menu_loop,menu_loop,menu_loop,$0000,menu_loop
    .word $0000,$0000,menu_loop,$0000,menu_loop,menu_loop,reset,menu_loop
