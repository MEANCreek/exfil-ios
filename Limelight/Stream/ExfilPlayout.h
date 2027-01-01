//
//  ExfilPlayout.h
//  Exfil
//
//  The sound waiting on this phone between the network and the speaker, kept as
//  short as the connection allows so it stays with the picture.
//
//  The network's thread pushes, the speaker's realtime thread pulls; neither ever
//  waits for the other. What counts is the least that was waiting just after a
//  pull: anything beyond a small margin there is delay that does nothing, so it's
//  played off at up to 2% faster (not heard), or skipped when it's a lot. The
//  margin grows when a late packet caused a gap, and slowly shrinks again. A PC
//  that goes quiet sends nothing, which also empties the buffer: that isn't
//  lateness and never makes the delay grow.
//
//  Tests: Tools/playout-test.c
//

#ifndef ExfilPlayout_h
#define ExfilPlayout_h

#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define EXFIL_PLAYOUT_FRAMES 32768      // 0.68 s at 48 kHz, a power of two
#define EXFIL_PLAYOUT_WINDOWS 12        // × 250 ms: how long a close call is remembered
#define EXFIL_PLAYOUT_START_MS 10.0
#define EXFIL_PLAYOUT_MIN_MS 5.0
#define EXFIL_PLAYOUT_MAX_MS 60.0
#define EXFIL_PLAYOUT_SKIP_MS 40.0      // this much too much is skipped, not played off

typedef struct {
    short* ring;
    int channels, rate;
    _Atomic uint64_t written, read;     // frames, ever
    _Atomic bool resetAsked;
    _Atomic uint32_t dries;             // times it ran out while playing
    _Atomic uint32_t pulls;
    _Atomic float marginMs;
    _Atomic float waitingMs;            // smoothed, for the connection monitor
    _Atomic int packetFrames;

    // The pushing thread's own
    double pushedMs, baseMs, lastPushMs, lastLateMs, lastShrinkMs, gapMs, watchUntilMs;
    uint32_t driesSeen;
    bool pushedAny;

    // The pulling thread's own
    bool playing;
    double part, speed;                 // part: how far between two frames the next one is
    int fadeIn;
    double lows[EXFIL_PLAYOUT_WINDOWS]; // least waiting in each window, in frames
    int lowCount;
    double low;
    int windowFrames;
} ExfilPlayout;

static inline bool ExfilPlayoutInit(ExfilPlayout* p, int rate, int channels) {
    memset(p, 0, sizeof(*p));
    p->ring = (short*)calloc((size_t)EXFIL_PLAYOUT_FRAMES * channels, sizeof(short));
    p->rate = rate;
    p->channels = channels;
    p->speed = 1;
    p->low = 1e9;
    atomic_store(&p->marginMs, (float)EXFIL_PLAYOUT_START_MS);
    return p->ring != NULL;
}

/// Only once nothing pushes or pulls any more
static inline void ExfilPlayoutFree(ExfilPlayout* p) {
    free(p->ring);
    p->ring = NULL;
}

/// Forget what's waiting (the speaker was away). Any thread.
static inline void ExfilPlayoutReset(ExfilPlayout* p) {
    atomic_store(&p->resetAsked, true);
}

// ---------------------------------------------------------------- network side

static inline void ExfilPlayoutJudge(ExfilPlayout* p, double nowMs) {
    // How late this packet is, against the quickest lately. Packets that were held up
    // arrive in a bunch and catch up again; after a silence they stay "late" for good.
    double late = nowMs - p->pushedMs;
    if (!p->pushedAny) {
        p->pushedAny = true;
        p->baseMs = late;
        p->lastShrinkMs = p->lastLateMs = nowMs;
    }
    p->baseMs = fmin(p->baseMs + (nowMs - p->lastPushMs) * 0.0005, late);

    uint32_t dries = atomic_load(&p->dries);
    if (dries != p->driesSeen) {
        p->driesSeen = dries;
        if (p->watchUntilMs == 0) {
            p->gapMs = late - p->baseMs;
            p->watchUntilMs = nowMs + fmin(p->gapMs, 1000) + 40;
        }
    }
    if (p->watchUntilMs > 0) {
        if (late <= p->baseMs + p->gapMs / 2) {
            float margin = atomic_load(&p->marginMs) + (float)fmin(fmax(p->gapMs / 2, 5), 20);
            atomic_store(&p->marginMs, fminf(margin, (float)EXFIL_PLAYOUT_MAX_MS));
            p->lastLateMs = nowMs;
            p->watchUntilMs = 0;
        } else if (nowMs > p->watchUntilMs) {
            p->baseMs = late;   // it was quiet, that's all
            p->watchUntilMs = 0;
        }
    } else if (late - p->baseMs > 1000) {
        p->baseMs = late;
    }

    if (nowMs - p->lastLateMs > 5000 && nowMs - p->lastShrinkMs > 5000) {
        atomic_store(&p->marginMs, fmaxf(atomic_load(&p->marginMs) - 1, (float)EXFIL_PLAYOUT_MIN_MS));
        p->lastShrinkMs = nowMs;
    }
    p->lastPushMs = nowMs;
}

