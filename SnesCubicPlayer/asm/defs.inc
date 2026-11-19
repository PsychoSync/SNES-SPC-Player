; Shared definitions for SnesCubicPlayer.

; Nonzero in the experimental player, whose master volume control scales the
; song's volume registers while the SPC state is restored (spc_transplant.s).
VOL_SCALE := 0

; Value spc_load writes to $4200 when it is done: auto-joypad only, or also NMI
; (the experimental player counts vblanks in its NMI handler).
NMI_ENABLE := $01

; S-CPU APU ports
APUIO0      = $2140
APUIO1      = $2141
APUIO2      = $2142
APUIO3      = $2143

; Driver hook magic written to port 0 (see tools/build_rom.py HOOK_MAGIC)
HOOK_MAGIC  = $A5
NATIVE_FF6   = 1
NATIVE_KART  = 2
NATIVE_FOX   = 3
NATIVE_FF4_SERVICE = 4
NATIVE_FF4_GAIN = 5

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
HOOK_PEND    = $0376        ; 16-bit, 1 while the new driver's hook has not yet echoed a DSP exchange
HOOK_TRY     = $0378        ; 16-bit, echo attempts left before the hook is given up
HOOK_TRIES   = 90           ; attempts, one per text-view frame (about 1.5 s)
LD_ACTIVE    = $0340        ; 8-bit, 1 through staging and the blocking snapshot upload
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

; Block staging that spans several passes (see ps_block in ocp_play.s). A pass
; decodes at most BLK_CHUNK bytes of a block, then the decoder keeps its state.
BLK_CHUNK    = 256          ; bytes of one block decoded per pass
BLK_BUSY     = $079A        ; 8-bit: 1 while a block is part way through
EXO_STOP     = $079E        ; 16-bit: exo_decrunch stops once EXO_REM <= EXO_STOP
LZ_STOP      = $07A0        ; 16-bit: lzss_run stops once LZ_REMAIN <= LZ_STOP
LZ_FIN       = $07A2        ; 8-bit: 1 once lzss_run has made the whole block
SPEC_RNG     = $07A4        ; 16-bit: generator for the band jitter (never zero)

