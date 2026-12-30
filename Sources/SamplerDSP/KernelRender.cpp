#include "SamplerDSP.h"
#include "KernelInternal.hpp"

#include <algorithm>
#include <cmath>
#include <climits>
#include <cstring>

#ifdef __APPLE__
#include <mach/mach_time.h>
#endif

using namespace sampler;

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kHalfPi = 1.5707963267948966;
constexpr double kBarTicks = 3840.0;
constexpr double kBeatTicks = 960.0;
constexpr double kSwingUnit = 480.0;
constexpr double kSwingHalf = 240.0;
constexpr double kTicksPerQuarter = 960.0;
constexpr float kReverbSigns[8] = {1.0f, -1.0f, 1.0f, -1.0f, 1.0f, -1.0f, 1.0f, -1.0f};

double readClockTicks() noexcept {
#ifdef __APPLE__
    return static_cast<double>(mach_absolute_time());
#else
    struct timespec ts {};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<double>(ts.tv_sec) * 1e9 + static_cast<double>(ts.tv_nsec);
#endif
}

inline int clampIndex(int index, uint32_t frames) noexcept {
    if (index < 0) return 0;
    const int maxIndex = static_cast<int>(frames) - 1;
    return index > maxIndex ? maxIndex : index;
}

inline float lookupSinc(const SDEngine &e, double x) noexcept {
    const double pos = std::fabs(x) * (4096.0 / e.sincMax);
    if (pos >= 4096.0) return 0.0f;
    const int i = static_cast<int>(pos);
    const float frac = static_cast<float>(pos - static_cast<double>(i));
    return e.sincTable[i] + frac * (e.sincTable[i + 1] - e.sincTable[i]);
}

inline float lookupWindow(const SDEngine &e, double u) noexcept {
    const double pos = clampd(u, 0.0, 1.0) * 2048.0;
    int i = static_cast<int>(pos);
    if (i >= 2048) return e.windowTable[2048];
    if (i < 0) i = 0;
    const float frac = static_cast<float>(pos - static_cast<double>(i));
    return e.windowTable[i] + frac * (e.windowTable[i + 1] - e.windowTable[i]);
}

inline float readHermite(const float *data, uint32_t frames, double pos) noexcept {
    if (frames == 0) return 0.0f;
    const int i = static_cast<int>(std::floor(pos));
    const float f = static_cast<float>(pos - static_cast<double>(i));
    const float y0 = data[clampIndex(i - 1, frames)];
    const float y1 = data[clampIndex(i, frames)];
    const float y2 = data[clampIndex(i + 1, frames)];
    const float y3 = data[clampIndex(i + 2, frames)];
    const float c0 = -0.5f * y0 + 1.5f * y1 - 1.5f * y2 + 0.5f * y3;
    const float c1 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
    const float c2 = -0.5f * y0 + 0.5f * y2;
    const float out = ((c0 * f + c1) * f + c2) * f + y1;
    return flushDenormal(clampf(sanitizeFloat(out), -32.0f, 32.0f));
}

inline void readBandLimited(const SDEngine &e, const BufferView &b, double pos, double step,
                            int half, float &outL, float &outR) noexcept {
    const int center = static_cast<int>(std::floor(pos));
    const double frac = pos - static_cast<double>(center);
    const double fc = 0.48 / step;
    const double xScale = 2.0 * fc;
    const float xScaleF = static_cast<float>(xScale);
    const double invHalf = 1.0 / static_cast<double>(half);
    const double halfD = static_cast<double>(half);
    const double sincPosScale = xScale * (4096.0 / e.sincMax);
    const bool inBounds = (center - half + 1 >= 0)
        && (center + half < static_cast<int>(b.frames));
    const float *sincTable = e.sincTable;
    const float *winTable = e.windowTable;
    const float *srcL = b.left;

    float sumL = 0.0f;
    float sumR = 0.0f;
    float wsum = 0.0f;

    auto tapWeight = [&](double d) noexcept -> float {
        const double ad = std::fabs(d);
        if (ad >= halfD) return 0.0f;
        const double sp = ad * sincPosScale;
        if (sp >= 4096.0) return 0.0f;
        const int si = static_cast<int>(sp);
        const float sf = static_cast<float>(sp - static_cast<double>(si));
        const float sincVal = sincTable[si] + sf * (sincTable[si + 1] - sincTable[si]);

        const double wp = 1024.0 * (1.0 + d * invHalf);
        int wi = static_cast<int>(wp);
        float winVal;
        if (wi >= 2048) winVal = winTable[2048];
        else if (wi < 0) winVal = winTable[0];
        else {
            const float wf = static_cast<float>(wp - static_cast<double>(wi));
            winVal = winTable[wi] + wf * (winTable[wi + 1] - winTable[wi]);
        }
        return xScaleF * sincVal * winVal;
    };

    if (b.mono) {
        if (inBounds) {
            for (int k = -half + 1; k <= half; ++k) {
                const float w = tapWeight(static_cast<double>(k) - frac);
                sumL += w * srcL[center + k];
                wsum += w;
            }
        } else {
            for (int k = -half + 1; k <= half; ++k) {
                const float w = tapWeight(static_cast<double>(k) - frac);
                sumL += w * srcL[clampIndex(center + k, b.frames)];
                wsum += w;
            }
        }
        if (std::fabs(wsum) < 1e-9f) {
            outL = readHermite(srcL, b.frames, pos);
            outR = outL;
            return;
        }
        outL = flushDenormal(clampf(sanitizeFloat(sumL / wsum), -32.0f, 32.0f));
        outR = outL;
        return;
    }

    const float *srcR = b.right;
    if (inBounds) {
        for (int k = -half + 1; k <= half; ++k) {
            const float w = tapWeight(static_cast<double>(k) - frac);
            const int idx = center + k;
            sumL += w * srcL[idx];
            sumR += w * srcR[idx];
            wsum += w;
        }
    } else {
        for (int k = -half + 1; k <= half; ++k) {
            const float w = tapWeight(static_cast<double>(k) - frac);
            const int idx = clampIndex(center + k, b.frames);
            sumL += w * srcL[idx];
            sumR += w * srcR[idx];
            wsum += w;
        }
    }
    if (std::fabs(wsum) < 1e-9f) {
        outL = readHermite(srcL, b.frames, pos);
        outR = readHermite(srcR, b.frames, pos);
        return;
    }
    const float inv = 1.0f / wsum;
    outL = flushDenormal(clampf(sanitizeFloat(sumL * inv), -32.0f, 32.0f));
    outR = flushDenormal(clampf(sanitizeFloat(sumR * inv), -32.0f, 32.0f));
}

inline void readBuffer(const SDEngine &e, const BufferView &b, double pos, double step,
                       float &outL, float &outR) noexcept {
    if (!b.valid || b.frames == 0 || b.left == nullptr) {
        outL = 0.0f;
        outR = 0.0f;
        return;
    }
    if (step <= 1.02) {
        outL = readHermite(b.left, b.frames, pos);
        outR = b.mono ? outL : readHermite(b.right, b.frames, pos);
        return;
    }
    int half = 48;
    if (step <= 1.5) half = 16;
    else if (step <= 2.5) half = 32;
    readBandLimited(e, b, pos, step, half, outL, outR);
}

inline float smoothToneCoef(float tone, double sampleRate) noexcept {
    const double t = clampd(static_cast<double>(tone), 0.0, 1.0);
    const double hz = 150.0 + 19500.0 * t * t;
    return static_cast<float>(1.0 - std::exp(-2.0 * kPi * hz / sampleRate));
}

inline float smoothReverbDamp(float damping) noexcept {
    return 0.12f + 0.88f * (1.0f - clampf(damping, 0.0f, 1.0f));
}

double patternLength(const SDEngine &e, int slot) noexcept {
    if (slot >= 0 && slot < kMaxPatternSlots) {
        const PatternData *p = e.patterns[slot];
        if (p && p->lengthTicks > 0) return static_cast<double>(p->lengthTicks);
    }
    return kBarTicks;
}

double computeDeckFrame(const SDEngine &e) noexcept {
    if (e.activeDeckMask == 0) return -1.0;
    double best = -1.0;
    uint64_t newest = 0;
    uint8_t mask = e.activeDeckMask;
    while (mask) {
        const int i = __builtin_ctz(mask);
        mask &= static_cast<uint8_t>(mask - 1);
        const DeckReader &r = e.deck.readers[i];
        if (!r.active) continue;
        if (r.serial >= newest) {
            newest = r.serial;
            best = clampd(r.from + r.pos, r.from, std::max(r.from, r.to - 1.0));
        }
    }
    return best;
}

void finishVoice(SDEngine &e, Voice &v) noexcept {
    if (!v.active) return;
    if (v.tokenSlot >= 0) {
        releaseTokenRef(e, v.tokenSlot);
        v.tokenSlot = -1;
    }
    if (!v.tail) {
        clearVoiceBit(e, static_cast<int>(&v - e.voices));
    } else {
        clearTailBit(e, static_cast<int>(&v - e.tails));
    }
    v.active = false;
}

void finishDeckReader(SDEngine &e, DeckReader &r) noexcept {
    if (!r.active) return;
    if (r.tokenSlot >= 0) {
        releaseTokenRef(e, r.tokenSlot);
        r.tokenSlot = -1;
    }
    clearDeckBit(e, static_cast<int>(&r - e.deck.readers));
    r = DeckReader{};
}

int acquireTailSlot(SDEngine &e) noexcept {
    for (int i = 0; i < kMaxTails; ++i) {
        if (!e.tails[i].active) return i;
    }
    int best = 0;
    int bestRemain = INT_MAX;
    for (int i = 0; i < kMaxTails; ++i) {
        const Voice &t = e.tails[i];
        int remain = t.fadeRemaining > 0 ? t.fadeRemaining : t.relRemaining;
        if (remain < bestRemain) {
            bestRemain = remain;
            best = i;
        }
    }
    finishVoice(e, e.tails[best]);
    e.tails[best] = Voice{};
    return best;
}

void moveVoiceToTail(SDEngine &e, int idx) noexcept {
    if (idx < 0 || idx >= kMaxVoices) return;
    Voice &src = e.voices[idx];
    if (!src.active) return;
    const int t = acquireTailSlot(e);
    Voice moved = src;
    moved.tail = true;
    moved.forcedFade = true;
    moved.releasing = false;
    moved.relRemaining = 0;
    moved.relStep = 0.0f;
    moved.attackInc = 0.0f;
    moved.fadeGain = 1.0f;
    moved.fadeRemaining = std::max(1, declickFrames(e));
    moved.fadeStep = -1.0f / static_cast<float>(moved.fadeRemaining);
    e.tails[t] = moved;
    setTailBit(e, t);
    src = Voice{};
    clearVoiceBit(e, idx);
}

int chooseStealVictim(const SDEngine &e) noexcept {
    int quietestReleasing = -1;
    float quietestAmp = 1e30f;
    uint64_t quietestSerial = UINT64_MAX;
    int oldest = -1;
    uint64_t oldestSerial = UINT64_MAX;
    for (int i = 0; i < kMaxVoices; ++i) {
        const Voice &v = e.voices[i];
        if (!v.active) continue;
        if (v.releasing) {
            const float amp = v.env * v.fadeGain * v.gain.value * v.velocityGain;
            if (amp < quietestAmp - 1e-12f
                || (std::fabs(amp - quietestAmp) <= 1e-12f && v.serial < quietestSerial)) {
                quietestAmp = amp;
                quietestReleasing = i;
                quietestSerial = v.serial;
            }
        }
        if (v.serial < oldestSerial) {
            oldestSerial = v.serial;
            oldest = i;
        }
    }
    return quietestReleasing >= 0 ? quietestReleasing : oldest;
}

void emitHit(SDEngine &e, uint32_t pad, uint8_t lane, float velocity, float semitones,
             bool isRelease) noexcept {
    const TransportState &t = e.transport;
    SDHit hit{};
    hit.tick = t.running ? t.patternPos : 0.0;
    hit.absoluteTick = t.playing ? t.absTick : 0.0;
    hit.deckFrame = computeDeckFrame(e);
    hit.velocity = velocity;
    hit.semitones = semitones;
    hit.patternSlot = t.playing ? t.activeSlot : -1;
    hit.pad = static_cast<uint16_t>(pad < SD_PAD_COUNT ? pad : 0);
    hit.lane = lane;
    hit.isRelease = isRelease;
    hit.transportPlaying = t.running;
    pushHit(e, hit);
}

