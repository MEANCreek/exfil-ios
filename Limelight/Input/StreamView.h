//
//  StreamView.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "ControllerSupport.h"
#import "OnScreenControls.h"
#import "Moonlight-Swift.h"
#import "StreamConfiguration.h"

@protocol UserInteractionDelegate <NSObject>

- (void) userInteractionBegan;
- (void) userInteractionEnded;

@end

#if TARGET_OS_TV
@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate>
#else
@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate, UIPointerInteractionDelegate>
#endif

- (void) setupStreamView:(ControllerSupport*)controllerSupport
     interactionDelegate:(id<UserInteractionDelegate>)interactionDelegate
                  config:(StreamConfiguration*)streamConfig;
- (void) showOnScreenControls;
- (OnScreenControlsLevel) getCurrentOscState;
- (void) toggleKeyboard;

#if !TARGET_OS_TV
- (BOOL) isAbsoluteTouchMode;
- (void) setAbsoluteTouchMode:(BOOL)absolute;

// Exfil: YES while a finger is dragging something on the PC. Zooming and panning
// wait until it's let go, so more fingers can carry the drag on.
@property (nonatomic) BOOL exfilDragHeld;
@property (nonatomic, copy) void (^exfilOnDragHeld)(void);
/// The fingers on the picture itself, not ones on the buttons or scroll strip
- (NSSet<UITouch*>*) exfilFingers:(UIEvent*)event;
/// How often the picture has been touched, and when the click being sent for a tap is
/// over: a key held on a button is let go after it
@property (nonatomic) NSUInteger exfilTouchCount;
@property (nonatomic) CFTimeInterval exfilClickEnds;
#endif

#if !TARGET_OS_TV
- (void) updateCursorLocation:(CGPoint)location isMouse:(BOOL)isMouse;
#endif

@end
