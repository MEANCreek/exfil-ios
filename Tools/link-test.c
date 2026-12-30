// Tests for Limelight/Stream/ExfilLink.h, against a pretend network.
//   cc -Wall -Wextra -fsanitize=address,undefined Tools/link-test.c -o /tmp/link-test && /tmp/link-test
#include "../Limelight/Stream/ExfilLink.h"
#include <stdio.h>
#include <stdlib.h>

static int failures;
#define CHECK(c, ...) do { if (!(c)) { failures++; printf("FAIL line %d: ", __LINE__); printf(__VA_ARGS__); puts(""); } } while (0)

// A link with one queue in it: frames leave the PC on time and wait their turn
typedef struct { double now, freeAt, capacityKbps; } Net;
typedef struct { float worstLag, lagSum; int seconds, firstStep, finalKbps; ExfilLink link; } Run;

// capacity(t) in kbps; pauses(t) true while the radio sends nothing at all
static Run simulate(double (*capacity)(int), bool (*pause)(double), int seconds, int kbps, bool adapt, double hostExtraMs, double upExtraMs) {
    Run r = {0};
    Net n = {0};
    ExfilFrameWindow w = {0};
    double arrivals[60 * 400]; int count = 0;   // arrival times still ahead of the clock
    double sent[60 * 400];
    int read = 0;
    double silentUntil = 0;
    for (int sec = 0; sec < seconds; sec++) {
        n.capacityKbps = capacity(sec);
        for (int f = 0; f < 60; f++) {
            double t = sec + f / 60.0;
            if (t >= silentUntil) {
                // 80% of the setting is picture, 20% repair data: the queue carries both
                double start = t > n.freeAt ? t : n.freeAt;
                while (pause && pause(start)) start += 0.01;
                n.freeAt = start + kbps / 60.0 / n.capacityKbps;
                sent[count] = t;
                arrivals[count++] = n.freeAt + 0.020;
            }
        }
        double end = sec + 1;
        while (read < count && arrivals[read] <= end) {
            double host = hostExtraMs / 1000 * (sec % 2 ? 1 : 0.9);
            ExfilWindowAdd(&w, (uint64_t)((arrivals[read] + host + 1000) * 1e6), (uint64_t)(sent[read] * 1e6), (int)(kbps * 0.8 * 1000 / 8 / 60), 0);
            read++;
        }
        double q = n.freeAt > end ? n.freeAt - end : 0;
        ExfilLinkSample s = ExfilLinkTick(&r.link, ExfilWindowTake(&w), (float)(40 + q * 1000 + (sec > 10 ? upExtraMs : 0)), 5, 10);
        float lag = (float)(q * 1000);
        if (lag > r.worstLag) r.worstLag = lag;
        if (sec >= seconds / 2) { r.lagSum += lag; r.seconds++; }
        int lower = adapt ? ExfilLinkLowerTo(&r.link, kbps) : 0;
        (void)s;
        if (lower) {
            CHECK(lower < kbps && lower >= EXFIL_LINK_FLOOR_KBPS, "step %d -> %d", kbps, lower);
            if (!r.firstStep) r.firstStep = sec;
            kbps = lower;
            ExfilLinkStepped(&r.link);
            ExfilLinkNewStream(&r.link);
            // The old stream ends; what's queued still has to drain
            silentUntil = sec + 1 + 2.5;
            count = read = 0;
        }
    }
    r.finalKbps = kbps;
    return r;
}

static double steady100(int s) { (void)s; return 100000; }
static double drop(int s) { return s < 20 ? 60000 : 17000; }
static double tiny(int s) { return s < 20 ? 60000 : 1500; }
static bool blip(double t) { return t > 30 && t < 30.7; }           // one 700 ms radio pause
static bool blips(double t) { double p = t - (int)(t / 10) * 10; return t > 15 && p < 0.7; }