void startRelease(SDEngine &e, Voice &v) noexcept {
    if (!v.active || v.tail) return;
    if (v.playMode == SD_PLAY_ONE_SHOT) return;
    if (v.releasing) return;
    v.releasing = true;
    v.attackInc = 0.0f;
    v.relRemaining = releaseFrames(e, e.pads[v.pad].params.releaseMs);
    if (v.env <= 1e-6f) {
        v.env = 0.0f;
        v.relStep = 0.0f;
        v.relRemaining = 1;
    } else {
        v.relStep = v.env / static_cast<float>(v.relRemaining);
    }
}

void activateVoice(SDEngine &e, uint32_t pad, uint8_t lane, float velocity, float semitones,
                   uint64_t tag) noexcept {
    if (pad >= SD_PAD_COUNT) return;
    const SDPadParams &params = e.pads[pad].params;
    const BufferView buf = e.pads[pad].buffer;
    if (!buf.valid || buf.frames == 0) return;

    const double frames = static_cast<double>(buf.frames);
    const double s = clampd(params.startFrame, 0.0, frames);
    const double en = params.endFrame <= 0.0 ? frames : clampd(params.endFrame, s, frames);
    if (en - s < 1.0 / 16.0) return;

    const bool mono = params.mono;
    const int group = params.chokeGroup;
    if (mono || group > 0) {
        for (int i = 0; i < kMaxVoices; ++i) {
            Voice &v = e.voices[i];
            if (!v.active) continue;
            const bool monoHit = mono && v.pad == static_cast<int>(pad);
            const bool chokeHit = group > 0 && v.pad != static_cast<int>(pad)
                && e.pads[v.pad].params.chokeGroup == group;
            if (monoHit || chokeHit) moveVoiceToTail(e, i);
        }
    }

    int slot = -1;
    for (int i = 0; i < kMaxVoices; ++i) {
        if (!e.voices[i].active) {
            slot = i;
            break;
        }
    }
    if (slot < 0) {
        const int victim = chooseStealVictim(e);
        if (victim >= 0) moveVoiceToTail(e, victim);
        for (int i = 0; i < kMaxVoices; ++i) {
            if (!e.voices[i].active) {
                slot = i;
                break;
            }
        }
    }
    if (slot < 0) return;

    Voice &v = e.voices[slot];
    v = Voice{};
    v.active = true;
    setVoiceBit(e, slot);
    v.tail = false;
    v.pad = static_cast<int>(pad);
    v.lane = lane;
    v.playMode = params.playMode;
    v.reverse = params.reverse;
    v.eventSemitones = semitones;
    v.velocityGain = clampf(1.0f - params.velocitySensitivity * (1.0f - clampf(velocity, 0.0f, 1.0f)),
                            0.0f, 1.0f);
    v.serial = e.triggerSerial++;
    v.tag = tag;
    v.buffer = buf;
    v.startF = s;
    v.endF = en;
    v.pos = 0.0;
    const double L = en - s;
    const double totalSemis = clampd(static_cast<double>(params.semitones)
                                         + static_cast<double>(semitones), -48.0, 48.0);
    const double step = clampd(buf.sampleRate / e.sampleRate * std::exp2(totalSemis / 12.0),
                               1.0 / 16.0, 16.0);
    v.xfadeFrames = params.playMode == SD_PLAY_LOOP
        ? std::min(step * e.sampleRate * 0.005, L * 0.25) : 0.0;
    v.stepSmooth.snap(static_cast<float>(step));

    if (params.attackMs > 0.001f) {
        v.env = 0.0f;
        v.attackInc = 1.0f / static_cast<float>(params.attackMs * 0.001 * e.sampleRate);
    } else {
        v.env = 1.0f;
        v.attackInc = 0.0f;
    }
    v.fadeGain = 1.0f;

    const PadTargets &t = e.targets[pad];
    v.gain.snap(t.gain);
    v.panL.snap(t.panL);
    v.panR.snap(t.panR);
    v.delaySend.snap(t.delaySend);
    v.reverbSend.snap(t.reverbSend);
    v.cutoffG.snap(t.cutoffG);
    v.resK.snap(t.resK);
    v.drive.snap(t.drive);
    v.crush.snap(t.crush);
    v.filterType = params.filterType;
    v.wantedFilterType = params.filterType;
    v.filterMix.snap(1.0f);
    v.svf = SvfState{};
    v.crushCounter = 0.0;
    v.tokenSlot = acquireToken(e, buf.token);
}

void triggerSound(SDEngine &e, uint32_t pad, uint8_t lane, float velocity, float semitones,
                  uint64_t tag) noexcept {
    if (pad >= SD_PAD_COUNT) return;
    emitHit(e, pad, lane, velocity, semitones, false);
    activateVoice(e, pad, lane, velocity, semitones, tag);
}

void handleTrigger(SDEngine &e, const PerformancePayload &p) noexcept {
    uint8_t lane = static_cast<uint8_t>(std::min<uint32_t>(p.lane, SD_LANE_SEQUENCER));
    triggerSound(e, p.pad, lane, p.velocity, p.semitones, 0);
}

void handleRelease(SDEngine &e, const PerformancePayload &p) noexcept {
    if (p.pad >= SD_PAD_COUNT) return;
    uint8_t lane = static_cast<uint8_t>(std::min<uint32_t>(p.lane, SD_LANE_SEQUENCER));
    emitHit(e, p.pad, lane, 0.0f, p.semitones, true);
    bool matched = false;
    for (int i = 0; i < kMaxVoices; ++i) {
        Voice &v = e.voices[i];
        if (!v.active || v.tail || v.tag != 0) continue;
        if (v.pad != static_cast<int>(p.pad)) continue;
        if (std::fabs(v.eventSemitones - p.semitones) < 1e-3f) {
            matched = true;
            startRelease(e, v);
        }
    }
    if (!matched) {
        for (int i = 0; i < kMaxVoices; ++i) {
            Voice &v = e.voices[i];
            if (!v.active || v.tail || v.tag != 0) continue;
            if (v.pad != static_cast<int>(p.pad)) continue;
            startRelease(e, v);
        }
    }
}

void releaseByTag(SDEngine &e, uint64_t tag) noexcept {
    for (int i = 0; i < kMaxVoices; ++i) {
        Voice &v = e.voices[i];
        if (v.active && !v.tail && v.tag == tag) startRelease(e, v);
    }
}

void releaseSequencerVoices(SDEngine &e) noexcept {
    for (int i = 0; i < kMaxVoices; ++i) {
        Voice &v = e.voices[i];
        if (v.active && !v.tail && v.lane == SD_LANE_SEQUENCER
            && v.playMode != SD_PLAY_ONE_SHOT && !v.releasing) {
            emitHit(e, static_cast<uint32_t>(v.pad), SD_LANE_SEQUENCER, 0.0f,
                    v.eventSemitones, true);
            startRelease(e, v);
        }
    }
}

void clearPending(SDEngine &e) noexcept {
    e.triggerCount = 0;
    e.releaseCount = 0;
}

uint32_t cursorAfterPos(const SDEngine &e, double lastPos) noexcept {
    const TransportState &t = e.transport;
    if (t.activeSlot < 0 || t.activeSlot >= kMaxPatternSlots) return 0;
    const PatternData *pat = e.patterns[t.activeSlot];
    if (!pat || pat->count == 0) return 0;
    const double threshold = lastPos + 1e-12;
    uint32_t lo = 0;
    uint32_t hi = pat->count;
    while (lo < hi) {
        const uint32_t mid = lo + (hi - lo) / 2;
        if (static_cast<double>(pat->events[mid].tick) <= threshold) lo = mid + 1;
        else hi = mid;
    }
    return lo;
}

void scheduleTrigger(SDEngine &e, double at, uint32_t pad, uint8_t lane, float velocity,
                     float semitones, uint64_t tag) noexcept {
    if (e.triggerCount >= kMaxPendingTriggers) return;
    PendingTrigger p{};
    p.absTick = at;
    p.order = e.transport.nextOrder++;
    p.tag = tag;
    p.pad = pad;
    p.velocity = velocity;
    p.semitones = semitones;
    p.lane = lane;
    int i = e.triggerCount;
    while (i > 0 && (e.triggers[i - 1].absTick > p.absTick
                     || (e.triggers[i - 1].absTick == p.absTick
                         && e.triggers[i - 1].order > p.order))) {
        e.triggers[i] = e.triggers[i - 1];
        --i;
    }
    e.triggers[i] = p;
    ++e.triggerCount;
}

void scheduleRelease(SDEngine &e, double at, uint32_t pad, float semitones, uint64_t tag,
                     uint8_t lane) noexcept {
    if (e.releaseCount >= kMaxPendingReleases) return;
    PendingRelease p{};
    p.absTick = at;
    p.order = e.transport.nextOrder++;
    p.tag = tag;
    p.pad = pad;
    p.semitones = semitones;
    p.lane = lane;
    int i = e.releaseCount;
    while (i > 0 && (e.releases[i - 1].absTick > p.absTick
                     || (e.releases[i - 1].absTick == p.absTick
                         && e.releases[i - 1].order > p.order))) {
        e.releases[i] = e.releases[i - 1];
        --i;
    }
    e.releases[i] = p;
    ++e.releaseCount;
}

void processPending(SDEngine &e) noexcept {
    const double now = e.transport.absTick + 1e-9;
    while (e.releaseCount > 0 || e.triggerCount > 0) {
        const bool releaseDue = e.releaseCount > 0 && e.releases[0].absTick <= now;
        const bool triggerDue = e.triggerCount > 0 && e.triggers[0].absTick <= now;
        if (!releaseDue && !triggerDue) break;
        if (releaseDue && (!triggerDue || e.releases[0].order <= e.triggers[0].order)) {
            const PendingRelease r = e.releases[0];
            --e.releaseCount;
            if (e.releaseCount > 0) {
                std::memmove(e.releases, e.releases + 1,
                             sizeof(PendingRelease) * static_cast<size_t>(e.releaseCount));
            }
            emitHit(e, r.pad, r.lane, 0.0f, r.semitones, true);
            releaseByTag(e, r.tag);
        } else {
            const PendingTrigger t = e.triggers[0];
            --e.triggerCount;
            if (e.triggerCount > 0) {
                std::memmove(e.triggers, e.triggers + 1,
                             sizeof(PendingTrigger) * static_cast<size_t>(e.triggerCount));
            }
            triggerSound(e, t.pad, t.lane, t.velocity, t.semitones, t.tag);
        }
    }
}

inline double nextRandom(SDEngine &e) noexcept {
    uint64_t &s = e.transport.rngState;
    s += 0x9E3779B97F4A7C15ull;
    uint64_t z = s;
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ull;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBull;
    z = z ^ (z >> 31);
    return static_cast<double>(z >> 11) * (1.0 / 9007199254740992.0);
}

void handleEvent(SDEngine &e, const SDEvent &ev) noexcept {
    if (ev.pad >= SD_PAD_COUNT) return;
    TransportState &t = e.transport;
    if (t.mode == SD_MODE_SONG && e.sections && e.sections->count > 0
        && t.sectionIndex >= 0 && t.sectionIndex < static_cast<int>(e.sections->count)) {
        const SDSection &sec = e.sections->sections[t.sectionIndex];
        if ((sec.mutedPads >> ev.pad) & 1ull) return;
    }
    if (ev.armTick > 0.0 && t.absTick < ev.armTick) return;
    const double r = nextRandom(e);
    if (ev.probability < 0.999999f && r >= static_cast<double>(ev.probability)) return;

    const int ratchets = ev.ratchet == 0 ? 1 : std::min<int>(8, ev.ratchet);
    const double span = ev.ratchet == 0
        ? 240.0
        : (ev.durationTicks > 0 ? static_cast<double>(ev.durationTicks) : 240.0);
    double spacing = span / static_cast<double>(ratchets);
    if (spacing < 1e-6) spacing = 1e-6;
    const bool gated = e.pads[ev.pad].params.playMode != SD_PLAY_ONE_SHOT;
    const double baseAbs = t.absTick;
    for (int i = 0; i < ratchets; ++i) {
        const uint64_t tag = t.nextTag++;
        if (i == 0) {
            triggerSound(e, ev.pad, SD_LANE_SEQUENCER, ev.velocity, ev.semitones, tag);
        } else {
            scheduleTrigger(e, baseAbs + spacing * static_cast<double>(i), ev.pad,
                            SD_LANE_SEQUENCER, ev.velocity, ev.semitones, tag);
        }
        if (gated) {
            scheduleRelease(e, baseAbs + spacing * static_cast<double>(i + 1), ev.pad,
                            ev.semitones, tag, SD_LANE_SEQUENCER);
        }
    }
}

