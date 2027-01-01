// Tests for Limelight/Stream/ExfilPlayout.h, against a pretend network and speaker,
// next to the buffer it replaced (builds up to 46).
//   cc -O1 -Wall -Wextra -fsanitize=address,undefined Tools/playout-test.c -o /tmp/playout-test && /tmp/playout-test
#include "../Limelight/Stream/ExfilPlayout.h"
#include <stdio.h>

static int failures;
#define CHECK(c, ...) do { if (!(c)) { failures++; printf("FAIL line %d: ", __LINE__); printf(__VA_ARGS__); puts(""); } } while (0)

enum { PACKET = 240, SDL_HIDDEN_MS = 30 };   // 5 ms packets; SDL kept 6 × 5 ms of its own

typedef struct {
    const char* name;
    double seconds;
    double (*delay)(int packet, double sent);  // ms on the way
    bool (*quiet)(double sent);                // the PC plays nothing, so sends nothing
    double clock;                              // the PC's clock against the phone's
    int pull;                                  // frames the speaker asks for at a time
} Scene;
typedef struct { double avg, end, worst; int gaps; double margin; } Result;

static double noise(void) { return rand() / (double)RAND_MAX; }

// ---- the old logic: SDL's queue, as it was in Connection.m
typedef struct { double target, lastDry, lastShrink, queued; bool started; } Old;
static void oldPush(Old* o, double now) {
    if (o->queued <= 0.5) {
        if (o->started) { o->target = fmin(80, o->target + 10); o->lastDry = now; }
        o->started = true;
        o->queued += o->target;
    } else if (now - o->lastDry > 10000 && now - o->lastShrink > 10000 && o->target > 20) {
        o->target = fmax(20, o->target - 5);
        o->lastShrink = now;
    }
    if (o->queued > o->target + 40) return;
    o->queued += 5;
}

static void run(const Scene* s, Result* old, Result* new) {
    static ExfilPlayout p;
    ExfilPlayoutInit(&p, 48000, 2);
    Old o = { .target = 20 };
    srand(7);
    memset(old, 0, sizeof *old);
    memset(new, 0, sizeof *new);
    int packets = (int)((s->seconds + 2) * 200 * fmax(1, s->clock));
    double* at = malloc(sizeof(double) * packets);
    int count = 0;
    double before = 0;
    for (int i = 0; i < packets; i++) {
        double sent = i * 5.0 / s->clock;
        if (s->quiet && s->quiet(sent)) continue;
        double t = sent + s->delay(i, sent);
        before = at[count++] = fmax(before, t);   // in order
    }
    short in[PACKET * 2], out[4096 * 2];
    for (int i = 0; i < PACKET * 2; i++) in[i] = 1000;
    int next = 0, oldN = 0, newN = 0, endN = 0;
    double step = s->pull / 48.0;
    for (double now = 0; now < s->seconds * 1000; now += step) {
        while (next < count && at[next] <= now) {
            CHECK(ExfilPlayoutPush(&p, in, PACKET, at[next]), "%s: no room", s->name);
            oldPush(&o, at[next++]);
        }
        bool wasPlaying = p.playing, hadSound = o.queued > 0;
        ExfilPlayoutPull(&p, out, s->pull);
        o.queued = fmax(0, o.queued - step);
        bool quiet = s->quiet && (s->quiet(now) || s->quiet(now - 250));
        if (now < 2000 || quiet) continue;
        if (wasPlaying && !p.playing) new->gaps++;
        if (hadSound && o.queued <= 0) old->gaps++;
        double newMs = (atomic_load(&p.written) - atomic_load(&p.read)) / 48.0, oldMs = o.queued + SDL_HIDDEN_MS;
        new->avg += newMs; newN++; old->avg += oldMs; oldN++;
        new->worst = fmax(new->worst, newMs); old->worst = fmax(old->worst, oldMs);
        if (now > s->seconds * 1000 - 5000) { new->end += newMs; old->end += oldMs; endN++; }
    }
    new->avg /= newN; old->avg /= oldN; new->end /= endN; old->end /= endN;
    new->margin = atomic_load(&p.marginMs);
    free(at);
    ExfilPlayoutFree(&p);
    printf("%-38s old: %5.0f ms, end %4.0f, worst %4.0f, %3d gaps | new: %4.0f ms, end %4.0f, worst %4.0f, %3d gaps, margin %2.0f\n",
           s->name, old->avg, old->end, old->worst, old->gaps, new->avg, new->end, new->worst, new->gaps, new->margin);
}