/// Adds a decoded packet. False when there's no room, which only happens when nothing pulls.
static inline bool ExfilPlayoutPush(ExfilPlayout* p, const short* samples, int frames, double nowMs) {
    if (frames <= 0) return true;
    if (!p->pushedAny) p->lastPushMs = nowMs;
    ExfilPlayoutJudge(p, nowMs);
    p->pushedMs += frames * 1000.0 / p->rate;
    atomic_store(&p->packetFrames, frames);

    uint64_t w = atomic_load_explicit(&p->written, memory_order_relaxed);
    uint64_t r = atomic_load_explicit(&p->read, memory_order_acquire);
    if (w - r + (uint64_t)frames > EXFIL_PLAYOUT_FRAMES) return false;
    int at = (int)(w & (EXFIL_PLAYOUT_FRAMES - 1));
    int first = EXFIL_PLAYOUT_FRAMES - at < frames ? EXFIL_PLAYOUT_FRAMES - at : frames;
    memcpy(p->ring + (size_t)at * p->channels, samples, (size_t)first * p->channels * sizeof(short));
    memcpy(p->ring, samples + (size_t)first * p->channels, (size_t)(frames - first) * p->channels * sizeof(short));
    atomic_store_explicit(&p->written, w + (uint64_t)frames, memory_order_release);
    return true;
}

// ---------------------------------------------------------------- speaker side

static inline short* ExfilPlayoutFrame(ExfilPlayout* p, uint64_t frame) {
    return p->ring + (size_t)(frame & (EXFIL_PLAYOUT_FRAMES - 1)) * p->channels;
}

static inline void ExfilPlayoutForgetLows(ExfilPlayout* p) {
    p->lowCount = 0;
    p->low = 1e9;
    p->windowFrames = 0;
    p->speed = 1;
}

/// Ends a 250 ms window: sets the speed for the next one, returns frames to skip now
static inline uint64_t ExfilPlayoutEndWindow(ExfilPlayout* p) {
    double ms = p->rate / 1000.0, margin = atomic_load(&p->marginMs) * ms, low = p->low;
    // Earlier windows had what was played off since still waiting, so they count for less
    double playedOff = (p->speed - 1) * p->windowFrames;
    for (int i = 0; i < p->lowCount; i++) p->lows[i] -= playedOff;
    if (p->lowCount == EXFIL_PLAYOUT_WINDOWS) {
        memmove(p->lows, p->lows + 1, (EXFIL_PLAYOUT_WINDOWS - 1) * sizeof(double));
        p->lowCount--;
    }
    p->lows[p->lowCount++] = low;
    p->low = 1e9;
    p->windowFrames = 0;
    p->speed = 1;
    if (low > margin + EXFIL_PLAYOUT_SKIP_MS * ms) {
        ExfilPlayoutForgetLows(p);
        return (uint64_t)(low - margin);
    }
    double least = low;
    for (int i = 0; i < p->lowCount; i++) least = fmin(least, p->lows[i]);
    double extra = least - margin;
    if (extra > ms) p->speed = 1 + fmin(extra / p->rate, 0.02);           // gone in a second
    else if (least < margin / 2) p->speed = 1 - fmin((margin - least) / p->rate, 0.005);
    return 0;
}

