//
//  ExfilVolume.h
//  Exfil
//
//  The stream's volume on this phone, up to 5×. Only the sound from the PC is
//  changed: not the PC, the phone's volume or other apps' music.
//

#ifndef ExfilVolume_h
#define ExfilVolume_h

#include <math.h>
#include <stdlib.h>

/// Scales one frame (about 5 ms) in place. `current` is the gain in use, kept
/// between frames. Turned up, loud moments (a gunshot in a quiet game) would clip
/// and crackle, so the gain drops for those within 1 ms and comes back over about
/// half a second. At 1× the sound passes through untouched.
static inline void ExfilApplyVolume(short* samples, int frames, int channels, float volume, float* current) {
    if (frames <= 0 || channels <= 0 || (volume == 1.0f && *current == 1.0f)) return;
    int peak = 0;
    for (int i = 0; i < frames * channels; i++) {
        int v = abs((int)samples[i]);
        if (v > peak) peak = v;
    }
    float target = volume;
    if (volume > 1.0f && peak * volume > 32767.0f) target = 32767.0f / peak;

    float from = *current, to;
    int ramp;
    if (target < from) {
        to = target;
        ramp = frames < 48 ? frames : 48;
    } else {
        to = from + (target - from) * 0.03f;
        if (target - to < 0.002f) to = target;
        ramp = frames;
    }
    for (int f = 0; f < frames; f++) {
        float g = f < ramp ? from + (to - from) * (f + 1) / ramp : to;
        for (int c = 0; c < channels; c++) {
            float v = samples[f * channels + c] * g;
            samples[f * channels + c] = (short)lrintf(v > 32767.0f ? 32767.0f : v < -32768.0f ? -32768.0f : v);
        }
    }
    *current = to;
}

#endif