void processPatternEvents(SDEngine &e) noexcept {
    TransportState &t = e.transport;
    if (!t.running) return;
    if (t.activeSlot < 0 || t.activeSlot >= kMaxPatternSlots) {
        t.lastEventPos = t.patternPos;
        return;
    }
    PatternData *pat = e.patterns[t.activeSlot];
    if (pat) {
        while (t.nextEventIdx < pat->count) {
            const SDEvent &ev = pat->events[t.nextEventIdx];
            if (static_cast<double>(ev.tick) > t.patternPos + 1e-9) break;
            ++t.nextEventIdx;
            handleEvent(e, ev);
        }
    }
    t.lastEventPos = t.patternPos;
}

void fireClick(SDEngine &e, float amplitude, bool accent) noexcept {
    const float gain = amplitude * e.transport.metronomeGain;
    if (gain <= 0.0f) return;
    int slot = -1;
    for (int i = 0; i < 4; ++i) {
        if (!e.clicks[i].active) {
            slot = i;
            break;
        }
    }
    if (slot < 0) {
        slot = 0;
        for (int i = 1; i < 4; ++i) {
            if (e.clicks[i].env < e.clicks[slot].env) slot = i;
        }
    }
    ClickVoice &c = e.clicks[slot];
    c.active = true;
    setClickBit(e, slot);
    c.phase = 0.0;
    c.phaseInc = 2.0 * kPi * (accent ? 1600.0 : 1000.0) / e.sampleRate;
    c.gain = gain;
    c.env = 1.0f;
    c.decay = static_cast<float>(std::exp(-1.0 / (0.008 * e.sampleRate)));
}

inline void setCountInPos(TransportState &t, double value) noexcept {
    t.countInPos = value;
    t.countInPosComp = 0.0;
}

inline void setPatternPos(TransportState &t, double value) noexcept {
    t.patternPos = value;
    t.patternPosComp = 0.0;
}

inline void setAbsTick(TransportState &t, double value) noexcept {
    t.absTick = value;
    t.absTickComp = 0.0;
}

void updateTransportAtSample(SDEngine &e) noexcept {
    TransportState &t = e.transport;
    if (!t.playing) return;
    if (t.countIn) {
        while (t.countInBeatFired < t.countInTotal
               && t.countInPos + 1e-9 >= static_cast<double>(t.countInBeatFired)) {
            if (t.metronomeEnabled) {
                fireClick(e, t.countInBeatFired == 0 ? 1.0f : 0.5f, t.countInBeatFired == 0);
            }
            ++t.countInBeatFired;
        }
        if (t.countInPos + 1e-9 >= static_cast<double>(t.countInTotal)) {
            t.countIn = false;
            setCountInPos(t, 0.0);
            t.countInBeatFired = 0;
            t.running = true;
            setAbsTick(t, 0.0);
            t.lastEventPos = -1.0;
            t.nextEventIdx = 0;
            t.nextMetronomeAbs = 0.0;
            if (t.mode == SD_MODE_SONG) {
                if (e.sections && e.sections->count > 0) {
                    if (t.sectionIndex < 0 || t.sectionIndex >= static_cast<int>(e.sections->count)) {
                        t.sectionIndex = 0;
                    }
                    t.activeSlot = static_cast<int>(e.sections->sections[t.sectionIndex].patternSlot);
                }
                t.sectionRepeat = 0;
                setPatternPos(t, 0.0);
            } else {
                const double len = patternLength(e, t.activeSlot);
                if (t.patternPos >= len && len > 0.0) {
                    double wrapped = std::fmod(t.patternPos, len);
                    setPatternPos(t, wrapped);
                }
                if (t.patternPos > 0.0) {
                    t.lastEventPos = t.patternPos - 1e-9;
                    t.nextEventIdx = cursorAfterPos(e, t.lastEventPos);
                }
            }
        } else {
            return;
        }
    }
    if (!t.running) return;
    if (t.metronomeEnabled && t.absTick + 1e-9 >= t.nextMetronomeAbs) {
        double phase = std::fmod(t.nextMetronomeAbs, kBarTicks);
        if (phase < 0.0) phase += kBarTicks;
        const bool accent = phase < 0.5 || phase > kBarTicks - 0.5;
        fireClick(e, accent ? 1.0f : 0.5f, accent);
        t.nextMetronomeAbs += kBeatTicks;
    }
    processPending(e);
    processPatternEvents(e);
}

void advanceTransportAfterSample(SDEngine &e) noexcept {
    TransportState &t = e.transport;
    if (!t.playing) return;
    if (t.countIn) {
        compensatedAdd(t.countInPos, t.countInPosComp, t.bpm / 60.0 / e.sampleRate);
        return;
    }
    if (!t.running) return;

    double speed = 1.0;
    if (t.swing > 0.500001) {
        double phase = std::fmod(t.patternPos, kSwingUnit);
        if (phase < 0.0) phase += kSwingUnit;
        speed = phase < kSwingHalf ? 1.0 / (2.0 * t.swing) : 1.0 / (2.0 * (1.0 - t.swing));
    }
    const double delta = t.ticksPerFrame * speed;
    compensatedAdd(t.absTick, t.absTickComp, delta);
    compensatedAdd(t.patternPos, t.patternPosComp, delta);
    const double len = patternLength(e, t.activeSlot);

    if (t.mode == SD_MODE_PATTERN && t.queuedSlot >= 0) {
        if (t.absTick >= t.queuedAtAbs - 1e-9) {
            double overshoot = t.absTick - t.queuedAtAbs;
            if (overshoot < 0.0) overshoot = 0.0;
            t.activeSlot = t.queuedSlot;
            t.queuedSlot = -1;
            setPatternPos(t, overshoot);
            t.lastEventPos = -1.0;
            t.nextEventIdx = 0;
            const double newLen = patternLength(e, t.activeSlot);
            if (t.patternPos >= newLen && newLen > 0.0) {
                setPatternPos(t, std::fmod(t.patternPos, newLen));
            }
            return;
        }
    }

    if (t.patternPos >= len) {
        double overshoot = t.patternPos - len;
        if (t.mode == SD_MODE_SONG && e.sections && e.sections->count > 0) {
            const int secIdx = std::max(0, std::min(t.sectionIndex,
                                                    static_cast<int>(e.sections->count) - 1));
            const int repeats = std::max<int>(1, static_cast<int>(e.sections->sections[secIdx].repeats));
            t.sectionRepeat++;
            if (t.sectionRepeat >= repeats) {
                t.sectionRepeat = 0;
                t.sectionIndex++;
                if (t.sectionIndex >= static_cast<int>(e.sections->count)) {
                    t.sectionIndex = static_cast<int>(e.sections->count) - 1;
                    t.sectionRepeat = repeats - 1;
                    t.songFinished = true;
                    clearPending(e);
                    releaseSequencerVoices(e);
                    t.running = false;
                    t.playing = false;
                    setPatternPos(t, 0.0);
                    return;
                }
                t.activeSlot = static_cast<int>(e.sections->sections[t.sectionIndex].patternSlot);
            }
            setPatternPos(t, overshoot);
            t.lastEventPos = -1.0;
            t.nextEventIdx = 0;
            const double newLen = patternLength(e, t.activeSlot);
            if (t.patternPos >= newLen && newLen > 0.0) {
                setPatternPos(t, std::fmod(t.patternPos, newLen));
            }
            return;
        }
        setPatternPos(t, overshoot);
        t.lastEventPos = -1.0;
        t.nextEventIdx = 0;
        const double newLen = len;
        if (t.patternPos >= newLen && newLen > 0.0) {
            setPatternPos(t, std::fmod(t.patternPos, newLen));
        }
    }
}

struct VoiceSample {
    float l = 0.0f;
    float r = 0.0f;
    float delayL = 0.0f;
    float delayR = 0.0f;
    float reverbL = 0.0f;
    float reverbR = 0.0f;
};

inline float selectFilter(uint32_t type, float dry, float low, float band, float high) noexcept {
    switch (type) {
        case SD_FILTER_LOW_PASS: return low;
        case SD_FILTER_HIGH_PASS: return high;
        case SD_FILTER_BAND_PASS: return band;
        default: return dry;
    }
}

