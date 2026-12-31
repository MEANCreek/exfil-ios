//
//  RelativeTouchHandler.m
//  Moonlight
//
//  Created by Cameron Gutman on 11/1/20.
//  Copyright © 2020 Moonlight Game Streaming Project. All rights reserved.
//

#import "RelativeTouchHandler.h"

#include <Limelight.h>
#import "Utils.h"

static const int REFERENCE_WIDTH = 1280;
static const int REFERENCE_HEIGHT = 720;

@implementation RelativeTouchHandler {
    CGPoint touchLocation, originalLocation;
#if !TARGET_OS_TV
    // Exfil: sub-pixel leftovers and finger speed for smooth, accelerated movement
    CGPoint moveRemainder;
    CFTimeInterval lastMoveTime;
    CGFloat smoothedSpeed;
    UIImpactFeedbackGenerator* haptic;
    // Exfil: the finger steering a hold-to-drag. Another finger can take over
    // mid-drag, so the item stays held while you lift and re-place fingers.
    UITouch* dragTouch;
#endif
    BOOL touchMoved;
    BOOL isDragging;
    NSTimer* dragTimer;
    NSUInteger peakTouchCount;
    
#if TARGET_OS_TV
    UIGestureRecognizer* remotePressRecognizer;
    UIGestureRecognizer* remoteLongPressRecognizer;
#endif
    
    StreamView* view;
}

// Exfil: only fingers on the picture count, so a finger on a button or the
// scroll strip doesn't turn a drag into a scroll or keep an item held
- (NSSet<UITouch*>*)fingers:(UIEvent*)event {
#if TARGET_OS_TV
    return [event allTouches];
#else
    return [view exfilFingers:event];
#endif
}

- (void)setDragHeld:(BOOL)held {
#if !TARGET_OS_TV
    view.exfilDragHeld = held;
#endif
}

- (id)initWithView:(StreamView*)view {
    self = [self init];
    self->view = view;
    
#if TARGET_OS_TV
    remotePressRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(remoteButtonPressed:)];
    remotePressRecognizer.allowedPressTypes = @[@(UIPressTypeSelect)];
    
    remoteLongPressRecognizer = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(remoteButtonLongPressed:)];
    remoteLongPressRecognizer.allowedPressTypes = @[@(UIPressTypeSelect)];
    
    [self->view addGestureRecognizer:remotePressRecognizer];
    [self->view addGestureRecognizer:remoteLongPressRecognizer];
#endif
    
    return self;
}

- (BOOL)isConfirmedMove:(CGPoint)currentPoint from:(CGPoint)originalPoint {
    // Movements of greater than 5 pixels are considered confirmed
    return hypotf(originalPoint.x - currentPoint.x, originalPoint.y - currentPoint.y) >= 5;
}

- (void)onDragStart:(NSTimer*)timer {
    if (!touchMoved && !isDragging){
        isDragging = true;
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
#if !TARGET_OS_TV
        // Pinch to zoom would otherwise take the fingers away and drop the item
        [self setDragHeld:YES];
        // A firm tap so you can feel the item being picked up
        [Utils exfilImpact:UIImpactFeedbackStyleMedium];
#endif
    }
}

