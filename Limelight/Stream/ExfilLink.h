//
//  ExfilLink.h
//  Exfil
//
//  Reads the connection from the frames themselves: how long they queue on the
//  way, where the lag comes from, and when a smaller stream would fix it. Plain C
//  with no iOS in it, so Tools/link-test.c can run it against a pretend network.
//

#ifndef ExfilLink_h
#define ExfilLink_h

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

// ---------------------------------------------------------------- per frame

/// What arrived since the last look. Filled in by the video thread.
typedef struct {
    int frames, lost;
    long long bytes;
    // Arrival time minus the PC's timestamp. The two clocks differ by an unknown
    // fixed amount, so only the change matters: when it grows, frames are queueing.
    int64_t minDelayUs, maxDelayUs;
    uint64_t lastReceiveUs;   // kept between windows
} ExfilFrameWindow;

static inline void ExfilWindowAdd(ExfilFrameWindow* w, uint64_t receiveUs, uint64_t ptsUs, int bytes, int lostBefore) {
    int64_t delay = (int64_t)receiveUs - (int64_t)ptsUs;
    if (w->frames == 0 || delay < w->minDelayUs) w->minDelayUs = delay;
    if (w->frames == 0 || delay > w->maxDelayUs) w->maxDelayUs = delay;
    w->frames++;
    w->bytes += bytes;
    if (lostBefore > 0) w->lost += lostBefore;
    w->lastReceiveUs = receiveUs;
}

/// Hands over the window and starts the next one.
static inline ExfilFrameWindow ExfilWindowTake(ExfilFrameWindow* w) {
    ExfilFrameWindow out = *w;
    memset(w, 0, sizeof(*w));
    w->lastReceiveUs = out.lastReceiveUs;
    return out;
}

// ---------------------------------------------------------------- per second

#define EXFIL_LINK_HISTORY 120     // seconds kept for the report
#define EXFIL_LINK_BASE 60         // seconds the "nothing queueing" level is taken over
#define EXFIL_LINK_FLOOR_KBPS 3000 // below this the picture is unusable, and size isn't the problem
#define EXFIL_LINK_MAX_STEPS 3     // each step is a short reconnect: don't keep doing it

typedef struct {
    float queueMs;    // the least-delayed frame's wait: a queue that never emptied
    float spikeMs;    // the most-delayed frame's wait
    float rttMs;      // -1 when unknown
    float lossPct, kbps, hostMs, phoneMs;
    bool congested, stalled;
} ExfilLinkSample;

typedef struct {
    ExfilLinkSample samples[EXFIL_LINK_HISTORY];
    int count, next;
    int64_t delays[EXFIL_LINK_BASE];
    int delayCount, delayNext;
    float rtts[EXFIL_LINK_BASE];
    int rttCount, rttNext;
    bool timestamps;          // this PC sends real frame times
    int secondsInStream;      // since the picture came up
    int secondsSinceStep;
    int steps;
} ExfilLink;

/// A reconnect: frame times start over, the history and the step count don't.
static inline void ExfilLinkNewStream(ExfilLink* l) {
    l->delayCount = l->delayNext = 0;
    l->timestamps = false;
    l->secondsInStream = 0;
}

static inline const ExfilLinkSample* ExfilLinkBack(const ExfilLink* l, int secondsAgo) {
    if (secondsAgo >= l->count) return NULL;
    return &l->samples[(l->next - 1 - secondsAgo + 2 * EXFIL_LINK_HISTORY) % EXFIL_LINK_HISTORY];
}

/// One second of stream. `rttMs` is -1 when unknown.
static inline ExfilLinkSample ExfilLinkTick(ExfilLink* l, ExfilFrameWindow w, float rttMs, float hostMs, float phoneMs) {
    ExfilLinkSample s = { .rttMs = rttMs, .hostMs = hostMs, .phoneMs = phoneMs };
    l->secondsInStream++;
    l->secondsSinceStep++;
    s.stalled = w.frames == 0;
    s.kbps = w.bytes * 8 / 1000.0f;
    if (w.frames + w.lost > 0) s.lossPct = 100.0f * w.lost / (w.frames + w.lost);

    if (w.frames > 0) {
        // A PC that sends no frame times gets them made up from arrival times: always the same delay
        if (w.maxDelayUs != w.minDelayUs) l->timestamps = true;
        l->delays[l->delayNext] = w.minDelayUs;
        l->delayNext = (l->delayNext + 1) % EXFIL_LINK_BASE;
        if (l->delayCount < EXFIL_LINK_BASE) l->delayCount++;
        int64_t base = l->delays[0];
        for (int i = 1; i < l->delayCount; i++) if (l->delays[i] < base) base = l->delays[i];
        if (l->timestamps) {
            s.queueMs = (w.minDelayUs - base) / 1000.0f;
            s.spikeMs = (w.maxDelayUs - base) / 1000.0f;
        }
    }

    float rttOver = 0;
    if (rttMs >= 0) {
        l->rtts[l->rttNext] = rttMs;
        l->rttNext = (l->rttNext + 1) % EXFIL_LINK_BASE;
        if (l->rttCount < EXFIL_LINK_BASE) l->rttCount++;
        float base = l->rtts[0];
        for (int i = 1; i < l->rttCount; i++) if (l->rtts[i] < base) base = l->rtts[i];
        rttOver = rttMs - base;
    }

    // Congested: a queue that stayed up the whole second, and the round trip agrees (a slow
    // PC delays frames too, but not the round trip). One late burst isn't: its last frames
    // are back on time. Neither is the round trip alone when frames arrive on time: that's
    // the other direction, and a smaller picture won't help it.
    if (!s.stalled) {
        bool queue = l->timestamps ? s.queueMs >= 150 && (rttMs < 0 || rttOver >= 75) : rttOver >= 250;
        s.congested = queue || (s.lossPct >= 10 && w.frames + w.lost >= 10);
    }

    l->samples[l->next] = s;
    l->next = (l->next + 1) % EXFIL_LINK_HISTORY;
    if (l->count < EXFIL_LINK_HISTORY) l->count++;
    return s;
}

