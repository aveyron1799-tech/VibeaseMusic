#pragma once

#include "SamplerDSP.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <limits>
#include <new>

namespace sampler {

constexpr int kMaxVoices = 64;
constexpr int kMaxTails = 160;
constexpr int kMaxPatternSlots = SD_PATTERN_SLOTS;
constexpr int kMaxTokenRefs = 1024;
constexpr int kMaxDeckReaders = 4;
constexpr int kMaxPendingTriggers = 2048;
constexpr int kMaxPendingReleases = 2048;
constexpr int kMaxRetiredObjects = 2048;
constexpr int kRenderChunkFrames = 128;
constexpr double kCeiling = 0.9660508822207403; // -0.3 dBFS

template <typename T, uint32_t kCapacity>
class SpscRing {
public:
    static_assert((kCapacity & (kCapacity - 1)) == 0, "capacity must be a power of two");

    bool init() noexcept {
        slots = new (std::nothrow) T[kCapacity];
        head.store(0, std::memory_order_relaxed);
        tail.store(0, std::memory_order_relaxed);
        return slots != nullptr;
    }

    void destroy() noexcept {
        delete[] slots;
        slots = nullptr;
    }

    bool push(const T &value) noexcept {
        const uint32_t t = tail.load(std::memory_order_relaxed);
        const uint32_t next = (t + 1) & (kCapacity - 1);
        const uint32_t h = head.load(std::memory_order_acquire);
        if (next == h) return false;
        slots[t] = value;
        tail.store(next, std::memory_order_release);
        return true;
    }

    bool pop(T &value) noexcept {
        const uint32_t h = head.load(std::memory_order_relaxed);
        const uint32_t t = tail.load(std::memory_order_acquire);
        if (h == t) return false;
        value = slots[h];
        head.store((h + 1) & (kCapacity - 1), std::memory_order_release);
        return true;
    }

    bool empty() const noexcept {
        return head.load(std::memory_order_acquire) == tail.load(std::memory_order_acquire);
    }

    T *slots = nullptr;
    std::atomic<uint32_t> head{0};
    std::atomic<uint32_t> tail{0};
};

struct PatternData {
    uint32_t lengthTicks = 3840;
    uint32_t count = 0;
    SDEvent *events = nullptr;
};

struct SectionList {
    uint32_t count = 0;
    SDSection *sections = nullptr;
};

enum class CmdKind : uint8_t {
    SetPadBuffer,
    SetPadParams,
    SetMaster,
    SetPattern,
    SetSections,
    SetMode,
    SelectPattern,
    SetTempo,
    SetSwing,
    SetMetronome,
    SetSeed,
    Play,
    Stop,
    Locate,
    LocateSection,
    AllNotesOff,
    DeckSetBuffer,
    DeckPlay,
    DeckSetRange,
    DeckStop,
    DeckSetGain,
    DeckSetPitch,
    Trigger,
    Release,
};

struct PadBufferPayload {
    uint32_t pad;
    const float *left;
    const float *right;
    uint32_t frames;
    double sampleRate;
    uint64_t token;
};

struct PadParamsPayload {
    uint32_t pad;
    SDPadParams params;
};

struct PatternPayload {
    uint32_t slot;
    PatternData *pattern;
};

struct SelectPayload {
    uint32_t slot;
    bool immediately;
};

struct MetronomePayload {
    bool enabled;
    float gain;
};

struct DeckBufferPayload {
    const float *left;
    const float *right;
    uint32_t frames;
    double sampleRate;
    uint64_t token;
};

struct DeckPlayPayload {
    double from;
    double to;
    bool loop;
};

struct PerformancePayload {
    uint32_t lane;
    uint32_t pad;
    float velocity;
    float semitones;
};

struct Command {
    CmdKind kind = CmdKind::Stop;
    union {
        PadBufferPayload padBuffer;
        PadParamsPayload padParams;
        SDMasterParams master;
        PatternPayload pattern;
        SectionList *sections;
        int32_t mode;
        SelectPayload select;
        double bpm;
        float swing;
        MetronomePayload metronome;
        uint64_t seed;
        uint32_t countIn;
        double tick;
        uint32_t sectionIndex;
        DeckBufferPayload deckBuffer;
        DeckPlayPayload deckPlay;
        float deckGain;
        float deckPitch;
        PerformancePayload perf;
    };
};

struct RetiredObject {
    uint8_t kind = 0; // 0 pattern, 1 sections
    void *ptr = nullptr;
};

struct TokenEntry {
    uint64_t token = 0;
    uint32_t refs = 0;
    bool occupied = false;
    bool ready = false;
};

struct BufferView {
    const float *left = nullptr;
    const float *right = nullptr;
    uint32_t frames = 0;
    double sampleRate = 48000.0;
    uint64_t token = 0;
    int tokenSlot = -1;
    bool valid = false;
    bool mono = true;
};

struct Smooth {
    float value = 0.0f;
    float target = 0.0f;
    float step = 0.0f;
    int remaining = 0;

