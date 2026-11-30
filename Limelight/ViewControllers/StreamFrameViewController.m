//
//  StreamFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "StreamFrameViewController.h"
#import "MainFrameViewController.h"
#import "VideoDecoderRenderer.h"
#import "StreamManager.h"
#import "ControllerSupport.h"
#import "DataManager.h"
#import "Utils.h"

#if !TARGET_OS_TV
#include <Limelight.h>
// On-screen combat controls for the unfolded, landscape screen: a floating
// WASD joystick on the left (push fully forward to sprint), a look area on
// the right, FIRE and ADS (held mouse buttons) plus jump, crouch, reload
// and interact. Every held key and button is released when it goes away.
@interface ExfilCombatOverlay : UIView
@property (nonatomic, copy) void (^onInventory)(void);   // TAB tapped
- (void) releaseAll;
- (CGRect) tabButtonFrame;                                // in the overlay's coordinates
@end

@interface ExfilScrollStrip : UIView
@property (nonatomic, copy) void (^onInteraction)(void);
@property (nonatomic, readonly) BOOL isTracking;
@end
#endif


#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <Limelight.h>

#if TARGET_OS_TV
#import <AVFoundation/AVDisplayCriteria.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>
#endif

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end

#if !TARGET_OS_TV
#pragma mark - Exfil glass and scroll strip

static UIImageSymbolConfiguration* ExfilSymbolConfig(CGFloat size) {
    return [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightSemibold];
}

// Liquid Glass where available, frosted blur otherwise, tinted olive
static UIVisualEffectView* ExfilGlassView(CGFloat cornerRadius) {
    UIVisualEffect* effect;
    if (@available(iOS 26.0, *)) {
        UIGlassEffect* glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        glass.tintColor = [UIColor colorWithRed:0.10 green:0.11 blue:0.08 alpha:0.55];
        glass.interactive = YES;
        effect = glass;
    } else {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark];
    }
    UIVisualEffectView* view = [[UIVisualEffectView alloc] initWithEffect:effect];
    view.layer.cornerRadius = cornerRadius;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.layer.borderWidth = 0.5;
    view.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.35].CGColor;
    view.clipsToBounds = YES;
    view.translatesAutoresizingMaskIntoConstraints = NO;
    return view;
}

static const double kExfilScrollSpeeds[] = { 0.5, 1.0, 2.0, 3.0 };
static NSString* const kExfilScrollSpeedNames[] = { @"½×", @"1×", @"2×", @"3×" };

// A joystick-style scroll strip: drag the thumb up or down and the PC
// scrolls continuously, faster the further you push it; let go and it
// springs back. Tap the speed badge to cycle ½× / 1× / 2× / 3×.

#pragma mark - Exfil combat overlay

static const short kVK_W = 0x57, kVK_A = 0x41, kVK_S = 0x53, kVK_D = 0x44;
static const short kVK_SHIFT = 0xA0, kVK_SPACE = 0x20, kVK_C = 0x43, kVK_R = 0x52, kVK_F = 0x46;

typedef NS_ENUM(NSInteger, ExfilCombatRole) {
    ExfilRoleNone, ExfilRoleStick, ExfilRoleLook, ExfilRoleFire, ExfilRoleFireLeft, ExfilRoleAds,
    ExfilRoleJump, ExfilRoleCrouch, ExfilRoleReload, ExfilRoleInteract, ExfilRoleTab,
};

@implementation ExfilCombatOverlay {
    UIView* _stickBase;
    UIView* _stickKnob;
    NSDictionary<NSNumber*, UIView*>* _buttons;   // role -> button view
    NSMapTable<UITouch*, NSNumber*>* _roles;       // live touch -> role
    NSMapTable<UITouch*, NSValue*>* _lastPoint;    // for look deltas
    CGPoint _stickCenter;
    NSMutableSet<NSNumber*>* _keysDown;
    BOOL _sprinting;
    CGPoint _lookRemainder;
    NSInteger _fireCount;                          // fingers holding either FIRE button
    BOOL _adsLatched;                              // ADS locked on by a quick tap
    NSMapTable<UITouch*, NSNumber*>* _startTime;
    NSMapTable<UITouch*, NSValue*>* _startPoint;
    UIImageView* _adsLock;
}

static const CGFloat kStickRadius = 72;

- (instancetype) initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.multipleTouchEnabled = YES;
    self.backgroundColor = [UIColor clearColor];
    _roles = [NSMapTable strongToStrongObjectsMapTable];
    _lastPoint = [NSMapTable strongToStrongObjectsMapTable];
    _keysDown = [NSMutableSet set];
    _startTime = [NSMapTable strongToStrongObjectsMapTable];
    _startPoint = [NSMapTable strongToStrongObjectsMapTable];

    _stickBase = ExfilGlassView(kStickRadius);
    _stickBase.translatesAutoresizingMaskIntoConstraints = YES;
    _stickBase.userInteractionEnabled = NO;
    _stickBase.bounds = CGRectMake(0, 0, kStickRadius * 2, kStickRadius * 2);
    [self addSubview:_stickBase];
    _stickKnob = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 62, 62)];
    _stickKnob.backgroundColor = [Utils exfilKhaki];
    _stickKnob.layer.cornerRadius = 31;
    _stickKnob.userInteractionEnabled = NO;
    [self addSubview:_stickKnob];

    _buttons = @{
        @(ExfilRoleFire):     [self buttonWithTitle:@"FIRE" symbol:nil radius:52],
        @(ExfilRoleFireLeft): [self buttonWithTitle:@"FIRE" symbol:nil radius:38],
        @(ExfilRoleAds):      [self buttonWithTitle:@"ADS" symbol:nil radius:38],
        @(ExfilRoleJump):     [self buttonWithTitle:nil symbol:@"chevron.up.2" radius:30],
        @(ExfilRoleCrouch):   [self buttonWithTitle:nil symbol:@"chevron.down.2" radius:30],
        @(ExfilRoleReload):   [self buttonWithTitle:nil symbol:@"arrow.triangle.2.circlepath" radius:30],
        @(ExfilRoleInteract): [self buttonWithTitle:nil symbol:@"hand.raised.fill" radius:28],
        @(ExfilRoleTab):      [self buttonWithTitle:@"TAB" symbol:nil radius:28],
    };
    for (UIView* b in _buttons.allValues) {
        [self addSubview:b];
    }
    // Lock badge shown while ADS is locked on
    UIView* ads = _buttons[@(ExfilRoleAds)];
    _adsLock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill" withConfiguration:ExfilSymbolConfig(11)]];
    _adsLock.tintColor = [UIColor colorWithRed:0.08 green:0.08 blue:0.06 alpha:1];
    _adsLock.backgroundColor = [Utils exfilFlare];
    _adsLock.contentMode = UIViewContentModeCenter;
    _adsLock.frame = CGRectMake(0, 0, 22, 22);
    _adsLock.layer.cornerRadius = 11;
    _adsLock.clipsToBounds = YES;
    _adsLock.hidden = YES;
    [self addSubview:_adsLock];
    (void)ads;
    return self;
}

- (UIView*) buttonWithTitle:(NSString*)title symbol:(NSString*)symbol radius:(CGFloat)r {
    UIVisualEffectView* b = ExfilGlassView(r);
    b.translatesAutoresizingMaskIntoConstraints = YES;
    b.userInteractionEnabled = NO;
    b.bounds = CGRectMake(0, 0, r * 2, r * 2);
    UIView* fill = [[UIView alloc] initWithFrame:b.bounds];
    fill.backgroundColor = [Utils exfilKhaki];
    fill.alpha = 0;
    fill.tag = 1;
    [b.contentView addSubview:fill];
    if (title != nil) {
        UILabel* label = [[UILabel alloc] initWithFrame:b.bounds];
        label.text = title;
        label.font = [Utils exfilFontOfSize:r > 45 ? 24 : 19];
        label.textColor = [Utils exfilBone];
        label.textAlignment = NSTextAlignmentCenter;
        label.tag = 2;
        [b.contentView addSubview:label];
    } else {
        UIImageView* icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:ExfilSymbolConfig(17)]];
        icon.tintColor = [Utils exfilBone];
        icon.contentMode = UIViewContentModeCenter;
        icon.frame = b.bounds;
        icon.tag = 2;
        [b.contentView addSubview:icon];
    }
    return b;
}

- (void) layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    UIEdgeInsets safe = self.safeAreaInsets;
    CGFloat right = W - MAX(safe.right, 12), bottom = H - MAX(safe.bottom, 12);
    _buttons[@(ExfilRoleFire)].center     = CGPointMake(right - 90,  bottom - 150);
    _buttons[@(ExfilRoleAds)].center      = CGPointMake(right - 210, bottom - 90);
    _buttons[@(ExfilRoleJump)].center     = CGPointMake(right - 40,  bottom - 270);
    _buttons[@(ExfilRoleCrouch)].center   = CGPointMake(right - 40,  bottom - 40);
    _buttons[@(ExfilRoleReload)].center   = CGPointMake(right - 210, bottom - 220);
    _buttons[@(ExfilRoleInteract)].center = CGPointMake(right - 130, bottom - 290);
    _buttons[@(ExfilRoleTab)].center      = CGPointMake(right - 40,  bottom - 370);
    // Left FIRE sits above the joystick so the right thumb is free to look
    _buttons[@(ExfilRoleFireLeft)].center = CGPointMake(MAX(safe.left, 12) + 70, bottom - 330);
    UIView* ads = _buttons[@(ExfilRoleAds)];
    _adsLock.center = CGPointMake(ads.center.x + 28, ads.center.y - 28);
    if (![_roles.objectEnumerator.allObjects containsObject:@(ExfilRoleStick)]) {
        [self restStick];
    }
}

