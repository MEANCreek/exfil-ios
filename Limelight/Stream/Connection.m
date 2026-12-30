//
//  Connection.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "Connection.h"
#import "Utils.h"

#import <VideoToolbox/VideoToolbox.h>

#define SDL_MAIN_HANDLED
#import <SDL.h>

#include "Limelight.h"
#include <arpa/inet.h>
#include <pthread.h>
#import <UIKit/UIKit.h>
#include "opus_multistream.h"
#include "ExfilVolume.h"
#import <QuartzCore/QuartzCore.h>

static void ExfilAudioResetBuffer(void);
static void ExfilAudioWatchSession(void);

@implementation Connection {
    SERVER_INFORMATION _serverInfo;
    STREAM_CONFIGURATION _streamConfig;
    CONNECTION_LISTENER_CALLBACKS _clCallbacks;
    DECODER_RENDERER_CALLBACKS _drCallbacks;
    AUDIO_RENDERER_CALLBACKS _arCallbacks;
    char _hostString[256];
    char _appVersionString[32];
    char _gfeVersionString[32];
    char _rtspSessionUrl[128];
    // Exfil: the renderer and callbacks this connection hands to the C callbacks
    // once it actually starts (they're process-wide, see main)
    VideoDecoderRenderer* _myRenderer;
    id<ConnectionCallbacks> _myCallbacks;
    BOOL _started;
    BOOL _stopped;
}

// Exfil: starts and stops run here, one at a time, in the order they were asked
// for. Before, a restart's new connection could start before the old one had
// stopped, and the old one's stop then shut down the new stream's video or sound
// (frozen picture, no audio, or a crash). A stop queued for a connection that
// hasn't started yet makes it skip starting.
static dispatch_queue_t ExfilConnectionQueue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("dev.exfil.connection", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static NSLock* initLock;
static OpusMSDecoder* opusDecoder;
static id<ConnectionCallbacks> _callbacks;
static int lastFrameNumber;
static int activeVideoFormat;
static video_stats_t currentVideoStats;
static video_stats_t lastVideoStats;
static NSLock* videoStatsLock;
static ExfilFrameWindow exfilFrames;   // under videoStatsLock

static SDL_AudioDeviceID audioDevice;
static SDL_AudioSpec exfilAudioWant;
// Exfil: the audio device is used by the audio thread (every 5 ms) and, rarely,
// rebuilt from the main thread after iOS resets or interrupts the audio session
static pthread_mutex_t exfilAudioLock = PTHREAD_MUTEX_INITIALIZER;
static volatile CFTimeInterval exfilLastAudioSample = 0;
static volatile CFTimeInterval exfilAudioOpenedAt = 0;
// Exfil: since when sound has been arriving from the PC but this phone can't
// play it (no device, it won't decode, or the device stopped taking it), else 0.
// A quiet PC sends nothing, which is fine and never counts.
static volatile CFTimeInterval exfilAudioTroubleSince = 0;
static volatile CFTimeInterval exfilAudioStuckSince = 0;
static OPUS_MULTISTREAM_CONFIGURATION audioConfig;
static void* audioBuffer;
static int audioFrameSize;

static VideoDecoderRenderer* renderer;

int DrDecoderSetup(int videoFormat, int width, int height, int redrawRate, void* context, int drFlags)
{
    [renderer setupWithVideoFormat:videoFormat width:width height:height frameRate:redrawRate];
    lastFrameNumber = 0;
    activeVideoFormat = videoFormat;
    memset(&currentVideoStats, 0, sizeof(currentVideoStats));
    memset(&lastVideoStats, 0, sizeof(lastVideoStats));
    [videoStatsLock lock];
    memset(&exfilFrames, 0, sizeof(exfilFrames));
    [videoStatsLock unlock];
    return 0;
}

ExfilFrameWindow ExfilTakeFrameWindow(void)
{
    [videoStatsLock lock];
    ExfilFrameWindow window = ExfilWindowTake(&exfilFrames);
    [videoStatsLock unlock];
    return window;
}

double ExfilSecondsSinceLastFrame(void)
{
    [videoStatsLock lock];
    uint64_t last = exfilFrames.lastReceiveUs;
    [videoStatsLock unlock];
    uint64_t now = LiGetMicroseconds();
    return last > 0 && now > last ? (now - last) / 1000000.0 : 0;
}

void DrStart(void)
{
    [renderer start];
}

void DrStop(void)
{
    [renderer stop];
}

-(BOOL) getVideoStats:(video_stats_t*)stats
{
    // We return lastVideoStats because it is a complete 1 second window
    [videoStatsLock lock];
    if (lastVideoStats.endTime != 0) {
        memcpy(stats, &lastVideoStats, sizeof(*stats));
        [videoStatsLock unlock];
        // Windows only roll over when a frame arrives, so during a stall the last good second
        // would keep showing. Past 2 seconds with no new window, report the frames received
        // so far in the current one (few or none), so the monitor shows the stall
        CFTimeInterval now = CACurrentMediaTime();
        if (now - stats->endTime > 2.0) {
            video_stats_t current = currentVideoStats;
            if (current.startTime > 0 && now > current.startTime) {
                memcpy(stats, &current, sizeof(*stats));
                stats->endTime = now;
            }
        }
        return YES;
    }
    
    // No stats yet
    [videoStatsLock unlock];
    return NO;
}

-(NSString*) getActiveCodecName
{
    switch (activeVideoFormat)
    {
        case VIDEO_FORMAT_H264:
            return @"H.264";
        case VIDEO_FORMAT_H264_HIGH8_444:
            return @"H.264 (4:4:4)";
        case VIDEO_FORMAT_H265:
            return @"HEVC";
        case VIDEO_FORMAT_H265_REXT8_444:
            return @"HEVC (4:4:4)";
        case VIDEO_FORMAT_H265_MAIN10:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"HEVC Main 10 HDR";
            }
            else {
                return @"HEVC Main 10 SDR";
            }
        case VIDEO_FORMAT_H265_REXT10_444:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"HEVC Main 10 HDR (4:4:4)";
            }
            else {
                return @"HEVC Main 10 SDR (4:4:4)";
            }
        case VIDEO_FORMAT_AV1_MAIN8:
            return @"AV1";
        case VIDEO_FORMAT_AV1_HIGH8_444:
            return @"AV1 (4:4:4)";
        case VIDEO_FORMAT_AV1_MAIN10:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"AV1 10-bit HDR";
            }
            else {
                return @"AV1 10-bit SDR";
            }
        case VIDEO_FORMAT_AV1_HIGH10_444:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"AV1 10-bit HDR (4:4:4)";
            }
            else {
                return @"AV1 10-bit SDR (4:4:4)";
            }
        default:
            return @"UNKNOWN";
    }
}

