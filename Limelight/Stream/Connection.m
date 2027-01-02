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
#include "ExfilPlayout.h"
#import <AudioToolbox/AudioToolbox.h>
#import <QuartzCore/QuartzCore.h>

#define Log LogForReport   // these lines go in the reports people send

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

// Exfil: what plays the sound waiting in exfilPlayout. Stereo goes straight to iOS's
// output unit, which asks for sound right when the speaker needs it. SDL keeps 30 ms
// of its own on top, so it's only for surround (it knows the channel orders) and for
// when the output unit won't open.
static AudioUnit exfilOutput;
static SDL_AudioDeviceID audioDevice;
static ExfilPlayout exfilPlayout;
static float exfilAudioGain = 1;   // in use right now, moving towards ExfilPhoneVolume
// Guards the two above being opened, kicked and closed: by the connection and, rarely,
// the main thread after iOS resets or interrupts the audio session. The audio threads
// never take it
static pthread_mutex_t exfilAudioLock = PTHREAD_MUTEX_INITIALIZER;
static volatile CFTimeInterval exfilLastAudioSample = 0;
static volatile CFTimeInterval exfilAudioOpenedAt = 0;   // a stream wants sound since, else 0
// When to try the output again after iOS refused it, else 0. Under exfilAudioLock to write
static volatile CFTimeInterval exfilAudioRetryAt = 0;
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

// Exfil: 5 ms at a time from iOS, or 10 ms once 5 turned out too tight on this phone
static BOOL exfilSlowOutput = NO;
static _Atomic int exfilOutputMisses;
static double exfilOutputNext;     // where the next turn should start; the output's thread only

static OSStatus ExfilOutputTurn(void* context, AudioUnitRenderActionFlags* flags, const AudioTimeStamp* time,
                                UInt32 bus, UInt32 frames, AudioBufferList* out)
{
    // A jump in the output's clock means a turn came too late and was heard as a crackle
    if (time->mFlags & kAudioTimeStampSampleTimeValid) {
        if (exfilOutputNext > 0 && time->mSampleTime > exfilOutputNext + 1) atomic_fetch_add(&exfilOutputMisses, 1);
        exfilOutputNext = time->mSampleTime + frames;
    }
    ExfilPlayoutPull(&exfilPlayout, (short*)out->mBuffers[0].mData, (int)frames);
    return noErr;
}

static void ExfilSDLTurn(void* context, Uint8* out, int bytes)
{
    ExfilPlayoutPull(&exfilPlayout, (short*)out, bytes / (int)(sizeof(short) * exfilPlayout.channels));
}

