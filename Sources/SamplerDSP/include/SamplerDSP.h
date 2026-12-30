#ifndef SAMPLER_DSP_H
#define SAMPLER_DSP_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Threading contract
//   render thread   : sd_render only. Never allocates, locks, frees or makes system calls.
//   control thread  : every setter, transport call, sd_poll_* and sd_destroy. One thread at a time.
//   MIDI thread     : sd_trigger / sd_release_pad with lane SD_LANE_MIDI.
//   any thread      : sd_get_status.
// Sample memory is borrowed. The caller keeps a buffer alive until its token comes back
// from sd_poll_released_tokens.

#define SD_PAD_COUNT 64
#define SD_PATTERN_SLOTS 32
#define SD_PPQ 960

typedef struct SDEngine SDEngine;

enum { SD_LANE_UI = 0, SD_LANE_MIDI = 1, SD_LANE_SEQUENCER = 2 };
enum { SD_PLAY_ONE_SHOT = 0, SD_PLAY_GATE = 1, SD_PLAY_LOOP = 2 };
enum { SD_FILTER_OFF = 0, SD_FILTER_LOW_PASS = 1, SD_FILTER_HIGH_PASS = 2, SD_FILTER_BAND_PASS = 3 };
enum { SD_MODE_PATTERN = 0, SD_MODE_SONG = 1 };

typedef struct {
    double startFrame;       // in frames of the attached buffer
    double endFrame;         // exclusive
    float gain;              // linear
    float pan;               // -1 left ... 1 right, equal power
    float semitones;         // tune + fine, applied as varispeed
    float attackMs;
    float releaseMs;
    float cutoffHz;
    float resonance;         // 0...1
    float drive;             // 0...1
    float crush;             // 0...1, 0 bypasses; 1 is roughly 8 bit at 8 kHz
    float delaySend;         // 0...1
    float reverbSend;        // 0...1
    float velocitySensitivity; // 0 ignores velocity, 1 is full range
    int32_t playMode;
    int32_t filterType;
    int32_t chokeGroup;      // 0 is none; a hit fades every other voice in the same group
    bool reverse;
    bool mono;               // a new hit fades the pad's previous voice
    bool mute;
    bool solo;
} SDPadParams;

typedef struct {
    float gain;              // linear
    float delayBeats;        // delay time in quarter notes, follows tempo
    float delayFeedback;     // 0...0.95
    float delayTone;         // 0 dark ... 1 bright
    float reverbSize;        // 0...1
    float reverbDamping;     // 0...1
    float compressor;        // 0...1 one-knob glue
    float djFilter;          // -1 low pass closed ... 0 bypass ... 1 high pass closed
    bool limiter;
} SDMasterParams;

typedef struct {
    uint32_t tick;           // from the start of the pattern, before swing
    uint32_t durationTicks;  // gate length; ignored by one-shot pads
    double armTick;          // stays silent while absoluteTick < armTick (freshly recorded notes)
    float velocity;          // 0...1
    float semitones;
    float probability;       // 0...1
    uint16_t pad;
    uint16_t ratchet;        // 1...8 evenly spaced repeats inside durationTicks (or one 1/16 if 0)
} SDEvent;

typedef struct {
    uint32_t patternSlot;
    uint32_t repeats;        // >= 1
    uint64_t mutedPads;      // bit n mutes pad n for the section
} SDSection;

typedef struct {
    double tick;             // pattern-relative transport position, 0 when stopped
    double absoluteTick;     // monotonic since play
    double deckFrame;        // source deck playhead, < 0 when idle
    float velocity;
    float semitones;
    int32_t patternSlot;     // -1 when stopped
    uint16_t pad;
    uint8_t lane;
    bool isRelease;
    bool transportPlaying;
} SDHit;

