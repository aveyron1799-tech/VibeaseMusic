#include "SamplerDSP.h"
#include "KernelInternal.hpp"

#include <algorithm>

#ifdef __APPLE__
#include <mach/mach_time.h>
#include <time.h>
#endif

using namespace sampler;

namespace {

constexpr double kDeclickMs = 5.0;
constexpr double kMinReleaseMs = 3.0;

float finiteOr(float value, float fallback) noexcept {
    return std::isfinite(value) ? value : fallback;
}

double finiteOr(double value, double fallback) noexcept {
    return std::isfinite(value) ? value : fallback;
}

int fadeFramesForMs(double ms, double sampleRate) noexcept {
    return static_cast<int>(std::max(1.0, std::round(ms * 0.001 * sampleRate)));
}

float toneCoefFor(float tone, double sampleRate) noexcept {
    const double t = clampd(static_cast<double>(tone), 0.0, 1.0);
    const double hz = 150.0 + 19500.0 * t * t;
    return static_cast<float>(1.0 - std::exp(-2.0 * 3.14159265358979323846 * hz / sampleRate));
}

float reverbDampCoefFor(float damping) noexcept {
    return 0.12f + 0.88f * (1.0f - clampf(damping, 0.0f, 1.0f));
}

SDPadParams sanitizePadParams(const SDPadParams &in, double sampleRate) noexcept {
    SDPadParams def = defaultPadParams();
    SDPadParams out = in;
    out.startFrame = std::max(0.0, finiteOr(in.startFrame, 0.0));
    out.endFrame = std::max(0.0, finiteOr(in.endFrame, 0.0));
    out.gain = clampf(finiteOr(in.gain, 0.0f), 0.0f, 4.0f);
    out.pan = clampf(finiteOr(in.pan, 0.0f), -1.0f, 1.0f);
    out.semitones = clampf(finiteOr(in.semitones, 0.0f), -48.0f, 48.0f);
    out.attackMs = clampf(finiteOr(in.attackMs, 0.0f), 0.0f, 20000.0f);
    out.releaseMs = clampf(finiteOr(in.releaseMs, def.releaseMs), 0.0f, 30000.0f);
    out.cutoffHz = clampf(finiteOr(in.cutoffHz, 20000.0f), 20.0f,
                          static_cast<float>(std::min(24000.0, sampleRate * 0.45)));
    out.resonance = clampf(finiteOr(in.resonance, 0.0f), 0.0f, 1.0f);
    out.drive = clampf(finiteOr(in.drive, 0.0f), 0.0f, 1.0f);
    out.crush = clampf(finiteOr(in.crush, 0.0f), 0.0f, 1.0f);
    out.delaySend = clampf(finiteOr(in.delaySend, 0.0f), 0.0f, 1.0f);
    out.reverbSend = clampf(finiteOr(in.reverbSend, 0.0f), 0.0f, 1.0f);
    out.velocitySensitivity = clampf(finiteOr(in.velocitySensitivity, 0.0f), 0.0f, 1.0f);
    out.playMode = in.playMode < SD_PLAY_ONE_SHOT ? SD_PLAY_ONE_SHOT
                  : (in.playMode > SD_PLAY_LOOP ? SD_PLAY_LOOP : in.playMode);
    out.filterType = in.filterType < SD_FILTER_OFF ? SD_FILTER_OFF
                     : (in.filterType > SD_FILTER_BAND_PASS ? SD_FILTER_BAND_PASS : in.filterType);
    out.chokeGroup = std::max<int32_t>(0, std::min<int32_t>(64, in.chokeGroup));
    out.reverse = in.reverse;
    out.mono = in.mono;
    out.mute = in.mute;
    out.solo = in.solo;
    return out;
}

SDMasterParams sanitizeMasterParams(const SDMasterParams &in) noexcept {
    SDMasterParams out{};
    out.gain = clampf(finiteOr(in.gain, 0.0f), 0.0f, 8.0f);
    out.delayBeats = clampf(finiteOr(in.delayBeats, 0.0f), 0.0f, 8.0f);
    out.delayFeedback = clampf(finiteOr(in.delayFeedback, 0.0f), 0.0f, 0.95f);
    out.delayTone = clampf(finiteOr(in.delayTone, 0.5f), 0.0f, 1.0f);
    out.reverbSize = clampf(finiteOr(in.reverbSize, 0.45f), 0.0f, 1.0f);
    out.reverbDamping = clampf(finiteOr(in.reverbDamping, 0.5f), 0.0f, 1.0f);
    out.compressor = clampf(finiteOr(in.compressor, 0.0f), 0.0f, 1.0f);
    out.djFilter = clampf(finiteOr(in.djFilter, 0.0f), -1.0f, 1.0f);
    out.limiter = in.limiter;
    return out;
}

void buildTables(SDEngine &e) noexcept {
    constexpr int sincCount = 4097;
    constexpr int windowCount = 2049;
    e.sincMax = 32.0;
    for (int i = 0; i < sincCount; ++i) {
        const double x = e.sincMax * static_cast<double>(i) / static_cast<double>(sincCount - 1);
        e.sincTable[i] = static_cast<float>(x == 0.0 ? 1.0 : std::sin(3.14159265358979323846 * x)
                                                               / (3.14159265358979323846 * x));
    }
    constexpr double a0 = 0.35875;
    constexpr double a1 = 0.48829;
    constexpr double a2 = 0.14128;
    constexpr double a3 = 0.01168;
    for (int i = 0; i < windowCount; ++i) {
        const double u = static_cast<double>(i) / static_cast<double>(windowCount - 1);
        const double w = a0 - a1 * std::cos(2.0 * 3.14159265358979323846 * u)
                         + a2 * std::cos(4.0 * 3.14159265358979323846 * u)
                         - a3 * std::cos(6.0 * 3.14159265358979323846 * u);
        e.windowTable[i] = static_cast<float>(std::max(0.0, w));
    }
    for (int i = 0; i < 1025; ++i) {
        const float c = static_cast<float>(i) / 1024.0f;
        const float levels = static_cast<float>(std::exp2(23.0 - 16.0 * static_cast<double>(c)));
        e.crushLevels[i] = levels;
        e.crushInvLevels[i] = 1.0f / levels;
    }
}

double delaySamplesFor(const SDEngine &e) noexcept {
    const double seconds = static_cast<double>(e.master.params.delayBeats) * 60.0 / e.transport.bpm;
    return clampd(seconds * e.sampleRate, 1.0, static_cast<double>(e.master.delay.capacity - 4));
}

bool initializeEngine(SDEngine &e, double sampleRate, uint32_t maxFrames) noexcept {
    if (!std::isfinite(sampleRate) || sampleRate < 8000.0 || sampleRate > 384000.0) {
        sampleRate = 48000.0;
    }
    e.sampleRate = sampleRate;
    e.maxFrames = maxFrames == 0 ? 4096 : maxFrames;

#ifdef __APPLE__
    mach_timebase_info_data_t tb{};
    mach_timebase_info(&tb);
    e.nsPerTick = tb.denom > 0 ? static_cast<double>(tb.numer) / static_cast<double>(tb.denom) : 1.0;
#else
    e.nsPerTick = 1.0;
#endif

    if (!e.controlRing.init() || !e.midiRing.init() || !e.hitRing.init() || !e.tokenRing.init()
        || !e.retiredRing.init()) {
        return false;
    }

    const SDPadParams padDefaults = defaultPadParams();
    for (int i = 0; i < SD_PAD_COUNT; ++i) {
        e.pads[i].buffer = BufferView{};
        e.pads[i].params = padDefaults;
    }
    computeTargets(e);

    e.transport = TransportState{};
    e.transport.bpm = 120.0;
    e.transport.swing = 0.5;
    e.transport.ticksPerFrame = 120.0 * SD_PPQ / 60.0 / e.sampleRate;
    e.transport.seed = 1;
    e.transport.rngState = 1;
    e.transport.nextTag = 1;
    e.transport.nextOrder = 1;

    e.master = MasterState{};
    e.master.params = defaultMasterParams();
    e.master.gain.snap(e.master.params.gain);
    e.master.delay.feedback.snap(e.master.params.delayFeedback);
    e.master.dj.snap(0.0f);
    e.master.compAmount.snap(0.0f);
    e.master.compAttackCoef = static_cast<float>(std::exp(-1.0 / (0.010 * e.sampleRate)));
    e.master.compReleaseCoef = static_cast<float>(std::exp(-1.0 / (0.120 * e.sampleRate)));
    e.master.limiterOn = false;

    e.master.reverb.dampCoef.snap(reverbDampCoefFor(e.master.params.reverbDamping));
    e.master.reverb.size.snap(e.master.params.reverbSize);

    e.deck = DeckState{};
    e.deck.gain.snap(1.0f);
    e.deck.pitch.snap(0.0f);

    e.bend.snap(0.0f);
    e.bendTarget.store(0.0f, std::memory_order_relaxed);

    const double delaySeconds = 8.0;
    e.master.delay.capacity = static_cast<int>(std::ceil(e.sampleRate * delaySeconds)) + 8;
    e.master.delay.lineL = new (std::nothrow) float[e.master.delay.capacity]();
    e.master.delay.lineR = new (std::nothrow) float[e.master.delay.capacity]();
    e.master.delay.toneCoef.snap(toneCoefFor(e.master.params.delayTone, e.sampleRate));
    e.master.delay.delaySamples.snap(36000.0);

    e.master.reverb.lineCapacity = static_cast<int>(std::ceil(e.sampleRate * 0.12)) + 64;
    e.master.reverb.lines = new (std::nothrow) float[e.master.reverb.lineCapacity * 8]();
    e.master.reverb.diffCapacity = static_cast<int>(std::ceil(e.sampleRate * 0.012)) + 16;
    e.master.reverb.diffL = new (std::nothrow) float[e.master.reverb.diffCapacity * 2]();
    e.master.reverb.diffR = new (std::nothrow) float[e.master.reverb.diffCapacity * 2]();
    e.master.reverb.diffLen[0] = std::max(1, std::min(e.master.reverb.diffCapacity - 1,
        static_cast<int>(std::round(e.sampleRate * 0.0043))));
    e.master.reverb.diffLen[1] = std::max(1, std::min(e.master.reverb.diffCapacity - 1,
        static_cast<int>(std::round(e.sampleRate * 0.0011))));
    e.master.reverb.diffLen[2] = std::max(1, std::min(e.master.reverb.diffCapacity - 1,
        static_cast<int>(std::round(e.sampleRate * 0.0051))));
    e.master.reverb.diffLen[3] = std::max(1, std::min(e.master.reverb.diffCapacity - 1,
        static_cast<int>(std::round(e.sampleRate * 0.0013))));

    e.master.limiter.lookahead = std::max(
        16, std::min(2048, static_cast<int>(std::ceil(e.sampleRate * 0.005))));
    e.master.limiter.capacity = e.master.limiter.lookahead + 4;
    e.master.limiter.delayL = new (std::nothrow) float[e.master.limiter.capacity]();
    e.master.limiter.delayR = new (std::nothrow) float[e.master.limiter.capacity]();
    e.master.limiter.req = new (std::nothrow) float[e.master.limiter.capacity]();
    if (e.master.limiter.req) {
        for (int i = 0; i < e.master.limiter.capacity; ++i) e.master.limiter.req[i] = 1.0f;
    }
    e.master.limiter.ceiling = static_cast<float>(kCeiling);
    e.master.limiter.releaseStep = 1.0f / static_cast<float>(std::max(1.0, e.sampleRate * 0.15));
    e.master.limiter.blend.snap(0.0f);

    buildTables(e);
    initStatusStore(e.status);

    e.master.delayTargetSamples = delaySamplesFor(e);
    e.master.delay.delaySamples.snap(e.master.delayTargetSamples);

    return e.master.delay.lineL != nullptr && e.master.delay.lineR != nullptr
        && e.master.reverb.lines != nullptr && e.master.reverb.diffL != nullptr
        && e.master.reverb.diffR != nullptr && e.master.limiter.delayL != nullptr
        && e.master.limiter.delayR != nullptr && e.master.limiter.req != nullptr;
}

void destroyEngine(SDEngine *e) {
    if (!e) return;

    RetiredObject retired;
    while (e->retiredRing.pop(retired)) {
        if (!retired.ptr) continue;
        if (retired.kind == 0) {
            auto *p = static_cast<PatternData *>(retired.ptr);
            delete[] p->events;
            delete p;
        } else {
            auto *s = static_cast<SectionList *>(retired.ptr);
            delete[] s->sections;
            delete s;
        }
    }

    Command cmd;
    while (e->controlRing.pop(cmd)) {
        if (cmd.kind == CmdKind::SetPattern && cmd.pattern.pattern) {
            delete[] cmd.pattern.pattern->events;
            delete cmd.pattern.pattern;
        } else if (cmd.kind == CmdKind::SetSections && cmd.sections) {
            delete[] cmd.sections->sections;
            delete cmd.sections;
        }
    }
    while (e->midiRing.pop(cmd)) {}

    for (int i = 0; i < kMaxPatternSlots; ++i) {
        if (!e->patterns[i]) continue;
        delete[] e->patterns[i]->events;
        delete e->patterns[i];
        e->patterns[i] = nullptr;
    }
    if (e->sections) {
        delete[] e->sections->sections;
        delete e->sections;
        e->sections = nullptr;
    }

    delete[] e->master.delay.lineL;
    delete[] e->master.delay.lineR;
    delete[] e->master.reverb.lines;
    delete[] e->master.reverb.diffL;
    delete[] e->master.reverb.diffR;
    delete[] e->master.limiter.delayL;
    delete[] e->master.limiter.delayR;
    delete[] e->master.limiter.req;

    e->controlRing.destroy();
    e->midiRing.destroy();
    e->hitRing.destroy();
    e->tokenRing.destroy();
    e->retiredRing.destroy();
    delete e;
}

void reclaimRetiredObjects(SDEngine &e) noexcept {
    RetiredObject obj;
    while (e.retiredRing.pop(obj)) {
        if (!obj.ptr) continue;
        if (obj.kind == 0) {
            auto *p = static_cast<PatternData *>(obj.ptr);
            delete[] p->events;
            delete p;
        } else {
            auto *s = static_cast<SectionList *>(obj.ptr);
            delete[] s->sections;
            delete s;
        }
    }
}

void pushControl(SDEngine &e, const Command &cmd) noexcept {
    if (!e.controlRing.push(cmd)) {
        e.droppedCommands.fetch_add(1, std::memory_order_relaxed);
    }
}

void pushMidi(SDEngine &e, const Command &cmd) noexcept {
    if (!e.midiRing.push(cmd)) {
        e.droppedCommands.fetch_add(1, std::memory_order_relaxed);
    }
}

} // namespace