/// Fills `out`. Silence when there's nothing to play. Never blocks or allocates.
static inline void ExfilPlayoutPull(ExfilPlayout* p, short* out, int frames) {
    int ch = p->channels;
    double ms = p->rate / 1000.0;
    atomic_fetch_add(&p->pulls, 1);
    uint64_t w = atomic_load_explicit(&p->written, memory_order_acquire);
    uint64_t r = atomic_load_explicit(&p->read, memory_order_relaxed);
    if (atomic_exchange(&p->resetAsked, false)) {
        r = w;
        p->playing = false;
    }
    int waiting = (int)(w - r);
    if (!p->playing) {
        int enough = (int)(atomic_load(&p->marginMs) * ms) + frames + atomic_load(&p->packetFrames);
        if (enough > EXFIL_PLAYOUT_FRAMES / 2) enough = EXFIL_PLAYOUT_FRAMES / 2;
        if (waiting == 0 || waiting < enough) {
            memset(out, 0, (size_t)frames * ch * sizeof(short));
            atomic_store_explicit(&p->read, r, memory_order_release);
            atomic_store(&p->waitingMs, 0);
            return;
        }
        r = w - (uint64_t)enough;
        waiting = enough;
        p->playing = true;
        p->part = 0;
        p->fadeIn = (int)(2 * ms);
        ExfilPlayoutForgetLows(p);
    }

    double speed = p->speed;
    if (speed == 1) p->part = 0;
    if ((int)(p->part + (frames - 1) * speed) + 2 > waiting) {
        speed = 1;
        p->part = 0;
    }
    int got = frames;
    if (waiting < frames) {
        // Ran out: fade what's left and wait until there's enough again
        got = waiting;
        int fade = got < (int)(2 * ms) ? got : (int)(2 * ms);
        for (int f = 0; f < got; f++) {
            const short* from = ExfilPlayoutFrame(p, r + (uint64_t)f);
            float g = f >= got - fade ? (float)(got - f) / (fade + 1) : 1;
            for (int c = 0; c < ch; c++) out[f * ch + c] = (short)(from[c] * g);
        }
        memset(out + (size_t)got * ch, 0, (size_t)(frames - got) * ch * sizeof(short));
        r = w;
        p->playing = false;
        atomic_fetch_add(&p->dries, 1);
    } else if (speed == 1) {
        for (int f = 0; f < frames; f++) memcpy(out + f * ch, ExfilPlayoutFrame(p, r + (uint64_t)f), (size_t)ch * sizeof(short));
        r += (uint64_t)frames;
    } else {
        for (int f = 0; f < frames; f++) {
            double at = p->part + f * speed;
            int whole = (int)at;
            float between = (float)(at - whole);
            const short* a = ExfilPlayoutFrame(p, r + (uint64_t)whole);
            const short* b = ExfilPlayoutFrame(p, r + (uint64_t)whole + 1);
            for (int c = 0; c < ch; c++) out[f * ch + c] = (short)lrintf(a[c] + (b[c] - a[c]) * between);
        }
        double end = p->part + frames * speed;
        r += (uint64_t)end;
        p->part = end - floor(end);
    }
    for (int f = 0; f < got && p->fadeIn > 0; f++, p->fadeIn--) {
        float g = 1 - p->fadeIn / (float)(2 * ms);
        for (int c = 0; c < ch; c++) out[f * ch + c] = (short)(out[f * ch + c] * g);
    }

    if (p->playing) {
        double left = (double)(w - r);
        p->low = fmin(p->low, left);
        p->windowFrames += frames;
        float shown = atomic_load(&p->waitingMs), nowMs = (float)((left + frames / 2.0) / ms);
        atomic_store(&p->waitingMs, shown == 0 ? nowMs : shown + (nowMs - shown) * 0.02f);
        if (p->windowFrames >= p->rate / 4) {
            uint64_t skip = ExfilPlayoutEndWindow(p);
            if (skip > w - r) skip = w - r;
            if (skip > 0) {
                // Blend the last of this buffer into the place it jumps to, so it doesn't click
                int blend = frames < (int)(5 * ms) ? frames : (int)(5 * ms);
                if ((uint64_t)blend > r + skip) blend = 0;
                for (int i = 0; i < blend; i++) {
                    const short* to = ExfilPlayoutFrame(p, r + skip - (uint64_t)(blend - i));
                    float g = (float)(i + 1) / (blend + 1);
                    short* o = out + (size_t)(frames - blend + i) * ch;
                    for (int c = 0; c < ch; c++) o[c] = (short)lrintf(o[c] + (to[c] - o[c]) * g);
                }
                r += skip;
                p->part = 0;
            }
        }
    }
    atomic_store_explicit(&p->read, r, memory_order_release);
}

#endif