// Where the joystick waits when nobody is touching it
- (void) restStick {
    UIEdgeInsets safe = self.safeAreaInsets;
    _stickCenter = CGPointMake(MAX(safe.left, 12) + 150, self.bounds.size.height - MAX(safe.bottom, 12) - 150);
    _stickBase.center = _stickCenter;
    _stickKnob.center = _stickCenter;
    _stickBase.alpha = 0.55;
    _stickKnob.alpha = 0.55;
}

- (ExfilCombatRole) roleForPoint:(CGPoint)p {
    ExfilCombatRole best = ExfilRoleNone;
    CGFloat bestDistance = CGFLOAT_MAX;
    for (NSNumber* role in _buttons) {
        UIView* b = _buttons[role];
        CGFloat d = hypot(p.x - b.center.x, p.y - b.center.y);
        if (d <= b.bounds.size.width / 2 + 10 && d < bestDistance) {
            best = role.integerValue;
            bestDistance = d;
        }
    }
    if (best != ExfilRoleNone) return best;
    // Left 42% moves, the rest looks around
    return (p.x < self.bounds.size.width * 0.42) ? ExfilRoleStick : ExfilRoleLook;
}

#pragma mark Input

- (void) key:(short)vk down:(BOOL)down {
    NSNumber* k = @(vk);
    if (down == [_keysDown containsObject:k]) return;
    LiSendKeyboardEvent(vk, down ? KEY_ACTION_DOWN : KEY_ACTION_UP, 0);
    if (down) [_keysDown addObject:k]; else [_keysDown removeObject:k];
}

- (void) tapKey:(short)vk {
    LiSendKeyboardEvent(vk, KEY_ACTION_DOWN, 0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        LiSendKeyboardEvent(vk, KEY_ACTION_UP, 0);
    });
}

- (void) setButton:(ExfilCombatRole)role pressed:(BOOL)pressed {
    UIView* b = _buttons[@(role)];
    UIView* fill = [b viewWithTag:1];
    UIView* ink = [b viewWithTag:2];
    UIColor* color = pressed ? [UIColor colorWithRed:0.08 green:0.08 blue:0.06 alpha:1] : [Utils exfilBone];
    [UIView animateWithDuration:0.08 animations:^{
        fill.alpha = pressed ? 1 : 0;
        b.transform = pressed ? CGAffineTransformMakeScale(0.93, 0.93) : CGAffineTransformIdentity;
    }];
    if ([ink isKindOfClass:[UILabel class]]) ((UILabel*)ink).textColor = color; else ink.tintColor = color;
}

- (void) fireDown {
    if (_fireCount++ == 0) {
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
    }
}

- (void) fireUp {
    if (_fireCount > 0 && --_fireCount == 0) {
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    }
}

- (void) setAdsLatched:(BOOL)latched {
    _adsLatched = latched;
    _adsLock.hidden = !latched;
    [self setButton:ExfilRoleAds pressed:latched];
    if (latched) {
        _adsLock.transform = CGAffineTransformMakeScale(0.3, 0.3);
        [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0.8 options:0 animations:^{
            self->_adsLock.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
}

- (void) updateStickWithPoint:(CGPoint)p {
    CGFloat dx = p.x - _stickCenter.x, dy = p.y - _stickCenter.y;
    CGFloat dist = hypot(dx, dy);
    CGFloat clamped = MIN(dist, kStickRadius);
    CGFloat ux = dist > 0 ? dx / dist : 0, uy = dist > 0 ? dy / dist : 0;
    _stickKnob.center = CGPointMake(_stickCenter.x + ux * clamped, _stickCenter.y + uy * clamped);

    BOOL active = clamped > kStickRadius * 0.22;
    [self key:kVK_W down:active && uy < -0.38];
    [self key:kVK_S down:active && uy > 0.38];
    [self key:kVK_A down:active && ux < -0.38];
    [self key:kVK_D down:active && ux > 0.38];

    // Push the stick fully forward to sprint
    BOOL sprint = dist > kStickRadius * 1.05 && uy < -0.85;
    if (sprint != _sprinting) {
        _sprinting = sprint;
        [self key:kVK_SHIFT down:sprint];
        [Utils exfilImpact:UIImpactFeedbackStyleMedium];
        _stickBase.layer.borderColor = (sprint ? [Utils exfilFlare] : [[Utils exfilKhaki] colorWithAlphaComponent:0.35]).CGColor;
        _stickBase.layer.borderWidth = sprint ? 2 : 0.5;
    }
}

- (void) releaseStick {
    for (NSNumber* k in @[@(kVK_W), @(kVK_A), @(kVK_S), @(kVK_D), @(kVK_SHIFT)]) {
        [self key:k.shortValue down:NO];
    }
    _sprinting = NO;
    _stickBase.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.35].CGColor;
    _stickBase.layer.borderWidth = 0.5;
    [UIView animateWithDuration:0.2 animations:^{ [self restStick]; }];
}

- (void) look:(UITouch*)touch {
    CGPoint now = [touch locationInView:self];
    CGPoint last = [[_lastPoint objectForKey:touch] CGPointValue];
    [_lastPoint setObject:[NSValue valueWithCGPoint:now] forKey:touch];
    CGFloat gain = 2.2 * [Utils exfilLookSensitivity];
    CGFloat x = (now.x - last.x) * gain + _lookRemainder.x;
    CGFloat y = (now.y - last.y) * gain + _lookRemainder.y;
    short sx = (short)x, sy = (short)y;
    _lookRemainder = CGPointMake(x - sx, y - sy);
    if (sx != 0 || sy != 0) {
        LiSendMouseMoveEvent(sx, sy);
    }
}

- (void) touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    for (UITouch* t in touches) {
        CGPoint p = [t locationInView:self];
        ExfilCombatRole role = [self roleForPoint:p];
        // One finger per control (a second finger in the stick area looks instead)
        if (role == ExfilRoleStick && [_roles.objectEnumerator.allObjects containsObject:@(ExfilRoleStick)]) {
            role = ExfilRoleLook;
        }
        [_roles setObject:@(role) forKey:t];
        [_lastPoint setObject:[NSValue valueWithCGPoint:p] forKey:t];
        [_startPoint setObject:[NSValue valueWithCGPoint:p] forKey:t];
        [_startTime setObject:@(CACurrentMediaTime()) forKey:t];
        switch (role) {
            case ExfilRoleStick:
                _stickCenter = p;  // the stick appears under your thumb
                _stickBase.center = p;
                _stickKnob.center = p;
                _stickBase.alpha = 1;
                _stickKnob.alpha = 1;
                break;
            case ExfilRoleFire:
            case ExfilRoleFireLeft:
                [self fireDown];
                [Utils exfilImpact:UIImpactFeedbackStyleMedium];
                [self setButton:role pressed:YES];
                break;
            case ExfilRoleAds:
                if (_adsLatched) {
                    // Tap again to unlock
                    [self setAdsLatched:NO];
                    LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
                    [Utils exfilImpact:UIImpactFeedbackStyleLight];
                    [_roles setObject:@(ExfilRoleLook) forKey:t]; // the rest of this touch just looks
                } else {
                    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_RIGHT);
                    [Utils exfilImpact:UIImpactFeedbackStyleLight];
                    [self setButton:role pressed:YES];
                }
                break;
            case ExfilRoleCrouch:
                [self key:kVK_C down:YES];
                [Utils exfilImpact:UIImpactFeedbackStyleLight];
                [self setButton:role pressed:YES];
                break;
            case ExfilRoleTab:
                [Utils exfilImpact:UIImpactFeedbackStyleMedium];
                [self setButton:role pressed:YES];
                break;
            case ExfilRoleJump:
            case ExfilRoleReload:
            case ExfilRoleInteract:
                [self tapKey:role == ExfilRoleJump ? kVK_SPACE : role == ExfilRoleReload ? kVK_R : kVK_F];
                [Utils exfilImpact:UIImpactFeedbackStyleLight];
                [self setButton:role pressed:YES];
                break;
            default:
                break;
        }
    }
}

- (void) touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    for (UITouch* t in touches) {
        ExfilCombatRole role = [[_roles objectForKey:t] integerValue];
        if (role == ExfilRoleStick) {
            [self updateStickWithPoint:[t locationInView:self]];
        } else if (role == ExfilRoleLook || role == ExfilRoleFire || role == ExfilRoleAds) {
            // Drag FIRE or ADS to aim while shooting or aiming down sights
            [self look:t];
        }
    }
}

