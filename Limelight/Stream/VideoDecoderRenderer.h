//
//  VideoDecoderRenderer.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/18/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@import AVFoundation;

#import "ConnectionCallbacks.h"

#include "Limelight.h"

extern NSNotificationName const ExfilDisplayLayerChangedNotification;

@interface VideoDecoderRenderer : NSObject

- (id)initWithView:(UIView*)view callbacks:(id<ConnectionCallbacks>)callbacks streamAspectRatio:(float)aspectRatio useFramePacing:(BOOL)useFramePacing;

- (void)setupWithVideoFormat:(int)videoFormat width:(int)videoWidth height:(int)videoHeight frameRate:(int)frameRate;
- (void)start;
- (void)stop;
- (void)setHdrMode:(BOOL)enabled;

// Exfil: the layer the stream is drawn into (picture in picture plays it). It is
// replaced if the decoder fails; ExfilDisplayLayerChangedNotification says so.
@property (nonatomic, readonly) AVSampleBufferDisplayLayer* exfilDisplayLayer;
// Off screen (picture in picture) the display link stops firing, so frame
// pacing hands frames to the layer from a thread instead until back on screen.
- (void)exfilSetOffScreen:(BOOL)offScreen;
// A fresh layer and a full frame from the PC: after picture in picture hands the
// layer back, it can stay frozen on its last frame
- (void)exfilResetDisplayLayer;

- (int)submitDecodeBuffer:(unsigned char *)data length:(int)length bufferType:(int)bufferType decodeUnit:(PDECODE_UNIT)du;

@end