    void snap(float v) noexcept {
        if (!std::isfinite(v)) v = 0.0f;
        value = target = v;
        step = 0.0f;
        remaining = 0;
    }

    void setTarget(float v, int frames) noexcept {
        if (!std::isfinite(v)) v = 0.0f;
        if (std::fabs(v - target) <= 1e-7f * (1.0f + std::fabs(target))) return;
        target = v;
        if (frames <= 0) {
            snap(v);
            return;
        }
        remaining = frames;
        step = (target - value) / static_cast<float>(frames);
    }

    inline float next() noexcept {
        if (remaining > 0) {
            value += step;
            --remaining;
            if (remaining == 0) value = target;
        }
        return value;
    }

    inline void skip(int frames) noexcept {
        if (remaining <= 0 || frames <= 0) return;
        if (frames >= remaining) {
            value = target;
            remaining = 0;
        } else {
            value += step * static_cast<float>(frames);
            remaining -= frames;
        }
    }
};

struct SmoothD {
    double value = 0.0;
    double target = 0.0;
    double step = 0.0;
    int remaining = 0;

    void snap(double v) noexcept {
        if (!std::isfinite(v)) v = 0.0;
        value = target = v;
        step = 0.0;
        remaining = 0;
    }

    void setTarget(double v, int frames) noexcept {
        if (!std::isfinite(v)) v = 0.0;
        if (std::fabs(v - target) <= 1e-9 * (1.0 + std::fabs(target))) return;
        target = v;
        if (frames <= 0) {
            snap(v);
            return;
        }
        remaining = frames;
        step = (target - value) / static_cast<double>(frames);
    }

    inline double next() noexcept {
        if (remaining > 0) {
            value += step;
            --remaining;
            if (remaining == 0) value = target;
        }
        return value;
    }

    inline void skip(int frames) noexcept {
        if (remaining <= 0 || frames <= 0) return;
        if (frames >= remaining) {
            value = target;
            remaining = 0;
        } else {
            value += step * static_cast<double>(frames);
            remaining -= frames;
        }
    }
};

struct SvfState {
    float ic1[2]{0.0f, 0.0f};
    float ic2[2]{0.0f, 0.0f};
};

struct PadState {
    BufferView buffer;
    SDPadParams params;
};

struct PadTargets {
    float gain = 1.0f;
    float panL = 0.70710678f;
    float panR = 0.70710678f;
    float cutoffG = 3.73205f;
    float resK = 2.0f;
    float drive = 0.0f;
    float crush = 0.0f;
    float delaySend = 0.0f;
    float reverbSend = 0.0f;
    bool muted = false;
};

struct Voice {
    bool active = false;
    bool tail = false;
    int pad = -1;
    uint8_t lane = 0;
    uint32_t playMode = SD_PLAY_ONE_SHOT;
    bool reverse = false;
    float eventSemitones = 0.0f;
    float velocityGain = 1.0f;
    uint64_t serial = 0;
    uint64_t tag = 0;

    BufferView buffer;
    double startF = 0.0;
    double endF = 0.0;
    double pos = 0.0;      // read offset from region start (or from end for reverse)
    double xfadeFrames = 0.0;