// Exfil: a private home-network address (or a .local name), not Tailscale's 100.64/10
static BOOL ExfilIsLanAddress(NSString* hostPort)
{
    NSString* host = hostPort;
    if ([host hasPrefix:@"["]) {
        NSRange end = [host rangeOfString:@"]"];
        if (end.location != NSNotFound) host = [host substringWithRange:NSMakeRange(1, end.location - 1)];
    } else if ([host componentsSeparatedByString:@":"].count == 2) {
        host = [host componentsSeparatedByString:@":"][0];
    }
    if ([host.lowercaseString hasSuffix:@".local"]) return YES;
    struct in_addr v4;
    if (inet_pton(AF_INET, host.UTF8String, &v4) == 1) {
        uint32_t ip = ntohl(v4.s_addr);
        return (ip & 0xFF000000) == 0x0A000000      // 10/8
            || (ip & 0xFFF00000) == 0xAC100000      // 172.16/12
            || (ip & 0xFFFF0000) == 0xC0A80000      // 192.168/16
            || (ip & 0xFFFF0000) == 0xA9FE0000;     // 169.254/16
    }
    struct in6_addr v6;
    if (inet_pton(AF_INET6, host.UTF8String, &v6) == 1) {
        static const uint8_t tailscale[6] = {0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0};   // fd7a:115c:a1e0::/48
        if (memcmp(v6.s6_addr, tailscale, sizeof(tailscale)) == 0) return NO;
        return (v6.s6_addr[0] & 0xFE) == 0xFC                              // fc00::/7 unique local
            || (v6.s6_addr[0] == 0xFE && (v6.s6_addr[1] & 0xC0) == 0x80);  // fe80::/10 link local
    }
    return NO;
}