namespace sampler {

int acquireToken(SDEngine &e, uint64_t token) noexcept {
    for (int i = 0; i < kMaxTokenRefs; ++i) {
        if (e.tokens[i].occupied && e.tokens[i].token == token) {
            ++e.tokens[i].refs;
            e.tokens[i].ready = false;
            return i;
        }
    }
    for (int i = 0; i < kMaxTokenRefs; ++i) {
        if (!e.tokens[i].occupied) {
            e.tokens[i].occupied = true;
            e.tokens[i].ready = false;
            e.tokens[i].token = token;
            e.tokens[i].refs = 1;
            return i;
        }
    }
    return -1;
}

void releaseTokenRef(SDEngine &e, int slot) noexcept {
    if (slot < 0 || slot >= kMaxTokenRefs) return;
    TokenEntry &t = e.tokens[slot];
    if (!t.occupied) return;
    if (t.refs > 0) --t.refs;
    if (t.refs == 0) {
        t.ready = true;
        e.tokensDirty = true;
    }
}

void flushReadyTokens(SDEngine &e) noexcept {
    if (!e.tokensDirty) return;
    bool remaining = false;
    for (int i = 0; i < kMaxTokenRefs; ++i) {
        TokenEntry &t = e.tokens[i];
        if (t.occupied && t.ready && t.refs == 0) {
            if (e.tokenRing.push(t.token)) {
                t.occupied = false;
                t.ready = false;
            } else {
                remaining = true;
            }
        }
    }
    e.tokensDirty = remaining;
}

BufferView makeBufferView(const float *left, const float *right, uint32_t frames, double sampleRate,
                          uint64_t token, int tokenSlot) noexcept {
    BufferView b;
    b.left = left;
    b.right = right ? right : left;
    b.frames = frames;
    b.sampleRate = std::isfinite(sampleRate) && sampleRate > 0.0 ? sampleRate : 48000.0;
    b.token = token;
    b.tokenSlot = tokenSlot;
    b.valid = left != nullptr && frames > 0;
    b.mono = b.right == b.left;
    return b;
}

void pushHit(SDEngine &e, const SDHit &hit) noexcept {
    if (!e.hitRing.push(hit)) {
        e.droppedCommands.fetch_add(1, std::memory_order_relaxed);
    }
}

int declickFrames(const SDEngine &e) noexcept {
    return fadeFramesForMs(kDeclickMs, e.sampleRate);
}

int releaseFrames(const SDEngine &e, float releaseMs) noexcept {
    const double ms = std::max(kMinReleaseMs, static_cast<double>(finiteOr(releaseMs, 12.0f)));
    return fadeFramesForMs(ms, e.sampleRate);
}

int smoothFrames(const SDEngine &e) noexcept {
    return fadeFramesForMs(kDeclickMs, e.sampleRate);
}

void initStatusStore(StatusStore &s) noexcept {
    s.seq.store(0, std::memory_order_relaxed);
    s.tick.store(0.0, std::memory_order_relaxed);
    s.absoluteTick.store(0.0, std::memory_order_relaxed);
    s.deckFrame.store(-1.0, std::memory_order_relaxed);
    s.patternSlot.store(-1, std::memory_order_relaxed);
    s.queuedPatternSlot.store(-1, std::memory_order_relaxed);
    s.sectionIndex.store(-1, std::memory_order_relaxed);
    s.sectionRepeat.store(0, std::memory_order_relaxed);
    s.countInBeatsLeft.store(0, std::memory_order_relaxed);
    s.activeVoices.store(0, std::memory_order_relaxed);
    s.droppedCommands.store(0, std::memory_order_relaxed);
    s.masterPeakL.store(0.0f, std::memory_order_relaxed);
    s.masterPeakR.store(0.0f, std::memory_order_relaxed);
    s.gainReductionDb.store(0.0f, std::memory_order_relaxed);
    s.renderLoad.store(0.0f, std::memory_order_relaxed);
    for (int i = 0; i < SD_PAD_COUNT; ++i) {
        s.padPeak[i].store(0.0f, std::memory_order_relaxed);
        s.padPlayhead[i].store(-1.0f, std::memory_order_relaxed);
    }
    s.playing.store(false, std::memory_order_relaxed);
    s.songFinished.store(false, std::memory_order_relaxed);
}

} // namespace sampler