typedef struct {
    double tick;
    double absoluteTick;
    double deckFrame;                 // < 0 when idle
    int32_t patternSlot;
    int32_t queuedPatternSlot;        // -1 when none
    int32_t sectionIndex;             // -1 outside song mode
    int32_t sectionRepeat;
    int32_t countInBeatsLeft;         // 0 when not counting in
    uint32_t activeVoices;
    uint32_t droppedCommands;
    // Meters hold the peak and fall about 20 dB per 300 ms inside the kernel, so any number
    // of views may poll without stealing peaks from each other.
    float masterPeakL;                // linear
    float masterPeakR;
    float gainReductionDb;
    float renderLoad;                 // render time / buffer time, smoothed
    float padPeak[SD_PAD_COUNT];
    float padPlayhead[SD_PAD_COUNT];  // newest voice, 0...1 across start...end, < 0 when silent
    bool playing;
    bool songFinished;
} SDStatus;

SDEngine *sd_create(double sampleRate, uint32_t maxFrames);
void sd_destroy(SDEngine *engine);

// outL / outR are overwritten.
void sd_render(SDEngine *engine, float *outL, float *outR, uint32_t frames);
// Renders into outL / outR and returns true when non-silent audio was produced (false = pure silence).
bool sd_render_block(SDEngine *engine, float *outL, float *outR, uint32_t frames);
// Processes queued control/MIDI commands and flushes released tokens while the audio stream is suspended.
// Caller must ensure sd_render/sd_render_block is not running concurrently.
void sd_process_commands(SDEngine *engine);
// Lock-free hint: true when no voices, transport, deck readers, FX tails, or queued commands are active.
bool sd_is_idle(const SDEngine *engine);
void sd_get_status(SDEngine *engine, SDStatus *out);

// Samples. right may equal left for mono. Passing NULL left detaches the pad.
void sd_set_pad_buffer(SDEngine *engine, uint32_t pad, const float *left, const float *right,
                       uint32_t frames, double sampleRate, uint64_t token);
void sd_set_pad_params(SDEngine *engine, uint32_t pad, const SDPadParams *params);
uint32_t sd_poll_released_tokens(SDEngine *engine, uint64_t *out, uint32_t capacity);

// Performance
void sd_trigger(SDEngine *engine, uint32_t lane, uint32_t pad, float velocity, float semitones);
void sd_release_pad(SDEngine *engine, uint32_t lane, uint32_t pad, float semitones);
void sd_set_bend(SDEngine *engine, float semitones);
void sd_all_notes_off(SDEngine *engine);
uint32_t sd_poll_hits(SDEngine *engine, SDHit *out, uint32_t capacity);

// Sequencer. Event and section arrays are copied before the call returns.
void sd_set_pattern(SDEngine *engine, uint32_t slot, const SDEvent *events, uint32_t count,
                    uint32_t lengthTicks);
void sd_set_sections(SDEngine *engine, const SDSection *sections, uint32_t count);
void sd_set_mode(SDEngine *engine, int32_t mode);
void sd_select_pattern(SDEngine *engine, uint32_t slot, bool immediately); // else at the next bar
void sd_set_tempo(SDEngine *engine, double bpm);
void sd_set_swing(SDEngine *engine, float amount); // 0.5 straight ... 0.75, delays even 1/16 notes
void sd_set_metronome(SDEngine *engine, bool enabled, float gain);
void sd_set_seed(SDEngine *engine, uint64_t seed); // probability; fixed seed renders identically
void sd_play(SDEngine *engine, uint32_t countInBeats);
void sd_stop(SDEngine *engine);
void sd_locate(SDEngine *engine, double tick);
void sd_locate_section(SDEngine *engine, uint32_t sectionIndex);

void sd_set_master(SDEngine *engine, const SDMasterParams *params);

// Source deck: auditions the song being chopped, mixed after the pads and before the limiter.
void sd_deck_set_buffer(SDEngine *engine, const float *left, const float *right,
                        uint32_t frames, double sampleRate, uint64_t token);
void sd_deck_play(SDEngine *engine, double fromFrame, double toFrame, bool loop);
void sd_deck_set_range(SDEngine *engine, double fromFrame, double toFrame, bool loop);
void sd_deck_stop(SDEngine *engine);
void sd_deck_set_gain(SDEngine *engine, float gain);
void sd_deck_set_pitch(SDEngine *engine, float semitones);

#ifdef __cplusplus
}
#endif

#endif