- (void) endTouches:(NSSet<UITouch*>*)touches {
    for (UITouch* t in touches) {
        ExfilCombatRole role = [[_roles objectForKey:t] integerValue];
        CFTimeInterval held = CACurrentMediaTime() - [[_startTime objectForKey:t] doubleValue];
        CGPoint start = [[_startPoint objectForKey:t] CGPointValue];
        CGPoint end = [t locationInView:self];
        BOOL quickTap = held < 0.3 && hypot(end.x - start.x, end.y - start.y) < 12;
        [_roles removeObjectForKey:t];
        [_lastPoint removeObjectForKey:t];
        [_startTime removeObjectForKey:t];
        [_startPoint removeObjectForKey:t];
        switch (role) {
            case ExfilRoleStick:
                [self releaseStick];
                break;
            case ExfilRoleFire:
            case ExfilRoleFireLeft:
                [self fireUp];
                [self setButton:role pressed:NO];
                break;
            case ExfilRoleAds:
                if (quickTap && t.phase != UITouchPhaseCancelled) {
                    // A quick tap locks ADS on: keep holding the right button
                    [self setAdsLatched:YES];
                    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
                } else {
                    // Press and hold: release when the finger lifts
                    LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
                    [self setButton:role pressed:NO];
                }
                break;
            case ExfilRoleCrouch:
                [self key:kVK_C down:NO];
                [self setButton:role pressed:NO];
                break;
            case ExfilRoleJump:
            case ExfilRoleReload:
            case ExfilRoleInteract:
                [self setButton:role pressed:NO];
                break;
            case ExfilRoleTab:
                [self setButton:role pressed:NO];
                if (t.phase != UITouchPhaseCancelled && self.onInventory) {
                    dispatch_async(dispatch_get_main_queue(), self.onInventory);
                }
                break;
            default:
                break;
        }
    }
}

- (void) touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { [self endTouches:touches]; }
- (void) touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { [self endTouches:touches]; }

- (CGRect) tabButtonFrame {
    [self layoutIfNeeded];
    UIView* tab = _buttons[@(ExfilRoleTab)];
    return CGRectMake(tab.center.x - tab.bounds.size.width / 2, tab.center.y - tab.bounds.size.height / 2,
                      tab.bounds.size.width, tab.bounds.size.height);
}

- (void) releaseAll {
    NSMutableSet<UITouch*>* all = [NSMutableSet set];
    for (UITouch* t in _roles.keyEnumerator) [all addObject:t];
    [self endTouches:all];
    if (_adsLatched) {
        [self setAdsLatched:NO];
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
    }
    if (_fireCount > 0) {
        _fireCount = 0;
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    }
    for (NSNumber* k in [_keysDown copy]) {
        [self key:k.shortValue down:NO];
    }
}

@end

@implementation ExfilScrollStrip {
    UIVisualEffectView* _glass;
    UIButton* _speedButton;
    UIView* _track;
    UIView* _thumb;
    CGFloat _offset;       // thumb offset from the middle, in points
    double _notches;       // scroll notches waiting to be sent
    CADisplayLink* _link;
    NSInteger _speedIndex;
    UISelectionFeedbackGenerator* _tick;
}

- (instancetype) init {
    self = [super initWithFrame:CGRectZero];
    _glass = ExfilGlassView(24);
    [self addSubview:_glass];

    _speedIndex = [Utils exfilScrollSpeedIndex];

    _speedButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _speedButton.titleLabel.font = [Utils exfilFontOfSize:17];
    [_speedButton setTitleColor:[Utils exfilKhaki] forState:UIControlStateNormal];
    _speedButton.accessibilityLabel = @"Scroll speed";
    [_speedButton addTarget:self action:@selector(cycleSpeed) forControlEvents:UIControlEventTouchUpInside];
    [_glass.contentView addSubview:_speedButton];

    _track = [[UIView alloc] init];
    _track.backgroundColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.12];
    _track.layer.cornerRadius = 3;
    _track.userInteractionEnabled = NO;
    [_glass.contentView addSubview:_track];

    _thumb = [[UIView alloc] init];
    _thumb.backgroundColor = [Utils exfilKhaki];
    _thumb.layer.cornerRadius = 14;
    _thumb.layer.cornerCurve = kCACornerCurveContinuous;
    _thumb.userInteractionEnabled = NO;
    UIImageView* grip = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.up.chevron.down" withConfiguration:ExfilSymbolConfig(13)]];
    grip.tintColor = [UIColor colorWithRed:0.08 green:0.08 blue:0.06 alpha:0.9];
    grip.tag = 1;
    [_thumb addSubview:grip];
    [_glass.contentView addSubview:_thumb];

    UIPanGestureRecognizer* pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panned:)];
    [self addGestureRecognizer:pan];
    UITapGestureRecognizer* tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)];
    [self addGestureRecognizer:tap];

    _tick = [[UISelectionFeedbackGenerator alloc] init];
    self.accessibilityLabel = @"Scroll";
    [self updateSpeedTitle];
    return self;
}

- (BOOL) isTracking {
    return _link != nil;
}

- (void) layoutSubviews {
    [super layoutSubviews];
    _glass.frame = self.bounds;
    CGFloat w = self.bounds.size.width;
    _speedButton.frame = CGRectMake(0, 4, w, 34);
    _track.frame = CGRectMake(w / 2 - 3, 44, 6, self.bounds.size.height - 56);
    [self placeThumb];
}

- (CGFloat) maxOffset {
    return MAX(0, _track.bounds.size.height / 2 - 26);
}

- (void) placeThumb {
    CGFloat w = self.bounds.size.width;
    _thumb.bounds = CGRectMake(0, 0, w - 12, 48);
    _thumb.center = CGPointMake(w / 2, CGRectGetMidY(_track.frame) + _offset);
    UIView* grip = [_thumb viewWithTag:1];
    grip.center = CGPointMake(_thumb.bounds.size.width / 2, _thumb.bounds.size.height / 2);
}

- (void) updateSpeedTitle {
    [_speedButton setTitle:kExfilScrollSpeedNames[_speedIndex] forState:UIControlStateNormal];
}

- (void) cycleSpeed {
    _speedIndex = (_speedIndex + 1) % 4;
    [Utils setExfilScrollSpeedIndex:_speedIndex];
    [self updateSpeedTitle];
    [Utils exfilSelectionTick];
    if (self.onInteraction) self.onInteraction();
}

// Tap above or below the thumb to scroll one notch that way
- (void) tapped:(UITapGestureRecognizer*)tap {
    CGPoint p = [tap locationInView:self];
    if (CGRectContainsPoint(_speedButton.frame, p)) {
        return;
    }
    if (self.onInteraction) self.onInteraction();
    [self sendNotches:(p.y < CGRectGetMidY(_track.frame)) ? 1 : -1];
}

- (void) panned:(UIPanGestureRecognizer*)pan {
    if (self.onInteraction) self.onInteraction();
    switch (pan.state) {
        case UIGestureRecognizerStateBegan: {
            [_tick prepare];
            [_link invalidate];
            _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(step:)];
            [_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
            [UIView animateWithDuration:0.15 animations:^{ self->_thumb.transform = CGAffineTransformMakeScale(1.06, 1.06); }];
            break;
        }
        case UIGestureRecognizerStateChanged: {
            CGFloat max = [self maxOffset];
            _offset = MIN(MAX([pan translationInView:self].y, -max), max);
            [self placeThumb];
            break;
        }
        default: {
            [_link invalidate];
            _link = nil;
            _offset = 0;
            _notches = 0;
            [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.6 initialSpringVelocity:0.8 options:0 animations:^{
                self->_thumb.transform = CGAffineTransformIdentity;
                [self placeThumb];
            } completion:nil];
            break;
        }
    }
}

- (void) step:(CADisplayLink*)link {
    CGFloat max = [self maxOffset];
    if (max <= 0) return;
    double norm = _offset / max;                 // -1 (up) ... 1 (down)
    double mag = fabs(norm);
    if (mag < 0.08) return;                       // dead zone in the middle
    mag = (mag - 0.08) / 0.92;
    double perSecond = 14.0 * pow(mag, 1.6) * kExfilScrollSpeeds[_speedIndex]; // notches per second
    double dt = link.targetTimestamp - link.timestamp;
    _notches += perSecond * (dt > 0 ? dt : 1.0 / 60.0);
    while (_notches >= 1) {
        _notches -= 1;
        [self sendNotches:(norm < 0) ? 1 : -1];
    }
}

// Whole wheel notches (120 each), which every Windows game understands. Positive scrolls up.
- (void) sendNotches:(int)notches {
    LiSendHighResScrollEvent((short)(notches * 120));
    [Utils exfilSelectionTick];
}

@end
#endif

@implementation StreamFrameViewController {
    ControllerSupport *_controllerSupport;
    StreamManager *_streamMan;
    TemporarySettings *_settings;
    NSTimer *_inactivityTimer;
    NSTimer *_statsUpdateTimer;
    UITapGestureRecognizer *_menuTapGestureRecognizer;
    UITapGestureRecognizer *_menuDoubleTapGestureRecognizer;
    UITapGestureRecognizer *_playPauseTapGestureRecognizer;
    UITextView *_overlayView;
    UILabel *_stageLabel;
    UILabel *_tipLabel;
    UIActivityIndicatorView *_spinner;
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    CGSize _keyboardSize;

    // Exfil: restarting the stream to follow a screen size change
    BOOL _restarting;
#if !TARGET_OS_TV
    // Exfil controls: a dock (keyboard, pointer mode, hide, disconnect),
    // a scroll strip on the right edge, and a grabber to bring them back
    UIView *_exfilDock;
    UIView *_exfilModeHighlight;
    UIButton *_exfilTouchButton;
    UIButton *_exfilTrackpadButton;
    ExfilScrollStrip *_exfilScrollStrip;
    UIView *_exfilGrabber;
    UILabel *_exfilToast;
    NSTimer *_exfilFadeTimer;
    BOOL _exfilHidden;
    UIButton *_exfilMonitorButton;
    UIVisualEffectView *_exfilHud;
    UILabel *_exfilHudLabel;
    NSTimer *_exfilHudTimer;
    BOOL _exfilKeyboardUp;
    ExfilCombatOverlay *_exfilCombat;
    UIButton *_exfilCombatButton;
    BOOL _exfilInventory;          // combat controls set aside while the inventory is open
    UIView *_exfilBackToCombat;     // the TAB button kept on screen while the inventory is open
    NSLayoutConstraint *_exfilStripCenterY;
#endif
    NSTimer *_resizeTimer;

#if !TARGET_OS_TV
    UIScreenEdgePanGestureRecognizer *_exitSwipeRecognizer;
#endif
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
}