extern "C" {

SDEngine *sd_create(double sampleRate, uint32_t maxFrames) {
    SDEngine *engine = new (std::nothrow) SDEngine();
    if (!engine) return nullptr;
    if (!initializeEngine(*engine, sampleRate, maxFrames)) {
        destroyEngine(engine);
        return nullptr;
    }
    return engine;
}

void sd_destroy(SDEngine *engine) {
    destroyEngine(engine);
}

void sd_render(SDEngine *engine, float *outL, float *outR, uint32_t frames) {
    if (!engine || !outL || !outR || frames == 0) return;
    (void)sampler::renderBlock(*engine, outL, outR, frames);
}

bool sd_render_block(SDEngine *engine, float *outL, float *outR, uint32_t frames) {
    if (!engine || !outL || !outR || frames == 0) return false;
    return sampler::renderBlock(*engine, outL, outR, frames);
}

void sd_process_commands(SDEngine *engine) {
    if (!engine) return;
    sampler::processPendingCommandsOnly(*engine);
}

bool sd_is_idle(const SDEngine *engine) {
    if (!engine) return true;
    return sampler::isEngineIdle(*engine);
}

void sd_get_status(SDEngine *engine, SDStatus *out) {
    if (!engine || !out) return;
    StatusStore &s = engine->status;
    SDStatus value{};
    for (;;) {
        const uint64_t s1 = s.seq.load(std::memory_order_acquire);
        if (s1 & 1ull) continue;
        value.tick = s.tick.load(std::memory_order_relaxed);
        value.absoluteTick = s.absoluteTick.load(std::memory_order_relaxed);
        value.deckFrame = s.deckFrame.load(std::memory_order_relaxed);
        value.patternSlot = s.patternSlot.load(std::memory_order_relaxed);
        value.queuedPatternSlot = s.queuedPatternSlot.load(std::memory_order_relaxed);
        value.sectionIndex = s.sectionIndex.load(std::memory_order_relaxed);
        value.sectionRepeat = s.sectionRepeat.load(std::memory_order_relaxed);
        value.countInBeatsLeft = s.countInBeatsLeft.load(std::memory_order_relaxed);
        value.activeVoices = s.activeVoices.load(std::memory_order_relaxed);
        value.droppedCommands = s.droppedCommands.load(std::memory_order_relaxed);
        value.masterPeakL = s.masterPeakL.load(std::memory_order_relaxed);
        value.masterPeakR = s.masterPeakR.load(std::memory_order_relaxed);
        value.gainReductionDb = s.gainReductionDb.load(std::memory_order_relaxed);
        value.renderLoad = s.renderLoad.load(std::memory_order_relaxed);
        for (int i = 0; i < SD_PAD_COUNT; ++i) {
            value.padPeak[i] = s.padPeak[i].load(std::memory_order_relaxed);
            value.padPlayhead[i] = s.padPlayhead[i].load(std::memory_order_relaxed);
        }
        value.playing = s.playing.load(std::memory_order_relaxed);
        value.songFinished = s.songFinished.load(std::memory_order_relaxed);
        std::atomic_thread_fence(std::memory_order_acquire);
        const uint64_t s2 = s.seq.load(std::memory_order_acquire);
        if (s1 == s2) {
            *out = value;
            return;
        }
    }
}

void sd_set_pad_buffer(SDEngine *engine, uint32_t pad, const float *left, const float *right,
                       uint32_t frames, double sampleRate, uint64_t token) {
    if (!engine || pad >= SD_PAD_COUNT) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::SetPadBuffer;
    cmd.padBuffer = PadBufferPayload{pad, left, right, frames, sampleRate, token};
    pushControl(*engine, cmd);
}

void sd_set_pad_params(SDEngine *engine, uint32_t pad, const SDPadParams *params) {
    if (!engine || !params || pad >= SD_PAD_COUNT) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::SetPadParams;
    cmd.padParams = PadParamsPayload{pad, sanitizePadParams(*params, engine->sampleRate)};
    pushControl(*engine, cmd);
}

uint32_t sd_poll_released_tokens(SDEngine *engine, uint64_t *out, uint32_t capacity) {
    if (!engine || !out || capacity == 0) return 0;
    reclaimRetiredObjects(*engine);
    uint32_t count = 0;
    while (count < capacity) {
        uint64_t token = 0;
        if (!engine->tokenRing.pop(token)) break;
        out[count++] = token;
    }
    return count;
}

void sd_trigger(SDEngine *engine, uint32_t lane, uint32_t pad, float velocity, float semitones) {
    if (!engine) return;
    Command cmd{};
    cmd.kind = CmdKind::Trigger;
    cmd.perf = PerformancePayload{lane, pad, finiteOr(velocity, 0.0f), finiteOr(semitones, 0.0f)};
    if (lane == SD_LANE_MIDI) pushMidi(*engine, cmd);
    else pushControl(*engine, cmd);
}

void sd_release_pad(SDEngine *engine, uint32_t lane, uint32_t pad, float semitones) {
    if (!engine) return;
    Command cmd{};
    cmd.kind = CmdKind::Release;
    cmd.perf = PerformancePayload{lane, pad, 0.0f, finiteOr(semitones, 0.0f)};
    if (lane == SD_LANE_MIDI) pushMidi(*engine, cmd);
    else pushControl(*engine, cmd);
}

void sd_set_bend(SDEngine *engine, float semitones) {
    if (!engine) return;
    engine->bendTarget.store(clampf(finiteOr(semitones, 0.0f), -48.0f, 48.0f),
                             std::memory_order_relaxed);
}

void sd_all_notes_off(SDEngine *engine) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::AllNotesOff;
    pushControl(*engine, cmd);
}