#if !TARGET_OS_TV
// Exfil: move the pointer the same amount in both directions (Moonlight
// scaled X and Y separately, so on a tall phone screen sideways moves were
// ~2.5x faster), keep fractions of a pixel instead of dropping them, and
// speed up fast swipes while keeping slow moves precise, like a laptop trackpad.
- (void)sendPointerMoveFrom:(CGPoint)from to:(CGPoint)to {
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat dx = to.x - from.x;
    CGFloat dy = to.y - from.y;
    CGFloat distance = hypot(dx, dy);
    CFTimeInterval dt = MAX(now - lastMoveTime, 1.0 / 240.0);
    if (now - lastMoveTime > 0.1) {
        smoothedSpeed = 0; // first movement after a pause
    }
    smoothedSpeed = smoothedSpeed * 0.6 + (distance / dt) * 0.4; // points per second
    lastMoveTime = now;

    // Stream pixels per screen point: the stream matches the screen, so this is its scale
    // (0.55 of the screen scale: the full scale tracked too fast)
    CGFloat base = 0.55 * (view.window.screen.scale > 0 ? view.window.screen.scale : 3.0);
    CGFloat t = MIN(MAX((smoothedSpeed - 120.0) / 1400.0, 0.0), 1.0);
    base *= [Utils exfilPointerSpeed];
    CGFloat gain = [Utils exfilPointerAcceleration]
        ? base * (0.75 + 1.15 * t * t * (3 - 2 * t)) // smoothstep: 0.75x slow to 1.9x fast
        : base * 1.1;

    CGFloat outX = dx * gain + moveRemainder.x;
    CGFloat outY = dy * gain + moveRemainder.y;
    int sendX = (int)outX;
    int sendY = (int)outY;
    moveRemainder = CGPointMake(outX - sendX, outY - sendY);
    if (sendX != 0 || sendY != 0) {
        ExfilSendMouseMoveInView(sendX, sendY);
    }
}
#endif

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    // Exfil: while something is being dragged, a new finger takes over steering
    // instead of starting a right-click or scroll. The button stays held until
    // every finger is off the screen.
    if (isDragging) {
        dragTouch = [touches anyObject];
        touchLocation = [dragTouch locationInView:view];
        touchMoved = true;
        return;
    }
#endif
    touchMoved = false;
    peakTouchCount = [[self fingers:event] count];
    if ([[self fingers:event] count] == 1) {
        UITouch *touch = [[self fingers:event] anyObject];
        originalLocation = touchLocation = [touch locationInView:view];
#if !TARGET_OS_TV
        moveRemainder = CGPointZero;
        dragTouch = touch;
#endif
        if (!isDragging) {
            dragTimer = [NSTimer scheduledTimerWithTimeInterval:0.450
                                                     target:self
                                                   selector:@selector(onDragStart:)
                                                   userInfo:nil
                                                    repeats:NO];
        }
    }
    else if ([[self fingers:event] count] == 2) {
        // Exfil: a second finger makes this a right-click or scroll, so the
        // first finger's hold-to-drag timer mustn't fire a left press
        [dragTimer invalidate];
        dragTimer = nil;
        CGPoint firstLocation = [[[[self fingers:event] allObjects] objectAtIndex:0] locationInView:view];
        CGPoint secondLocation = [[[[self fingers:event] allObjects] objectAtIndex:1] locationInView:view];
        
        originalLocation = touchLocation = CGPointMake((firstLocation.x + secondLocation.x) / 2, (firstLocation.y + secondLocation.y) / 2);
    }
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    if (isDragging) {
        // Only the steering finger moves the pointer; a resting finger is ignored
        if (dragTouch != nil && [touches containsObject:dragTouch]) {
            CGPoint currentLocation = [dragTouch locationInView:view];
            [self sendPointerMoveFrom:touchLocation to:currentLocation];
            touchLocation = currentLocation;
        }
        return;
    }