#if TARGET_OS_TV
- (void)controllerPauseButtonPressed:(id)sender { }
- (void)controllerPauseButtonDoublePressed:(id)sender {
    Log(LOG_I, @"Menu double-pressed -- backing out of stream");
    [self returnToMainFrame];
}
- (void)controllerPlayPauseButtonPressed:(id)sender {
    Log(LOG_I, @"Play/Pause button pressed -- backing out of stream");
    [self returnToMainFrame];
}
#endif


- (void)viewDidLoad
{






    [super viewDidLoad];
    
    [self.navigationController setNavigationBarHidden:YES animated:YES];
    
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    
    _settings = [[[DataManager alloc] init] getSettings];
    
    _stageLabel = [[UILabel alloc] init];
    [_stageLabel setUserInteractionEnabled:NO];
    [_stageLabel setText:[NSString stringWithFormat:@"Starting %@...", self.streamConfig.appName]];
    [_stageLabel sizeToFit];
    _stageLabel.textAlignment = NSTextAlignmentCenter;
    _stageLabel.textColor = [UIColor whiteColor];
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    
    _spinner = [[UIActivityIndicatorView alloc] init];
    [_spinner setUserInteractionEnabled:NO];
#if TARGET_OS_TV
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhiteLarge];
#else
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhite];
#endif
    [_spinner sizeToFit];
    [_spinner startAnimating];
    _spinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    _streamView = [[StreamView alloc] initWithFrame:self.view.frame];
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];
    
#if TARGET_OS_TV
    if (!_menuTapGestureRecognizer || !_menuDoubleTapGestureRecognizer || !_playPauseTapGestureRecognizer) {
        _menuTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonPressed:)];
        _menuTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];

        _playPauseTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPlayPauseButtonPressed:)];
        _playPauseTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        
        _menuDoubleTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonDoublePressed:)];
        _menuDoubleTapGestureRecognizer.numberOfTapsRequired = 2;
        [_menuTapGestureRecognizer requireGestureRecognizerToFail:_menuDoubleTapGestureRecognizer];
        _menuDoubleTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    }
    
    [self.view addGestureRecognizer:_menuTapGestureRecognizer];
    [self.view addGestureRecognizer:_menuDoubleTapGestureRecognizer];
    [self.view addGestureRecognizer:_playPauseTapGestureRecognizer];

#else
    _exitSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped)];
    _exitSwipeRecognizer.edges = UIRectEdgeLeft;
    _exitSwipeRecognizer.delaysTouchesBegan = NO;
    _exitSwipeRecognizer.delaysTouchesEnded = NO;
    
    [self.view addGestureRecognizer:_exitSwipeRecognizer];
#endif
    
    _tipLabel = [[UILabel alloc] init];
    [_tipLabel setUserInteractionEnabled:NO];
    
#if TARGET_OS_TV
    [_tipLabel setText:@"Tip: Tap the Play/Pause button on the Apple TV Remote to disconnect from your PC"];
#else
    [_tipLabel setText:@"Tip: Swipe from the left edge to disconnect from your PC"];
#endif
    
    [_tipLabel sizeToFit];
    _tipLabel.textColor = [UIColor whiteColor];
    _tipLabel.textAlignment = NSTextAlignmentCenter;
    _tipLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height * 0.9);
    
    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidBecomeActive:)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidEnterBackground:)
                                                 name: UIApplicationDidEnterBackgroundNotification
                                               object: nil];

#if 0
    // FIXME: This doesn't work reliably on iPad for some reason. Showing and hiding the keyboard
    // several times in a row will not correctly restore the state of the UIScrollView.
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillShow:)
                                                 name: UIKeyboardWillShowNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillHide:)
                                                 name: UIKeyboardWillHideNotification
                                               object: nil];
#endif
    
    // Only enable scroll and zoom in absolute touch mode
    if (_settings.absoluteTouchMode) {
        _scrollView = [[UIScrollView alloc] initWithFrame:self.view.frame];
#if !TARGET_OS_TV
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:2];
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        [_scrollView setMaximumZoomScale:10.0f];
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
#if !TARGET_OS_TV
    [self addExfilControls];
#endif
    [self.view addSubview:_tipLabel];
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
        [_controllerSupport cleanup];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_streamMan stopStream];
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        [_resizeTimer invalidate];
        _resizeTimer = nil;
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

#if 0
- (void)keyboardWillShow:(NSNotification *)notification {
    _keyboardSize = [[[notification userInfo] objectForKey:UIKeyboardFrameBeginUserInfoKey] CGRectValue].size;

    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height -= self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}

-(void)keyboardWillHide:(NSNotification *)notification {
    // NOTE: UIKeyboardFrameEndUserInfoKey returns a different keyboard size
    // than UIKeyboardFrameBeginUserInfoKey, so it's unsuitable for use here
    // to undo the changes made by keyboardWillShow.
    
    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height += self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}
#endif

- (void)updateStatsOverlay {
    NSString* overlayText = [self->_streamMan getStatsOverlayText];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateOverlayText:overlayText];
    });
}

- (void)updateOverlayText:(NSString*)text {
    if (_overlayView == nil) {
        _overlayView = [[UITextView alloc] init];
#if !TARGET_OS_TV
        [_overlayView setEditable:NO];
#endif
        [_overlayView setUserInteractionEnabled:NO];
        [_overlayView setSelectable:NO];
        [_overlayView setScrollEnabled:NO];
        
        // HACK: If not using stats overlay, center the text
        if (_statsUpdateTimer == nil) {
            [_overlayView setTextAlignment:NSTextAlignmentCenter];
        }
        
        [_overlayView setTextColor:[UIColor lightGrayColor]];
        [_overlayView setBackgroundColor:[UIColor blackColor]];
#if TARGET_OS_TV
        [_overlayView setFont:[UIFont systemFontOfSize:24]];
#else
        [_overlayView setFont:[UIFont systemFontOfSize:12]];
#endif
        [_overlayView setAlpha:0.5];
        [self.view addSubview:_overlayView];
    }
    
    if (text != nil) {
        // We set our bounds to the maximum width in order to work around a bug where
        // sizeToFit interacts badly with the UITextView's line breaks, causing the
        // width to get smaller and smaller each time as more line breaks are inserted.
        [_overlayView setBounds:CGRectMake(self.view.frame.origin.x,
                                           _overlayView.frame.origin.y,
                                           self.view.frame.size.width,
                                           _overlayView.frame.size.height)];
        [_overlayView setText:text];
        [_overlayView sizeToFit];
        [_overlayView setCenter:CGPointMake(self.view.frame.size.width / 2, _overlayView.frame.size.height / 2)];
        [_overlayView setHidden:NO];
    }
    else {
        [_overlayView setHidden:YES];
    }
}

- (void) returnToMainFrame {
#if !TARGET_OS_TV
    [_exfilCombat releaseAll];
    [_exfilFadeTimer invalidate];
    _exfilFadeTimer = nil;
    [_exfilHudTimer invalidate];
    _exfilHudTimer = nil;
#endif
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    [self.navigationController popToRootViewControllerAnimated:YES];
}

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
#if !TARGET_OS_TV
    // Never leave a key or mouse button held while the app isn't in front
    [_exfilCombat releaseAll];
#endif
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
    }
    
#if !TARGET_OS_TV
    // Terminate the stream if the app is inactive for 60 seconds
    Log(LOG_I, @"Starting inactivity termination timer");
    _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:60
                                                      target:self
                                                    selector:@selector(inactiveTimerExpired:)
                                                    userInfo:nil
                                                     repeats:NO];
#endif
}

- (void)inactiveTimerExpired:(NSTimer*)timer {
    Log(LOG_I, @"Terminating stream after inactivity");

    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
    Log(LOG_I, @"Terminating stream immediately for backgrounding");

    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    [self returnToMainFrame];
}

#if !TARGET_OS_TV
#pragma mark - Exfil controls

- (UIButton*) exfilButtonWithSymbol:(NSString*)symbol label:(NSString*)label action:(SEL)action {
    UIButton* button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setImage:[UIImage systemImageNamed:symbol withConfiguration:ExfilSymbolConfig(18)] forState:UIControlStateNormal];
    button.tintColor = [Utils exfilBone];
    button.accessibilityLabel = label;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.widthAnchor constraintEqualToConstant:46].active = YES;
    [button.heightAnchor constraintEqualToConstant:46].active = YES;
    return button;
}