bool processVoice(SDEngine &e, Voice &v, float bendRatio, VoiceSample &out) noexcept {
    out = VoiceSample{};
    if (!v.active) return false;
    const double L = v.endF - v.startF;
    if (L <= 0.0) {
        finishVoice(e, v);
        return false;
    }
    const bool looping = v.playMode == SD_PLAY_LOOP;
    if (!looping) {
        if (!v.reverse && v.pos >= L) {
            finishVoice(e, v);
            return false;
        }
        if (v.reverse && v.pos > L - 1.0) {
            finishVoice(e, v);
            return false;
        }
    }

    const double step = clampd(static_cast<double>(v.stepSmooth.next()) * static_cast<double>(bendRatio),
                               1.0 / 16.0, 16.0);
    auto posAt = [&](double y) noexcept {
        return v.reverse ? (v.endF - 1.0 - y) : (v.startF + y);
    };

    float sL = 0.0f;
    float sR = 0.0f;
    if (looping && v.xfadeFrames >= 1.0 && v.pos > L - v.xfadeFrames) {
        const double xf = v.xfadeFrames;
        const double tX = clampd((v.pos - (L - xf)) / xf, 0.0, 1.0);
        const float wA = static_cast<float>(std::cos(tX * kHalfPi));
        const float wB = static_cast<float>(std::sin(tX * kHalfPi));
        float aL, aR, bL, bR;
        readBuffer(e, v.buffer, posAt(v.pos), step, aL, aR);
        readBuffer(e, v.buffer, posAt(v.pos - (L - xf)), step, bL, bR);
        sL = aL * wA + bL * wB;
        sR = aR * wA + bR * wB;
    } else {
        readBuffer(e, v.buffer, posAt(v.pos), step, sL, sR);
    }

    const float drive = v.drive.next();
    if (drive > 1e-4f) {
        const float g = 1.0f + 12.0f * drive;
        const float inv = 1.0f / g;
        sL = fastTanh(sL * g) * inv;
        sR = fastTanh(sR * g) * inv;
    }

    const float crush = v.crush.next();
    if (crush > 1e-4f) {
        if (v.crushCounter <= 0.0) {
            int idx = static_cast<int>(clampf(crush, 0.0f, 1.0f) * 1024.0f + 0.5f);
            if (idx < 0) idx = 0;
            if (idx > 1024) idx = 1024;
            const float levels = e.crushLevels[idx];
            const float inv = e.crushInvLevels[idx];
            v.heldL = std::round(sL * levels) * inv;
            v.heldR = std::round(sR * levels) * inv;
            float holdDiv = 1.0f + crush * static_cast<float>(e.sampleRate / 8000.0 - 1.0);
            if (holdDiv < 1.0f) holdDiv = 1.0f;
            v.crushCounter += static_cast<double>(holdDiv);
        }
        v.crushCounter -= 1.0;
        sL = v.heldL;
        sR = v.heldR;
    } else {
        v.crushCounter = 0.0;
    }

    if (v.filterType != SD_FILTER_OFF || v.wantedFilterType != SD_FILTER_OFF
        || v.filterMix.remaining > 0) {
        float g = v.cutoffG.next();
        float k = v.resK.next();
        if (g < 0.0005f) g = 0.0005f;
        if (k < 0.02f) k = 0.02f;
        const float a1 = 1.0f / (1.0f + g * (g + k));
        const float in[2] = {sL, sR};
        float low[2], band[2], high[2];
        for (int ch = 0; ch < 2; ++ch) {
            const float v3 = in[ch] - v.svf.ic2[ch];
            const float v1 = a1 * (v.svf.ic1[ch] + g * v3);
            const float v2 = v.svf.ic2[ch] + g * v1;
            v.svf.ic1[ch] = clampf(flushDenormal(2.0f * v1 - v.svf.ic1[ch]), -32.0f, 32.0f);
            v.svf.ic2[ch] = clampf(flushDenormal(2.0f * v2 - v.svf.ic2[ch]), -32.0f, 32.0f);
            low[ch] = v2;
            band[ch] = v1;
            high[ch] = in[ch] - k * v1 - v2;
        }
        if (v.filterType != v.wantedFilterType) {
            float mix = v.filterMix.next();
            if (v.filterMix.remaining == 0) {
                v.filterType = v.wantedFilterType;
                mix = 1.0f;
            }
            const float oldL = selectFilter(v.filterType, sL, low[0], band[0], high[0]);
            const float oldR = selectFilter(v.filterType, sR, low[1], band[1], high[1]);
            const float newL = selectFilter(v.wantedFilterType, sL, low[0], band[0], high[0]);
            const float newR = selectFilter(v.wantedFilterType, sR, low[1], band[1], high[1]);
            sL = oldL + (newL - oldL) * mix;
            sR = oldR + (newR - oldR) * mix;
        } else {
            sL = selectFilter(v.filterType, sL, low[0], band[0], high[0]);
            sR = selectFilter(v.filterType, sR, low[1], band[1], high[1]);
        }
    }

    if (v.attackInc > 0.0f && v.env < 1.0f) {
        v.env += v.attackInc;
        if (v.env > 1.0f) v.env = 1.0f;
    }
    bool done = false;
    if (v.relRemaining > 0) {
        v.env -= v.relStep;
        --v.relRemaining;
        if (v.env < 0.0f) v.env = 0.0f;
        if (v.relRemaining == 0) {
            v.env = 0.0f;
            done = true;
        }
    } else if (v.releasing) {
        done = true;
    }
    if (v.fadeRemaining > 0) {
        v.fadeGain += v.fadeStep;
        --v.fadeRemaining;
        if (v.fadeGain < 0.0f) v.fadeGain = 0.0f;
        if (v.fadeRemaining == 0) done = true;
    }

    float natural = 1.0f;
    if (!looping) {
        double remain = v.reverse ? (L - 1.0 - v.pos) : (L - v.pos);
        remain /= step;
        const float fadeFrames = static_cast<float>(0.003 * e.sampleRate);
        if (remain < static_cast<double>(fadeFrames)) {
            natural = static_cast<float>(std::max(0.0, remain / static_cast<double>(fadeFrames)));
        }
    }

    const float gain = v.gain.next();
    const float panL = v.panL.next();
    const float panR = v.panR.next();
    const float delaySend = v.delaySend.next();
    const float reverbSend = v.reverbSend.next();
    const float amp = v.env * v.fadeGain * v.velocityGain * gain * natural;
    out.l = sanitizeFloat(sL * amp * panL);
    out.r = sanitizeFloat(sR * amp * panR);
    out.delayL = out.l * delaySend;
    out.delayR = out.r * delaySend;
    out.reverbL = out.l * reverbSend;
    out.reverbR = out.r * reverbSend;

    v.pos += step;
    if (looping) {
        const double xf = v.xfadeFrames >= 1.0 ? v.xfadeFrames : 0.0;
        double period = L - xf;
        if (period < 1e-6) period = L;
        int guard = 0;
        while (v.pos >= L && guard++ < 64) v.pos -= period;
        if (v.pos < 0.0) v.pos = 0.0;
    } else {
        if (!v.reverse && v.pos >= L) done = true;
        if (v.reverse && v.pos > L - 1.0) done = true;
    }
    if (done) finishVoice(e, v);
    return true;
}

inline float allpass(float *buffer, int &index, int length, float input) noexcept {
    const float delayed = buffer[index];
    const float out = -0.6f * input + delayed;
    buffer[index] = cleanSample(flushDenormal(input + 0.6f * out));
    ++index;
    if (index >= length) index = 0;
    return sanitizeFloat(out);
}

void processDelay(SDEngine &e, float inL, float inR, float &wetL, float &wetR) noexcept {
    DelayState &d = e.master.delay;
    if (!d.lineL || !d.lineR || d.capacity <= 4) {
        wetL = 0.0f;
        wetR = 0.0f;
        return;
    }
    const bool hasInput = std::fabs(inL) > 1e-9f || std::fabs(inR) > 1e-9f;
    if (!d.awake) {
        if (!hasInput) {
            d.delaySamples.next();
            d.feedback.next();
            d.toneCoef.next();
            wetL = 0.0f;
            wetR = 0.0f;
            return;
        }
        d.awake = true;
        d.silentSamples = 0;
        d.clearing = false;
    }
    if (hasInput) {
        d.silentSamples = 0;
        d.clearing = false;
    }
    const double ds = d.delaySamples.next();
    const float fb = d.feedback.next();
    const float coef = d.toneCoef.next();
    const int cap = d.capacity;
    double read = static_cast<double>(d.writeIndex) - ds;
    while (read < 0.0) read += static_cast<double>(cap);
    while (read >= static_cast<double>(cap)) read -= static_cast<double>(cap);
    const int i0 = static_cast<int>(read);
    const float frac = static_cast<float>(read - static_cast<double>(i0));
    int i1 = i0 + 1;
    if (i1 >= cap) i1 -= cap;
    const float tapL = d.lineL[i0] + frac * (d.lineL[i1] - d.lineL[i0]);
    const float tapR = d.lineR[i0] + frac * (d.lineR[i1] - d.lineR[i0]);
    d.lpL = flushDenormal(d.lpL + coef * (sanitizeFloat(tapL) - d.lpL));
    d.lpR = flushDenormal(d.lpR + coef * (sanitizeFloat(tapR) - d.lpR));
    d.lineL[d.writeIndex] = cleanSample(flushDenormal(cleanSample(inL) + fb * d.lpL));
    d.lineR[d.writeIndex] = cleanSample(flushDenormal(cleanSample(inR) + fb * d.lpR));
    ++d.writeIndex;
    if (d.writeIndex >= cap) d.writeIndex = 0;
    wetL = sanitizeFloat(d.lpL);
    wetR = sanitizeFloat(d.lpR);
    if (!hasInput && std::fabs(wetL) < 1e-7f && std::fabs(wetR) < 1e-7f) {
        ++d.silentSamples;
    } else {
        d.silentSamples = 0;
        d.clearing = false;
    }
}

void processReverb(SDEngine &e, float inL, float inR, float &wetL, float &wetR) noexcept {
    ReverbState &rv = e.master.reverb;
    if (!rv.lines || !rv.diffL || !rv.diffR || rv.lineCapacity <= 0) {
        wetL = 0.0f;
        wetR = 0.0f;
        return;
    }
    const bool hasInput = std::fabs(inL) > 1e-9f || std::fabs(inR) > 1e-9f;
    if (!rv.awake) {
        if (!hasInput) {
            rv.size.next();
            rv.dampCoef.next();
            wetL = 0.0f;
            wetR = 0.0f;
            return;
        }
        rv.awake = true;
        rv.silentSamples = 0;
        rv.clearing = false;
    }
    if (hasInput) {
        rv.silentSamples = 0;
        rv.clearing = false;
    }
    const float size = rv.size.next();
    const float dampCoef = rv.dampCoef.next();
    inL = cleanSample(inL);
    inR = cleanSample(inR);
    const float mono = 0.5f * (inL + inR);
    float aL = allpass(rv.diffL, rv.diffIndex[0], rv.diffLen[0], mono + 0.25f * inL);
    aL = allpass(rv.diffL + rv.diffCapacity, rv.diffIndex[1], rv.diffLen[1], aL);
    float aR = allpass(rv.diffR, rv.diffIndex[2], rv.diffLen[2], mono + 0.25f * inR);
    aR = allpass(rv.diffR + rv.diffCapacity, rv.diffIndex[3], rv.diffLen[3], aR);

    const int cap = rv.lineCapacity;
    const double scale = 0.001 * e.sampleRate * (0.55 + static_cast<double>(size));
    float y[8];
    float sum = 0.0f;
    for (int i = 0; i < 8; ++i) {
        const double delay = rv.baseMs[i] * scale;
        double read = static_cast<double>(rv.writeIndex) - delay;
        while (read < 0.0) read += static_cast<double>(cap);
        const int i0 = static_cast<int>(read);
        const float frac = static_cast<float>(read - static_cast<double>(i0));
        int i1 = i0 + 1;
        if (i1 >= cap) i1 -= cap;
        const float *line = rv.lines + i * cap;
        const float value = line[i0] + frac * (line[i1] - line[i0]);
        rv.lp[i] = flushDenormal(rv.lp[i] + dampCoef * (sanitizeFloat(value) - rv.lp[i]));
        y[i] = rv.lp[i];
        sum += y[i];
    }
    const float outL = y[0] - y[1] + y[2] - y[3] + y[4] - y[5] + y[6] - y[7];
    const float outR = y[0] + y[1] - y[2] + y[3] + y[4] - y[5] - y[6] + y[7];
    wetL = sanitizeFloat(outL * 0.16f);
    wetR = sanitizeFloat(outR * 0.16f);

    const float feedback = 0.80f + 0.185f * size;
    for (int i = 0; i < 8; ++i) {
        const float h = y[i] - 0.25f * sum;
        const float src = i < 4 ? aL : aR;
        const float inj = src * kReverbSigns[i] * 0.35f + mono * 0.08f;
        rv.lines[i * cap + rv.writeIndex] = cleanSample(flushDenormal(inj + feedback * h));
    }
    ++rv.writeIndex;
    if (rv.writeIndex >= cap) rv.writeIndex = 0;
    if (!hasInput && std::fabs(wetL) < 1e-7f && std::fabs(wetR) < 1e-7f) {
        ++rv.silentSamples;
    } else {
        rv.silentSamples = 0;
        rv.clearing = false;
    }
}

void maintainFxSleep(SDEngine &e) noexcept {
    // Incrementally zero stale delay ring slots once active tap has decayed below -140 dBFS.
    DelayState &d = e.master.delay;
    if (d.awake && d.lineL && d.lineR && d.capacity > 4) {
        const int activeWindow = static_cast<int>(std::ceil(
            std::max(d.delaySamples.value, d.delaySamples.target))) + 256;
        if (d.silentSamples >= activeWindow) {
            if (!d.clearing) {
                d.clearing = true;
                d.clearCursor = 0;
            }
            const int end = std::min(d.capacity, d.clearCursor + 4096);
            const size_t count = static_cast<size_t>(end - d.clearCursor);
            std::memset(d.lineL + d.clearCursor, 0, count * sizeof(float));
            std::memset(d.lineR + d.clearCursor, 0, count * sizeof(float));
            d.clearCursor = end;
            if (d.clearCursor >= d.capacity) {
                d.lpL = 0.0f;
                d.lpR = 0.0f;
                d.awake = false;
                d.clearing = false;
                d.silentSamples = 0;
                d.clearCursor = 0;
            }
        }
    }

    // Incrementally zero reverb FDN lines once all 8 bands decay below -140 dBFS.
    ReverbState &rv = e.master.reverb;
    if (rv.awake && rv.lines && rv.diffL && rv.diffR && rv.lineCapacity > 0) {
        const int needSilent = rv.lineCapacity * 2 + 256;
        if (rv.silentSamples >= needSilent) {
            bool allQuiet = true;
            for (int i = 0; i < 8; ++i) {
                if (std::fabs(rv.lp[i]) >= 1e-7f) {
                    allQuiet = false;
                    break;
                }
            }
            if (allQuiet) {
                if (!rv.clearing) {
                    rv.clearing = true;
                    rv.clearCursor = 0;
                }
                const int totalLineFloats = rv.lineCapacity * 8;
                const int end = std::min(totalLineFloats, rv.clearCursor + 4096);
                std::memset(rv.lines + rv.clearCursor, 0,
                            static_cast<size_t>(end - rv.clearCursor) * sizeof(float));
                rv.clearCursor = end;
                if (rv.clearCursor >= totalLineFloats) {
                    std::memset(rv.diffL, 0, static_cast<size_t>(rv.diffCapacity * 2) * sizeof(float));
                    std::memset(rv.diffR, 0, static_cast<size_t>(rv.diffCapacity * 2) * sizeof(float));
                    for (int i = 0; i < 8; ++i) rv.lp[i] = 0.0f;
                    rv.awake = false;
                    rv.clearing = false;
                    rv.silentSamples = 0;
                    rv.clearCursor = 0;
                }
            }
        }
    }
}