#endif
    if ([[self fingers:event] count] == 1) {
        UITouch *touch = [[self fingers:event] anyObject];
        CGPoint currentLocation = [touch locationInView:view];
        
        if (touchLocation.x != currentLocation.x ||
            touchLocation.y != currentLocation.y)
        {
#if TARGET_OS_TV
            int deltaX = (currentLocation.x - touchLocation.x) * (REFERENCE_WIDTH / view.bounds.size.width);
            int deltaY = (currentLocation.y - touchLocation.y) * (REFERENCE_HEIGHT / view.bounds.size.height);
            
            if (deltaX != 0 || deltaY != 0) {
                LiSendMouseMoveEvent(deltaX, deltaY);
                touchLocation = currentLocation;
                
                // If we've moved far enough to confirm this wasn't just human/machine error,
                // mark it as such.
                if ([self isConfirmedMove:touchLocation from:originalLocation]) {
                    touchMoved = true;
                }
            }
#else
            [self sendPointerMoveFrom:touchLocation to:currentLocation];
            touchLocation = currentLocation;
            if ([self isConfirmedMove:touchLocation from:originalLocation]) {
                touchMoved = true;
            }
#endif
        }
    } else if ([[self fingers:event] count] == 2) {
        CGPoint firstLocation = [[[[self fingers:event] allObjects] objectAtIndex:0] locationInView:view];
        CGPoint secondLocation = [[[[self fingers:event] allObjects] objectAtIndex:1] locationInView:view];
        
        CGPoint avgLocation = CGPointMake((firstLocation.x + secondLocation.x) / 2, (firstLocation.y + secondLocation.y) / 2);

        // Exfil: Moonlight compared one finger with the point between both
        // fingers, which are always apart, so any wobble cancelled the
        // right-click. Compare the midpoint with where it started, a little
        // more loosely than one finger since two fingers wobble more.
        if (!touchMoved && hypot(avgLocation.x - originalLocation.x, avgLocation.y - originalLocation.y) >= 10) {
            touchMoved = true;
        }
        // Scroll only once it's clearly a scroll, so a right-click doesn't nudge the page
        if (touchMoved && touchLocation.y != avgLocation.y) {
            LiSendHighResScrollEvent((avgLocation.y - touchLocation.y) * 10);
        }
        
        touchLocation = avgLocation;
    }
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    if (isDragging) {
        NSMutableSet *remaining = [NSMutableSet setWithSet:[self fingers:event]];
        [remaining minusSet:touches];
        for (UITouch* t in [remaining allObjects]) {
            if (t.phase == UITouchPhaseEnded || t.phase == UITouchPhaseCancelled) {
                [remaining removeObject:t];
            }
        }
        if (remaining.count > 0) {
            // Still holding: hand steering to a finger that's still down
            if (dragTouch == nil || [touches containsObject:dragTouch]) {
                dragTouch = [remaining anyObject];
                touchLocation = [dragTouch locationInView:view];
            }
            return;
        }
        dragTouch = nil;
    }
#endif
    [dragTimer invalidate];
    dragTimer = nil;
    if (isDragging) {
        isDragging = false;
        [self setDragHeld:NO];
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    } else if (!touchMoved) {
#if !TARGET_OS_TV
        view.exfilClickEnds = CACurrentMediaTime() + 0.13;   // the 100 ms click below, and a little
#endif
        if (peakTouchCount == 2) {
#if !TARGET_OS_TV
            [Utils exfilImpact:UIImpactFeedbackStyleLight];
#endif
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                Log(LOG_D, @"Sending right mouse button press");
                
                LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_RIGHT);
                
                // Wait 100 ms to simulate a real button press
                usleep(100 * 1000);
                
                LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
            });
        } else if (peakTouchCount == 1) {
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                if (!self->isDragging){
                    Log(LOG_D, @"Sending left mouse button press");
                    
                    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
                    
                    // Wait 100 ms to simulate a real button press
                    usleep(100 * 1000);
                }
                self->isDragging = false;
                LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
            });
        }
    }
    
    // We we're moving from 2+ touches to 1. Synchronize the current position
    // of the active finger so we don't jump unexpectedly on the next touchesMoved
    // callback when finger 1 switches on us.
    if ([[self fingers:event] count] - [touches count] == 1) {
        NSMutableSet *activeSet = [[NSMutableSet alloc] initWithCapacity:[[self fingers:event] count]];
        [activeSet unionSet:[self fingers:event]];
        [activeSet minusSet:touches];
        touchLocation = [[activeSet anyObject] locationInView:view];
        
        // Mark this touch as moved so we don't send a left mouse click if the user
        // right clicks without moving their other finger.
        touchMoved = true;
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    [dragTimer invalidate];
    dragTimer = nil;
    if (isDragging) {
        isDragging = false;
        [self setDragHeld:NO];
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    }
#if !TARGET_OS_TV
    dragTouch = nil;
#endif
    peakTouchCount = 0;
}

#if TARGET_OS_TV
- (void)remoteButtonPressed:(id)sender {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        Log(LOG_D, @"Sending left mouse button press");
        
        // Mark this as touchMoved to avoid a duplicate press on touch up
        self->touchMoved = true;
        
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
        
        // Wait 100 ms to simulate a real button press
        usleep(100 * 1000);
            
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    });
}
- (void)remoteButtonLongPressed:(id)sender {
    Log(LOG_D, @"Holding left mouse button");
    
    isDragging = true;
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
}
#endif

@end