uint32_t sd_poll_hits(SDEngine *engine, SDHit *out, uint32_t capacity) {
    if (!engine || !out || capacity == 0) return 0;
    reclaimRetiredObjects(*engine);
    uint32_t count = 0;
    while (count < capacity) {
        SDHit hit{};
        if (!engine->hitRing.pop(hit)) break;
        out[count++] = hit;
    }
    return count;
}

void sd_set_pattern(SDEngine *engine, uint32_t slot, const SDEvent *events, uint32_t count,
                    uint32_t lengthTicks) {
    if (!engine || slot >= SD_PATTERN_SLOTS) return;
    reclaimRetiredObjects(*engine);

    PatternData *pattern = nullptr;
    if (!(events == nullptr && count == 0 && lengthTicks == 0)) {
        pattern = new (std::nothrow) PatternData();
        if (!pattern) return;
        pattern->lengthTicks = lengthTicks == 0 ? SD_PPQ * 4 : lengthTicks;
        if (count > 0 && events) {
            SDEvent *copy = new (std::nothrow) SDEvent[count];
            if (!copy) {
                delete pattern;
                return;
            }
            uint32_t kept = 0;
            for (uint32_t i = 0; i < count; ++i) {
                SDEvent ev = events[i];
                if (ev.tick >= pattern->lengthTicks) continue;
                ev.velocity = clampf(finiteOr(ev.velocity, 0.0f), 0.0f, 1.0f);
                ev.semitones = clampf(finiteOr(ev.semitones, 0.0f), -48.0f, 48.0f);
                ev.probability = clampf(finiteOr(ev.probability, 1.0f), 0.0f, 1.0f);
                ev.armTick = std::max(0.0, finiteOr(ev.armTick, 0.0));
                ev.ratchet = std::min<uint16_t>(8, ev.ratchet);
                copy[kept++] = ev;
            }
            pattern->count = kept;
            pattern->events = copy;
            std::stable_sort(copy, copy + kept, [](const SDEvent &a, const SDEvent &b) {
                return a.tick < b.tick || (a.tick == b.tick && a.pad < b.pad);
            });
        }
    }

    Command cmd{};
    cmd.kind = CmdKind::SetPattern;
    cmd.pattern = PatternPayload{slot, pattern};
    if (!engine->controlRing.push(cmd)) {
        engine->droppedCommands.fetch_add(1, std::memory_order_relaxed);
        if (pattern) {
            delete[] pattern->events;
            delete pattern;
        }
    }
}