- (UIView*) exfilDivider {
    UIView* line = [[UIView alloc] init];
    line.backgroundColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.25];
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [line.widthAnchor constraintEqualToConstant:1].active = YES;
    [line.heightAnchor constraintEqualToConstant:22].active = YES;
    return line;
}

- (void) addExfilControls {
    UILayoutGuide* safe = self.view.safeAreaLayoutGuide;

    // Dock along the bottom: keyboard | touch / trackpad | hide, disconnect
    UIVisualEffectView* dock = ExfilGlassView(27);
    _exfilTouchButton = [self exfilButtonWithSymbol:@"hand.tap.fill" label:@"Touchscreen mode" action:@selector(exfilTouchTapped)];
    _exfilTrackpadButton = [self exfilButtonWithSymbol:@"rectangle.and.hand.point.up.left.fill" label:@"Trackpad mode" action:@selector(exfilTrackpadTapped)];

    UIStackView* modes = [[UIStackView alloc] initWithArrangedSubviews:@[_exfilTouchButton, _exfilTrackpadButton]];
    modes.spacing = 0;
    _exfilModeHighlight = [[UIView alloc] init];
    _exfilModeHighlight.backgroundColor = [Utils exfilKhaki];
    _exfilModeHighlight.layer.cornerRadius = 19;
    _exfilModeHighlight.userInteractionEnabled = NO;
    [modes insertSubview:_exfilModeHighlight atIndex:0];

    _exfilCombatButton = [self exfilButtonWithSymbol:@"scope" label:@"Combat controls" action:@selector(exfilCombatTapped)];
    _exfilCombatButton.layer.cornerRadius = 19;
    UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self exfilButtonWithSymbol:@"keyboard" label:@"Keyboard" action:@selector(exfilKeyboardTapped)],
        (_exfilMonitorButton = [self exfilButtonWithSymbol:@"gauge.with.dots.needle.67percent" label:@"Connection monitor" action:@selector(exfilMonitorTapped)]),
        [self exfilDivider],
        modes,
        [self exfilDivider],
        _exfilCombatButton,
        [self exfilButtonWithSymbol:@"chevron.down.circle" label:@"Hide controls" action:@selector(exfilHideTapped)],
        [self exfilButtonWithSymbol:@"xmark" label:@"Disconnect" action:@selector(exfilExitTapped)],
    ]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 6;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [dock.contentView addSubview:row];
    [self.view addSubview:dock];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:dock.contentView.topAnchor constant:4],
        [row.bottomAnchor constraintEqualToAnchor:dock.contentView.bottomAnchor constant:-4],
        [row.leadingAnchor constraintEqualToAnchor:dock.contentView.leadingAnchor constant:8],
        [row.trailingAnchor constraintEqualToAnchor:dock.contentView.trailingAnchor constant:-8],
        [dock.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [dock.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-10],
    ]];
    _exfilDock = dock;
    UISwipeGestureRecognizer* swipeDown = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(exfilHideTapped)];
    swipeDown.direction = UISwipeGestureRecognizerDirectionDown;
    [dock addGestureRecognizer:swipeDown];

    // Scroll strip on the right edge
    _exfilScrollStrip = [[ExfilScrollStrip alloc] init];
    _exfilScrollStrip.translatesAutoresizingMaskIntoConstraints = NO;
    __weak typeof(self) weakSelf = self;
    _exfilScrollStrip.onInteraction = ^{ [weakSelf wakeExfilControls]; };
    [self.view addSubview:_exfilScrollStrip];
    [NSLayoutConstraint activateConstraints:@[
        [_exfilScrollStrip.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-10],
        (_exfilStripCenterY = [_exfilScrollStrip.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor constant:-30]),
        [_exfilScrollStrip.widthAnchor constraintEqualToConstant:48],
        [_exfilScrollStrip.heightAnchor constraintEqualToConstant:250],
    ]];

    // Small grabber that brings everything back when hidden
    UIVisualEffectView* grabber = ExfilGlassView(15);
    UIButton* show = [UIButton buttonWithType:UIButtonTypeSystem];
    [show setImage:[UIImage systemImageNamed:@"chevron.compact.up" withConfiguration:ExfilSymbolConfig(17)] forState:UIControlStateNormal];
    show.tintColor = [Utils exfilKhaki];
    show.accessibilityLabel = @"Show controls";
    [show addTarget:self action:@selector(exfilShowTapped) forControlEvents:UIControlEventTouchUpInside];
    show.translatesAutoresizingMaskIntoConstraints = NO;
    [grabber.contentView addSubview:show];
    [self.view addSubview:grabber];
    [NSLayoutConstraint activateConstraints:@[
        [show.topAnchor constraintEqualToAnchor:grabber.contentView.topAnchor],
        [show.bottomAnchor constraintEqualToAnchor:grabber.contentView.bottomAnchor],
        [show.leadingAnchor constraintEqualToAnchor:grabber.contentView.leadingAnchor],
        [show.trailingAnchor constraintEqualToAnchor:grabber.contentView.trailingAnchor],
        [grabber.widthAnchor constraintEqualToConstant:64],
        [grabber.heightAnchor constraintEqualToConstant:30],
        [grabber.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [grabber.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-6],
    ]];
    UISwipeGestureRecognizer* swipeUp = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(exfilShowTapped)];
    swipeUp.direction = UISwipeGestureRecognizerDirectionUp;
    [grabber addGestureRecognizer:swipeUp];
    grabber.alpha = 0;
    grabber.hidden = YES;
    _exfilGrabber = grabber;

    // Toast for mode changes
    _exfilToast = [[UILabel alloc] init];
    _exfilToast.font = [Utils exfilFontOfSize:19];
    _exfilToast.textColor = [Utils exfilKhaki];
    _exfilToast.backgroundColor = [UIColor colorWithRed:0.05 green:0.055 blue:0.04 alpha:0.85];
    _exfilToast.textAlignment = NSTextAlignmentCenter;
    _exfilToast.layer.cornerRadius = 17;
    _exfilToast.layer.borderWidth = 1;
    _exfilToast.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.3].CGColor;
    _exfilToast.clipsToBounds = YES;
    _exfilToast.alpha = 0;
    _exfilToast.userInteractionEnabled = NO;
    _exfilToast.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_exfilToast];
    [NSLayoutConstraint activateConstraints:@[
        [_exfilToast.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_exfilToast.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16],
        [_exfilToast.heightAnchor constraintEqualToConstant:34],
    ]];

    // Connection monitor, top left (the Duo's camera is top right)
    _exfilHud = ExfilGlassView(16);
    _exfilHudLabel = [[UILabel alloc] init];
    _exfilHudLabel.numberOfLines = 2;
    _exfilHudLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_exfilHud.contentView addSubview:_exfilHudLabel];
    [self.view addSubview:_exfilHud];
    [NSLayoutConstraint activateConstraints:@[
        [_exfilHudLabel.topAnchor constraintEqualToAnchor:_exfilHud.contentView.topAnchor constant:7],
        [_exfilHudLabel.bottomAnchor constraintEqualToAnchor:_exfilHud.contentView.bottomAnchor constant:-7],
        [_exfilHudLabel.leadingAnchor constraintEqualToAnchor:_exfilHud.contentView.leadingAnchor constant:12],
        [_exfilHudLabel.trailingAnchor constraintEqualToAnchor:_exfilHud.contentView.trailingAnchor constant:-12],
        [_exfilHud.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [_exfilHud.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
    ]];
    UITapGestureRecognizer* hudTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(exfilHudTapped)];
    [_exfilHud addGestureRecognizer:hudTap];
    [self updateExfilHud];

    // Tuck the dock and scroll strip away while the keyboard is up
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(exfilKeyboardWillShow:) name:UIKeyboardWillShowNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(exfilKeyboardWillHide:) name:UIKeyboardWillHideNotification object:nil];

    [self applyExfilTouchMode:[_streamView isAbsoluteTouchMode] animated:NO];
    [self wakeExfilControls];
}

- (void) exfilKeyboardWillShow:(NSNotification*)note {
    // Rotation and hardware keyboards also send this; only react when a
    // keyboard really covers part of the screen
    CGRect end = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect covered = CGRectIntersection([self.view convertRect:end fromView:nil], self.view.bounds);
    if (CGRectIsNull(covered) || covered.size.height < 100) {
        [self exfilKeyboardWillHide:note];
        return;
    }
    _exfilKeyboardUp = YES;
    [_exfilFadeTimer invalidate];
    [UIView animateWithDuration:0.2 animations:^{
        self->_exfilDock.alpha = 0;
        self->_exfilScrollStrip.alpha = 0;
    }];
}

- (void) exfilKeyboardWillHide:(NSNotification*)note {
    _exfilKeyboardUp = NO;
    if (!_exfilHidden) {
        [self wakeExfilControls];
    }
}

#pragma mark - Exfil connection monitor

- (void) startExfilHudTimer {
    [_exfilHudTimer invalidate];
    _exfilHudTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(updateExfilHud) userInfo:nil repeats:YES];
}

