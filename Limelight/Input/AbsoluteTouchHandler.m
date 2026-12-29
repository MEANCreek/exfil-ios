//
//  AbsoluteTouchHandler.m
//  Moonlight
//
//  Created by Cameron Gutman on 11/1/20.
//  Copyright © 2020 Moonlight Game Streaming Project. All rights reserved.
//

#import "AbsoluteTouchHandler.h"

#include <Limelight.h>

// How long the fingers must be stationary to start a right click
#define LONG_PRESS_ACTIVATION_DELAY 0.650f

// How far the finger can move before it cancels a right click
#define LONG_PRESS_ACTIVATION_DELTA 0.01f

// How long the double tap deadzone stays in effect between touch up and touch down
#define DOUBLE_TAP_DEAD_ZONE_DELAY 0.250f

// How far the finger can move before it can override the double tap deadzone
#define DOUBLE_TAP_DEAD_ZONE_DELTA 0.025f

// How long a moving finger must be down before it's a drag and not the start of a pinch
#define DRAG_MIN_DURATION 0.150

@implementation AbsoluteTouchHandler {
    StreamView* view;
    
    NSTimer* longPressTimer;
    NSTimeInterval lastTouchDownTime;
    CGPoint lastTouchDownLocation;
    NSTimeInterval lastTouchUpTime;
    CGPoint lastTouchUpLocation;

    // Exfil: which finger moves the pointer, and how far the pointer is from it
    UITouch* steeringTouch;
    CGPoint steeringOffset;
    CGPoint cursor;
    BOOL fingerDown;
    BOOL movedFar;
}

- (id)initWithView:(StreamView*)view {
    self = [self init];
    self->view = view;
    return self;
}

- (void)onLongPressStart:(NSTimer*)timer {
    // Raise the left click and start a right click
    LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_RIGHT);
}

// Exfil: a drag is one finger that has clearly moved and has been down a moment.
// Two fingers landing together are still a pinch. Once it's a drag, zooming waits
// and another finger can carry the item on while the first one holds it.
- (void)startDragIfReady:(NSTimeInterval)now {
    if (fingerDown && movedFar && !view.exfilDragHeld && now - lastTouchDownTime >= DRAG_MIN_DURATION) {
        view.exfilDragHeld = YES;
    }
}

// The item stays where it is and moves as this finger moves, wherever it landed
- (void)steerWith:(UITouch*)touch {
    CGPoint location = [touch locationInView:view];
    steeringTouch = touch;
    steeringOffset = CGPointMake(cursor.x - location.x, cursor.y - location.y);
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    UITouch* touch = [touches anyObject];

    if ([[view exfilFingers:event] count] > 1) {
        [self startDragIfReady:touch.timestamp];
        if (view.exfilDragHeld) {
            [self steerWith:touch];
        }
        return;
    }
    
    CGPoint touchLocation = [touch locationInView:view];
    
    // Don't reposition for finger down events within the deadzone. This makes double-clicking easier.
    if (touch.timestamp - lastTouchUpTime > DOUBLE_TAP_DEAD_ZONE_DELAY ||
        sqrt(pow((touchLocation.x / view.bounds.size.width) - (lastTouchUpLocation.x / view.bounds.size.width), 2) +
             pow((touchLocation.y / view.bounds.size.height) - (lastTouchUpLocation.y / view.bounds.size.height), 2)) > DOUBLE_TAP_DEAD_ZONE_DELTA) {
        [view updateCursorLocation:touchLocation isMouse:NO];
    }
    
    // Press the left button down
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
    
    // Start the long press timer
    [longPressTimer invalidate];
    longPressTimer = [NSTimer scheduledTimerWithTimeInterval:LONG_PRESS_ACTIVATION_DELAY
                                                      target:self
                                                    selector:@selector(onLongPressStart:)
                                                    userInfo:nil
                                                     repeats:NO];
    
    fingerDown = YES;
    movedFar = NO;
    lastTouchDownTime = touch.timestamp;
    lastTouchDownLocation = touchLocation;
    cursor = touchLocation;
    [self steerWith:touch];
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    // Two fingers that aren't dragging are a pinch or a pan
    if (!view.exfilDragHeld && [[view exfilFingers:event] count] > 1) {
        return;
    }
    // Only the steering finger moves the item; one that's resting is ignored
    if (steeringTouch == nil || ![touches containsObject:steeringTouch]) {
        return;
    }
    
    CGPoint location = [steeringTouch locationInView:view];
    cursor = CGPointMake(MIN(MAX(location.x + steeringOffset.x, 0), view.bounds.size.width),
                         MIN(MAX(location.y + steeringOffset.y, 0), view.bounds.size.height));
    
    if (sqrt(pow((cursor.x / view.bounds.size.width) - (lastTouchDownLocation.x / view.bounds.size.width), 2) +
             pow((cursor.y / view.bounds.size.height) - (lastTouchDownLocation.y / view.bounds.size.height), 2)) > LONG_PRESS_ACTIVATION_DELTA) {
        // Moved too far since touch down. Cancel the long press timer.
        [longPressTimer invalidate];
        longPressTimer = nil;
        movedFar = YES;
    }
    [self startDragIfReady:steeringTouch.timestamp];
    
    [view updateCursorLocation:cursor isMouse:NO];
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    NSMutableSet<UITouch*>* remaining = [NSMutableSet set];
    for (UITouch* t in [view exfilFingers:event]) {
        if (![touches containsObject:t] && t.phase != UITouchPhaseEnded && t.phase != UITouchPhaseCancelled) {
            [remaining addObject:t];
        }
    }
    if (remaining.count > 0) {
        // Still held: a finger that's still down carries on from here
        if (steeringTouch == nil || [touches containsObject:steeringTouch]) {
            [self steerWith:[remaining anyObject]];
        }
        return;
    }
    
    // Cancel the long press timer
    [longPressTimer invalidate];
    longPressTimer = nil;

    // Left button up on finger up
    LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);

    // Raise right button too in case we triggered a long press gesture
    LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
    
    // Remember where this ended for touch-down deadzoning
    lastTouchUpTime = ((UITouch*)[touches anyObject]).timestamp;
    lastTouchUpLocation = cursor;
    steeringTouch = nil;
    fingerDown = NO;
    view.exfilDragHeld = NO;
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    // Treat this as a normal touchesEnded event
    [self touchesEnded:touches withEvent:event];
}

@end