static BOOL ExfilAudioActivate(NSString* why)
{
    AVAudioSession* session = [AVAudioSession sharedInstance];
    // Mixes with other apps' sound without lowering it
    [session setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    [session setPreferredSampleRate:audioConfig.sampleRate error:nil];
    [session setPreferredIOBufferDuration:exfilSlowOutput || exfilOutput == NULL ? 0.010 : 0.005 error:nil];
    // Changing the category can leave the session inactive on some routes: make sure
    NSError* error = nil;
    if (![session setActive:YES error:&error]) {
        Log(LOG_W, @"Audio session didn't activate (%@): %@", why, error);
        return NO;
    }
    return YES;
}

static void ExfilOutputClose(void)
{
    if (exfilOutput != NULL) {
        AudioOutputUnitStop(exfilOutput);
        AudioUnitUninitialize(exfilOutput);
        AudioComponentInstanceDispose(exfilOutput);
        exfilOutput = NULL;
    }
    if (audioDevice != 0) {
        SDL_CloseAudioDevice(audioDevice);
        audioDevice = 0;
    }
}

static BOOL ExfilOutputOpenUnit(void)
{
    AudioComponentDescription what = {
        .componentType = kAudioUnitType_Output,
        .componentSubType = kAudioUnitSubType_RemoteIO,
        .componentManufacturer = kAudioUnitManufacturer_Apple,
    };
    AudioComponent component = AudioComponentFindNext(NULL, &what);
    if (component == NULL || AudioComponentInstanceNew(component, &exfilOutput) != noErr) {
        exfilOutput = NULL;
        return NO;
    }
    UInt32 frameBytes = (UInt32)(sizeof(short) * audioConfig.channelCount);
    AudioStreamBasicDescription format = {
        .mSampleRate = audioConfig.sampleRate,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = frameBytes,
        .mFramesPerPacket = 1,
        .mBytesPerFrame = frameBytes,
        .mChannelsPerFrame = (UInt32)audioConfig.channelCount,
        .mBitsPerChannel = 16,
    };
    AURenderCallbackStruct callback = { .inputProc = ExfilOutputTurn };
    UInt32 most = 4096;   // what iOS asks for at once while the phone is locked
    exfilOutputNext = 0;
    OSStatus status = AudioUnitSetProperty(exfilOutput, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, sizeof(format));
    if (status == noErr) status = AudioUnitSetProperty(exfilOutput, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, sizeof(callback));
    if (status == noErr) status = AudioUnitSetProperty(exfilOutput, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &most, sizeof(most));
    const char* step = "setup";
    ExfilAudioActivate(@"opening the output");   // first: the unit takes its shape from the session
    if (status == noErr) { step = "initialize"; status = AudioUnitInitialize(exfilOutput); }
    if (status == noErr) { step = "start"; status = AudioOutputUnitStart(exfilOutput); }
    if (status != noErr) {
        Log(LOG_W, @"The output unit didn't open (%s: %d), using SDL", step, (int)status);
        ExfilOutputClose();
        return NO;
    }
    return YES;
}

static BOOL ExfilOutputOpen(void)
{
    if (audioConfig.channelCount <= 2 && ExfilOutputOpenUnit()) return YES;
    // SDL otherwise uses the "ambient" audio category, which the Mute toggle silences
    // (iPads are often left muted in Control Center) and which SDL puts back whenever
    // it reopens the session
    SDL_SetHint(SDL_HINT_AUDIO_CATEGORY, "playback");
    if (SDL_WasInit(SDL_INIT_AUDIO) == 0 && SDL_InitSubSystem(SDL_INIT_AUDIO) < 0) {
        Log(LOG_E, @"Failed to initialize audio subsystem: %s\n", SDL_GetError());
        return NO;
    }
    SDL_AudioSpec want, have;
    SDL_zero(want);
    want.freq = audioConfig.sampleRate;
    want.format = AUDIO_S16;
    want.channels = audioConfig.channelCount;
    want.samples = audioConfig.samplesPerFrame;
    want.callback = ExfilSDLTurn;
    audioDevice = SDL_OpenAudioDevice(NULL, 0, &want, &have, 0);
    if (audioDevice == 0) {
        Log(LOG_E, @"Failed to open audio device: %s\n", SDL_GetError());
        return NO;
    }
    SDL_PauseAudioDevice(audioDevice, 0);
    ExfilAudioActivate(@"opening SDL");   // SDL sets the category to lower other apps' sound
    return YES;
}

#define EXFIL_AUDIO_RETRY 0.7   // seconds between tries while iOS refuses the output

/// What iOS says about sound right now, for the log
NSString* ExfilAudioSessionState(void)
{
    AVAudioSession* session = [AVAudioSession sharedInstance];
    return [NSString stringWithFormat:@"%@, %.0f Hz, %ld channels, route %@", session.category, session.sampleRate,
            (long)session.outputNumberOfChannels,
            [[session.currentRoute.outputs valueForKey:@"portType"] componentsJoinedByString:@"+"]];
}

int ArInit(int audioConfiguration, POPUS_MULTISTREAM_CONFIGURATION opusConfig, void* context, int flags)
{
    int err;

    // Exfil: a new stream is never held. The picture-in-picture hold drops all
    // sound while it lasts, and if a stream ended mid-hold the flag stayed set,
    // so every later stream was silent with no warning until the app restarted.
    ExfilAudioHeld = NO;
    audioConfig = *opusConfig;
    exfilLastAudioSample = 0;
    exfilAudioTroubleSince = 0;
    exfilAudioStuckSince = 0;
    atomic_store(&exfilOutputMisses, 0);

    audioFrameSize = opusConfig->samplesPerFrame * sizeof(short) * opusConfig->channelCount;
    audioBuffer = SDL_malloc(audioFrameSize);
    if (audioBuffer == NULL || !ExfilPlayoutInit(&exfilPlayout, opusConfig->sampleRate, opusConfig->channelCount)) {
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
    pthread_mutex_lock(&exfilAudioLock);
    BOOL opened = ExfilOutputOpen();
    exfilAudioOpenedAt = CACurrentMediaTime();
    exfilAudioRetryAt = opened ? 0 : exfilAudioOpenedAt + EXFIL_AUDIO_RETRY;
    pthread_mutex_unlock(&exfilAudioLock);
    ExfilAudioWatchSession();
    if (!opened) {
        // iOS can refuse sound for a moment, such as while the phone is being closed. The
        // picture doesn't need it, so that must not end the stream: it's tried again as
        // sound arrives and when the app comes back to the front
        Log(LOG_W, @"No audio output yet, starting without sound (session %@)", ExfilAudioSessionState());
        return 0;
    }
    AVAudioSession* session = [AVAudioSession sharedInstance];
    Log(LOG_I, @"Audio open (%@): %d Hz, %d channels, route %@, %.1f ms at a time, %.0f ms to the ear",
        exfilOutput != NULL ? @"direct" : @"SDL", opusConfig->sampleRate, opusConfig->channelCount,
        [[session.currentRoute.outputs valueForKey:@"portType"] componentsJoinedByString:@"+"], session.IOBufferDuration * 1000, session.outputLatency * 1000);
    
    return 0;
}

// Exfil: sound that stops for good after a phone call, Siri, an alarm, AirPods
// connecting, or iOS restarting its audio service, was one way a stream ended up
// silent. These bring it back without restarting the stream.
static void ExfilAudioReopenLocked(NSString* why)
{
    ExfilOutputClose();
    ExfilPlayoutReset(&exfilPlayout);
    BOOL opened = ExfilOutputOpen();
    exfilAudioRetryAt = opened ? 0 : CACurrentMediaTime() + EXFIL_AUDIO_RETRY;
    Log(opened ? LOG_I : LOG_E, @"Audio device %@ (%@; %@)", opened ? @"reopened" : @"didn't reopen", why, ExfilAudioSessionState());
}

static void ExfilAudioKick(NSString* why)
{
    pthread_mutex_lock(&exfilAudioLock);
    if (exfilAudioOpenedAt > 0 && exfilOutput == NULL && audioDevice == 0) {
        ExfilAudioReopenLocked(why);   // it never opened
    }
    else if (exfilOutput != NULL || audioDevice != 0) {
        ExfilAudioActivate(why);
        OSStatus status = noErr;
        if (exfilOutput != NULL) {
            AudioOutputUnitStop(exfilOutput);   // it may think it's still running
            exfilOutputNext = 0;
            status = AudioOutputUnitStart(exfilOutput);
        }
        else {
            SDL_PauseAudioDevice(audioDevice, 0);
        }
        ExfilPlayoutReset(&exfilPlayout);
        Log(LOG_I, @"Audio resumed (%@): %d", why, (int)status);
        if (status != noErr) ExfilAudioReopenLocked(why);
    }
    pthread_mutex_unlock(&exfilAudioLock);
}

// iOS threw its audio service away: the old device is dead, so open a new one
static void ExfilAudioReopen(NSString* why)
{
    pthread_mutex_lock(&exfilAudioLock);
    if (exfilAudioOpenedAt > 0) ExfilAudioReopenLocked(why);
    pthread_mutex_unlock(&exfilAudioLock);
}

// Sound is arriving but iOS refused the output earlier: see if it allows it now
static void ExfilAudioRetry(void)
{
    exfilAudioRetryAt = CACurrentMediaTime() + EXFIL_AUDIO_RETRY;   // one at a time
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        pthread_mutex_lock(&exfilAudioLock);
        if (exfilAudioOpenedAt > 0 && exfilOutput == NULL && audioDevice == 0) ExfilAudioReopenLocked(@"trying again");
        pthread_mutex_unlock(&exfilAudioLock);
    });
}