    float env = 1.0f;
    float attackInc = 0.0f;
    bool releasing = false;
    int relRemaining = 0;
    float relStep = 0.0f;
    bool forcedFade = false;
    int fadeRemaining = 0;
    float fadeGain = 1.0f;
    float fadeStep = 0.0f;

    Smooth gain;
    Smooth panL;
    Smooth panR;
    Smooth delaySend;
    Smooth reverbSend;
    Smooth cutoffG;
    Smooth resK;
    Smooth drive;
    Smooth crush;
    Smooth filterMix;
    Smooth stepSmooth;

    uint32_t filterType = SD_FILTER_OFF;
    uint32_t wantedFilterType = SD_FILTER_OFF;
    SvfState svf;

    double crushCounter = 0.0;
    float heldL = 0.0f;
    float heldR = 0.0f;

    int tokenSlot = -1;
};

struct ClickVoice {
    bool active = false;
    double phase = 0.0;
    double phaseInc = 0.0;
    float env = 0.0f;
    float decay = 0.0f;
    float gain = 0.0f;
};

struct DeckReader {
    bool active = false;
    bool fadingOut = false;
    bool loop = false;
    BufferView buffer;
    double from = 0.0;
    double to = 0.0;
    double pos = 0.0;      // read offset from `from`
    double xfadeFrames = 0.0;
    float env = 0.0f;
    float envStep = 0.0f;
    uint64_t serial = 0;
    int tokenSlot = -1;
};

struct DeckState {
    BufferView attached;
    DeckReader readers[kMaxDeckReaders];
    Smooth gain;
    Smooth pitch;
    uint64_t nextSerial = 1;
};

struct PendingTrigger {
    double absTick = 0.0;
    uint64_t order = 0;
    uint64_t tag = 0;
    uint32_t pad = 0;
    float velocity = 0.0f;
    float semitones = 0.0f;
    uint8_t lane = SD_LANE_SEQUENCER;
};

struct PendingRelease {
    double absTick = 0.0;
    uint64_t order = 0;
    uint64_t tag = 0;
    uint32_t pad = 0;
    float semitones = 0.0f;
    uint8_t lane = SD_LANE_SEQUENCER;
};

struct TransportState {
    bool playing = false;
    bool running = false;
    bool countIn = false;
    int countInTotal = 0;
    double countInPos = 0.0;
    double countInPosComp = 0.0;
    int countInBeatFired = 0;
    double patternPos = 0.0;
    double patternPosComp = 0.0;
    double absTick = 0.0;
    double absTickComp = 0.0;
    double lastEventPos = -1.0;
    int activeSlot = 0;
    int selectedSlot = 0;
    int queuedSlot = -1;
    double queuedAtAbs = 0.0;
    int mode = SD_MODE_PATTERN;
    int sectionIndex = 0;
    int sectionRepeat = 0;
    bool songFinished = false;
    double bpm = 120.0;
    double swing = 0.5;
    double ticksPerFrame = 0.04;
    bool metronomeEnabled = false;
    float metronomeGain = 0.5f;
    double nextMetronomeAbs = 0.0;
    uint32_t nextEventIdx = 0;
    uint64_t rngState = 1;
    uint64_t seed = 1;
    uint64_t nextTag = 1;
    uint64_t nextOrder = 1;
};

struct ReverbState {
    float *lines = nullptr;
    float *diffL = nullptr;
    float *diffR = nullptr;
    int lineCapacity = 0;
    int diffCapacity = 0;
    int writeIndex = 0;
    int diffIndex[4]{0, 0, 0, 0};
    int diffLen[4]{0, 0, 0, 0};
    float lp[8]{};
    double baseMs[8] = {29.7, 33.1, 37.9, 41.3, 47.7, 53.1, 59.9, 67.3};
    Smooth size;
    Smooth dampCoef;
    bool awake = false;
    int silentSamples = 0;
    bool clearing = false;
    int clearCursor = 0;
};

struct DelayState {
    float *lineL = nullptr;
    float *lineR = nullptr;
    int capacity = 0;
    int writeIndex = 0;
    SmoothD delaySamples;
    Smooth feedback;
    Smooth toneCoef;
    float lpL = 0.0f;
    float lpR = 0.0f;
    bool awake = false;
    int silentSamples = 0;
    bool clearing = false;
    int clearCursor = 0;
};

struct LimiterState {
    float *delayL = nullptr;
    float *delayR = nullptr;
    float *req = nullptr;
    int capacity = 0;
    int lookahead = 0;
    uint64_t seq = 0;
    float gain = 1.0f;
    float releaseStep = 0.0f;
    int active = 0;
    Smooth blend;
    float ceiling = static_cast<float>(kCeiling);
    bool awake = false;
    int silentSamples = 0;
};

struct MasterState {
    SDMasterParams params;
    Smooth gain;
    Smooth dj;
    Smooth compAmount;
    float compEnvDb = -120.0f;
    float compGain = 1.0f;
    float compReduction = 1.0f;
    float compAttackCoef = 0.99792f;
    float compReleaseCoef = 0.999826f;
    float compCachedA = -1.0f;
    float compCachedThreshold = 0.0f;
    float compCachedInvRatio = 0.0f;
    float compCachedMakeUp = 1.0f;
    float djCachedVal = 0.0f;
    float djCachedG = 0.0f;
    float djCachedA = 0.0f;
    bool djCachedLowPass = false;
    bool djHasCache = false;
    bool djHasState = false;
    double delayTargetSamples = 36000.0;
    SvfState djSvf;
    DelayState delay;
    ReverbState reverb;
    LimiterState limiter;
    bool limiterOn = false;
};

struct StatusStore {
    std::atomic<uint64_t> seq{0};
    std::atomic<double> tick{0.0};
    std::atomic<double> absoluteTick{0.0};
    std::atomic<double> deckFrame{-1.0};
    std::atomic<int32_t> patternSlot{-1};
    std::atomic<int32_t> queuedPatternSlot{-1};
    std::atomic<int32_t> sectionIndex{-1};
    std::atomic<int32_t> sectionRepeat{0};
    std::atomic<int32_t> countInBeatsLeft{0};
    std::atomic<uint32_t> activeVoices{0};
    std::atomic<uint32_t> droppedCommands{0};
    std::atomic<float> masterPeakL{0.0f};
    std::atomic<float> masterPeakR{0.0f};
    std::atomic<float> gainReductionDb{0.0f};
    std::atomic<float> renderLoad{0.0f};
    std::atomic<float> padPeak[SD_PAD_COUNT];
    std::atomic<float> padPlayhead[SD_PAD_COUNT];
    std::atomic<bool> playing{false};
    std::atomic<bool> songFinished{false};
};

struct EngineState {
    double sampleRate = 48000.0;
    uint32_t maxFrames = 4096;
    double nsPerTick = 1.0;