- (NSAttributedString*) exfilHudText {
    UIFont* big = [Utils exfilFontOfSize:17];
    UIFont* small = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    NSDictionary* bone = @{ NSFontAttributeName: big, NSForegroundColorAttributeName: [Utils exfilBone] };
    NSDictionary* dim = @{ NSFontAttributeName: big, NSForegroundColorAttributeName: [[Utils exfilBone] colorWithAlphaComponent:0.55] };
    NSMutableAttributedString* text = [[NSMutableAttributedString alloc] init];

    NSDictionary* stats = [_streamMan exfilConnectionStats];
    if (stats == nil) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"● " attributes:@{ NSFontAttributeName: big, NSForegroundColorAttributeName: [Utils exfilKhaki] }]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"CONNECTING…" attributes:dim]];
        return text;
    }

    double rtt = [stats[@"rttMs"] doubleValue];
    double loss = [stats[@"lossPercent"] doubleValue];
    double fps = [stats[@"fps"] doubleValue];
    double target = MAX(1, self.streamConfig.frameRate);
    UIColor* dot;
    if (stats[@"rttMs"] != nil && rtt <= 25 && loss < 1 && fps >= target * 0.9) {
        dot = [Utils exfilFlare];                                         // great
    } else if ((stats[@"rttMs"] == nil || rtt <= 60) && loss < 5 && fps >= target * 0.6) {
        dot = [UIColor colorWithRed:0.95 green:0.75 blue:0.25 alpha:1]; // okay
    } else {
        dot = [UIColor colorWithRed:0.95 green:0.33 blue:0.28 alpha:1]; // poor
    }
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"● " attributes:@{ NSFontAttributeName: big, NSForegroundColorAttributeName: dot }]];

    void (^add)(NSString*, NSString*) = ^(NSString* value, NSString* unit) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:value attributes:bone]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:unit attributes:dim]];
    };
    add(stats[@"rttMs"] != nil ? [NSString stringWithFormat:@"%.0f", rtt] : @"–", @" MS   ");
    add([NSString stringWithFormat:@"%.0f", fps], @" FPS   ");
    add([NSString stringWithFormat:@"%.1f", [stats[@"mbps"] doubleValue]], @" MBPS   ");
    add([NSString stringWithFormat:@"%.1f%%", loss], @" LOSS");

    if ([Utils exfilConnectionMonitor] == 2) {
        NSMutableArray* parts = [NSMutableArray array];
        if ([stats[@"codec"] length] > 0) [parts addObject:stats[@"codec"]];
        [parts addObject:[NSString stringWithFormat:@"%@×%@", stats[@"width"], stats[@"height"]]];
        if (stats[@"jitterMs"] != nil) [parts addObject:[NSString stringWithFormat:@"jitter %@ ms", stats[@"jitterMs"]]];
        if (stats[@"hostMs"] != nil) [parts addObject:[NSString stringWithFormat:@"PC encode %.1f ms", [stats[@"hostMs"] doubleValue]]];
        [parts addObject:[NSString stringWithFormat:@"target %d Mbps", self.streamConfig.bitRate / 1000]];
        NSString* line = [@"\n" stringByAppendingString:[parts componentsJoinedByString:@"  ·  "]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:line attributes:@{ NSFontAttributeName: small, NSForegroundColorAttributeName: [[Utils exfilBone] colorWithAlphaComponent:0.7] }]];
    }
    return text;
}

- (void) updateExfilHud {
    NSInteger mode = [Utils exfilConnectionMonitor];
    _exfilHud.hidden = (mode == 0);
    _exfilMonitorButton.tintColor = (mode == 0) ? [[Utils exfilBone] colorWithAlphaComponent:0.45] : [Utils exfilKhaki];
    if (mode != 0) {
        _exfilHudLabel.attributedText = [self exfilHudText];
    }
}

- (void) exfilMonitorTapped {
    [self wakeExfilControls];
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    NSInteger mode = ([Utils exfilConnectionMonitor] + 1) % 3;   // off → compact → detailed → off
    [Utils setExfilConnectionMonitor:mode];
    [self updateExfilHud];
    [self showExfilToast:@[@"CONNECTION MONITOR OFF", @"CONNECTION MONITOR", @"CONNECTION MONITOR · DETAILED"][mode]];
}

- (void) exfilHudTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [Utils setExfilConnectionMonitor:[Utils exfilConnectionMonitor] == 2 ? 1 : 2];
    [self updateExfilHud];
}

- (void) exfilBringControlsToFront {
    if (_exfilCombat != nil) [self.view bringSubviewToFront:_exfilCombat];
    [self.view bringSubviewToFront:_exfilHud];
    [self.view bringSubviewToFront:_exfilScrollStrip];
    [self.view bringSubviewToFront:_exfilDock];
    [self.view bringSubviewToFront:_exfilGrabber];
    [self.view bringSubviewToFront:_exfilToast];
    if (_exfilBackToCombat != nil) [self.view bringSubviewToFront:_exfilBackToCombat];
}

// Full strength while in use, then fade so they don't cover the game
- (void) wakeExfilControls {
    if (_exfilHidden || _exfilKeyboardUp) {
        return;
    }
    [UIView animateWithDuration:0.2 animations:^{
        self->_exfilDock.alpha = 1.0;
        self->_exfilScrollStrip.alpha = 1.0;
    }];
    [_exfilFadeTimer invalidate];
    if (![Utils exfilAutoFadeControls]) {
        return;
    }
    _exfilFadeTimer = [NSTimer scheduledTimerWithTimeInterval:4.0 repeats:NO block:^(NSTimer* timer) {
        if (self->_exfilHidden || self->_exfilKeyboardUp || self->_exfilScrollStrip.isTracking) {
            return;
        }
        [UIView animateWithDuration:0.6 animations:^{
            self->_exfilDock.alpha = 0.45;
            self->_exfilScrollStrip.alpha = 0.45;
        }];
    }];
}

- (void) showExfilToast:(NSString*)text {
    _exfilToast.text = [NSString stringWithFormat:@"    %@    ", text];
    [self.view bringSubviewToFront:_exfilToast];
    [_exfilToast.layer removeAllAnimations];
    _exfilToast.alpha = 0;
    _exfilToast.transform = CGAffineTransformMakeTranslation(0, -8);
    [UIView animateWithDuration:0.25 animations:^{
        self->_exfilToast.alpha = 1;
        self->_exfilToast.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.4 delay:1.1 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
            self->_exfilToast.alpha = 0;
        } completion:nil];
    }];
}

- (void) applyExfilTouchMode:(BOOL)absolute {
    [self applyExfilTouchMode:absolute animated:NO];
}

- (void) applyExfilTouchMode:(BOOL)absolute animated:(BOOL)animated {
    UIButton* selected = absolute ? _exfilTouchButton : _exfilTrackpadButton;
    UIButton* other = absolute ? _exfilTrackpadButton : _exfilTouchButton;
    _exfilTouchButton.accessibilityTraits = absolute ? UIAccessibilityTraitSelected : UIAccessibilityTraitNone;
    _exfilTrackpadButton.accessibilityTraits = absolute ? UIAccessibilityTraitNone : UIAccessibilityTraitSelected;

    [_exfilModeHighlight.superview layoutIfNeeded];
    void (^move)(void) = ^{
        self->_exfilModeHighlight.frame = CGRectInset(selected.frame, 3, 4);
        selected.tintColor = [UIColor colorWithRed:0.08 green:0.08 blue:0.06 alpha:1];
        other.tintColor = [Utils exfilBone];
    };
    if (animated) {
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0.5 options:0 animations:move completion:nil];
    } else {
        move();
    }

    // Two-finger pan and pinch zoom belong to the trackpad's scrolling in trackpad mode
    if (_scrollView != nil) {
        _scrollView.scrollEnabled = absolute;
        _scrollView.pinchGestureRecognizer.enabled = absolute;
        if (!absolute) {
            [_scrollView setZoomScale:1.0f animated:YES];
        }
    }
}

- (void) viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_exfilModeHighlight != nil) {
        [self applyExfilTouchMode:[_streamView isAbsoluteTouchMode] animated:NO];
        [self updateExfilCombatAvailability];
    }
}

#pragma mark - Exfil combat controls

// TAB: open the inventory, put the combat controls away and hand touches back
// to the normal mouse (touch or trackpad mode). "Back to combat" closes it.
- (void) setExfilInventory:(BOOL)open {
    [self setExfilInventory:open sendTab:YES];
}