int DrSubmitDecodeUnit(PDECODE_UNIT decodeUnit)
{
    int offset = 0;
    int ret;
    unsigned char* data = (unsigned char*) malloc(decodeUnit->fullLength);
    if (data == NULL) {
        // A frame was lost due to OOM condition
        return DR_NEED_IDR;
    }
    
    if (decodeUnit->receiveTimeUs != 0) {
        [videoStatsLock lock];
        ExfilWindowAdd(&exfilFrames, decodeUnit->receiveTimeUs, decodeUnit->presentationTimeUs, decodeUnit->fullLength,
                       lastFrameNumber ? decodeUnit->frameNumber - (lastFrameNumber + 1) : 0);
        [videoStatsLock unlock];
    }

    CFTimeInterval now = CACurrentMediaTime();
    if (!lastFrameNumber) {
        currentVideoStats.startTime = now;
        lastFrameNumber = decodeUnit->frameNumber;
    }
    else {
        // Flip stats roughly every second
        if (now - currentVideoStats.startTime >= 1.0f) {
            currentVideoStats.endTime = now;
            
            [videoStatsLock lock];
            lastVideoStats = currentVideoStats;
            [videoStatsLock unlock];
            
            memset(&currentVideoStats, 0, sizeof(currentVideoStats));
            currentVideoStats.startTime = now;
        }
        
        // Any frame number greater than m_LastFrameNumber + 1 represents a dropped frame
        currentVideoStats.networkDroppedFrames += decodeUnit->frameNumber - (lastFrameNumber + 1);
        currentVideoStats.totalFrames += decodeUnit->frameNumber - (lastFrameNumber + 1);
        lastFrameNumber = decodeUnit->frameNumber;
    }
    
    if (decodeUnit->frameHostProcessingLatency != 0) {
        if (currentVideoStats.minHostProcessingLatency == 0 || decodeUnit->frameHostProcessingLatency < currentVideoStats.minHostProcessingLatency) {
            currentVideoStats.minHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        if (decodeUnit->frameHostProcessingLatency > currentVideoStats.maxHostProcessingLatency) {
            currentVideoStats.maxHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        currentVideoStats.framesWithHostProcessingLatency++;
        currentVideoStats.totalHostProcessingLatency += decodeUnit->frameHostProcessingLatency;
    }
    
    if (decodeUnit->receiveTimeUs != 0 && decodeUnit->enqueueTimeUs >= decodeUnit->receiveTimeUs) {
        uint64_t nowUs = LiGetMicroseconds();
        currentVideoStats.totalReceiveUs += decodeUnit->enqueueTimeUs - decodeUnit->receiveTimeUs;
        if (nowUs >= decodeUnit->enqueueTimeUs) {
            currentVideoStats.totalQueueUs += nowUs - decodeUnit->enqueueTimeUs;
        }
        currentVideoStats.framesWithTiming++;
    }

    currentVideoStats.receivedFrames++;
    currentVideoStats.totalFrames++;
    currentVideoStats.receivedBytes += decodeUnit->fullLength;

    PLENTRY entry = decodeUnit->bufferList;
    while (entry != NULL) {
        // Submit parameter set NALUs directly since no copy is required by the decoder
        if (entry->bufferType != BUFFER_TYPE_PICDATA) {
            ret = [renderer submitDecodeBuffer:(unsigned char*)entry->data
                                        length:entry->length
                                    bufferType:entry->bufferType
                                     decodeUnit:decodeUnit];
            if (ret != DR_OK) {
                free(data);
                return ret;
            }
        }
        else {
            memcpy(&data[offset], entry->data, entry->length);
            offset += entry->length;
        }

        entry = entry->next;
    }

    // This function will take our picture data buffer
    return [renderer submitDecodeBuffer:data
                                 length:offset
                             bufferType:BUFFER_TYPE_PICDATA
                             decodeUnit:decodeUnit];
}

int ArInit(int audioConfiguration, POPUS_MULTISTREAM_CONFIGURATION opusConfig, void* context, int flags)
{
    int err;
    SDL_AudioSpec want, have;

    // Exfil: SDL otherwise uses the "ambient" audio category, which the Mute toggle
    // silences (iPads are often left muted in Control Center) and which SDL puts back
    // whenever it reopens the session, undoing the setCategory call below
    SDL_SetHint(SDL_HINT_AUDIO_CATEGORY, "playback");

    if (SDL_InitSubSystem(SDL_INIT_AUDIO) < 0) {
        Log(LOG_E, @"Failed to initialize audio subsystem: %s\n", SDL_GetError());
        return -1;
    }
        
    [[AVAudioSession sharedInstance] setPreferredIOBufferDuration:0.010 error:nil];
    ExfilAudioResetBuffer();
    // Exfil: a new stream is never held. The picture-in-picture hold drops all
    // sound while it lasts, and if a stream ended mid-hold the flag stayed set,
    // so every later stream was silent with no warning until the app restarted.
    ExfilAudioHeld = NO;
    SDL_zero(want);
    want.freq = opusConfig->sampleRate;
    want.format = AUDIO_S16;
    want.channels = opusConfig->channelCount;
    want.samples = opusConfig->samplesPerFrame;

    exfilAudioWant = want;
    pthread_mutex_lock(&exfilAudioLock);
    audioDevice = SDL_OpenAudioDevice(NULL, 0, &want, &have, 0);
    pthread_mutex_unlock(&exfilAudioLock);
    if (audioDevice == 0) {
        Log(LOG_E, @"Failed to open audio device: %s\n", SDL_GetError());
        ArCleanup();
        return -1;
    }
    
    audioConfig = *opusConfig;
    audioFrameSize = opusConfig->samplesPerFrame * sizeof(short) * opusConfig->channelCount;
    audioBuffer = SDL_malloc(audioFrameSize);
    if (audioBuffer == NULL) {
        Log(LOG_E, @"Failed to allocate audio frame buffer");
        ArCleanup();
        return -1;
    }
    
    opusDecoder = opus_multistream_decoder_create(opusConfig->sampleRate,
                                                  opusConfig->channelCount,
                                                  opusConfig->streams,
                                                  opusConfig->coupledStreams,
                                                  opusConfig->mapping,
                                                  &err);
    if (opusDecoder == NULL) {
        Log(LOG_E, @"Failed to create Opus decoder");
        ArCleanup();
        return -1;
    }
    
    // Start playback
    SDL_PauseAudioDevice(audioDevice, 0);
    
    // Disable lowering volume of other audio streams (SDL sets AVAudioSessionCategoryOptionDuckOthers by default)
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    // Exfil: ask iOS for a 10 ms output buffer instead of its default (about 20 ms), so
    // footsteps and shots reach the ears sooner. 5 ms crackled when the phone was busy.
    [[AVAudioSession sharedInstance] setPreferredIOBufferDuration:0.010 error:nil];
    // Changing the category can leave the session inactive on some routes: make sure
    NSError* activeError = nil;
    if (![[AVAudioSession sharedInstance] setActive:YES error:&activeError]) {
        Log(LOG_W, @"Audio session didn't activate at stream start: %@", activeError);
    }
    ExfilAudioWatchSession();
    exfilLastAudioSample = 0;
    exfilAudioTroubleSince = 0;
    exfilAudioStuckSince = 0;
    exfilAudioOpenedAt = CACurrentMediaTime();
    Log(LOG_I, @"Audio open: %d Hz, %d channels, route %@", have.freq, have.channels,
        [[AVAudioSession sharedInstance].currentRoute.outputs valueForKey:@"portType"]);
    
    return 0;
}

// Exfil: sound that stops for good after a phone call, Siri, an alarm, AirPods
// connecting, or iOS restarting its audio service, was one way a stream ended up
// silent. These bring it back without restarting the stream.
static void ExfilAudioKick(NSString* why)
{
    pthread_mutex_lock(&exfilAudioLock);
    if (audioDevice != 0) {
        NSError* error = nil;
        [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
        if (![[AVAudioSession sharedInstance] setActive:YES error:&error]) {
            Log(LOG_W, @"Audio session didn't reactivate (%@): %@", why, error);
        }
        SDL_ClearQueuedAudio(audioDevice);
        SDL_PauseAudioDevice(audioDevice, 0);
        ExfilAudioResetBuffer();
        Log(LOG_I, @"Audio resumed (%@)", why);
    }
    pthread_mutex_unlock(&exfilAudioLock);
}

// iOS threw its audio service away: the old device is dead, so open a new one
static void ExfilAudioReopen(NSString* why)
{
    pthread_mutex_lock(&exfilAudioLock);
    if (audioDevice != 0 || exfilAudioOpenedAt > 0) {
        if (audioDevice != 0) SDL_CloseAudioDevice(audioDevice);
        SDL_AudioSpec have;
        audioDevice = SDL_OpenAudioDevice(NULL, 0, &exfilAudioWant, &have, 0);
        if (audioDevice != 0) {
            SDL_PauseAudioDevice(audioDevice, 0);
            [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
            [[AVAudioSession sharedInstance] setActive:YES error:nil];
            ExfilAudioResetBuffer();
            Log(LOG_I, @"Audio device reopened (%@)", why);
        }
        else {
            Log(LOG_E, @"Audio device didn't reopen (%@): %s", why, SDL_GetError());
        }
    }
    pthread_mutex_unlock(&exfilAudioLock);
}

static void ExfilAudioWatchSession(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification* note) {
            NSUInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
            if (type == AVAudioSessionInterruptionTypeEnded) {
                ExfilAudioKick(@"interruption ended");
            }
            else {
                Log(LOG_I, @"Audio interrupted");
            }
        }];
        [nc addObserverForName:AVAudioSessionMediaServicesWereResetNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification* note) {
            ExfilAudioReopen(@"media services reset");
        }];
        [nc addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification* note) {
            NSUInteger reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
            if (reason == AVAudioSessionRouteChangeReasonNewDeviceAvailable ||
                reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable ||
                reason == AVAudioSessionRouteChangeReasonOverride) {
                ExfilAudioKick(@"route changed");
            }
        }];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification* note) {
            ExfilAudioKick(@"app active");
        }];
    });
}

