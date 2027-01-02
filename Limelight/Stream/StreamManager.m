//
//  StreamManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamManager.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Utils.h"

#import "StreamView.h"
#import "ServerInfoResponse.h"
#import "HttpResponse.h"
#import "HttpRequest.h"
#import "IdManager.h"

#include <Limelight.h>

#define Log LogForReport   // these lines go in the reports people send

@implementation StreamManager {
    StreamConfiguration* _config;

    UIView* _renderView;
    id<ConnectionCallbacks> _callbacks;
    Connection* _connection;
}

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callbacks {
    self = [super init];
    _config = config;
    _renderView = view;
    _callbacks = callbacks;
    _config.riKey = [Utils randomBytes:16];
    _config.riKeyId = arc4random();
    return self;
}

- (void)main {
    // Exfil: one start at a time. A start that was replaced may still be waiting for the PC's
    // answer; talking to the PC over it would have the two end each other's sessions.
    static NSLock* starting;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ starting = [[NSLock alloc] init]; });
    BOOL locked = [starting lockBeforeDate:[NSDate dateWithTimeIntervalSinceNow:10]];
    if (!self.isCancelled) [self exfilStart];
    if (locked) [starting unlock];
}

/// Nothing to report from a start that was stopped
- (void) exfilFail:(NSString*)message {
    if (!self.isCancelled) [_callbacks launchFailed:message];
}

- (void) exfilStart {
    [CryptoManager generateKeyPairUsingSSL];
    
    HttpManager* hMan = [[HttpManager alloc] initWithAddress:_config.host httpsPort:_config.httpsPort
                                                     serverCert:_config.serverCert];
    
    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                       fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
    NSString* pairStatus = [serverInfoResp getStringTag:@"PairStatus"];
    NSString* appversion = [serverInfoResp getStringTag:@"appversion"];
    NSString* gfeVersion = [serverInfoResp getStringTag:@"GfeVersion"];
    NSString* serverState = [serverInfoResp getStringTag:@"state"];
    if (self.isCancelled) return;
    if (![serverInfoResp isStatusOk]) {
        [self exfilFail:serverInfoResp.statusMessage];
        return;
    }
    else if (pairStatus == NULL || appversion == NULL || serverState == NULL) {
        [self exfilFail:@"Failed to connect to PC"];
        return;
    }
    
    if (![pairStatus isEqualToString:@"1"]) {
        // Not paired
        [self exfilFail:@"Device not paired to PC"];
        return;
    }
    
    // Only perform this check on GFE (as indicated by MJOLNIR in state value)
    if ((_config.width > 4096 || _config.height > 4096) && [serverState containsString:@"MJOLNIR"]) {
        // Pascal added support for 8K HEVC encoding support. Maxwell 2 could encode HEVC but only up to 4K.
        // We can't directly identify Pascal, but we can look for HEVC Main10 which was added in the same generation.
        NSString* codecSupport = [serverInfoResp getStringTag:@"ServerCodecModeSupport"];
        if (codecSupport == nil || !([codecSupport intValue] & 0x200)) {
            [self exfilFail:@"Your host PC's GPU doesn't support streaming video resolutions over 4K."];
            return;
        }
    }
    
    // Populate the config's version fields from serverinfo
    _config.appVersion = appversion;
    _config.gfeVersion = gfeVersion;
    
    // resumeApp and launchApp handle calling launchFailed
    NSString* sessionUrl;
    // Exfil: also start fresh if the running session was opened at another size
    NSString* sizeKey = [NSString stringWithFormat:@"ExfilSessionSize-%@", _config.host ?: @""];
    NSString* wantSize = [NSString stringWithFormat:@"%dx%d", _config.width, _config.height];
    NSString* lastSize = [[NSUserDefaults standardUserDefaults] stringForKey:sizeKey];
    if (!self.exfilResumeOnly && lastSize != nil && ![lastSize isEqualToString:wantSize]) {
        self.freshSession = YES;
    }
    if (self.freshSession && [serverState hasSuffix:@"_SERVER_BUSY"]) {
        // Exfil: end the old session first. Resuming keeps the PC's screen
        // at the old size and shape; a new launch rebuilds it at ours.
        Log(LOG_I, @"Quitting the running session to start fresh at %dx%d", _config.width, _config.height);
        HttpResponse* quitResp = [[HttpResponse alloc] init];
        [hMan executeRequestSynchronously:[HttpRequest requestForResponse:quitResp withUrlRequest:[hMan newQuitAppRequest]]];
        if ([quitResp isStatusOk]) {
            serverState = @"";
            // Give the host time to tear down its virtual display; with only
            // a second, Apollo sometimes dropped the new session (error -1)
            [NSThread sleepForTimeInterval:2.0];
        } else {
            Log(LOG_W, @"Quit failed (%@); resuming instead", quitResp.statusMessage);
        }
    }
    if (self.isCancelled) return;
    if ([serverState hasSuffix:@"_SERVER_BUSY"]) {
        // App already running, resume it
        if (![self resumeApp:hMan receiveSessionUrl:&sessionUrl]) {
            return;
        }
    } else {
        // Start app
        if (![self launchApp:hMan receiveSessionUrl:&sessionUrl]) {
            return;
        }
    }
    
    // Populate RTSP session URL from launch/resume response
    _config.rtspSessionUrl = sessionUrl;
    [[NSUserDefaults standardUserDefaults] setObject:wantSize forKey:sizeKey];
    
    // Initializing the renderer must be done on the main thread
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.isCancelled) return;
        VideoDecoderRenderer* renderer = [[VideoDecoderRenderer alloc] initWithView:self->_renderView callbacks:self->_callbacks streamAspectRatio:(float)self->_config.width / (float)self->_config.height useFramePacing:self->_config.useFramePacing];
        self->_exfilRenderer = renderer;
        self->_connection = [[Connection alloc] initWithConfig:self->_config renderer:renderer connectionCallbacks:self->_callbacks];
        NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
        [opQueue addOperation:self->_connection];
    });
}