void processDjFilter(SDEngine &e, float &l, float &r) noexcept {
    MasterState &m = e.master;
    const float dj = m.dj.next();
    if (std::fabs(dj) < 1e-6f && m.dj.remaining == 0) {
        if (m.djHasState) {
            m.djSvf = SvfState{};
            m.djHasState = false;
        }
        return;
    }
    if (!m.djHasCache || dj != m.djCachedVal) {
        const float a = clampf(std::fabs(dj), 0.0f, 1.0f);
        const bool lowPass = dj < 0.0f;
        const float cutoffHz = lowPass
            ? 20000.0f * std::exp2(-a * 9.965784f)
            : 20.0f * std::exp2(a * 9.965784f);
        m.djCachedG = std::tan(static_cast<float>(kPi) * clampf(cutoffHz, 20.0f,
                                     static_cast<float>(e.sampleRate * 0.45))
                                 / static_cast<float>(e.sampleRate));
        m.djCachedA = a;
        m.djCachedLowPass = lowPass;
        m.djCachedVal = dj;
        m.djHasCache = true;
    }
    const float a = m.djCachedA;
    const bool lowPass = m.djCachedLowPass;
    const float g = m.djCachedG;
    const float k = 1.41421356f;
    const float a1 = 1.0f / (1.0f + g * (g + k));
    const float in[2] = {sanitizeFloat(l), sanitizeFloat(r)};
    if (!m.djHasState && std::fabs(in[0]) <= 1e-9f && std::fabs(in[1]) <= 1e-9f) {
        return;
    }
    float wet[2];
    for (int ch = 0; ch < 2; ++ch) {
        const float v3 = in[ch] - m.djSvf.ic2[ch];
        const float v1 = a1 * (m.djSvf.ic1[ch] + g * v3);
        const float v2 = m.djSvf.ic2[ch] + g * v1;
        m.djSvf.ic1[ch] = clampf(flushDenormal(2.0f * v1 - m.djSvf.ic1[ch]), -32.0f, 32.0f);
        m.djSvf.ic2[ch] = clampf(flushDenormal(2.0f * v2 - m.djSvf.ic2[ch]), -32.0f, 32.0f);
        wet[ch] = lowPass ? v2 : (in[ch] - k * v1 - v2);
    }
    m.djHasState = (std::fabs(m.djSvf.ic1[0]) + std::fabs(m.djSvf.ic2[0])
                    + std::fabs(m.djSvf.ic1[1]) + std::fabs(m.djSvf.ic2[1])) > 1e-7f;
    if (!m.djHasState) m.djSvf = SvfState{};
    l = sanitizeFloat(in[0] + (wet[0] - in[0]) * a);
    r = sanitizeFloat(in[1] + (wet[1] - in[1]) * a);
}

void processCompressor(SDEngine &e, float &l, float &r, float &reduction) noexcept {
    MasterState &m = e.master;
    const float a = m.compAmount.next();
    if (a < 1e-5f && m.compAmount.target < 1e-5f) {
        m.compEnvDb = -120.0f;
        m.compGain = 1.0f;
        m.compReduction = 1.0f;
        reduction = 1.0f;
        return;
    }
    if (a != m.compCachedA) {
        const float threshold = -24.0f * a;
        const float ratio = 1.0f + 11.0f * a;
        const float invRatio = 1.0f - 1.0f / ratio;
        const float makeUpDb = 0.65f * (-threshold) * invRatio;
        m.compCachedA = a;
        m.compCachedThreshold = threshold;
        m.compCachedInvRatio = invRatio;
        m.compCachedMakeUp = std::exp2(makeUpDb / 6.020599913f);
    }
    const float peak = std::max(std::fabs(l), std::fabs(r));
    if (peak <= 1e-9f && m.compEnvDb <= -119.5f) {
        m.compEnvDb = -120.0f;
        m.compReduction = 1.0f;
        m.compGain = m.compCachedMakeUp;
        l = 0.0f;
        r = 0.0f;
        reduction = 1.0f;
        return;
    }
    const float peakDb = 20.0f * std::log10(std::max(peak, 1e-6f));
    const float coef = peakDb > m.compEnvDb ? m.compAttackCoef : m.compReleaseCoef;
    m.compEnvDb = peakDb + (m.compEnvDb - peakDb) * coef;
    const float over = std::max(0.0f, m.compEnvDb - m.compCachedThreshold);
    const float reductionGain = over > 0.0f
        ? clampf(std::exp2(-(over * m.compCachedInvRatio) / 6.020599913f), 0.0f, 1.0f)
        : 1.0f;
    m.compReduction = reductionGain;
    m.compGain = reductionGain * m.compCachedMakeUp;
    l = sanitizeFloat(l * m.compGain);
    r = sanitizeFloat(r * m.compGain);
    reduction = reductionGain;
}

void processLimiter(SDEngine &e, float &l, float &r, float &gainOut) noexcept {
    MasterState &m = e.master;
    LimiterState &lim = m.limiter;
    if (!lim.delayL || !lim.delayR || !lim.req || lim.lookahead <= 0 || lim.capacity <= 0) {
        gainOut = 1.0f;
        return;
    }
    const float blend = lim.blend.next();
    const bool active = m.limiterOn || blend > 0.0f;
    const bool hasInput = std::fabs(l) > 1e-9f || std::fabs(r) > 1e-9f;
    if (!active && !lim.awake) {
        lim.active = 0;
        lim.gain = 1.0f;
        gainOut = 1.0f;
        return;
    }
    if (!lim.awake && !hasInput && lim.blend.remaining == 0 && lim.gain >= 0.999999f) {
        gainOut = 1.0f;
        return;
    }
    if (hasInput) {
        lim.awake = true;
        lim.silentSamples = 0;
    }
    const int D = lim.lookahead;
    const int cap = lim.capacity;
    const uint64_t seq = lim.seq;
    const int idx = static_cast<int>(seq % static_cast<uint64_t>(cap));

    lim.delayL[idx] = l;
    lim.delayR[idx] = r;
    const float peak = std::max(std::fabs(l), std::fabs(r));
    float req = 1.0f;
    if (peak > lim.ceiling) req = lim.ceiling / peak;
    if (req < 1e-4f) req = 1e-4f;
    lim.req[idx] = req;

    int didx = idx - D;
    if (didx < 0) didx += cap;
    const float delayedL = lim.delayL[didx];
    const float delayedR = lim.delayR[didx];

    float limGain = 1.0f;
    if (active) {
        if (req < 1.0f) lim.active = D + 1;
        float targetMin = 1.0f;
        if (lim.active > 0) {
            const float invD = 1.0f / static_cast<float>(D);
            for (int age = 0; age <= D; ++age) {
                int ri = idx - age;
                if (ri < 0) ri += cap;
                const float rr = lim.req[ri];
                if (rr < 1.0f) {
                    const float term = 1.0f - (1.0f - rr) * (static_cast<float>(age) * invD);
                    if (term < targetMin) targetMin = term;
                }
            }
            --lim.active;
        }
        if (targetMin < lim.gain) {
            lim.gain = targetMin;
        } else {
            lim.gain += lim.releaseStep;
            if (lim.gain > targetMin) lim.gain = targetMin;
        }
        if (lim.gain < 1e-4f) lim.gain = 1e-4f;
        limGain = lim.gain;
        const float limitedL = delayedL * limGain;
        const float limitedR = delayedR * limGain;
        l = l + (limitedL - l) * blend;
        r = r + (limitedR - r) * blend;
        if (m.limiterOn) {
            l = clampf(l, -lim.ceiling, lim.ceiling);
            r = clampf(r, -lim.ceiling, lim.ceiling);
        }
    } else {
        lim.active = 0;
        lim.gain = 1.0f;
        limGain = 1.0f;
    }
    lim.seq = seq + 1;
    gainOut = limGain;
    if (!hasInput && std::fabs(delayedL) <= 1e-9f && std::fabs(delayedR) <= 1e-9f
        && lim.active == 0 && lim.gain >= 0.999999f && lim.blend.remaining == 0) {
        ++lim.silentSamples;
        if (lim.silentSamples > cap + 4) {
            lim.awake = false;
            lim.silentSamples = 0;
        }
    } else {
        lim.silentSamples = 0;
    }
}

void stopDeckReaders(SDEngine &e) noexcept {
    for (int i = 0; i < kMaxDeckReaders; ++i) {
        if (e.deck.readers[i].active) e.deck.readers[i].fadingOut = true;
    }
}

bool startDeckReader(SDEngine &e, double from, double to, bool loop) noexcept {
    const BufferView b = e.deck.attached;
    if (!b.valid || b.frames == 0) return false;
    const double lo = clampd(from, 0.0, static_cast<double>(b.frames));
    const double hi = clampd(to, 0.0, static_cast<double>(b.frames));
    if (hi <= lo) return false;
    stopDeckReaders(e);
    int slot = -1;
    for (int i = 0; i < kMaxDeckReaders; ++i) {
        if (!e.deck.readers[i].active) {
            slot = i;
            break;
        }
    }
    if (slot < 0) {
        int best = 0;
        for (int i = 1; i < kMaxDeckReaders; ++i) {
            if (e.deck.readers[i].env < e.deck.readers[best].env) best = i;
        }
        finishDeckReader(e, e.deck.readers[best]);
        slot = best;
    }
    DeckReader &r = e.deck.readers[slot];
    r = DeckReader{};
    r.active = true;
    setDeckBit(e, slot);
    r.fadingOut = false;
    r.loop = loop;
    r.buffer = b;
    r.from = lo;
    r.to = hi;
    r.pos = 0.0;
    const double L = hi - lo;
    const double pitchRatio = e.deck.pitch.target == 0.0f
        ? 1.0 : std::exp2(static_cast<double>(e.deck.pitch.target) * (1.0 / 12.0));
    const double step = clampd((b.sampleRate / e.sampleRate) * pitchRatio, 1.0 / 16.0, 16.0);
    r.xfadeFrames = loop ? std::min(step * e.sampleRate * 0.005, L * 0.25) : 0.0;
    r.env = 0.0f;
    r.envStep = 1.0f / static_cast<float>(std::max(1, declickFrames(e)));
    r.serial = e.deck.nextSerial++;
    r.tokenSlot = acquireToken(e, b.token);
    return true;
}