static double steady(int i, double t) { (void)i; (void)t; return 3 + noise() * 2; }
static double wifi(int i, double t) { (void)i; return 3 + noise() * 6 + (fmod(t, 7000) < 25 ? 25 - fmod(t, 7000) : 0); }
static double cellular(int i, double t) { (void)i; double c = fmod(t, 900); return 25 + noise() * 12 + (c < 45 ? 45 - c : 0); }
static double stall(int i, double t) { (void)i; return 3 + noise() * 2 + (t > 20000 && t < 20300 ? 20300 - t : 0); }
// A shot, a pause, a menu: half a second of quiet every three seconds
static bool pauses(double t) { return fmod(t, 3000) > 2500; }

int main(void) {
    Result a, b;
    run(&(Scene){"good Wi-Fi", 120, steady, NULL, 1, 256}, &a, &b);
    CHECK(b.avg < 20 && b.gaps == 0, "avg %.1f gaps %d", b.avg, b.gaps);
    run(&(Scene){"good Wi-Fi, 10 ms speaker buffer", 120, steady, NULL, 1, 512}, &a, &b);
    CHECK(b.avg < 25 && b.gaps == 0, "avg %.1f gaps %d", b.avg, b.gaps);
    run(&(Scene){"good Wi-Fi, game with quiet moments", 120, steady, pauses, 1, 256}, &a, &b);
    CHECK(b.avg < 20 && b.margin <= EXFIL_PLAYOUT_START_MS, "quiet counted as lateness: avg %.1f margin %.0f", b.avg, b.margin);
    run(&(Scene){"Wi-Fi with a 25 ms spike every 7 s", 300, wifi, NULL, 1, 256}, &a, &b);
    CHECK(b.avg < 45 && b.gaps <= 8, "avg %.1f gaps %d", b.avg, b.gaps);
    run(&(Scene){"cellular, 45 ms bursts", 300, cellular, NULL, 1, 256}, &a, &b);
    CHECK(b.avg < 80 && b.gaps <= 8, "avg %.1f gaps %d", b.avg, b.gaps);
    run(&(Scene){"one 300 ms stall", 60, stall, NULL, 1, 256}, &a, &b);
    CHECK(b.end < 50 && b.gaps <= 2, "end %.1f gaps %d", b.end, b.gaps);
    run(&(Scene){"an hour, PC's clock 0.01% fast", 3600, steady, NULL, 1.0001, 256}, &a, &b);
    CHECK(b.end < 20 && b.gaps == 0, "end %.1f gaps %d", b.end, b.gaps);
    run(&(Scene){"an hour, PC's clock 0.01% slow", 3600, steady, NULL, 0.9999, 256}, &a, &b);
    CHECK(b.end < 20 && b.gaps <= 1, "end %.1f gaps %d", b.end, b.gaps);
    run(&(Scene){"phone locked, 4096-frame pulls", 60, steady, NULL, 1, 4096}, &a, &b);
    CHECK(b.gaps == 0, "gaps %d", b.gaps);

    // A tone comes out as a tone: no clicks from starting, speeding up or skipping
    ExfilPlayout p;
    ExfilPlayoutInit(&p, 48000, 2);
    short in[PACKET * 2], out[512];
    double phase = 0, now = 0;
    int biggest = 0; short last = 0;
    for (int i = 0; i < 4000; i++, now += 5.3333) {
        int n = i == 1000 ? 30 : i == 2000 ? 5 : 1;   // 150 ms too much, then 20 ms
        if (i % 16 == 15) n++;                        // 5 ms packets against 5.33 ms pulls
        while (n-- > 0) {
            for (int f = 0; f < PACKET; f++) {
                in[f * 2] = in[f * 2 + 1] = (short)(10000 * sin(phase));
                phase += 2 * M_PI * 440 / 48000;
            }
            ExfilPlayoutPush(&p, in, PACKET, now);
        }
        ExfilPlayoutPull(&p, out, 256);
        for (int f = 0; f < 256; f++) {
            CHECK(out[f * 2] == out[f * 2 + 1], "channels mixed up");
            biggest = abs(out[f * 2] - last) > biggest ? abs(out[f * 2] - last) : biggest;
            last = out[f * 2];
        }
    }
    printf("largest step in a 440 Hz tone: %d (the tone's own: 576)\n", biggest);
    CHECK(biggest < 1200, "click: %d", biggest);
    ExfilPlayoutReset(&p);
    ExfilPlayoutPull(&p, out, 256);
    CHECK(!p.playing && out[0] == 0, "reset kept playing");
    ExfilPlayoutFree(&p);

    puts(failures ? "FAILED" : "ok");
    return failures != 0;
}