// Seconds since the last sound packet arrived from the PC, or -1 if none has
// this stream. Read by the stream screen to spot a PC that isn't sending sound.
double ExfilAudioSecondsSinceLastPacket(void)
{
    CFTimeInterval last = exfilLastAudioSample;
    return last > 0 ? CACurrentMediaTime() - last : -1;
}

static void ExfilAudioTrouble(CFTimeInterval now)
{
    if (exfilAudioTroubleSince == 0) exfilAudioTroubleSince = now;
}

double ExfilAudioSecondsPlaybackBroken(void)
{
    CFTimeInterval since = exfilAudioTroubleSince;
    // Only while sound is still coming in: if the PC went quiet, there's nothing to judge
    if (since <= 0 || CACurrentMediaTime() - exfilLastAudioSample > 1.5) return 0;
    return CACurrentMediaTime() - since;
}

void ExfilAudioRecover(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        exfilAudioTroubleSince = 0;
        exfilAudioStuckSince = 0;
        ExfilAudioReopen(@"sound wasn't playing");
    });
}

double ExfilAudioSecondsSinceOpen(void)
{
    CFTimeInterval opened = exfilAudioOpenedAt;
    return opened > 0 ? CACurrentMediaTime() - opened : -1;
}

void ArCleanup(void)
{
    if (opusDecoder != NULL) {
        opus_multistream_decoder_destroy(opusDecoder);
        opusDecoder = NULL;
    }
    
    pthread_mutex_lock(&exfilAudioLock);
    if (audioDevice != 0) {
        SDL_CloseAudioDevice(audioDevice);
        audioDevice = 0;
    }
    pthread_mutex_unlock(&exfilAudioLock);
    exfilAudioOpenedAt = 0;
    ExfilAudioHeld = NO;
    
    if (audioBuffer != NULL) {
        SDL_free(audioBuffer);
        audioBuffer = NULL;
    }
    
    SDL_QuitSubSystem(SDL_INIT_AUDIO);
}

