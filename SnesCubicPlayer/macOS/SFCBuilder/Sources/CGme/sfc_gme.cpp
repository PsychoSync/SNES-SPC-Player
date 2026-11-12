#include "include/CGme.h"

#include "gme.h"

#include <cstdio>

namespace {

Music_Emu *music(CGmeEmu *emu) { return reinterpret_cast<Music_Emu *>(emu); }

void set_error(char *err, int err_size, const char *message) {
    if (err && err_size > 0) {
        std::snprintf(err, static_cast<size_t>(err_size), "%s", message ? message : "Unknown error");
    }
}

void copy_text(char *dst, size_t size, const char *src) {
    std::snprintf(dst, size, "%s", src ? src : "");
}

}  // namespace

extern "C" {

int cgme_read_info(const char *path, CGmeTrackInfo *info, char *err, int err_size) {
    Music_Emu *emu = nullptr;
    gme_err_t status = gme_open_file(path, &emu, gme_info_only);
    if (status) {
        set_error(err, err_size, status);
        return -1;
    }

    gme_info_t *track = nullptr;
    status = gme_track_info(emu, &track, 0);
    if (status) {
        set_error(err, err_size, status);
        gme_delete(emu);
        return -1;
    }

    copy_text(info->song, sizeof info->song, track->song);
    copy_text(info->game, sizeof info->game, track->game);
    copy_text(info->author, sizeof info->author, track->author);
    copy_text(info->dumper, sizeof info->dumper, track->dumper);
    copy_text(info->copyright, sizeof info->copyright, track->copyright);
    copy_text(info->comment, sizeof info->comment, track->comment);
    info->play_length_ms = track->play_length;

    gme_free_info(track);
    gme_delete(emu);
    return 0;
}

CGmeEmu *cgme_open(const char *path, int sample_rate, char *err, int err_size) {
    Music_Emu *emu = nullptr;
    gme_err_t status = gme_open_file(path, &emu, sample_rate);
    if (status) {
        set_error(err, err_size, status);
        return nullptr;
    }
    return reinterpret_cast<CGmeEmu *>(emu);
}

void cgme_close(CGmeEmu *emu) {
    if (emu) {
        gme_delete(music(emu));
    }
}

int cgme_start(CGmeEmu *emu) {
    // GME otherwise ends a track after 6 seconds of silence. A track with a known
    // length ends at that length instead, so quiet passages don't skip to the next song.
    gme_info_t *info = nullptr;
    if (!gme_track_info(music(emu), &info, 0) && info && info->length > 0) {
        gme_ignore_silence(music(emu), 1);
    }
    if (info) gme_free_info(info);
    return gme_start_track(music(emu), 0) ? -1 : 0;
}

int cgme_play(CGmeEmu *emu, int frames, short *stereo_out) {
    return gme_play(music(emu), frames * 2, stereo_out) ? -1 : 0;
}

int cgme_track_ended(const CGmeEmu *emu) {
    return gme_track_ended(reinterpret_cast<const Music_Emu *>(emu));
}

const char *cgme_warning(CGmeEmu *emu) {
    const char *warning = gme_warning(music(emu));
    return warning && *warning ? warning : nullptr;
}

}  // extern "C"