- (void) setExfilInventory:(BOOL)open sendTab:(BOOL)sendTab {
    if (open == _exfilInventory || _exfilCombat == nil) {
        if (!open) { [_exfilBackToCombat removeFromSuperview]; _exfilBackToCombat = nil; _exfilInventory = NO; _exfilStripCenterY.constant = -30; }
        return;
    }
    _exfilInventory = open;
    if (sendTab) {
        LiSendKeyboardEvent(0x09, KEY_ACTION_DOWN, 0);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            LiSendKeyboardEvent(0x09, KEY_ACTION_UP, 0);
        });
    }
    if (open) {
        [_exfilCombat releaseAll];
        [UIView animateWithDuration:0.2 animations:^{ self->_exfilCombat.alpha = 0; } completion:^(BOOL f) {
            if (self->_exfilInventory) self->_exfilCombat.hidden = YES;
        }];
        _exitSwipeRecognizer.enabled = YES;

        // Keep a TAB button exactly where the combat one was; tapping it closes the inventory
        CGRect tabFrame = [self.view convertRect:[_exfilCombat tabButtonFrame] fromView:_exfilCombat];
        UIVisualEffectView* tab = ExfilGlassView(tabFrame.size.width / 2);
        tab.translatesAutoresizingMaskIntoConstraints = YES;
        tab.frame = tabFrame;
        UIView* fill = [[UIView alloc] initWithFrame:tab.bounds];
        fill.backgroundColor = [Utils exfilKhaki];
        fill.userInteractionEnabled = NO;
        [tab.contentView addSubview:fill];
        UIButton* back = [UIButton buttonWithType:UIButtonTypeCustom];
        back.frame = tab.bounds;
        [back setTitle:@"TAB" forState:UIControlStateNormal];
        back.titleLabel.font = [Utils exfilFontOfSize:19];
        [back setTitleColor:[UIColor colorWithRed:0.08 green:0.08 blue:0.06 alpha:1] forState:UIControlStateNormal];
        back.accessibilityLabel = @"Close inventory";
        [back addTarget:self action:@selector(exfilBackToCombatTapped) forControlEvents:UIControlEventTouchUpInside];
        [tab.contentView addSubview:back];
        [self.view addSubview:tab];
        tab.alpha = 0;
        [UIView animateWithDuration:0.2 animations:^{ tab.alpha = 1; }];
        _exfilBackToCombat = tab;

        // Scroll strip for the stash, always shown here, moved down clear of TAB
        CGFloat stripTop = CGRectGetMaxY(tabFrame) + 14;
        _exfilStripCenterY.constant = MAX(-30, stripTop + 125 - self.view.bounds.size.height / 2);
        _exfilScrollStrip.hidden = NO;
        _exfilScrollStrip.transform = CGAffineTransformIdentity;
        _exfilScrollStrip.alpha = 1;
        [self.view layoutIfNeeded];
    } else {
        _exfilCombat.hidden = NO;
        [self exfilBringControlsToFront];
        [UIView animateWithDuration:0.2 animations:^{ self->_exfilCombat.alpha = 1; }];
        _exfilScrollStrip.hidden = YES;
        _exfilStripCenterY.constant = -30;
        _exitSwipeRecognizer.enabled = NO;
        UIView* pill = _exfilBackToCombat;
        _exfilBackToCombat = nil;
        [UIView animateWithDuration:0.2 animations:^{ pill.alpha = 0; } completion:^(BOOL f) { [pill removeFromSuperview]; }];
    }
}

- (void) exfilBackToCombatTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [self setExfilInventory:NO];
}

// Only on the big inner screen, in landscape
- (BOOL) exfilCombatAvailable {
    CGSize size = self.view.bounds.size;
    return size.width >= 700 && size.width > size.height;
}

- (void) updateExfilCombatAvailability {
    BOOL available = [self exfilCombatAvailable];
    _exfilCombatButton.hidden = !available;
    if (!available && _exfilCombat != nil) {
        [self setExfilCombat:NO];
    }
}

- (void) exfilCombatTapped {
    [self wakeExfilControls];
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [self setExfilCombat:(_exfilCombat == nil)];
}

- (void) setExfilCombat:(BOOL)on {
    if (on && _exfilCombat == nil && [self exfilCombatAvailable]) {
        _exfilCombat = [[ExfilCombatOverlay alloc] initWithFrame:self.view.bounds];
        _exfilCombat.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        __weak typeof(self) weakSelf = self;
        _exfilCombat.onInventory = ^{ [weakSelf setExfilInventory:YES]; };
        _exfilCombat.alpha = 0;
        [self.view addSubview:_exfilCombat];
        [self exfilBringControlsToFront];
        [UIView animateWithDuration:0.25 animations:^{ self->_exfilCombat.alpha = 1; }];
        _exfilScrollStrip.hidden = YES;
        _exitSwipeRecognizer.enabled = NO; // the joystick sits near the left edge
        _exfilCombatButton.backgroundColor = [Utils exfilKhaki];
        _exfilCombatButton.tintColor = [UIColor colorWithRed:0.08 green:0.08 blue:0.06 alpha:1];
        [self showExfilToast:@"COMBAT CONTROLS ON"];
    }
    else if (!on && _exfilCombat != nil) {
        [self setExfilInventory:NO sendTab:NO];
        [_exfilCombat releaseAll];
        ExfilCombatOverlay* overlay = _exfilCombat;
        _exfilCombat = nil;
        [UIView animateWithDuration:0.2 animations:^{ overlay.alpha = 0; } completion:^(BOOL finished) { [overlay removeFromSuperview]; }];
        _exfilScrollStrip.hidden = _exfilHidden;
        _exitSwipeRecognizer.enabled = YES;
        _exfilCombatButton.backgroundColor = [UIColor clearColor];
        _exfilCombatButton.tintColor = [Utils exfilBone];
        [self showExfilToast:@"COMBAT CONTROLS OFF"];
    }
}

- (void) setExfilTouchMode:(BOOL)absolute {
    [self wakeExfilControls];
    if ([_streamView isAbsoluteTouchMode] == absolute) {
        return;
    }
    [Utils exfilSelectionTick];
    [_streamView setAbsoluteTouchMode:absolute];
    [[[DataManager alloc] init] saveAbsoluteTouchMode:absolute];
    [self applyExfilTouchMode:absolute animated:YES];
    [self showExfilToast:absolute ? @"TOUCHSCREEN · TAP TO CLICK" : @"TRACKPAD · DRAG TO MOVE"];
}

- (void) exfilTouchTapped { [self setExfilTouchMode:YES]; }
- (void) exfilTrackpadTapped { [self setExfilTouchMode:NO]; }

- (void) exfilKeyboardTapped {
    [self wakeExfilControls];
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [_streamView toggleKeyboard];
}

- (void) exfilHideTapped {
    if (_exfilHidden) {
        return;
    }
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self showExfilToast:@"CONTROLS HIDDEN · TAP ⌃ TO SHOW"];
    _exfilHidden = YES;
    [_exfilFadeTimer invalidate];
    _exfilGrabber.hidden = NO;
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0 options:0 animations:^{
        self->_exfilDock.alpha = 0;
        self->_exfilDock.transform = CGAffineTransformMakeTranslation(0, 40);
        self->_exfilScrollStrip.alpha = 0;
        self->_exfilScrollStrip.transform = CGAffineTransformMakeTranslation(40, 0);
        self->_exfilGrabber.alpha = 0.6;
    } completion:^(BOOL finished) {
        if (self->_exfilHidden) {
            self->_exfilDock.hidden = YES;
            self->_exfilScrollStrip.hidden = YES;
        }
    }];
}

- (void) exfilShowTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    _exfilHidden = NO;
    _exfilDock.hidden = NO;
    _exfilScrollStrip.hidden = (_exfilCombat != nil);
    [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0 options:0 animations:^{
        self->_exfilDock.alpha = 1;
        self->_exfilDock.transform = CGAffineTransformIdentity;
        self->_exfilScrollStrip.alpha = 1;
        self->_exfilScrollStrip.transform = CGAffineTransformIdentity;
        self->_exfilGrabber.alpha = 0;
    } completion:^(BOOL finished) {
        if (!self->_exfilHidden) {
            self->_exfilGrabber.hidden = YES;
        }
    }];
    [self wakeExfilControls];
}

- (void) exfilExitTapped {
    [self wakeExfilControls];
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Disconnect?"
                                                                   message:@"Your PC and game keep running."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Disconnect" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        [self returnToMainFrame];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
#endif

- (void)edgeSwiped {
    Log(LOG_I, @"User swiped to end stream");
    
    [self returnToMainFrame];
}

- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    dispatch_async(dispatch_get_main_queue(), ^{
        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
        
        [self->_streamView showOnScreenControls];
        
        [self->_controllerSupport connectionEstablished];
        
#if !TARGET_OS_TV
        [self startExfilHudTimer];
#endif
        if (self->_settings.statsOverlay) {
            self->_statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                                       target:self
                                                                     selector:@selector(updateStatsOverlay)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
    });
}

#if !TARGET_OS_TV
#pragma mark - Exfil: follow the screen size

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self scheduleResizeCheck];
    }];
}

- (void)scheduleResizeCheck {
    if (![Utils matchScreenEnabled]) {
        return;
    }
    // Wait for the fold or rotation to settle before reconnecting
    [_resizeTimer invalidate];
    _resizeTimer = [NSTimer scheduledTimerWithTimeInterval:0.8
                                                    target:self
                                                  selector:@selector(resizeTimerFired:)
                                                  userInfo:nil
                                                   repeats:NO];
}

- (void)resizeTimerFired:(NSTimer*)timer {
    _resizeTimer = nil;
    UIWindow* window = self.view.window;
    if (window == nil) {
        return;
    }
    if (_restarting) {
        // Still reconnecting from the last change: look again once that's done
        [self scheduleResizeCheck];
        return;
    }

    CGSize want = [Utils streamSizeForBounds:window.bounds.size scale:window.screen.scale];
    if ((int)want.width == self.streamConfig.width && (int)want.height == self.streamConfig.height) {
        return;
    }
    [self restartStreamWithSize:want];
}

