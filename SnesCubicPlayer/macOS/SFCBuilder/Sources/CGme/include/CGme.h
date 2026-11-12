#ifndef CGME_H
#define CGME_H

/* Small C interface over Game_Music_Emu (Blargg) for the SFC builder app. */

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CGmeEmu CGmeEmu;

typedef struct CGmeTrackInfo {
    char song[256];
    char game[256];
    char author[256];
    char dumper[256];
    char copyright[256];
    char comment[1024];
    int play_length_ms;
} CGmeTrackInfo;

/* Reads ID666 metadata for the first track without starting emulation. Returns 0 on success. */
int cgme_read_info(const char *path, CGmeTrackInfo *info, char *err, int err_size);

/* Opens a file for playback at the given sample rate. Returns NULL on failure. */
CGmeEmu *cgme_open(const char *path, int sample_rate, char *err, int err_size);
void cgme_close(CGmeEmu *emu);

/* Starts the first track. Returns 0 on success. */
int cgme_start(CGmeEmu *emu);

/* Renders `frames` stereo frames as interleaved 16-bit samples. Returns 0 on success. */
int cgme_play(CGmeEmu *emu, int frames, short *stereo_out);

/* Non-zero once the track has reached its play length. */
int cgme_track_ended(const CGmeEmu *emu);

/* Emulator warning for the current track, such as an SPC emulation error. NULL when there is none. */
const char *cgme_warning(CGmeEmu *emu);

#ifdef __cplusplus
}
#endif

#endif
