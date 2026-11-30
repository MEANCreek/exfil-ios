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

- (NSString*) getStatsOverlayText;

// Exfil: live numbers for the connection monitor (nil until the first second of video).
// Keys: fps, mbps, lossPercent, rttMs, jitterMs, hostMs (may be missing), codec, width, height
- (NSDictionary*) exfilConnectionStats;

@end