- (void)restartStreamWithSize:(CGSize)size {
    Log(LOG_I, @"Screen changed: restarting stream at %dx%d (was %dx%d)",
        (int)size.width, (int)size.height, self.streamConfig.width, self.streamConfig.height);
    _restarting = YES;

    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;

    [_streamMan stopStream];
    _streamMan = nil;
    [_streamView removeFromSuperview];
    _streamView = nil;

    self.streamConfig.width = (int)size.width;
    self.streamConfig.height = (int)size.height;

    CGRect bounds = self.view.bounds;
    [_stageLabel setText:[NSString stringWithFormat:@"Resizing to %d×%d...", (int)size.width, (int)size.height]];
    [_stageLabel sizeToFit];
    _stageLabel.center = CGPointMake(bounds.size.width / 2, bounds.size.height / 2);
    _stageLabel.hidden = NO;
    _spinner.center = CGPointMake(bounds.size.width / 2, bounds.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    _spinner.hidden = NO;
    [_spinner startAnimating];
    [self.view bringSubviewToFront:_stageLabel];
    [self.view bringSubviewToFront:_spinner];

    // Give the PC a moment to end the old session before resuming at the new size
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self startStreamAfterResize];
    });
}

- (void)startStreamAfterResize {
    if (self.navigationController == nil) {
        // The person left the stream while we were waiting
        _restarting = NO;
        return;
    }

    CGRect bounds = self.view.bounds;
    _streamView = [[StreamView alloc] initWithFrame:bounds];
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];

    if (_scrollView != nil) {
        [_scrollView setZoomScale:1.0f animated:NO];
        _scrollView.frame = bounds;
        [_scrollView addSubview:_streamView];
    }
    else {
        [self.view insertSubview:_streamView atIndex:0];
    }
    [self.view bringSubviewToFront:_stageLabel];
    [self.view bringSubviewToFront:_spinner];
#if !TARGET_OS_TV
    [self exfilBringControlsToFront];
    [self applyExfilTouchMode:[_streamView isAbsoluteTouchMode]];
#endif

    // From here on, callbacks belong to the new session
    _restarting = NO;

    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
}
#endif

- (void)connectionTerminated:(int)errorCode {
    Log(LOG_I, @"Connection terminated: %d", errorCode);

    if (_restarting) {
        // The old session ending because we're resizing: not an error
        return;
    }

    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* title;
        NSString* message;
        
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            title = @"Connection Error";
            message = @"Your device's network connection is blocking Moonlight. Streaming may not work while connected to this network.";
        }
        else {
            switch (errorCode) {
                case ML_ERROR_GRACEFUL_TERMINATION:
                    [self returnToMainFrame];
                    return;
                    
                case ML_ERROR_NO_VIDEO_TRAFFIC:
                    title = @"Connection Error";
                    message = @"No video received from host.";
                    if (portFlags != 0) {
                        char failingPorts[256];
                        LiStringifyPortFlags(portFlags, "\n", failingPorts, sizeof(failingPorts));
                        message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
                    }
                    break;
                    
                case ML_ERROR_NO_VIDEO_FRAME:
                    title = @"Connection Error";
                    message = @"Your network connection isn't performing well. Reduce your video bitrate setting or try a faster connection.";
                    break;
                    
                case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
                case ML_ERROR_PROTECTED_CONTENT:
                    title = @"Connection Error";
                    message = @"Something went wrong on your host PC when starting the stream.\n\nMake sure you don't have any DRM-protected content open on your host PC. You can also try restarting your host PC.\n\nIf the issue persists, try reinstalling your GPU drivers and GeForce Experience.";
                    break;
                    
                case ML_ERROR_FRAME_CONVERSION:
                    title = @"Connection Error";
                    message = @"The host PC reported a fatal video encoding error.\n\nTry disabling HDR mode, changing the streaming resolution, or changing your host PC's display resolution.";
                    break;
                    
                default:
                {
                    NSString* errorString;
                    if (abs(errorCode) > 1000) {
                        // We'll assume large errors are hex values
                        errorString = [NSString stringWithFormat:@"%08X", (uint32_t)errorCode];
                    }
                    else {
                        // Smaller values will just be printed as decimal (probably errno.h values)
                        errorString = [NSString stringWithFormat:@"%d", errorCode];
                    }
                    
                    title = @"Connection Terminated";
                    message = [NSString stringWithFormat: @"The connection was terminated\n\nError code: %@", errorString];
                    break;
                }
            }
        }
        
        UIAlertController* conTermAlert = [UIAlertController alertControllerWithTitle:title
                                                                              message:message
                                                                       preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:conTermAlert];
        [conTermAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:conTermAlert animated:YES completion:nil];
    });

    [_streamMan stopStream];
}

- (void) stageStarting:(const char*)stageName {
    Log(LOG_I, @"Starting %s", stageName);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString* lowerCase = [NSString stringWithFormat:@"%s in progress...", stageName];
        NSString* titleCase = [[[lowerCase substringToIndex:1] uppercaseString] stringByAppendingString:[lowerCase substringFromIndex:1]];
        [self->_stageLabel setText:titleCase];
        [self->_stageLabel sizeToFit];
        self->_stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self->_stageLabel.center.y);
    });
}

- (void) stageComplete:(const char*)stageName {
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    Log(LOG_I, @"Stage %s failed: %d", stageName, errorCode);

    if (_restarting) {
        // A leftover from the session we're replacing
        return;
    }

    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portTestFlags);

    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* message = [NSString stringWithFormat:@"%s failed with error %d", stageName, errorCode];
        if (portTestFlags != 0) {
            char failingPorts[256];
            LiStringifyPortFlags(portTestFlags, "\n", failingPorts, sizeof(failingPorts));
            message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
        }
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            message = [message stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
        }
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Failed"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
    
    [_streamMan stopStream];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Error"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    Log(LOG_I, @"Rumble on gamepad %d: %04x %04x", controllerNumber, lowFreqMotor, highFreqMotor);
    
    [_controllerSupport rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    Log(LOG_I, @"Trigger rumble on gamepad %d: %04x %04x", controllerNumber, leftTrigger, rightTrigger);
    
    [_controllerSupport rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    Log(LOG_I, @"Set motion state on gamepad %d: %02x %u Hz", controllerNumber, motionType, reportRateHz);
    
    [_controllerSupport setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    Log(LOG_I, @"Set controller LED on gamepad %d: l%02x%02x%02x", controllerNumber, r, g, b);
    
    [_controllerSupport setControllerLed:controllerNumber r:r g:g b:b];
}

- (void)connectionStatusUpdate:(int)status {
    Log(LOG_W, @"Connection status update: %d", status);

    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        switch (status) {
            case CONN_STATUS_OKAY:
                [self updateOverlayText:nil];
                break;
                
            case CONN_STATUS_POOR:
                if (self->_streamConfig.bitRate > 5000) {
                    [self updateOverlayText:@"Slow connection to PC\nReduce your bitrate"];
                }
                else {
                    [self updateOverlayText:@"Poor connection to PC"];
                }
                break;
        }
    });
}

- (void) updatePreferredDisplayMode:(BOOL)streamActive {
#if TARGET_OS_TV
    if (@available(tvOS 11.2, *)) {
        UIWindow* window = [[[UIApplication sharedApplication] delegate] window];
        AVDisplayManager* displayManager = [window avDisplayManager];
        
        // This logic comes from Kodi and MrMC
        if (streamActive) {
            int dynamicRange;
            
            if (LiGetCurrentHostDisplayHdrMode()) {
                dynamicRange = 2; // HDR10
            }
            else {
                dynamicRange = 0; // SDR
            }
            
            AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:[_settings.framerate floatValue]
                                                                              videoDynamicRange:dynamicRange];
            displayManager.preferredDisplayCriteria = displayCriteria;
        }
        else {
            // Switch back to the default display mode
            displayManager.preferredDisplayCriteria = nil;
        }
    }
#endif
}

- (void) setHdrMode:(bool)enabled {
    Log(LOG_I, @"HDR is now: %s", enabled ? "active" : "inactive");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePreferredDisplayMode:YES];
    });
}

- (void) videoContentShown {
    [_spinner stopAnimating];
    [self.view setBackgroundColor:[UIColor blackColor]];
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}

- (void)gamepadPresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)mousePresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 14.0, *)) {
        [self setNeedsUpdateOfPrefersPointerLocked];
    }
#endif
}

- (void) streamExitRequested {
    Log(LOG_I, @"Gamepad combo requested stream exit");
    
    [self returnToMainFrame];
}

- (void)userInteractionBegan {
    // Disable hiding home bar when user is interacting.
    // iOS will force it to be shown anyway, but it will
    // also discard our edges deferring system gestures unless
    // we willingly give up home bar hiding preference.
    _userIsInteracting = YES;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)userInteractionEnded {
    // Enable home bar hiding again if conditions allow
    _userIsInteracting = NO;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

#if !TARGET_OS_TV
// Require a confirmation when streaming to activate a system gesture
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if ([_controllerSupport getConnectedGamepadCount] > 0 &&
        [_streamView getCurrentOscState] == OnScreenControlsLevelOff &&
        _userIsInteracting == NO) {
        // Autohide the home bar when a gamepad is connected
        // and the on-screen controls are disabled. We can't
        // do this all the time because any touch on the display
        // will cause the home indicator to reappear, and our
        // preferredScreenEdgesDeferringSystemGestures will also
        // be suppressed (leading to possible errant exits of the
        // stream).
        return YES;
    }
    
    return NO;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (BOOL)prefersPointerLocked {
    // Pointer lock breaks the UIKit mouse APIs, which is a problem because
    // GCMouse is horribly broken on iOS 14.0 for certain mice. Only lock
    // the cursor if there is a GCMouse present.
    return [GCMouse mice].count > 0;
}
#endif

@end