void sd_set_sections(SDEngine *engine, const SDSection *sections, uint32_t count) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);

    SectionList *list = nullptr;
    if (sections && count > 0) {
        list = new (std::nothrow) SectionList();
        if (!list) return;
        SDSection *copy = new (std::nothrow) SDSection[count];
        if (!copy) {
            delete list;
            return;
        }
        for (uint32_t i = 0; i < count; ++i) {
            copy[i] = sections[i];
            copy[i].repeats = std::max<uint32_t>(1, copy[i].repeats);
        }
        list->count = count;
        list->sections = copy;
    }

    Command cmd{};
    cmd.kind = CmdKind::SetSections;
    cmd.sections = list;
    if (!engine->controlRing.push(cmd)) {
        engine->droppedCommands.fetch_add(1, std::memory_order_relaxed);
        if (list) {
            delete[] list->sections;
            delete list;
        }
    }
}

void sd_set_mode(SDEngine *engine, int32_t mode) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::SetMode;
    cmd.mode = mode == SD_MODE_SONG ? SD_MODE_SONG : SD_MODE_PATTERN;
    pushControl(*engine, cmd);
}

void sd_select_pattern(SDEngine *engine, uint32_t slot, bool immediately) {
    if (!engine || slot >= SD_PATTERN_SLOTS) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::SelectPattern;
    cmd.select = SelectPayload{slot, immediately};
    pushControl(*engine, cmd);
}

