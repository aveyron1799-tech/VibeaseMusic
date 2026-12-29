#include "SamplerDSP.h"

#include <cstring>

// Contract stub: links and renders silence. Replaced by the kernel implementation.

struct SDEngine {
    double sampleRate;
};

extern "C" {

SDEngine *sd_create(double sampleRate, uint32_t) { return new SDEngine{sampleRate}; }
void sd_destroy(SDEngine *engine) { delete engine; }

void sd_render(SDEngine *, float *outL, float *outR, uint32_t frames) {
    std::memset(outL, 0, frames * sizeof(float));
    std::memset(outR, 0, frames * sizeof(float));
}

void sd_get_status(SDEngine *, SDStatus *out) {
    std::memset(out, 0, sizeof(SDStatus));
    out->deckFrame = -1;
    out->patternSlot = -1;
    out->queuedPatternSlot = -1;
    out->sectionIndex = -1;
    for (float &playhead : out->padPlayhead) playhead = -1;
}

void sd_set_pad_buffer(SDEngine *, uint32_t, const float *, const float *, uint32_t, double, uint64_t) {}
void sd_set_pad_params(SDEngine *, uint32_t, const SDPadParams *) {}
uint32_t sd_poll_released_tokens(SDEngine *, uint64_t *, uint32_t) { return 0; }

void sd_trigger(SDEngine *, uint32_t, uint32_t, float, float) {}
void sd_release_pad(SDEngine *, uint32_t, uint32_t, float) {}
void sd_set_bend(SDEngine *, float) {}
void sd_all_notes_off(SDEngine *) {}
uint32_t sd_poll_hits(SDEngine *, SDHit *, uint32_t) { return 0; }

void sd_set_pattern(SDEngine *, uint32_t, const SDEvent *, uint32_t, uint32_t) {}
void sd_set_sections(SDEngine *, const SDSection *, uint32_t) {}
void sd_set_mode(SDEngine *, int32_t) {}
void sd_select_pattern(SDEngine *, uint32_t, bool) {}
void sd_set_tempo(SDEngine *, double) {}
void sd_set_swing(SDEngine *, float) {}
void sd_set_metronome(SDEngine *, bool, float) {}
void sd_set_seed(SDEngine *, uint64_t) {}
void sd_play(SDEngine *, uint32_t) {}
void sd_stop(SDEngine *) {}
void sd_locate(SDEngine *, double) {}
void sd_locate_section(SDEngine *, uint32_t) {}
void sd_set_master(SDEngine *, const SDMasterParams *) {}

void sd_deck_set_buffer(SDEngine *, const float *, const float *, uint32_t, double, uint64_t) {}
void sd_deck_play(SDEngine *, double, double, bool) {}
void sd_deck_set_range(SDEngine *, double, double, bool) {}
void sd_deck_stop(SDEngine *) {}
void sd_deck_set_gain(SDEngine *, float) {}

}
