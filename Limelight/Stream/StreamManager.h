//
//  StreamManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamConfiguration.h"
#import "Connection.h"

@interface StreamManager : NSOperation

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callback;

- (void) stopStream;

// Exfil: quit the session running on the PC and launch a new one instead of
// resuming it, so the PC's (virtual) screen is rebuilt at the new size.
@property (nonatomic) BOOL freshSession;
// Exfil: never quit what's running on the PC, whatever size it was opened at: this is
// only picking the same stream back up, and quitting could close the game
@property (nonatomic) BOOL exfilResumeOnly;

- (NSString*) getStatsOverlayText;

// Exfil: the stream's renderer, once the stream has started (nil before)
@property (nonatomic, readonly) VideoDecoderRenderer* exfilRenderer;

// Exfil: live numbers for the connection monitor (nil until the first second of video).
// Keys: fps, mbps, lossPercent, rttMs, jitterMs, hostMs (may be missing), codec, width, height
- (NSDictionary*) exfilConnectionStats;

@end