// Gives the audio session back once no stream has wanted it for a while. Not between the two
// halves of a reconnect: iOS may refuse to hand it back while the phone is being folded
static void ExfilAudioRest(void)
{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        pthread_mutex_lock(&exfilAudioLock);
        if (exfilAudioOpenedAt == 0) {
            [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
        }
        pthread_mutex_unlock(&exfilAudioLock);
    });
}

// 5 ms at a time crackles when a phone is too busy to keep up: settle for 10
static void ExfilOutputEase(void)
{
    exfilSlowOutput = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        pthread_mutex_lock(&exfilAudioLock);
        if (exfilOutput != NULL) [[AVAudioSession sharedInstance] setPreferredIOBufferDuration:0.010 error:nil];
        pthread_mutex_unlock(&exfilAudioLock);
        Log(LOG_I, @"Audio output missed its turn a few times: 10 ms at a time from now on");
    });
}

double ExfilAudioBufferedMs(void)
{
    return exfilAudioOpenedAt > 0 ? atomic_load(&exfilPlayout.waitingMs) : 0;
}

double ExfilAudioOutputMs(void)
{
    AVAudioSession* session = [AVAudioSession sharedInstance];
    return (session.IOBufferDuration + session.outputLatency) * 1000;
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
    exfilAudioOpenedAt = 0;
    exfilAudioRetryAt = 0;
    ExfilOutputClose();
    pthread_mutex_unlock(&exfilAudioLock);
    ExfilPlayoutFree(&exfilPlayout);   // the output is closed, so nothing pulls any more
    ExfilAudioHeld = NO;
    
    if (audioBuffer != NULL) {
        SDL_free(audioBuffer);
        audioBuffer = NULL;
    }
    
    if (SDL_WasInit(SDL_INIT_AUDIO) != 0) SDL_QuitSubSystem(SDL_INIT_AUDIO);
    ExfilAudioRest();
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

    CFTimeInterval retryAt = exfilAudioRetryAt;
    if (retryAt > 0 && arrived >= retryAt) ExfilAudioRetry();

    // Way behind (the phone stalled): skip ahead rather than play old sound
    if (LiGetPendingAudioDuration() > 120) {
        return;
    }
    
    decodeLen = opus_multistream_decode(opusDecoder, (unsigned char *)sampleData, sampleLength,
                                        (short*)audioBuffer, audioConfig.samplesPerFrame, 0);
    if (decodeLen <= 0) {
        ExfilAudioTrouble(arrived);
        return;
    }
    ExfilApplyVolume((short*)audioBuffer, decodeLen, audioConfig.channelCount, ExfilPhoneVolume, &exfilAudioGain);
    ExfilPlayoutPush(&exfilPlayout, (short*)audioBuffer, decodeLen, arrived * 1000);

    // The output asks for sound all the time, even with none waiting. If it hasn't
    // for two seconds, it has stopped playing.
    static uint32_t pullsSeen;
    uint32_t pulls = atomic_load(&exfilPlayout.pulls);
    if (pulls != pullsSeen) {
        pullsSeen = pulls;
        exfilAudioStuckSince = 0;
        exfilAudioTroubleSince = 0;
    }
    else if (exfilAudioStuckSince == 0) {
        exfilAudioStuckSince = arrived;
    }
    else if (arrived - exfilAudioStuckSince > 2) {
        ExfilAudioTrouble(exfilAudioStuckSince);
    }
    if (!exfilSlowOutput && atomic_load(&exfilOutputMisses) >= 3) ExfilOutputEase();
}