// Exfil: a small jitter buffer that sizes itself to the connection. It starts at
// 20 ms (good Wi-Fi). Each time the phone runs out of sound (packets came late,
// which is what cuts the audio in and out on cellular), it holds 10 ms more, up to
// 80 ms. After 10 s with no dropouts it gives 5 ms back. It never blocks the
// receive thread and only drops sound when far behind, so there are no gaps from that.
static double exfilAudioTargetMs = 20;
static CFTimeInterval exfilAudioLastUnderrun = 0;
static CFTimeInterval exfilAudioLastShrink = 0;
static BOOL exfilAudioStarted = NO;
static float exfilAudioGain = 1;   // in use right now, moving towards ExfilPhoneVolume

static void ExfilAudioResetBuffer(void)
{
    exfilAudioTargetMs = 20;
    exfilAudioLastUnderrun = exfilAudioLastShrink = CACurrentMediaTime();
    exfilAudioStarted = NO;
}

static double ExfilAudioQueuedMs(void)
{
    int bytesPerMs = audioConfig.sampleRate / 1000 * (int)sizeof(short) * audioConfig.channelCount;
    return bytesPerMs > 0 ? (double)SDL_GetQueuedAudioSize(audioDevice) / bytesPerMs : 0;
}

static void ExfilAudioQueueSilence(double ms)
{
    int bytesPerMs = audioConfig.sampleRate / 1000 * (int)sizeof(short) * audioConfig.channelCount;
    int bytes = (int)ms * bytesPerMs;
    if (bytes <= 0) return;
    void* silence = SDL_calloc(1, bytes);
    if (silence == NULL) return;
    SDL_QueueAudio(audioDevice, silence, bytes);
    SDL_free(silence);
}