void sd_set_tempo(SDEngine *engine, double bpm) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::SetTempo;
    cmd.bpm = clampd(finiteOr(bpm, 120.0), 20.0, 480.0);
    pushControl(*engine, cmd);
}

void sd_set_swing(SDEngine *engine, float amount) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::SetSwing;
    cmd.swing = clampf(finiteOr(amount, 0.5f), 0.5f, 0.75f);
    pushControl(*engine, cmd);
}

void sd_set_metronome(SDEngine *engine, bool enabled, float gain) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::SetMetronome;
    cmd.metronome = MetronomePayload{enabled, clampf(finiteOr(gain, 0.5f), 0.0f, 2.0f)};
    pushControl(*engine, cmd);
}

void sd_set_seed(SDEngine *engine, uint64_t seed) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::SetSeed;
    cmd.seed = seed;
    pushControl(*engine, cmd);
}

void sd_play(SDEngine *engine, uint32_t countInBeats) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::Play;
    cmd.countIn = std::min<uint32_t>(16, countInBeats);
    pushControl(*engine, cmd);
}

void sd_stop(SDEngine *engine) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::Stop;
    pushControl(*engine, cmd);
}

void sd_locate(SDEngine *engine, double tick) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::Locate;
    cmd.tick = std::max(0.0, finiteOr(tick, 0.0));
    pushControl(*engine, cmd);
}