int main(void) {
    // A good link is left alone
    Run r = simulate(steady100, NULL, 120, 20000, true, 0, 0);
    CHECK(r.link.steps == 0, "good link stepped %d times", r.link.steps);
    CHECK(ExfilLinkSummary(&r.link).cause == ExfilCauseNone, "good link blamed on %d", ExfilLinkSummary(&r.link).cause);

    // The link shrinks under the stream: without adapting the lag never ends
    Run off = simulate(drop, NULL, 120, 20000, false, 0, 0);
    Run on = simulate(drop, NULL, 120, 20000, true, 0, 0);
    CHECK(ExfilLinkSummary(&off.link).cause == ExfilCauseFull, "full link blamed on %d", ExfilLinkSummary(&off.link).cause);
    CHECK(on.link.steps == 1 && on.finalKbps < 17000 && on.finalKbps >= 7000, "steps %d final %d", on.link.steps, on.finalKbps);
    CHECK(on.lagSum / on.seconds < 5, "still lagging %.0f ms", on.lagSum / on.seconds);
    printf("link drops 60 -> 17 Mbps under a 20 Mbps stream: average added lag %.0f ms fixed, %.0f ms adapting (steps at %d s, to %d kbps, worst %.0f ms)\n",
           off.lagSum / off.seconds, on.lagSum / on.seconds, on.firstStep, on.finalKbps, on.worstLag);

    // Short radio pauses clear by themselves: a reconnect would cost more than it saves
    r = simulate(steady100, blip, 60, 20000, true, 0, 0);
    CHECK(r.link.steps == 0, "one 700 ms blip caused a reconnect");
    r = simulate(steady100, blips, 120, 20000, true, 0, 0);
    CHECK(r.link.steps == 0, "repeated blips caused %d reconnects", r.link.steps);
    CHECK(ExfilLinkSummary(&r.link).cause == ExfilCauseJitter, "blips blamed on %d", ExfilLinkSummary(&r.link).cause);

    // A hopeless link: a few tries, then stop
    r = simulate(tiny, NULL, 300, 20000, true, 0, 0);
    CHECK(r.link.steps <= EXFIL_LINK_MAX_STEPS && r.finalKbps >= EXFIL_LINK_FLOOR_KBPS, "steps %d final %d", r.link.steps, r.finalKbps);

    // Slow in the other direction only, or a slow PC: a smaller picture won't help
    r = simulate(steady100, NULL, 60, 20000, true, 0, 400);
    CHECK(r.link.steps == 0 && ExfilLinkSummary(&r.link).cause == ExfilCauseUpload, "upload: steps %d cause %d", r.link.steps, ExfilLinkSummary(&r.link).cause);
    ExfilLink l = {0};
    for (int i = 0; i < 60; i++) {
        ExfilFrameWindow w = {0};
        int64_t late = i < 20 ? 0 : 300000;   // frames late, round trip fine
        ExfilWindowAdd(&w, 2000000000 + late, 1000000000, 20000, 0);
        ExfilWindowAdd(&w, 2000016000 + late, 1000015000, 20000, 0);
        ExfilLinkTick(&l, w, 20, 60, 10);
        CHECK(ExfilLinkLowerTo(&l, 20000) == 0, "slow PC lowered the stream");
    }
    CHECK(ExfilLinkSummary(&l).cause == ExfilCausePC, "slow PC blamed on %d", ExfilLinkSummary(&l).cause);

    // No frame times from the PC: the round trip decides
    memset(&l, 0, sizeof(l));
    int lowered = 0;
    for (int i = 0; i < 40; i++) {
        ExfilFrameWindow w = {0};
        for (int f = 0; f < 60; f++) ExfilWindowAdd(&w, 5000 + f, f, 20000, 0);
        ExfilLinkTick(&l, w, i < 20 ? 40 : 700, 5, 10);
        if (!lowered) lowered = ExfilLinkLowerTo(&l, 20000) ? i : 0;
    }
    CHECK(!l.timestamps && lowered >= 23 && lowered <= 25, "without frame times lowered at %d", lowered);

    // Stalls, loss
    memset(&l, 0, sizeof(l));
    for (int i = 0; i < 30; i++) { ExfilFrameWindow w = {0}; if (i % 5) ExfilWindowAdd(&w, 5, 1, 1, 0); ExfilLinkTick(&l, w, 40, 5, 10); }
    CHECK(ExfilLinkSummary(&l).cause == ExfilCauseStalls, "stalls");
    memset(&l, 0, sizeof(l));
    for (int i = 0; i < 30; i++) { ExfilFrameWindow w = {0}; for (int f = 0; f < 50; f++) ExfilWindowAdd(&w, 5, 1, 1, f % 10 == 0); ExfilLinkTick(&l, w, 40, 5, 10); }
    CHECK(ExfilLinkSummary(&l).cause == ExfilCauseLoss, "loss");

    // Catching up: a burst shows only its newest frames, and a keyframe always
    int hidden = 0, shown = 0;
    for (int waiting = 9; waiting >= 0; waiting--) shown += !ExfilHideStaleFrame(waiting, false, &hidden);
    CHECK(shown == 2, "burst showed %d", shown);
    CHECK(!ExfilHideStaleFrame(9, true, &hidden), "keyframe hidden");
    shown = 0;
    for (int i = 0; i < 130; i++) shown += !ExfilHideStaleFrame(5, false, &hidden);
    CHECK(shown == 10, "always behind showed %d of 130", shown);

    puts(failures ? "FAILED" : "all link tests passed");
    return failures != 0;
}
