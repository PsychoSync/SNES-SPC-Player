; Shared definitions for SnesCubicPlayer.

; S-CPU APU ports
APUIO0      = $2140
APUIO1      = $2141
APUIO2      = $2142
APUIO3      = $2143

; Driver hook magic written to port 0 (see tools/build_rom.py HOOK_MAGIC)
HOOK_MAGIC  = $A5

; WRAM staging. Block k (0..63) of the SPC RAM image lives at
; APU_RAM + k*1024; block 64 (DSP registers) lives at SPC_DSP.
SPC_HEADER  = $7E2000       ; 256-byte header area read by spc_load
APU_RAM     = $7E2100       ; 64 KB SPC RAM image
SPC_DSP     = $7F2100       ; 128 bytes of DSP registers
SHADOW1     = $7F4000       ; BG1 tilemap shadow, 2 KB
SHADOW2     = $7F4800       ; BG2 tilemap shadow, 2 KB

; Transplant state (low RAM, used by spc_transplant.s)
APU_COMMAND          = $0300
APU_COMMAND_SUCCESS  = $0301
APU_TIMEOUT_CODE     = $0302
APU_TRANSFER_SUCCESS = $0303
DSP_RAMP_LEFT_VALUE  = $0304
DSP_RAMP_LEFT_TARGET = $0305
DSP_RAMP_LEFT_STEP   = $0306
DSP_RAMP_RIGHT_VALUE = $0307
DSP_RAMP_RIGHT_TARGET= $0308
DSP_RAMP_RIGHT_STEP  = $0309
DSP_RAMP_COUNT       = $030A

; Player state (low RAM)
CURSOR       = $0320        ; 16-bit, selected song index
TOP          = $0322        ; 16-bit, first song shown in the list
PLAYING      = $0324        ; 16-bit, playing song index or $FFFF
N_SONGS      = $0326        ; 16-bit
PAD          = $0328        ; 16-bit, joypad state this frame
PAD_PREV     = $032A        ; 16-bit, joypad state last frame
FIRE         = $032C        ; 16-bit, d-pad directions to act on this frame
REP_CNT      = $032E        ; 8-bit, d-pad autorepeat counter
START_REQ    = $032F        ; 8-bit, set when A is pressed
LIST_DIRTY   = $0330        ; 8-bit, list must be rebuilt
VRAM_DIRTY   = $0331        ; 8-bit, shadows must be copied to VRAM
PLAY_IDX     = $0332        ; 16-bit, song requested by START
HOOK_LIVE    = $0334        ; 16-bit, 1 when the loaded driver has the hook
NEW_HOOK     = $0336        ; 16-bit, hook flag of the song being loaded
LD_ACTIVE    = $0340        ; 8-bit, 1 while a song is being staged one block per frame
LD_ENT       = $0341        ; 16-bit saved ENT_OFF between frames
LD_DST       = $0343        ; 24-bit saved BLK_DST between frames
LD_REC       = $0346        ; 24-bit saved REC_PTR between frames
PF_IDX       = $034D        ; 16-bit, song whose image APU_RAM holds (or is being prefetched); $FFFF = none
PF_READY     = $034F        ; 8-bit, 1 when APU_RAM holds the complete image of PF_IDX
LD_PREFETCH  = $0350        ; 8-bit, 1 while the active load only stages the cursor song
CT_FILL      = $0338        ; 16-bit, colour preset index for the glyph fill
CT_SHADOW    = $033A        ; 16-bit, colour preset index for the glyph shadow
CT_BACK      = $033C        ; 16-bit, colour preset index for the backdrop
CGRAM_DIRTY  = $033E        ; 8-bit, CT_* changed; write CGRAM in vblank
HOLD_T       = $033F        ; 8-bit, frames the current d-pad direction has been held (saturates)
HOLD_FAST    = 90           ; frames held before auto-repeat speeds up (~1.5 s at 60 Hz)
FRAME_CNT    = $0349        ; 16-bit, vblanks since boot, drives the highlight animation
CUR_CYC      = $034B        ; 16-bit, colour preset shown on the cursor row
BLINK_BIT    = $0010        ; FRAME_CNT bit that flips the playing row's visibility every 16 frames

COLOR_PRESET_COUNT = 8      ; must match COLOR_PRESET_COUNT in tools/dual_layer_font.py

LINE_BUF     = $0400        ; 56 characters for one list row
BLOCK_BUF    = $0800        ; 1 KB decode buffer for LZSS and Exomizer blocks

; Direct page (DP must be $0000). Exomizer owns $00-$BB.
SRC_PTR      = $C0          ; 24-bit ROM source pointer (LZSS and Exomizer)
DST_PTR      = $C3          ; 24-bit WRAM destination pointer (LZSS)
LZ_REMAIN    = $C6          ; LZSS scratch, used by lzss.s
LZ_BITS      = $C8
LZ_FLAGS     = $C9
LZ_DIST      = $CA
LZ_LEN       = $CC
MATCH_PTR    = $CD
REC_PTR      = $D0          ; 24-bit pointer to the current 512-byte record
REC_LABEL    = $012C        ; record offset of the 32-byte compression label (after the block table)
REC_RAM      = $014C        ; record offset of the 32-byte "SPC RAM USED n/64 KB" text (after the label)
BLK_DST      = $D3          ; 24-bit WRAM address of the current 1 KB block
BLK_NUM      = $D6          ; 16-bit block counter (0..64)
BLK_MODE     = $D8          ; 8-bit codec of the current block
ENT_OFF      = $D9          ; 16-bit record offset of the current entry
SHADOW_PTR   = $DB          ; 24-bit pointer into SHADOW1
SHADOW_PTR2  = $DE          ; 24-bit pointer into SHADOW2
DMA_SRC      = $E1          ; 24-bit DMA source for dma0_start
DMA_LEN      = $E4          ; 16-bit DMA byte count
WRAM_ADDR    = $E6          ; 24-bit WRAM target for wram_dma
ROW          = $E9          ; 16-bit list row being built (0..23)
ROW_IDX      = $EB          ; 16-bit song index shown on that row
CHAR_I       = $ED          ; 16-bit character index in LINE_BUF (0..55)
CELL_OFF     = $EF          ; 16-bit tilemap byte offset of the cell
PALHI        = $F1          ; 16-bit, low byte = tilemap palette bits (pal << 2)
TMP_A        = $F3          ; 16-bit scratch
TMP_B        = $F5          ; 16-bit scratch
CS_IDX       = $F7          ; 16-bit, tries made by a colour step
CS_REF       = $F9          ; 16-bit, BGR555 word the colour step must avoid