    SpscRing<Command, 4096> controlRing;
    SpscRing<Command, 4096> midiRing;
    SpscRing<SDHit, 65536> hitRing;
    SpscRing<uint64_t, 4096> tokenRing;
    SpscRing<RetiredObject, 2048> retiredRing;
    std::atomic<uint32_t> droppedCommands{0};
    std::atomic<float> bendTarget{0.0f};

    PadState pads[SD_PAD_COUNT];
    PadTargets targets[SD_PAD_COUNT];
    Voice voices[kMaxVoices];
    Voice tails[kMaxTails];
    PatternData *patterns[kMaxPatternSlots]{};
    SectionList *sections = nullptr;

    TokenEntry tokens[kMaxTokenRefs];
    TransportState transport;
    MasterState master;
    DeckState deck;
    ClickVoice clicks[4];
    PendingTrigger triggers[kMaxPendingTriggers];
    int triggerCount = 0;
    PendingRelease releases[kMaxPendingReleases];
    int releaseCount = 0;

    float sincTable[4097]{};
    float windowTable[2049]{};
    float crushLevels[1025]{};
    float crushInvLevels[1025]{};
    double sincMax = 32.0;

    uint64_t triggerSerial = 1;
    uint64_t attachmentSerial = 1;
    Smooth bend;