; Experimental 512x224 player (low RAM). Everything below $2000 is bank 0.
MAP1         = $0C00        ; BG1 tilemap shadow, 2 KB
MAP2         = $1400        ; BG2 tilemap shadow, 2 KB
ATTR_BUF     = $0440        ; 64 style bytes, one per LINE_BUF character
PLAY_TXT     = $0480        ; 128 characters of the scrolling "playing" text
PLAY_ATT     = $0500        ; 128 styles for PLAY_TXT
PL_LIST      = $0580        ; 64 u16 song indices in the playlist
PL_FLAGS     = $0600        ; 64 played-once flags
VOICE        = $0640        ; 8 voices x 4 words: note active, sample number, |volume L|, |volume R|
TGT_L        = $0680        ; 29 words: level of each band in steps (0..36+)
TGT_R        = $06C0
BAR_L        = $0700        ; 29 bar heights in lines (0..72, even)
BAR_R        = $0720
DRAWN_L      = $0740        ; heights the tilemap shows now
DRAWN_R      = $0760
SP_FORCE     = $0780        ; redraw every row of every cell
SP_VATT      = $0782        ; spectrum: attenuation of the volume setting, in steps
SP_LO        = $0784        ; spectrum: first profile band drawn
SP_HI        = $0786        ; spectrum: last profile band drawn
; Every variable below is a 16-bit slot, so 16-bit code can read and write it
; without touching its neighbours.
FOCUS        = $0380        ; 0 songs, 1 playlist, 2 volume
VOLUME_LEVEL = $0382        ; 0..16
SPECTRUM_ON  = $0384        ; bars visible
SPECTRUM_CAP = $0386        ; the loaded driver answers DSP peeks
STAT_DIRTY   = $0388        ; rows 2-3 need a rebuild
PLAY_DIRTY   = $038A        ; row 4 needs a rebuild
VRAM_ROWS    = $038C        ; bit0 rows 0-4, bit1 rows 5-16, bit2 rows 17-27 need upload
VOL_DIRTY    = $038E        ; send the master volume to the SPC
PL_COUNT     = $0390        ; entries in the playlist
MQ_LEN       = $0392        ; length of the scrolling text ring
MQ_POS       = $0394        ; scroll offset
MQ_TICK      = $0396        ; frames until the next scroll step
TIME_F       = $0398        ; frames within the current second
CMD_SEQ      = $039A        ; rolling SPC command byte
SPEC_VOICE   = $039C        ; voice being refreshed
SPEC_SIDE    = $039E        ; panel redrawn this frame
HOLD16       = $03A0        ; frames the D-pad has been held
REP16        = $03A2        ; frames until the next repeat
NEWP         = $03A4        ; buttons pressed this frame
PL_CUR       = $03A6        ; playlist cursor
PL_TOP       = $03A8        ; first playlist slot shown
TIME_SEC     = $03AA        ; seconds played
STEP16       = $03AC        ; rows moved by this D-pad repeat
MVOL_L       = $03AE        ; original master volume of the song
MVOL_R       = $03B0
LIST_BITS    = $03B2        ; bit0 songs side, bit1 playlist side need a rebuild
U0           = $03B4        ; scratch words
U1           = $03B6
U2           = $03B8
U3           = $03BA
U4           = $03BC
U5           = $03BE
U6           = $03C0
U7           = $03C2
RR_LO        = $03C4        ; first character index render_range draws
RR_HI        = $03C6        ; one past the last character index
LI           = $03C8        ; list row being built
LMASK        = $03CA        ; sides ui_lists rebuilds (bit0 songs, bit1 playlist)
LIDX         = $03CC        ; song index or playlist slot of that row
LSTY         = $03CE        ; style of that row
SP_J         = $03D0        ; spectrum: cell within the panel
SP_R         = $03D2        ; spectrum: bar row 0 (top) .. 8
SP_OFF       = $03D4        ; spectrum: lines below the current bar row
SP_HL        = $03D6        ; spectrum: left and right bar heights of a cell
SP_HR        = $03D8
SP_SL        = $03DA        ; spectrum: left and right bar states of a cell
SP_SR        = $03DC
SP_MAP       = $03DE        ; spectrum: tilemap byte offset being written
SP_COL       = $03E0        ; spectrum: tilemap byte offset of the cell's column
SP_BASE      = $03E2        ; spectrum: 0 or 32, offset of the panel's heights
SONG_PROF    = $03E4        ; 24-bit address of the song's band profiles (0 = none)
SP_SHIFT     = $03E8        ; spectrum: band shift of the voice being added
SP_CNT       = $03EA        ; spectrum: profile bands left to add
SP_REC       = $03EC        ; spectrum: offset of the voice in VOICE
SP_VOICE_OFF = $0788        ; spectrum: DSP register base of the voice
SP_WL        = $03EE        ; spectrum: attenuation of the voice on the left, in steps
SP_WR        = $03F0        ; spectrum: attenuation of the voice on the right
SP_ENVX      = $03F2        ; spectrum: envelope of the voice
SP_PITCH     = $03F4        ; spectrum: pitch of the voice
SP_VL        = $03F6        ; spectrum: |left volume| of the voice
SP_VR        = $03F8        ; spectrum: |right volume| of the voice
SP_TMP       = $03FA        ; spectrum: scratch
SP_CHAN      = $03FC        ; spectrum: right accumulator while the left one is converted
SP_DIRTY     = $03FE        ; spectrum: a cell was redrawn this frame
TL_BASE      = $07C0        ; 16-bit: VBL_CNT when the song started (spectrum timeline)
TL_LEN       = $07C2        ; 16-bit: timeline entries, 0 = the song has no timeline
TL_IDX       = $07C4        ; 16-bit: entry of the last bar update, 15 a second
TL_LVL       = $07C6        ; 16-bit scratch: level of the band being set
TL_RAW       = $07C8        ; 4 bytes: the timeline entry being read
TL_VOL       = $07CC        ; 8 bytes: voice levels 0..15 of the entry
TL_KIND      = $07E0        ; 16-bit: 0 legacy envelope timeline, 1 stereo PCM FFT
NATIVE_ID    = $07D4        ; 16-bit: 0 none, 1 FF6, 2 Kart, 3 Fox, 4 fixed FF4, 5 gain FF4
NEW_NATIVE   = $07D6        ; 16-bit: adapter of the staged song
NATIVE_VOL   = $07D8        ; 16-bit: original native music volume
NEW_NVOL     = $07DA        ; 16-bit: native music volume of the staged song
HOOK_SLOW    = $07DC        ; 16-bit: service runs at a timer boundary, not a busy poll
NR_TOKEN     = $07DE        ; 8-bit: native upload block token
NR_PHASE     = $07DF        ; 8-bit: reset error code (5 ready, 6 transfer, 7 escaped IPL)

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
PROF_PTR     = $BC          ; 24-bit pointer into the song's band profiles
REC_LABEL    = $012C        ; record offset of the 32-byte compression label (after the block table)
REC_RAM      = $014C        ; record offset of the 32-byte "SPC RAM USED n/64 KB" text (after the label)
REC_SECS     = $016C        ; record offset of the u16 song length in seconds (0 = unknown, see build_rom.py)
REC_CODEC    = $016E        ; record offset of visible codec (0=none, 2=LZSS, 3=EXO)
REC_SPEC_KIND = $01BF       ; record offset of spectrum timeline format
REC_PROF     = $016F        ; record offset of the 24-bit address of the song's band profiles (0 = none)
REC_GAME     = $0174        ; record offset of the 32-byte game title
REC_ARTIST   = $0194        ; record offset of the 32-byte artist
REC_SPEC     = $01B8        ; record offset of the 24-bit ROM address of the spectrum timeline (0 = none)
REC_SPEC_N   = $01BB        ; record offset of the u16 timeline entry count
REC_NATIVE   = $01BD        ; record offset of the native adapter ID
REC_NVOL     = $01BE        ; record offset of initial native music volume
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
TL_PTR       = $FB          ; 24-bit ROM pointer to the song's spectrum timeline