- (void) stopStream
{
    [self cancel];   // also when it hasn't reached the connection yet
    [_connection terminate];
}

- (BOOL) launchApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    HttpResponse* launchResp = [[HttpResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:launchResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"launch" config:_config]]];
    NSString *gameSession = [launchResp getStringTag:@"gamesession"];
    if (![launchResp isStatusOk]) {
        [self exfilFail:launchResp.statusMessage];
        Log(LOG_E, @"Failed Launch Response: %@", launchResp.statusMessage);
        return FALSE;
    } else if (gameSession == NULL || [gameSession isEqualToString:@"0"]) {
        [self exfilFail:@"Failed to launch app"];
        Log(LOG_E, @"Failed to parse game session");
        return FALSE;
    }
    
    *sessionUrl = [launchResp getStringTag:@"sessionUrl0"];
    return TRUE;
}

- (BOOL) resumeApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    HttpResponse* resumeResp = [[HttpResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:resumeResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"resume" config:_config]]];
    NSString* resume = [resumeResp getStringTag:@"resume"];
    if (![resumeResp isStatusOk]) {
        [self exfilFail:resumeResp.statusMessage];
        Log(LOG_E, @"Failed Resume Response: %@", resumeResp.statusMessage);
        return FALSE;
    } else if (resume == NULL || [resume isEqualToString:@"0"]) {
        [self exfilFail:@"Failed to resume app"];
        Log(LOG_E, @"Failed to parse resume response");
        return FALSE;
    }
    
    *sessionUrl = [resumeResp getStringTag:@"sessionUrl0"];
    return TRUE;
}

- (NSDictionary*) exfilConnectionStats {
    video_stats_t stats;
    if (!_connection || ![_connection getVideoStats:&stats]) {
        return nil;
    }
    float interval = stats.endTime - stats.startTime;
    if (interval <= 0) {
        return nil;
    }
    NSMutableDictionary* out = [NSMutableDictionary dictionary];
    out[@"fps"] = @(stats.receivedFrames / interval);
    out[@"mbps"] = @((stats.receivedBytes * 8.0) / interval / 1000000.0);
    out[@"lossPercent"] = @(stats.totalFrames > 0 ? 100.0 * stats.networkDroppedFrames / stats.totalFrames : 0);
    uint32_t rtt, variance;
    if (LiGetEstimatedRttInfo(&rtt, &variance)) {
        out[@"rttMs"] = @(rtt);
        out[@"jitterMs"] = @(variance);
    }
    if (stats.framesWithHostProcessingLatency != 0) {
        out[@"hostMs"] = @((float)stats.totalHostProcessingLatency / stats.framesWithHostProcessingLatency / 10.f);
    }
    // Estimated input-to-screen latency: the input travels to the PC and the frame
    // comes back (one round trip), plus the PC's capture + encode, the time to
    // receive the frame, the wait before it's handed to the screen, then decode
    // and display (about 1.5 refreshes on average, plus ~2 ms hardware decode)
    if (stats.framesWithTiming != 0) {
        double receiveMs = stats.totalReceiveUs / 1000.0 / stats.framesWithTiming;
        double queueMs = stats.totalQueueUs / 1000.0 / stats.framesWithTiming;
        double hz = MAX(30, (double)[UIScreen mainScreen].maximumFramesPerSecond);
        double phoneMs = queueMs + 2.0 + 1.5 * 1000.0 / hz;
        out[@"receiveMs"] = @(receiveMs);
        out[@"phoneMs"] = @(phoneMs);
        if (out[@"rttMs"] != nil) {
            out[@"latencyMs"] = @([out[@"rttMs"] doubleValue] + [out[@"hostMs"] doubleValue] + receiveMs + phoneMs);
        }
    }
    out[@"codec"] = [_connection getActiveCodecName] ?: @"";
    out[@"width"] = @(_config.width);
    out[@"height"] = @(_config.height);
    return out;
}

- (NSString*) getStatsOverlayText {
    video_stats_t stats;
    
    if (!_connection) {
        return nil;
    }
    
    if (![_connection getVideoStats:&stats]) {
        return nil;
    }
    
    uint32_t rtt, variance;
    NSString* latencyString;
    if (LiGetEstimatedRttInfo(&rtt, &variance)) {
        latencyString = [NSString stringWithFormat:@"%u ms (variance: %u ms)", rtt, variance];
    }
    else {
        latencyString = @"N/A";
    }
    
    NSString* hostProcessingString;
    if (stats.framesWithHostProcessingLatency != 0) {
        hostProcessingString = [NSString stringWithFormat:@"\nHost processing latency min/max/avg: %.1f/%.1f/%.1f ms",
                                stats.minHostProcessingLatency / 10.f,
                                stats.maxHostProcessingLatency / 10.f,
                                (float)stats.totalHostProcessingLatency / stats.framesWithHostProcessingLatency / 10.f];
    }
    else {
        hostProcessingString = @"";
    }
    
    float interval = stats.endTime - stats.startTime;
    return [NSString stringWithFormat:@"Video stream: %dx%d %.2f FPS (Codec: %@)\nFrames dropped by your network connection: %.2f%%\nAverage network latency: %@%@",
            _config.width,
            _config.height,
            stats.totalFrames / interval,
            [_connection getActiveCodecName],
            stats.networkDroppedFrames / interval,
            latencyString,
            hostProcessingString];
}

@end