void renderDeckSample(SDEngine &e, float &mixL, float &mixR) noexcept {
    const float deckGain = e.deck.gain.next();
    const float deckPitch = e.deck.pitch.next();
    if (e.activeDeckMask == 0) return;
    const double pitchRatio = deckPitch == 0.0f
        ? 1.0 : std::exp2(static_cast<double>(deckPitch) * (1.0 / 12.0));
    uint8_t mask = e.activeDeckMask;
    while (mask) {
        const int i = __builtin_ctz(mask);
        mask &= static_cast<uint8_t>(mask - 1);
        DeckReader &r = e.deck.readers[i];
        if (!r.active) continue;
        const float envStep = r.envStep > 0.0f
            ? r.envStep : 1.0f / static_cast<float>(std::max(1, declickFrames(e)));
        if (r.fadingOut) {
            r.env -= envStep;
            if (r.env <= 0.0f) {
                finishDeckReader(e, r);
                continue;
            }
        } else if (r.env < 1.0f) {
            r.env += envStep;
            if (r.env > 1.0f) r.env = 1.0f;
        }
        const double L = r.to - r.from;
        if (L <= 0.0) {
            finishDeckReader(e, r);
            continue;
        }
        if (!r.loop && r.pos >= L) {
            finishDeckReader(e, r);
            continue;
        }
        const double step = clampd((r.buffer.sampleRate / e.sampleRate) * pitchRatio, 1.0 / 16.0, 16.0);
        float sL = 0.0f;
        float sR = 0.0f;
        if (r.loop && r.xfadeFrames >= 1.0 && r.pos > L - r.xfadeFrames) {
            const double xf = r.xfadeFrames;
            const double tX = clampd((r.pos - (L - xf)) / xf, 0.0, 1.0);
            const float wA = static_cast<float>(std::cos(tX * kHalfPi));
            const float wB = static_cast<float>(std::sin(tX * kHalfPi));
            float aL, aR, bL, bR;
            readBuffer(e, r.buffer, r.from + r.pos, step, aL, aR);
            readBuffer(e, r.buffer, r.from + (r.pos - (L - xf)), step, bL, bR);
            sL = aL * wA + bL * wB;
            sR = aR * wA + bR * wB;
        } else {
            readBuffer(e, r.buffer, r.from + r.pos, step, sL, sR);
        }
        float natural = 1.0f;
        if (!r.loop) {
            const double remain = (L - r.pos) / step;
            const float fadeFrames = static_cast<float>(0.003 * e.sampleRate);
            if (remain < static_cast<double>(fadeFrames)) {
                natural = static_cast<float>(std::max(0.0, remain / static_cast<double>(fadeFrames)));
            }
        }
        const float g = r.env * deckGain * natural;
        mixL += sanitizeFloat(sL * g);
        mixR += sanitizeFloat(sR * g);
        r.pos += step;
        if (r.loop) {
            const double period = L - (r.xfadeFrames >= 1.0 ? r.xfadeFrames : 0.0);
            const double wrap = period > 1e-6 ? period : L;
            int guard = 0;
            while (r.pos >= L && guard++ < 64) r.pos -= wrap;
        } else if (r.pos >= L) {
            finishDeckReader(e, r);
        }
    }
}

void handleSetPadBuffer(SDEngine &e, const PadBufferPayload &p) noexcept {
    if (p.pad >= SD_PAD_COUNT) return;
    PadState &pad = e.pads[p.pad];
    const bool hasNew = p.left != nullptr && p.frames > 0;
    const float *newL = hasNew ? p.left : nullptr;
    const float *newR = hasNew ? (p.right ? p.right : p.left) : nullptr;
    const uint32_t newFrames = hasNew ? p.frames : 0;
    if (pad.buffer.left == newL && pad.buffer.right == newR && pad.buffer.frames == newFrames
        && (!hasNew || (pad.buffer.token == p.token && pad.buffer.sampleRate == p.sampleRate))) {
        return;
    }
    int newSlot = -1;
    if (hasNew) newSlot = acquireToken(e, p.token);
    if (pad.buffer.tokenSlot >= 0) releaseTokenRef(e, pad.buffer.tokenSlot);
    pad.buffer = BufferView{};
    if (hasNew) {
        pad.buffer = makeBufferView(newL, newR, newFrames, p.sampleRate, p.token, newSlot);
    }
    for (int i = 0; i < kMaxVoices; ++i) {
        if (e.voices[i].active && e.voices[i].pad == static_cast<int>(p.pad)) {
            moveVoiceToTail(e, i);
        }
    }
}

void handleSetPadParams(SDEngine &e, const PadParamsPayload &p) noexcept {
    if (p.pad >= SD_PAD_COUNT) return;
    e.pads[p.pad].params = p.params;
    computeTargets(e);
    const int sf = smoothFrames(e);
    for (int i = 0; i < kMaxVoices; ++i) {
        Voice &v = e.voices[i];
        if (!v.active) continue;
        const PadTargets &t = e.targets[v.pad];
        const SDPadParams &vp = e.pads[v.pad].params;
        v.gain.setTarget(t.gain, sf);
        v.panL.setTarget(t.panL, sf);
        v.panR.setTarget(t.panR, sf);
        v.cutoffG.setTarget(t.cutoffG, sf);
        v.resK.setTarget(t.resK, sf);
        v.drive.setTarget(t.drive, sf);
        v.crush.setTarget(t.crush, sf);
        v.delaySend.setTarget(t.delaySend, sf);
        v.reverbSend.setTarget(t.reverbSend, sf);
        const uint32_t newFilter = vp.filterType;
        if (newFilter != v.wantedFilterType) {
            v.filterType = v.wantedFilterType;
            v.wantedFilterType = newFilter;
            v.filterMix.snap(0.0f);
            v.filterMix.setTarget(1.0f, sf);
        }
        const double totalSemis = clampd(static_cast<double>(vp.semitones)
                                             + static_cast<double>(v.eventSemitones), -48.0, 48.0);
        const double step = clampd(v.buffer.sampleRate / e.sampleRate * std::exp2(totalSemis / 12.0),
                                   1.0 / 16.0, 16.0);
        v.stepSmooth.setTarget(static_cast<float>(step), sf);
    }
}

void applyMaster(SDEngine &e, const SDMasterParams &p) noexcept {
    MasterState &m = e.master;
    m.params = p;
    const int sf = smoothFrames(e);
    m.gain.setTarget(p.gain, sf);
    m.delay.feedback.setTarget(p.delayFeedback, sf);
    m.delay.toneCoef.setTarget(smoothToneCoef(p.delayTone, e.sampleRate), sf);
    m.reverb.size.setTarget(p.reverbSize, sf);
    m.reverb.dampCoef.setTarget(smoothReverbDamp(p.reverbDamping), sf);
    m.dj.setTarget(p.djFilter, sf);
    m.compAmount.setTarget(p.compressor, sf);
    m.delayTargetSamples = clampd(static_cast<double>(p.delayBeats) * 60.0 / e.transport.bpm
                                      * e.sampleRate,
                                  1.0, static_cast<double>(m.delay.capacity - 4));
    m.delay.delaySamples.setTarget(m.delayTargetSamples,
                                   static_cast<int>(std::max(1.0, std::round(0.025 * e.sampleRate))));
    const bool wasOn = m.limiterOn;
    m.limiterOn = p.limiter;
    if (p.limiter && !wasOn) {
        if (!e.renderedAnyBlock || (e.meterMasterL < 1e-7f && e.meterMasterR < 1e-7f)) {
            m.limiter.blend.snap(1.0f);
        } else {
            m.limiter.blend.setTarget(1.0f, sf);
        }
    } else if (!p.limiter && wasOn) {
        m.limiter.blend.setTarget(0.0f, sf);
    } else if (!p.limiter && !e.renderedAnyBlock) {
        m.limiter.blend.snap(0.0f);
    }
}

void handleSetPattern(SDEngine &e, const PatternPayload &p) noexcept {
    if (p.slot >= static_cast<uint32_t>(kMaxPatternSlots)) return;
    PatternData *old = e.patterns[p.slot];
    e.patterns[p.slot] = p.pattern;
    if (old) {
        RetiredObject r{0, old};
        if (!e.retiredRing.push(r)) {
            // Leaking an unreferenced pattern is preferable to freeing on the render thread.
        }
    }
    if (e.transport.playing && e.transport.activeSlot == static_cast<int>(p.slot)) {
        const double newLen = patternLength(e, static_cast<int>(p.slot));
        if (newLen > 0.0 && e.transport.patternPos >= newLen) {
            setPatternPos(e.transport, std::fmod(e.transport.patternPos, newLen));
            e.transport.lastEventPos = e.transport.patternPos - 1e-9;
        }
        e.transport.nextEventIdx = cursorAfterPos(e, e.transport.lastEventPos);
    }
}

void handleSetSections(SDEngine &e, SectionList *list) noexcept {
    SectionList *old = e.sections;
    e.sections = list;
    if (old) {
        RetiredObject r{1, old};
        if (!e.retiredRing.push(r)) {
            // Leaking unreferenced section memory is preferable to freeing on the render thread.
        }
    }
    TransportState &t = e.transport;
    if (t.mode == SD_MODE_SONG) {
        if (e.sections && e.sections->count > 0) {
            if (t.sectionIndex < 0 || t.sectionIndex >= static_cast<int>(e.sections->count)) {
                t.sectionIndex = 0;
                t.sectionRepeat = 0;
            }
            t.activeSlot = static_cast<int>(e.sections->sections[t.sectionIndex].patternSlot);
            if (t.playing) {
                const double len = patternLength(e, t.activeSlot);
                if (t.patternPos >= len && len > 0.0) {
                    setPatternPos(t, std::fmod(t.patternPos, len));
                }
                t.lastEventPos = t.patternPos - 1e-9;
                t.nextEventIdx = cursorAfterPos(e, t.lastEventPos);
            }
        } else {
            t.sectionIndex = 0;
            t.sectionRepeat = 0;
        }
    }
}

void handleSetMode(SDEngine &e, int32_t mode) noexcept {
    TransportState &t = e.transport;
    if (mode == t.mode) return;
    releaseSequencerVoices(e);
    clearPending(e);
    t.mode = mode == SD_MODE_SONG ? SD_MODE_SONG : SD_MODE_PATTERN;
    t.queuedSlot = -1;
    t.songFinished = false;
    if (t.mode == SD_MODE_SONG) {
        t.sectionIndex = 0;
        t.sectionRepeat = 0;
        if (e.sections && e.sections->count > 0) {
            t.activeSlot = static_cast<int>(e.sections->sections[0].patternSlot);
        }
        if (t.playing) {
            setPatternPos(t, 0.0);
            t.lastEventPos = -1.0;
            t.nextEventIdx = 0;
        }
    } else {
        t.activeSlot = t.selectedSlot;
        if (t.playing) {
            const double len = patternLength(e, t.activeSlot);
            if (t.patternPos >= len && len > 0.0) {
                setPatternPos(t, std::fmod(t.patternPos, len));
            }
            t.lastEventPos = t.patternPos - 1e-9;
            t.nextEventIdx = cursorAfterPos(e, t.lastEventPos);
        }
    }
}

void handleSelectPattern(SDEngine &e, const SelectPayload &p) noexcept {
    TransportState &t = e.transport;
    const int slot = static_cast<int>(p.slot);
    t.selectedSlot = slot;
    if (t.mode == SD_MODE_SONG) return;
    if (!t.playing || !t.running) {
        t.activeSlot = slot;
        t.queuedSlot = -1;
        const double len = patternLength(e, slot);
        if (t.patternPos >= len && len > 0.0) {
            setPatternPos(t, std::fmod(t.patternPos, len));
        }
        t.lastEventPos = t.patternPos - 1e-9;
        t.nextEventIdx = cursorAfterPos(e, t.lastEventPos);
        return;
    }
    if (p.immediately) {
        t.activeSlot = slot;
        t.queuedSlot = -1;
        const double len = patternLength(e, slot);
        if (t.patternPos >= len && len > 0.0) {
            setPatternPos(t, std::fmod(t.patternPos, len));
        }
        t.lastEventPos = t.patternPos - 1e-9;
        t.nextEventIdx = cursorAfterPos(e, t.lastEventPos);
        return;
    }
    if (slot == t.activeSlot) {
        t.queuedSlot = -1;
        return;
    }
    double nextBar;
    if (t.absTick < 1e-9) {
        nextBar = kBarTicks;
    } else {
        nextBar = std::ceil((t.absTick + 1e-9) / kBarTicks) * kBarTicks;
    }
    t.queuedSlot = slot;
    t.queuedAtAbs = nextBar;
}

void handleSetTempo(SDEngine &e, double bpm) noexcept {
    TransportState &t = e.transport;
    t.bpm = clampd(bpm, 20.0, 480.0);
    t.ticksPerFrame = t.bpm * kTicksPerQuarter / 60.0 / e.sampleRate;
    MasterState &m = e.master;
    m.delayTargetSamples = clampd(static_cast<double>(m.params.delayBeats) * 60.0 / t.bpm
                                      * e.sampleRate,
                                  1.0, static_cast<double>(m.delay.capacity - 4));
    m.delay.delaySamples.setTarget(m.delayTargetSamples,
                                   static_cast<int>(std::max(1.0, std::round(0.025 * e.sampleRate))));
}