void ArDecodeAndPlaySample(char* sampleData, int sampleLength)
{
    int decodeLen;
    
    CFTimeInterval arrived = CACurrentMediaTime();
    exfilLastAudioSample = arrived;

    // Exfil: sound set to play on the PC only
    if (ExfilPhoneAudioMuted || ExfilAudioHeld) {
        exfilAudioTroubleSince = 0;
        return;
    }

    // Way behind (the phone stalled): skip ahead rather than play old sound
    if (LiGetPendingAudioDuration() > 120) {
        return;
    }
    
    decodeLen = opus_multistream_decode(opusDecoder, (unsigned char *)sampleData, sampleLength,
                                        (short*)audioBuffer, audioConfig.samplesPerFrame, 0);
    if (decodeLen <= 0) {
        ExfilAudioTrouble(arrived);
    }
    if (decodeLen > 0) {
        // try: never make the network thread wait on a device being rebuilt
        if (pthread_mutex_trylock(&exfilAudioLock) != 0) {
            return;
        }
        if (audioDevice == 0) {
            pthread_mutex_unlock(&exfilAudioLock);
            ExfilAudioTrouble(arrived);
            return;
        }
        CFTimeInterval now = CACurrentMediaTime();
        double queued = ExfilAudioQueuedMs();
        if (queued <= 0.5) {
            // Ran dry: hold more from now on, and refill to the target before
            // playing on, so one late packet doesn't turn into a run of dropouts
            if (exfilAudioStarted) {
                exfilAudioTargetMs = MIN(80, exfilAudioTargetMs + 10);
                exfilAudioLastUnderrun = now;
            }
            exfilAudioStarted = YES;
            ExfilAudioQueueSilence(exfilAudioTargetMs);
        } else if (now - exfilAudioLastUnderrun > 10 && now - exfilAudioLastShrink > 10 && exfilAudioTargetMs > 20) {
            exfilAudioTargetMs = MAX(20, exfilAudioTargetMs - 5);
            exfilAudioLastShrink = now;
        }

        // Too much waiting (a burst arrived): drop this frame to catch up.
        // Still too much two seconds on, the device has stopped playing.
        if (queued > exfilAudioTargetMs + 40) {
            if (exfilAudioStuckSince == 0) exfilAudioStuckSince = now;
            else if (now - exfilAudioStuckSince > 2) ExfilAudioTrouble(exfilAudioStuckSince);
            pthread_mutex_unlock(&exfilAudioLock);
            return;
        }
        exfilAudioStuckSince = 0;
        ExfilApplyVolume((short*)audioBuffer, decodeLen, audioConfig.channelCount, ExfilPhoneVolume, &exfilAudioGain);
        
        if (SDL_QueueAudio(audioDevice,
                           audioBuffer,
                           sizeof(short) * decodeLen * audioConfig.channelCount) < 0) {
            Log(LOG_E, @"Failed to queue audio sample: %s\n", SDL_GetError());
            ExfilAudioTrouble(arrived);
        }
        else {
            exfilAudioTroubleSince = 0;
        }
        pthread_mutex_unlock(&exfilAudioLock);
    }
}