    StatusStore status;

    float meterMasterL = 0.0f;
    float meterMasterR = 0.0f;
    float chunkMasterL = 0.0f;
    float chunkMasterR = 0.0f;
    float meterPadPeak[SD_PAD_COUNT]{};
    float chunkPadPeak[SD_PAD_COUNT]{};
    float meterMinGain = 1.0f;
    float chunkMinGain = 1.0f;
    float meterGainReduction = 0.0f;
    float renderLoad = 0.0f;
    bool renderedAnyBlock = false;
    bool tokensDirty = false;
    double deckFrameNow = -1.0;

    uint64_t activeVoiceMask = 0;
    uint64_t activeTailMask[3]{0, 0, 0};
    uint8_t activeClickMask = 0;
    uint8_t activeDeckMask = 0;
    bool metersNonZero = false;
    bool statusPublishedIdle = false;
    std::atomic<bool> idleFlag{true};
};

inline void setVoiceBit(EngineState &e, int idx) noexcept {
    if (idx >= 0 && idx < kMaxVoices) e.activeVoiceMask |= (1ull << idx);
}
inline void clearVoiceBit(EngineState &e, int idx) noexcept {
    if (idx >= 0 && idx < kMaxVoices) e.activeVoiceMask &= ~(1ull << idx);
}
inline void setTailBit(EngineState &e, int idx) noexcept {
    if (idx >= 0 && idx < kMaxTails) e.activeTailMask[idx >> 6] |= (1ull << (idx & 63));
}
inline void clearTailBit(EngineState &e, int idx) noexcept {
    if (idx >= 0 && idx < kMaxTails) e.activeTailMask[idx >> 6] &= ~(1ull << (idx & 63));
}
inline bool hasActiveTails(const EngineState &e) noexcept {
    return (e.activeTailMask[0] | e.activeTailMask[1] | e.activeTailMask[2]) != 0;
}
inline void setClickBit(EngineState &e, int idx) noexcept {
    if (idx >= 0 && idx < 4) e.activeClickMask |= static_cast<uint8_t>(1u << idx);
}
inline void clearClickBit(EngineState &e, int idx) noexcept {
    if (idx >= 0 && idx < 4) e.activeClickMask &= static_cast<uint8_t>(~(1u << idx));
}
inline void setDeckBit(EngineState &e, int idx) noexcept {
    if (idx >= 0 && idx < kMaxDeckReaders) e.activeDeckMask |= static_cast<uint8_t>(1u << idx);
}
inline void clearDeckBit(EngineState &e, int idx) noexcept {
    if (idx >= 0 && idx < kMaxDeckReaders) e.activeDeckMask &= static_cast<uint8_t>(~(1u << idx));
}

inline float sanitizeFloat(float x, float fallback = 0.0f) noexcept {
    return std::isfinite(x) ? x : fallback;
}

inline double sanitizeDouble(double x, double fallback = 0.0) noexcept {
    return std::isfinite(x) ? x : fallback;
}

inline float clampf(float x, float lo, float hi) noexcept {
    return x < lo ? lo : (x > hi ? hi : x);
}

inline double clampd(double x, double lo, double hi) noexcept {
    return x < lo ? lo : (x > hi ? hi : x);
}

inline float flushDenormal(float x) noexcept {
    if (!std::isfinite(x)) return 0.0f;
    return std::fabs(x) < 1e-25f ? 0.0f : x;
}

inline void compensatedAdd(double &sum, double &compensation, double value) noexcept {
    const double adjusted = value - compensation;
    const double next = sum + adjusted;
    compensation = (next - sum) - adjusted;
    sum = next;
}

inline float cleanSample(float x) noexcept {
    if (!std::isfinite(x)) return 0.0f;
    return flushDenormal(clampf(x, -32.0f, 32.0f));
}

inline float fastTanh(float x) noexcept {
    if (!std::isfinite(x)) return 0.0f;
    x = clampf(x, -4.0f, 4.0f);
    const float x2 = x * x;
    return clampf(x * (27.0f + x2) / (27.0f + 9.0f * x2), -1.0f, 1.0f);
}

inline SDPadParams defaultPadParams() noexcept {
    SDPadParams p{};
    p.startFrame = 0.0;
    p.endFrame = 0.0;
    p.gain = 1.0f;
    p.pan = 0.0f;
    p.semitones = 0.0f;
    p.attackMs = 0.0f;
    p.releaseMs = 12.0f;
    p.cutoffHz = 20000.0f;
    p.resonance = 0.0f;
    p.drive = 0.0f;
    p.crush = 0.0f;
    p.delaySend = 0.0f;
    p.reverbSend = 0.0f;
    p.velocitySensitivity = 0.0f;
    p.playMode = SD_PLAY_ONE_SHOT;
    p.filterType = SD_FILTER_OFF;
    p.chokeGroup = 0;
    p.reverse = false;
    p.mono = true;
    p.mute = false;
    p.solo = false;
    return p;
}

inline SDMasterParams defaultMasterParams() noexcept {
    SDMasterParams p{};
    p.gain = 1.0f;
    p.delayBeats = 0.75f;
    p.delayFeedback = 0.35f;
    p.delayTone = 0.5f;
    p.reverbSize = 0.45f;
    p.reverbDamping = 0.5f;
    p.compressor = 0.0f;
    p.djFilter = 0.0f;
    p.limiter = false;
    return p;
}

inline float panGainL(float pan) noexcept {
    return std::cos((clampf(pan, -1.0f, 1.0f) + 1.0f) * 0.7853981633974483f);
}

inline float panGainR(float pan) noexcept {
    return std::sin((clampf(pan, -1.0f, 1.0f) + 1.0f) * 0.7853981633974483f);
}

inline float cutoffToG(float hz, double sampleRate) noexcept {
    const double maxHz = std::max(20.0, sampleRate * 0.45);
    const double f = clampd(static_cast<double>(hz), 20.0, maxHz);
    return static_cast<float>(std::tan(3.14159265358979323846 * f / sampleRate));
}

inline float resonanceToK(float resonance) noexcept {
    return 2.0f * (1.0f - 0.99f * clampf(resonance, 0.0f, 1.0f));
}

inline void computeTargets(EngineState &e) noexcept {
    bool anySolo = false;
    for (int i = 0; i < SD_PAD_COUNT; ++i) {
        if (e.pads[i].params.solo) {
            anySolo = true;
            break;
        }
    }
    for (int i = 0; i < SD_PAD_COUNT; ++i) {
        const SDPadParams &p = e.pads[i].params;
        PadTargets &t = e.targets[i];
        t.muted = p.mute || (anySolo && !p.solo);
        t.gain = t.muted ? 0.0f : p.gain;
        t.panL = panGainL(p.pan);
        t.panR = panGainR(p.pan);
        t.cutoffG = cutoffToG(p.cutoffHz, e.sampleRate);
        t.resK = resonanceToK(p.resonance);
        t.drive = p.drive;
        t.crush = p.crush;
        t.delaySend = p.delaySend;
        t.reverbSend = p.reverbSend;
    }
}

int acquireToken(SDEngine &e, uint64_t token) noexcept;
void releaseTokenRef(SDEngine &e, int slot) noexcept;
void flushReadyTokens(SDEngine &e) noexcept;
BufferView makeBufferView(const float *left, const float *right, uint32_t frames, double sampleRate,
                          uint64_t token, int tokenSlot) noexcept;
void pushHit(SDEngine &e, const SDHit &hit) noexcept;

int declickFrames(const SDEngine &e) noexcept;
int releaseFrames(const SDEngine &e, float releaseMs) noexcept;
int smoothFrames(const SDEngine &e) noexcept;
void initStatusStore(StatusStore &s) noexcept;
void publishStatus(SDEngine &e) noexcept;
bool renderBlock(SDEngine &e, float *outL, float *outR, uint32_t frames) noexcept;
void processPendingCommandsOnly(SDEngine &e) noexcept;
bool isEngineIdle(const SDEngine &e) noexcept;

} // namespace sampler

struct SDEngine : sampler::EngineState {};