void sd_locate_section(SDEngine *engine, uint32_t sectionIndex) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::LocateSection;
    cmd.sectionIndex = sectionIndex;
    pushControl(*engine, cmd);
}

void sd_set_master(SDEngine *engine, const SDMasterParams *params) {
    if (!engine || !params) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::SetMaster;
    cmd.master = sanitizeMasterParams(*params);
    pushControl(*engine, cmd);
}

void sd_deck_set_buffer(SDEngine *engine, const float *left, const float *right,
                        uint32_t frames, double sampleRate, uint64_t token) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::DeckSetBuffer;
    cmd.deckBuffer = DeckBufferPayload{left, right, frames, sampleRate, token};
    pushControl(*engine, cmd);
}

void sd_deck_play(SDEngine *engine, double fromFrame, double toFrame, bool loop) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::DeckPlay;
    cmd.deckPlay = DeckPlayPayload{finiteOr(fromFrame, 0.0), finiteOr(toFrame, 0.0), loop};
    pushControl(*engine, cmd);
}

void sd_deck_set_range(SDEngine *engine, double fromFrame, double toFrame, bool loop) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::DeckSetRange;
    cmd.deckPlay = DeckPlayPayload{finiteOr(fromFrame, 0.0), finiteOr(toFrame, 0.0), loop};
    pushControl(*engine, cmd);
}

void sd_deck_stop(SDEngine *engine) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::DeckStop;
    pushControl(*engine, cmd);
}

void sd_deck_set_gain(SDEngine *engine, float gain) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::DeckSetGain;
    cmd.deckGain = clampf(finiteOr(gain, 1.0f), 0.0f, 4.0f);
    pushControl(*engine, cmd);
}

void sd_deck_set_pitch(SDEngine *engine, float semitones) {
    if (!engine) return;
    reclaimRetiredObjects(*engine);
    Command cmd{};
    cmd.kind = CmdKind::DeckSetPitch;
    cmd.deckPitch = clampf(finiteOr(semitones, 0.0f), -24.0f, 24.0f);
    pushControl(*engine, cmd);
}

} // extern "C"