void handlePlay(SDEngine &e, uint32_t countIn) noexcept {
    TransportState &t = e.transport;
    const bool wasFinished = t.songFinished;
    releaseSequencerVoices(e);
    clearPending(e);
    t.rngState = t.seed;
    t.songFinished = false;
    t.queuedSlot = -1;
    setAbsTick(t, 0.0);
    t.lastEventPos = -1.0;
    t.nextEventIdx = 0;
    if (t.mode == SD_MODE_SONG && e.sections && e.sections->count > 0) {
        if (wasFinished || t.sectionIndex < 0
            || t.sectionIndex >= static_cast<int>(e.sections->count)) {
            t.sectionIndex = 0;
        }
        t.sectionRepeat = 0;
        t.activeSlot = static_cast<int>(e.sections->sections[t.sectionIndex].patternSlot);
        setPatternPos(t, 0.0);
    } else {
        const double len = patternLength(e, t.activeSlot);
        if (t.patternPos >= len && len > 0.0) {
            setPatternPos(t, std::fmod(t.patternPos, len));
        }
        if (t.patternPos > 0.0) {
            t.lastEventPos = t.patternPos - 1e-9;
            t.nextEventIdx = cursorAfterPos(e, t.lastEventPos);
        }
    }
    t.playing = true;
    t.nextMetronomeAbs = 0.0;
    if (countIn > 0) {
        t.countIn = true;
        t.countInTotal = static_cast<int>(countIn);
        setCountInPos(t, 0.0);
        t.countInBeatFired = 0;
        t.running = false;
    } else {
        t.countIn = false;
        t.countInTotal = 0;
        setCountInPos(t, 0.0);
        t.countInBeatFired = 0;
        t.running = true;
    }
}

void handleStop(SDEngine &e) noexcept {
    TransportState &t = e.transport;
    clearPending(e);
    releaseSequencerVoices(e);
    t.playing = false;
    t.running = false;
    t.countIn = false;
    t.countInTotal = 0;
    setCountInPos(t, 0.0);
    t.countInBeatFired = 0;
    setPatternPos(t, 0.0);
    setAbsTick(t, 0.0);
    t.lastEventPos = -1.0;
    t.nextEventIdx = 0;
    t.queuedSlot = -1;
    t.songFinished = false;
    t.sectionIndex = 0;
    t.sectionRepeat = 0;
}

void handleLocate(SDEngine &e, double tick) noexcept {
    TransportState &t = e.transport;
    double len = patternLength(e, t.activeSlot);
    if (len <= 0.0) len = kBarTicks;
    if (!std::isfinite(tick) || tick < 0.0) tick = 0.0;
    if (tick >= len) tick = std::fmod(tick, len);
    releaseSequencerVoices(e);
    clearPending(e);
    setPatternPos(t, tick);
    t.lastEventPos = tick - 1e-9;
    t.nextEventIdx = cursorAfterPos(e, t.lastEventPos);
    if (t.playing) {
        t.nextMetronomeAbs = std::ceil((t.absTick + 1e-9) / kBeatTicks) * kBeatTicks;
    }
}

void handleLocateSection(SDEngine &e, uint32_t sectionIndex) noexcept {
    if (!e.sections || sectionIndex >= e.sections->count) return;
    TransportState &t = e.transport;
    releaseSequencerVoices(e);
    clearPending(e);
    t.sectionIndex = static_cast<int>(sectionIndex);
    t.sectionRepeat = 0;
    t.activeSlot = static_cast<int>(e.sections->sections[sectionIndex].patternSlot);
    setPatternPos(t, 0.0);
    t.lastEventPos = -1.0;
    t.nextEventIdx = 0;
    t.songFinished = false;
}

void handleDeckSetBuffer(SDEngine &e, const DeckBufferPayload &p) noexcept {
    stopDeckReaders(e);
    if (e.deck.attached.tokenSlot >= 0) {
        releaseTokenRef(e, e.deck.attached.tokenSlot);
    }
    e.deck.attached = BufferView{};
    if (p.left && p.frames > 0) {
        const int slot = acquireToken(e, p.token);
        e.deck.attached = makeBufferView(p.left, p.right, p.frames, p.sampleRate, p.token, slot);
    }
}

void handleDeckPlay(SDEngine &e, const DeckPlayPayload &p) noexcept {
    if (!startDeckReader(e, p.from, p.to, p.loop)) {
        stopDeckReaders(e);
    }
}

void handleDeckSetRange(SDEngine &e, const DeckPlayPayload &p) noexcept {
    const BufferView b = e.deck.attached;
    if (!b.valid || b.frames == 0) return;
    const double lo = clampd(p.from, 0.0, static_cast<double>(b.frames));
    const double hi = clampd(p.to, 0.0, static_cast<double>(b.frames));
    if (hi <= lo) {
        stopDeckReaders(e);
        return;
    }
    int newest = -1;
    for (int i = 0; i < kMaxDeckReaders; ++i) {
        const DeckReader &r = e.deck.readers[i];
        if (!r.active || r.fadingOut) continue;
        if (newest < 0 || r.serial > e.deck.readers[newest].serial) newest = i;
    }
    if (newest < 0) return;
    DeckReader &r = e.deck.readers[newest];
    const double cur = r.from + r.pos;
    if (cur >= lo && cur < hi) {
        r.from = lo;
        r.to = hi;
        r.loop = p.loop;
        r.pos = cur - lo;
        const double L = hi - lo;
        const double step = clampd(b.sampleRate / e.sampleRate, 1.0 / 16.0, 16.0);
        r.xfadeFrames = p.loop ? std::min(step * e.sampleRate * 0.005, L * 0.25) : 0.0;
    } else {
        startDeckReader(e, p.from, p.to, p.loop);
    }
}

void handleCommand(SDEngine &e, const Command &cmd) noexcept {
    switch (cmd.kind) {
        case CmdKind::SetPadBuffer: handleSetPadBuffer(e, cmd.padBuffer); break;
        case CmdKind::SetPadParams: handleSetPadParams(e, cmd.padParams); break;
        case CmdKind::SetMaster: applyMaster(e, cmd.master); break;
        case CmdKind::SetPattern: handleSetPattern(e, cmd.pattern); break;
        case CmdKind::SetSections: handleSetSections(e, cmd.sections); break;
        case CmdKind::SetMode: handleSetMode(e, cmd.mode); break;
        case CmdKind::SelectPattern: handleSelectPattern(e, cmd.select); break;
        case CmdKind::SetTempo: handleSetTempo(e, cmd.bpm); break;
        case CmdKind::SetSwing: e.transport.swing = clampd(cmd.swing, 0.5, 0.75); break;
        case CmdKind::SetMetronome:
            e.transport.metronomeEnabled = cmd.metronome.enabled;
            e.transport.metronomeGain = cmd.metronome.gain;
            if (cmd.metronome.enabled && e.transport.running) {
                const double next = std::ceil((e.transport.absTick + 1e-9) / kBeatTicks)
                    * kBeatTicks;
                if (e.transport.nextMetronomeAbs < next) e.transport.nextMetronomeAbs = next;
            }
            break;
        case CmdKind::SetSeed:
            e.transport.seed = cmd.seed;
            e.transport.rngState = cmd.seed;
            break;
        case CmdKind::Play: handlePlay(e, cmd.countIn); break;
        case CmdKind::Stop: handleStop(e); break;
        case CmdKind::Locate: handleLocate(e, cmd.tick); break;
        case CmdKind::LocateSection: handleLocateSection(e, cmd.sectionIndex); break;
        case CmdKind::AllNotesOff:
            for (int i = 0; i < kMaxVoices; ++i) {
                Voice &v = e.voices[i];
                if (!v.active) continue;
                if (!v.releasing) {
                    emitHit(e, static_cast<uint32_t>(v.pad), v.lane, 0.0f,
                            v.eventSemitones, true);
                }
                moveVoiceToTail(e, i);
            }
            break;
        case CmdKind::DeckSetBuffer: handleDeckSetBuffer(e, cmd.deckBuffer); break;
        case CmdKind::DeckPlay: handleDeckPlay(e, cmd.deckPlay); break;
        case CmdKind::DeckSetRange: handleDeckSetRange(e, cmd.deckPlay); break;
        case CmdKind::DeckStop: stopDeckReaders(e); break;
        case CmdKind::DeckSetGain: e.deck.gain.setTarget(cmd.deckGain, smoothFrames(e)); break;
        case CmdKind::DeckSetPitch: e.deck.pitch.setTarget(cmd.deckPitch, smoothFrames(e)); break;
        case CmdKind::Trigger: handleTrigger(e, cmd.perf); break;
        case CmdKind::Release: handleRelease(e, cmd.perf); break;
    }
}

bool processCommands(SDEngine &e) noexcept {
    bool any = false;
    Command cmd;
    while (e.controlRing.pop(cmd)) {
        handleCommand(e, cmd);
        any = true;
    }
    while (e.midiRing.pop(cmd)) {
        handleCommand(e, cmd);
        any = true;
    }
    return any;
}

inline bool isAudioProcessingSilent(const SDEngine &e) noexcept {
    return !e.transport.playing
        && e.activeVoiceMask == 0
        && !hasActiveTails(e)
        && e.activeClickMask == 0
        && e.activeDeckMask == 0
        && !e.master.delay.awake
        && !e.master.reverb.awake
        && !e.master.limiter.awake
        && !e.master.djHasState;
}

void skipMasterSmoothers(SDEngine &e, uint32_t frames) noexcept {
    const int n = static_cast<int>(frames);
    e.bend.skip(n);
    e.deck.gain.skip(n);
    e.deck.pitch.skip(n);
    e.master.gain.skip(n);
    e.master.dj.skip(n);
    e.master.compAmount.skip(n);
    e.master.delay.delaySamples.skip(n);
    e.master.delay.feedback.skip(n);
    e.master.delay.toneCoef.skip(n);
    e.master.reverb.size.skip(n);
    e.master.reverb.dampCoef.skip(n);
    e.master.limiter.blend.skip(n);
}

void renderOneSample(SDEngine &e, float &outL, float &outR) noexcept {
    e.deckFrameNow = computeDeckFrame(e);
    updateTransportAtSample(e);

    float dryL = 0.0f;
    float dryR = 0.0f;
    float delayInL = 0.0f;
    float delayInR = 0.0f;
    float revInL = 0.0f;
    float revInR = 0.0f;

    const float bendVal = e.bend.next();
    const float bendRatio = bendVal == 0.0f
        ? 1.0f : static_cast<float>(std::exp2(static_cast<double>(bendVal) * (1.0 / 12.0)));

    VoiceSample s;
    uint64_t vm = e.activeVoiceMask;
    while (vm) {
        const int i = __builtin_ctzll(vm);
        vm &= vm - 1;
        Voice &v = e.voices[i];
        if (!v.active) continue;
        const int pad = v.pad;
        const bool wasTail = v.tail;
        if (!processVoice(e, v, bendRatio, s)) continue;
        dryL += s.l;
        dryR += s.r;
        delayInL += s.delayL;
        delayInR += s.delayR;
        revInL += s.reverbL;
        revInR += s.reverbR;
        if (!wasTail && pad >= 0 && pad < SD_PAD_COUNT) {
            const float peak = std::max(std::fabs(s.l), std::fabs(s.r));
            if (peak > e.chunkPadPeak[pad]) e.chunkPadPeak[pad] = peak;
        }
    }
    for (int word = 0; word < 3; ++word) {
        uint64_t tm = e.activeTailMask[word];
        const int base = word * 64;
        while (tm) {
            const int bit = __builtin_ctzll(tm);
            tm &= tm - 1;
            const int i = base + bit;
            Voice &v = e.tails[i];
            if (!v.active) continue;
            if (!processVoice(e, v, bendRatio, s)) continue;
            dryL += s.l;
            dryR += s.r;
            delayInL += s.delayL;
            delayInR += s.delayR;
            revInL += s.reverbL;
            revInR += s.reverbR;
        }
    }

    uint8_t cm = e.activeClickMask;
    while (cm) {
        const int i = __builtin_ctz(cm);
        cm &= static_cast<uint8_t>(cm - 1);
        ClickVoice &c = e.clicks[i];
        if (!c.active) continue;
        const float click = static_cast<float>(std::sin(c.phase) * c.gain * c.env);
        c.phase += c.phaseInc;
        c.env *= c.decay;
        if (c.env < 1e-4f) {
            c.active = false;
            clearClickBit(e, i);
        }
        dryL += click;
        dryR += click;
    }

    renderDeckSample(e, dryL, dryR);

    float wetL = 0.0f;
    float wetR = 0.0f;
    processDelay(e, delayInL, delayInR, wetL, wetR);
    float mixL = dryL + wetL;
    float mixR = dryR + wetR;
    processReverb(e, revInL, revInR, wetL, wetR);
    mixL += wetL;
    mixR += wetR;

    processDjFilter(e, mixL, mixR);
    float compReduction = 1.0f;
    processCompressor(e, mixL, mixR, compReduction);
    const float masterGain = e.master.gain.next();
    mixL *= masterGain;
    mixR *= masterGain;
    float limiterGain = 1.0f;
    processLimiter(e, mixL, mixR, limiterGain);

    mixL = flushDenormal(clampf(sanitizeFloat(mixL), -32.0f, 32.0f));
    mixR = flushDenormal(clampf(sanitizeFloat(mixR), -32.0f, 32.0f));

    const float absL = std::fabs(mixL);
    const float absR = std::fabs(mixR);
    if (absL > e.chunkMasterL) e.chunkMasterL = absL;
    if (absR > e.chunkMasterR) e.chunkMasterR = absR;
    float reduction = compReduction * limiterGain;
    if (reduction > 1.0f) reduction = 1.0f;
    if (reduction < 1e-4f) reduction = 1e-4f;
    if (reduction < e.chunkMinGain) e.chunkMinGain = reduction;

    outL = mixL;
    outR = mixR;
    advanceTransportAfterSample(e);
}

