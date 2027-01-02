//
//  Connection.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "VideoDecoderRenderer.h"
#import "StreamConfiguration.h"
#include "ExfilLink.h"

#define CONN_TEST_SERVER "ios.conntest.moonlight-stream.org"

typedef struct {
    CFTimeInterval startTime;
    CFTimeInterval endTime;
    int totalFrames;
    int receivedFrames;
    int networkDroppedFrames;
    int totalHostProcessingLatency;
    int framesWithHostProcessingLatency;
    int maxHostProcessingLatency;
    int minHostProcessingLatency;
    long long receivedBytes; // Exfil: video bytes received in this window, for the connection monitor
    long long totalReceiveUs;  // Exfil: first packet to frame assembled (transfer time), summed
    long long totalQueueUs;    // Exfil: frame assembled to handed to the display layer, summed
    int framesWithTiming;
} video_stats_t;

@interface Connection : NSOperation <NSStreamDelegate>

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks;
-(void) terminate;
-(void) main;
-(BOOL) getVideoStats:(video_stats_t*)stats;
-(NSString*) getActiveCodecName;

@end

// Exfil: the frames that arrived since the last call, for judging the connection
ExfilFrameWindow ExfilTakeFrameWindow(void);
// Seconds since the last video frame arrived in this stream, 0 before the first
double ExfilSecondsSinceLastFrame(void);

// Exfil: sound health, for spotting a PC that isn't sending any
double ExfilAudioSecondsSinceLastPacket(void);
double ExfilAudioSecondsSinceOpen(void);
// Seconds the PC's sound has been arriving but not playing on this phone, else 0.
// Silence from the PC is never counted: no sound playing isn't sound broken.
double ExfilAudioSecondsPlaybackBroken(void);
// How long sound waits on this phone before the output takes it, and then until it's
// heard (which is most of it on Bluetooth), in ms
double ExfilAudioBufferedMs(void);
double ExfilAudioOutputMs(void);
// Rebuild this phone's audio output without restarting the stream
void ExfilAudioRecover(void);
// What iOS says about this phone's sound right now, for reports
NSString* ExfilAudioSessionState(void);