/// The bitrate to drop to now, or 0 to leave the stream alone. The caller reconnects
/// with it and calls ExfilLinkStepped.
static inline int ExfilLinkLowerTo(const ExfilLink* l, int currentKbps) {
    if (l->steps >= EXFIL_LINK_MAX_STEPS || currentKbps <= EXFIL_LINK_FLOOR_KBPS * 4 / 3) return 0;
    if (l->secondsInStream < 8 || (l->steps > 0 && l->secondsSinceStep < 30)) return 0;
    int bad = 0;
    float kbps = 0;
    for (int i = 0; i < 6; i++) {
        const ExfilLinkSample* s = ExfilLinkBack(l, i);
        if (s == NULL) return 0;
        if (s->congested) { bad++; kbps += s->kbps; }
    }
    if (bad < 4 || !ExfilLinkBack(l, 0)->congested) return 0;   // already clearing up: let it
    // While a queue stands, what arrives is what the link carries. The setting also covers
    // repair data (20%), and staying at 70% of the link leaves room for it to wobble.
    float target = kbps / bad * 1.25f * 0.7f;
    if (target > currentKbps * 0.7f) target = currentKbps * 0.7f;
    if (target < currentKbps * 0.35f) target = currentKbps * 0.35f;
    if (target < EXFIL_LINK_FLOOR_KBPS) target = EXFIL_LINK_FLOOR_KBPS;
    return (int)(target / 500) * 500;
}

static inline void ExfilLinkStepped(ExfilLink* l) {
    l->steps++;
    l->secondsSinceStep = 0;
}

// ---------------------------------------------------------------- the report

typedef enum {
    ExfilCauseNone,
    ExfilCauseStalls,   // nothing arrived for whole seconds: signal, or a switch of network
    ExfilCauseFull,     // more stream than the link carries
    ExfilCauseLoss,
    ExfilCauseUpload,   // slow from the phone to the PC only
    ExfilCausePC,
    ExfilCausePhone,
    ExfilCauseJitter,   // short bursts of delay that clear by themselves
    ExfilCauseFar,      // steady, just a long way
} ExfilCause;

typedef struct {
    int seconds, stalledSeconds, congestedSeconds, spikes;
    float rttMs, worstSpikeMs, lossPct;
    ExfilCause cause;
} ExfilLinkReport;

static inline ExfilLinkReport ExfilLinkSummary(const ExfilLink* l) {
    ExfilLinkReport r = { .seconds = l->count, .rttMs = -1 };
    if (l->count == 0) return r;
    float rttSum = 0, rttMin = 0, host = 0, phone = 0, loss = 0;
    int rtts = 0, live = 0, upload = 0;
    for (int i = 0; i < l->count; i++) {
        const ExfilLinkSample* s = ExfilLinkBack(l, i);
        if (s->rttMs >= 0) {
            if (rtts == 0 || s->rttMs < rttMin) rttMin = s->rttMs;
            rttSum += s->rttMs;
            rtts++;
        }
    }
    for (int i = 0; i < l->count; i++) {
        const ExfilLinkSample* s = ExfilLinkBack(l, i);
        if (s->stalled) { r.stalledSeconds++; continue; }
        live++;
        if (s->congested) r.congestedSeconds++;
        if (s->spikeMs >= 100) r.spikes++;
        if (s->spikeMs > r.worstSpikeMs) r.worstSpikeMs = s->spikeMs;
        if (l->timestamps && s->rttMs >= rttMin + 150 && s->queueMs < 50) upload++;
        host += s->hostMs; phone += s->phoneMs; loss += s->lossPct;
    }
    if (rtts > 0) r.rttMs = rttSum / rtts;
    if (live > 0) { host /= live; phone /= live; loss /= live; }
    r.lossPct = loss;

    if (r.stalledSeconds >= 2) r.cause = ExfilCauseStalls;
    else if (loss >= 3) r.cause = ExfilCauseLoss;
    else if (r.congestedSeconds >= 3) r.cause = ExfilCauseFull;
    else if (upload >= 5) r.cause = ExfilCauseUpload;
    else if (host >= 20) r.cause = ExfilCausePC;
    else if (phone >= 40) r.cause = ExfilCausePhone;
    else if (r.spikes >= 3) r.cause = ExfilCauseJitter;
    else if (rtts > 0 && rttMin >= 90) r.cause = ExfilCauseFar;
    return r;
}

// ---------------------------------------------------------------- catching up

/// Late frames arrive in a burst. Each builds on the last, so all must be decoded, but
/// showing the old ones just replays the past: skip straight to the newest. `waiting`
/// is how many newer frames are already here; `*hidden` counts frames in a row not shown,
/// so a phone that's always behind still shows a picture.
static inline bool ExfilHideStaleFrame(int waiting, bool keyframe, int* hidden) {
    if (keyframe || waiting < 2 || *hidden >= 12) {
        *hidden = 0;
        return false;
    }
    (*hidden)++;
    return true;
}

#endif