void applyChunkMeters(SDEngine &e, uint32_t frames) noexcept {
    if (!e.metersNonZero && e.chunkMasterL == 0.0f && e.chunkMasterR == 0.0f
        && e.chunkMinGain >= 0.9999f) {
        return;
    }
    const double sec = static_cast<double>(frames) / e.sampleRate;
    const float decay = static_cast<float>(std::pow(0.1, sec / 0.3));
    e.meterMasterL = std::max(e.meterMasterL * decay, e.chunkMasterL);
    e.meterMasterR = std::max(e.meterMasterR * decay, e.chunkMasterR);
    if (e.meterMasterL < 1e-6f) e.meterMasterL = 0.0f;
    if (e.meterMasterR < 1e-6f) e.meterMasterR = 0.0f;

    bool anyNonZero = e.meterMasterL > 0.0f || e.meterMasterR > 0.0f;
    for (int i = 0; i < SD_PAD_COUNT; ++i) {
        float v = std::max(e.meterPadPeak[i] * decay, e.chunkPadPeak[i]);
        if (v < 1e-6f) v = 0.0f;
        else anyNonZero = true;
        e.meterPadPeak[i] = v;
        e.chunkPadPeak[i] = 0.0f;
    }
    const float chunkMin = std::min(e.chunkMinGain, 1.0f);
    e.meterMinGain = std::min(chunkMin, 1.0f - (1.0f - e.meterMinGain) * decay);
    e.chunkMinGain = 1.0f;
    const bool bypassed = e.master.compAmount.value <= 1e-6f
        && e.master.compAmount.target <= 1e-6f
        && !e.master.limiterOn && e.master.limiter.blend.value <= 1e-6f;
    if (bypassed || e.meterMinGain >= 0.9999f) {
        e.meterMinGain = 1.0f;
        e.meterGainReduction = 0.0f;
    } else {
        e.meterGainReduction = -20.0f * std::log10(std::max(e.meterMinGain, 1e-4f));
        anyNonZero = true;
    }
    e.chunkMasterL = 0.0f;
    e.chunkMasterR = 0.0f;
    e.metersNonZero = anyNonZero;
}

} // namespace

namespace sampler {

void publishStatus(SDEngine &e) noexcept {
    e.deckFrameNow = computeDeckFrame(e);
    StatusStore &s = e.status;
    const TransportState &t = e.transport;

    uint32_t activeVoices = 0;
    float playhead[SD_PAD_COUNT];
    uint64_t bestSerial[SD_PAD_COUNT];
    for (int i = 0; i < SD_PAD_COUNT; ++i) {
        playhead[i] = -1.0f;
        bestSerial[i] = 0;
    }
    uint64_t vm = e.activeVoiceMask;
    while (vm) {
        const int i = __builtin_ctzll(vm);
        vm &= vm - 1;
        const Voice &v = e.voices[i];
        if (!v.active) continue;
        ++activeVoices;
        if (v.pad >= 0 && v.pad < SD_PAD_COUNT && v.serial >= bestSerial[v.pad]) {
            bestSerial[v.pad] = v.serial;
            const double L = v.endF - v.startF;
            if (L > 0.0) {
                const double rp = v.reverse ? (v.endF - 1.0 - v.pos) : (v.startF + v.pos);
                playhead[v.pad] = static_cast<float>(clampd((rp - v.startF) / L, 0.0, 1.0));
            }
        }
    }
    if (activeVoices > 0) {
        for (int i = 0; i < SD_PAD_COUNT; ++i) {
            if (e.targets[i].muted) playhead[i] = -1.0f;
        }
    }

    int beatsLeft = 0;
    if (t.countIn) {
        beatsLeft = t.countInTotal - static_cast<int>(std::floor(t.countInPos + 1e-9));
        if (beatsLeft < 0) beatsLeft = 0;
        if (beatsLeft > t.countInTotal) beatsLeft = t.countInTotal;
    }
    const int32_t sectionIndex = (t.mode == SD_MODE_SONG && e.sections && e.sections->count > 0)
        ? t.sectionIndex : -1;

    const uint64_t seq = s.seq.load(std::memory_order_relaxed);
    s.seq.store(seq + 1, std::memory_order_release);
    s.tick.store(t.running ? t.patternPos : 0.0, std::memory_order_relaxed);
    s.absoluteTick.store(t.playing ? t.absTick : 0.0, std::memory_order_relaxed);
    s.deckFrame.store(e.deckFrameNow, std::memory_order_relaxed);
    s.patternSlot.store(t.playing ? t.activeSlot : -1, std::memory_order_relaxed);
    s.queuedPatternSlot.store(t.queuedSlot, std::memory_order_relaxed);
    s.sectionIndex.store(sectionIndex, std::memory_order_relaxed);
    s.sectionRepeat.store(t.mode == SD_MODE_SONG ? t.sectionRepeat : 0, std::memory_order_relaxed);
    s.countInBeatsLeft.store(beatsLeft, std::memory_order_relaxed);
    s.activeVoices.store(activeVoices, std::memory_order_relaxed);
    s.droppedCommands.store(e.droppedCommands.load(std::memory_order_relaxed),
                            std::memory_order_relaxed);
    s.masterPeakL.store(e.meterMasterL, std::memory_order_relaxed);
    s.masterPeakR.store(e.meterMasterR, std::memory_order_relaxed);
    s.gainReductionDb.store(e.meterGainReduction, std::memory_order_relaxed);
    s.renderLoad.store(e.renderLoad, std::memory_order_relaxed);
    for (int i = 0; i < SD_PAD_COUNT; ++i) {
        s.padPeak[i].store(e.meterPadPeak[i], std::memory_order_relaxed);
        s.padPlayhead[i].store(playhead[i], std::memory_order_relaxed);
    }
    s.playing.store(t.playing, std::memory_order_relaxed);
    s.songFinished.store(t.songFinished, std::memory_order_relaxed);
    std::atomic_thread_fence(std::memory_order_release);
    s.seq.store(seq + 2, std::memory_order_release);
}

void processPendingCommandsOnly(SDEngine &e) noexcept {
    const bool hadCommands = processCommands(e);
    e.bend.setTarget(e.bendTarget.load(std::memory_order_relaxed), smoothFrames(e));
    flushReadyTokens(e);
    const bool idle = isAudioProcessingSilent(e);
    e.idleFlag.store(idle, std::memory_order_release);
    if (hadCommands) {
        e.statusPublishedIdle = false;
        publishStatus(e);
    }
}

bool isEngineIdle(const SDEngine &e) noexcept {
    return e.idleFlag.load(std::memory_order_acquire)
        && e.controlRing.empty()
        && e.midiRing.empty();
}

bool renderBlock(SDEngine &e, float *outL, float *outR, uint32_t frames) noexcept {
    const bool hadCommands = processCommands(e);
    e.bend.setTarget(e.bendTarget.load(std::memory_order_relaxed), smoothFrames(e));

    // Ultra-fast idle path: zero CPU work when completely silent and settled.
    if (isAudioProcessingSilent(e)) {
        std::memset(outL, 0, static_cast<size_t>(frames) * sizeof(float));
        std::memset(outR, 0, static_cast<size_t>(frames) * sizeof(float));
        skipMasterSmoothers(e, frames);
        const bool hadMeters = e.metersNonZero;
        if (hadMeters) applyChunkMeters(e, frames);
        if (e.tokensDirty) flushReadyTokens(e);
        if (e.renderLoad > 0.0f) {
            const double dt = static_cast<double>(frames) / e.sampleRate;
            const float alpha = static_cast<float>(1.0 - std::exp(-dt / 0.05));
            e.renderLoad += (0.0f - e.renderLoad) * alpha;
            if (e.renderLoad < 1e-5f) e.renderLoad = 0.0f;
        }
        e.renderedAnyBlock = true;
        e.idleFlag.store(true, std::memory_order_release);
        if (hadCommands || hadMeters || e.renderLoad > 0.0f || !e.statusPublishedIdle) {
            publishStatus(e);
            e.statusPublishedIdle = !e.metersNonZero && e.renderLoad == 0.0f;
        }
        return false;
    }

    const double clockStart = readClockTicks();
    e.idleFlag.store(false, std::memory_order_release);
    e.statusPublishedIdle = false;

    bool anyNonZeroOutput = false;
    uint32_t done = 0;
    while (done < frames) {
        const uint32_t chunk = std::min<uint32_t>(frames - done, kRenderChunkFrames);
        if (isAudioProcessingSilent(e)) {
            std::memset(outL + done, 0, static_cast<size_t>(chunk) * sizeof(float));
            std::memset(outR + done, 0, static_cast<size_t>(chunk) * sizeof(float));
            skipMasterSmoothers(e, chunk);
            applyChunkMeters(e, chunk);
            if (e.tokensDirty) flushReadyTokens(e);
        } else {
            for (uint32_t i = 0; i < chunk; ++i) {
                float l = 0.0f;
                float r = 0.0f;
                renderOneSample(e, l, r);
                outL[done + i] = l;
                outR[done + i] = r;
            }
            if (e.chunkMasterL > 0.0f || e.chunkMasterR > 0.0f) anyNonZeroOutput = true;
            maintainFxSleep(e);
            applyChunkMeters(e, chunk);
            if (e.tokensDirty) flushReadyTokens(e);
        }
        done += chunk;
        if (done < frames) publishStatus(e);
    }

    const double elapsedNs = (readClockTicks() - clockStart) * e.nsPerTick;
    const double audioNs = static_cast<double>(frames) / e.sampleRate * 1e9;
    float load = audioNs > 0.0 ? static_cast<float>(elapsedNs / audioNs) : 0.0f;
    if (!std::isfinite(load) || load < 0.0f) load = 0.0f;
    if (!e.renderedAnyBlock) {
        e.renderLoad = load;
        e.renderedAnyBlock = true;
    } else {
        const double dt = static_cast<double>(frames) / e.sampleRate;
        const float alpha = static_cast<float>(1.0 - std::exp(-dt / 0.05));
        e.renderLoad += (load - e.renderLoad) * alpha;
    }
    e.idleFlag.store(isAudioProcessingSilent(e), std::memory_order_release);
    publishStatus(e);
    return anyNonZeroOutput;
}

} // namespace sampler