void ClStageStarting(int stage)
{
    [_callbacks stageStarting:LiGetStageName(stage)];
}

void ClStageComplete(int stage)
{
    [_callbacks stageComplete:LiGetStageName(stage)];
}

void ClStageFailed(int stage, int errorCode)
{
    [_callbacks stageFailed:LiGetStageName(stage) withError:errorCode portTestFlags:LiGetPortFlagsFromStage(stage)];
}

void ClConnectionStarted(void)
{
    [_callbacks connectionStarted];
}

void ClConnectionTerminated(int errorCode)
{
    [_callbacks connectionTerminated: errorCode];
}

void ClLogMessage(const char* format, ...)
{
    va_list va;
    va_start(va, format);
    vfprintf(stderr, format, va);
    va_end(va);
}

void ClRumble(unsigned short controllerNumber, unsigned short lowFreqMotor, unsigned short highFreqMotor)
{
    [_callbacks rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

void ClConnectionStatusUpdate(int status)
{
    [_callbacks connectionStatusUpdate:status];
}

void ClSetHdrMode(bool enabled)
{
    [renderer setHdrMode:enabled];
    [_callbacks setHdrMode:enabled];
}

void ClRumbleTriggers(uint16_t controllerNumber, uint16_t leftTriggerMotor, uint16_t rightTriggerMotor)
{
    [_callbacks rumbleTriggers:controllerNumber leftTrigger:leftTriggerMotor rightTrigger:rightTriggerMotor];
}

void ClSetMotionEventState(uint16_t controllerNumber, uint8_t motionType, uint16_t reportRateHz)
{
    [_callbacks setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

void ClSetControllerLED(uint16_t controllerNumber, uint8_t r, uint8_t g, uint8_t b)
{
    [_callbacks setControllerLed:controllerNumber r:r g:g b:b];
}

-(void) terminate
{
    // Interrupt any action blocking LiStartConnection(). This is
    // thread-safe and done outside initLock on purpose, since we
    // won't be able to acquire it if LiStartConnection is in
    // progress.
    LiInterruptConnection();
    
    // We dispatch this async to get out because this can be invoked
    // on a thread inside common and we don't want to deadlock. It also avoids
    // blocking on the caller's thread waiting to acquire initLock.
    dispatch_async(ExfilConnectionQueue(), ^{
        [initLock lock];
        self->_stopped = YES;
        if (self->_started) {
            LiStopConnection();
        }
        [initLock unlock];
    });
}

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks
{
    self = [super init];

    // Use a lock to ensure that only one thread is initializing
    // or deinitializing a connection at a time.
    if (initLock == nil) {
        initLock = [[NSLock alloc] init];
    }
    
    if (videoStatsLock == nil) {
        videoStatsLock = [[NSLock alloc] init];
    }
    
    NSString *rawAddress = [Utils addressPortStringToAddress:config.host];
    strncpy(_hostString,
            [rawAddress cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_hostString) - 1);
    strncpy(_appVersionString,
            [config.appVersion cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_appVersionString) - 1);
    if (config.gfeVersion != nil) {
        strncpy(_gfeVersionString,
                [config.gfeVersion cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_gfeVersionString) - 1);
    }
    if (config.rtspSessionUrl != nil) {
        strncpy(_rtspSessionUrl,
                [config.rtspSessionUrl cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_rtspSessionUrl) - 1);
    }

    LiInitializeServerInformation(&_serverInfo);
    _serverInfo.address = _hostString;
    _serverInfo.serverInfoAppVersion = _appVersionString;
    if (config.gfeVersion != nil) {
        _serverInfo.serverInfoGfeVersion = _gfeVersionString;
    }
    if (config.rtspSessionUrl != nil) {
        _serverInfo.rtspSessionUrl = _rtspSessionUrl;
    }
    _serverInfo.serverCodecModeSupport = config.serverCodecModeSupport;

    // Exfil: handed to the C callbacks in main, not here, so a connection that's
    // still stopping keeps talking to its own renderer
    _myRenderer = myRenderer;
    _myCallbacks = callbacks;

    LiInitializeStreamConfiguration(&_streamConfig);
    _streamConfig.width = config.width;
    _streamConfig.height = config.height;
    _streamConfig.fps = config.frameRate;
    _streamConfig.bitrate = config.bitRate;
    _streamConfig.supportedVideoFormats = config.supportedVideoFormats;
    _streamConfig.audioConfiguration = config.audioConfiguration;
    
    // Since we require iOS 12 or above, we're guaranteed to be running
    // on a 64-bit device with ARMv8 crypto instructions, so we don't
    // need to check for that here.
    _streamConfig.encryptionFlags = ENCFLG_ALL;
    
    if ([Utils isActiveNetworkVPN] && !ExfilIsLanAddress(config.host)) {
        // Force remote streaming mode when a VPN is connected
        // (Exfil: unless the PC is reached on the home network directly. Tailscale
        // stays on at home, and its tunnel isn't used for LAN addresses, so full-size
        // packets and local mode are fine there.)
        _streamConfig.streamingRemotely = STREAM_CFG_REMOTE;
        _streamConfig.packetSize = 1024;
    }
    else {
        // Detect remote streaming automatically based on the IP address of the target
        _streamConfig.streamingRemotely = STREAM_CFG_AUTO;
        _streamConfig.packetSize = 1392;
    }

    memcpy(_streamConfig.remoteInputAesKey, [config.riKey bytes], [config.riKey length]);
    memset(_streamConfig.remoteInputAesIv, 0, 16);
    int riKeyId = htonl(config.riKeyId);
    memcpy(_streamConfig.remoteInputAesIv, &riKeyId, sizeof(riKeyId));

    LiInitializeVideoCallbacks(&_drCallbacks);
    _drCallbacks.setup = DrDecoderSetup;
    _drCallbacks.start = DrStart;
    _drCallbacks.stop = DrStop;
    _drCallbacks.capabilities = CAPABILITY_PULL_RENDERER |
                                CAPABILITY_REFERENCE_FRAME_INVALIDATION_HEVC |
                                CAPABILITY_REFERENCE_FRAME_INVALIDATION_AV1;

    LiInitializeAudioCallbacks(&_arCallbacks);
    _arCallbacks.init = ArInit;
    _arCallbacks.cleanup = ArCleanup;
    _arCallbacks.decodeAndPlaySample = ArDecodeAndPlaySample;
    _arCallbacks.capabilities = CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION;

    LiInitializeConnectionCallbacks(&_clCallbacks);
    _clCallbacks.stageStarting = ClStageStarting;
    _clCallbacks.stageComplete = ClStageComplete;
    _clCallbacks.stageFailed = ClStageFailed;
    _clCallbacks.connectionStarted = ClConnectionStarted;
    _clCallbacks.connectionTerminated = ClConnectionTerminated;
    _clCallbacks.logMessage = ClLogMessage;
    _clCallbacks.rumble = ClRumble;
    _clCallbacks.connectionStatusUpdate = ClConnectionStatusUpdate;
    _clCallbacks.setHdrMode = ClSetHdrMode;
    _clCallbacks.rumbleTriggers = ClRumbleTriggers;
    _clCallbacks.setMotionEventState = ClSetMotionEventState;
    _clCallbacks.setControllerLED = ClSetControllerLED;

    return self;
}

-(void) main
{
    dispatch_sync(ExfilConnectionQueue(), ^{
        [initLock lock];
        if (self->_stopped) {
            // Stopped before it got to start: nothing to do
            [initLock unlock];
            return;
        }
        renderer = self->_myRenderer;
        _callbacks = self->_myCallbacks;
        self->_started = YES;
        LiStartConnection(&self->_serverInfo,
                          &self->_streamConfig,
                          &self->_clCallbacks,
                          &self->_drCallbacks,
                          &self->_arCallbacks,
                          NULL, 0,
                          NULL, 0);
        [initLock unlock];
    });
}

@end