// Exfil: a connection that was stopped has nothing more to say. Without this, one that was
// replaced (the phone folded or turned mid-connect) reports its failure as the new one's.
static __weak Connection* exfilCurrent;
static BOOL ExfilStale(void)
{
    Connection* current = exfilCurrent;
    return current == nil || current.isCancelled;
}

void ClStageStarting(int stage)
{
    if (ExfilStale()) return;
    [_callbacks stageStarting:LiGetStageName(stage)];
}

void ClStageComplete(int stage)
{
    [_callbacks stageComplete:LiGetStageName(stage)];
}

void ClStageFailed(int stage, int errorCode)
{
    if (ExfilStale()) return;
    [_callbacks stageFailed:LiGetStageName(stage) withError:errorCode portTestFlags:LiGetPortFlagsFromStage(stage)];
}

void ClConnectionStarted(void)
{
    if (ExfilStale()) return;
    [_callbacks connectionStarted];
}

void ClConnectionTerminated(int errorCode)
{
    if (ExfilStale()) return;
    [_callbacks connectionTerminated: errorCode];
}

void ClLogMessage(const char* format, ...)
{
    va_list va;
    va_start(va, format);
    char text[512];
    va_list again;
    va_copy(again, va);
    vsnprintf(text, sizeof(text), format, again);
    va_end(again);
    vfprintf(stderr, format, va);
    va_end(va);
    ExfilReportNote(text);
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
    [self cancel];   // at once: the rest waits its turn on the queue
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
        if (self->_stopped || self.isCancelled) {
            // Stopped before it got to start: nothing to do
            [initLock unlock];
            return;
        }
        renderer = self->_myRenderer;
        _callbacks = self->_myCallbacks;
        exfilCurrent = self;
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
