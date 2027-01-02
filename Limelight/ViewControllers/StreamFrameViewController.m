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
#import "HttpManager.h"
#import "ControllerSupport.h"
#import "ExfilGamepad.h"
#import "DataManager.h"
#import "Utils.h"
#import "Connection.h"

#define Log LogForReport   // these lines go in the reports people send

#if !TARGET_OS_TV
#include <Limelight.h>
// On-screen combat controls for the unfolded, landscape screen: a floating
// WASD joystick on the left (push fully forward to sprint), a look area on
// the right, FIRE and ADS (held mouse buttons) plus jump, crouch, reload
// and interact. Every held key and button is released when it goes away.
@interface ExfilCombatOverlay : UIView
@property (nonatomic, copy) void (^onInventory)(void);   // TAB tapped
@property (nonatomic, copy) void (^onBind)(NSInteger role, NSString* name, CGRect frame); // KEY in the layout editor
@property (nonatomic, copy) void (^onToast)(NSString* text);
- (void) reloadBindingLabels;
@property (nonatomic, copy) void (^onEditDone)(void);      // layout editing finished
@property (nonatomic, copy) void (^onAddButton)(void);     // "+ ADD" in the editor
- (void) reloadCustomButtons;
- (void) selectRoleForEditing:(NSInteger)role;
- (CGRect) viewFrameForRole:(NSInteger)role;
- (void) setEditingLayout:(BOOL)editing;
- (void) releaseAll;
- (CGRect) tabButtonFrame;                                // in the overlay's coordinates
@end

@interface ExfilPortraitTray : UIView
@property (nonatomic, weak) UIViewController* host;
@property (nonatomic, copy) void (^onToast)(NSString* text);
@property (nonatomic, copy) void (^onDragHeight)(CGFloat height);  // while dragging the bar
@property (nonatomic, copy) void (^onDragEnded)(CGFloat height);
@property (nonatomic) CGFloat bottomInset;                         // home-indicator space under the buttons
@property (nonatomic) CGFloat scrollSlotWidth;                     // room kept right of the trackpad for the scroll strip
@property (nonatomic, readonly) CGRect scrollSlot;                 // where it goes, in the tray's coordinates (empty: none)
@property (nonatomic) BOOL padMode;                                // full-screen keybind pad: big keys, no trackpad or resize bar
@property (nonatomic) CGFloat topReserve;                          // room under the resize bar kept for the control bar
- (void) reloadButtons;
- (void) releaseAll;
@end

@interface ExfilPCKeyboardView : UIView
@property (nonatomic, copy) void (^onTypeText)(void);             // the TYPE key: open the iOS keyboard
- (void) releaseAll;
@end

// Exfil: the phone's screen while the picture is on a plugged-in monitor. Pick how
// the phone plays: a big trackpad, a keybind pad of your keys, the combat controller,
// or a full PC keyboard.
@interface ExfilExternalPad : UIView
@property (nonatomic, copy) void (^onMode)(NSInteger mode);       // 0 trackpad, 1 keybind pad, 2 controller, 3 keyboard
@property (nonatomic, copy) void (^onTypeText)(void);
@property (nonatomic, readonly) ExfilPortraitTray* keybindPad;
@property (nonatomic) NSInteger mode;
@property (nonatomic) BOOL needsSideways;                          // controller chosen while upright
@property (nonatomic) UIEdgeInsets contentInsets;                  // room for the dock and monitor
- (instancetype) initWithHost:(UIViewController*)host toast:(void (^)(NSString* text))toast;
- (void) releaseAll;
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
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>
#endif
#import <AVKit/AVKit.h>

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end

#if !TARGET_OS_TV
#pragma mark - Exfil glass and scroll strip

static UIImageSymbolConfiguration* ExfilSymbolConfig(CGFloat size) {
    return [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightMedium];
}

/// A soft light falling on the top edge of the glass
@interface ExfilSheenView : UIView
@end
@implementation ExfilSheenView
+ (Class) layerClass { return [CAGradientLayer class]; }
- (instancetype) initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        CAGradientLayer* g = (CAGradientLayer*)self.layer;
        g.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.10].CGColor,
                     (id)[UIColor colorWithWhite:1 alpha:0.02].CGColor,
                     (id)[UIColor colorWithWhite:0 alpha:0.10].CGColor];
        g.locations = @[@0, @0.45, @1];
        self.userInteractionEnabled = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    return self;
}
@end

/// A label with room around its text (for the toast capsule)
@interface ExfilPaddedLabel : UILabel
@end
@implementation ExfilPaddedLabel
- (CGSize) intrinsicContentSize {
    CGSize size = [super intrinsicContentSize];
    return CGSizeMake(size.width + 44, size.height + (self.numberOfLines == 1 ? 0 : 12));
}
@end

/// Rounded, frosted dark panel (dock, scroll strip, monitor)
@interface ExfilPanelEffectView : UIVisualEffectView
@end
@implementation ExfilPanelEffectView
- (void) layoutSubviews {
    [super layoutSubviews];
    [Utils layoutExfilBrackets:self];
}
@end

static UIVisualEffectView* ExfilPanelView(void) {
    ExfilPanelEffectView* view = [[ExfilPanelEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];
    view.contentView.backgroundColor = [Utils exfilSurfaceWithAlpha:0.55];
    view.layer.cornerRadius = [Utils exfilCorner];
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.layer.borderWidth = 0.75;
    view.layer.borderColor = [Utils exfilLineColor].CGColor;
    view.clipsToBounds = YES;
    view.translatesAutoresizingMaskIntoConstraints = NO;
    return view;
}

// Liquid Glass where available, frosted blur otherwise, tinted olive
static UIVisualEffectView* ExfilGlassView(CGFloat cornerRadius) {
    UIVisualEffect* effect;
    if (@available(iOS 26.0, *)) {
        UIGlassEffect* glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        glass.tintColor = [Utils exfilSurfaceWithAlpha:0.55];
        glass.interactive = YES;
        effect = glass;
    } else {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark];
    }
    UIVisualEffectView* view = [[UIVisualEffectView alloc] initWithEffect:effect];
    view.layer.cornerRadius = cornerRadius;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.layer.borderWidth = 0.75;
    view.layer.borderColor = [Utils exfilHairline].CGColor;
    view.clipsToBounds = YES;
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [view.contentView addSubview:[[ExfilSheenView alloc] initWithFrame:view.contentView.bounds]];
    return view;
}

static const double kExfilScrollSpeeds[] = { 0.5, 1.0, 2.0, 3.0 };
static NSString* const kExfilScrollSpeedNames[] = { @"½×", @"1×", @"2×", @"3×" };

// A joystick-style scroll strip: drag the thumb up or down and the PC
// scrolls continuously, faster the further you push it; let go and it
// springs back. Tap the speed badge to cycle ½× / 1× / 2× / 3×.

#pragma mark - Exfil combat overlay

static const short kVK_W = 0x57, kVK_A = 0x41, kVK_S = 0x53, kVK_D = 0x44;
static const short kVK_SHIFT = 0xA0;

typedef NS_ENUM(NSInteger, ExfilCombatRole) {
    ExfilRoleNone, ExfilRoleStick, ExfilRoleLook, ExfilRoleFire, ExfilRoleFireLeft, ExfilRoleAds,
    ExfilRoleJump, ExfilRoleCrouch, ExfilRoleReload, ExfilRoleInteract, ExfilRoleTab,
    ExfilRoleScope, ExfilRoleMode,
    ExfilRoleStash,   // the first button beside the stash, not one of the combat controls
};

#pragma mark - Exfil combat key bindings
//
// The small combat buttons can be bound to a key (optionally with Alt, Ctrl
// or Shift), the mouse wheel or the middle mouse button. Stored as
// {"type": "key"|"wheelUp"|"wheelDown"|"mmb", "vk": int, "mods": int}.

// Custom buttons you add yourself: [{"id", "label", "binding"}], roles from 100 up
static const NSInteger kExfilCustomRoleBase = 100;
static NSString* const kExfilCustomKey = @"ExfilCustomButtons";

static NSArray<NSDictionary*>* ExfilCustomButtons(void) {
    return [[NSUserDefaults standardUserDefaults] arrayForKey:kExfilCustomKey] ?: @[];
}

static void ExfilSaveCustomButtons(NSArray<NSDictionary*>* list) {
    [[NSUserDefaults standardUserDefaults] setObject:list forKey:kExfilCustomKey];
}

static NSDictionary* ExfilCustomForRole(NSInteger role) {
    NSArray* list = ExfilCustomButtons();
    NSInteger i = role - kExfilCustomRoleBase;
    return (role >= kExfilCustomRoleBase && i < (NSInteger)list.count) ? list[i] : nil;
}

static BOOL ExfilRoleIsBindable(NSInteger role) {
    return role == ExfilRoleJump || role == ExfilRoleCrouch || role == ExfilRoleReload ||
           role == ExfilRoleInteract || role == ExfilRoleScope || role == ExfilRoleMode ||
           role >= kExfilCustomRoleBase;
}

static NSString* ExfilRoleName(NSInteger role) {
    if (role >= kExfilCustomRoleBase) return [ExfilCustomForRole(role)[@"label"] uppercaseString] ?: @"BUTTON";
    switch (role) {
        case ExfilRoleJump: return @"JUMP";
        case ExfilRoleCrouch: return @"CROUCH";
        case ExfilRoleReload: return @"RELOAD";
        case ExfilRoleInteract: return @"INTERACT";
        case ExfilRoleScope: return @"SCOPE";
        case ExfilRoleMode: return @"FIRE MODE";
        case ExfilRoleStash: return @"STASH BUTTON";
        default: return @"";
    }
}

static NSDictionary* ExfilDefaultBinding(NSInteger role) {
    switch (role) {
        case ExfilRoleJump: return @{ @"type": @"key", @"vk": @0x20, @"mods": @0 };
        case ExfilRoleCrouch: return @{ @"type": @"key", @"vk": @0x43, @"mods": @0 };
        case ExfilRoleReload: return @{ @"type": @"key", @"vk": @0x52, @"mods": @0 };
        case ExfilRoleInteract: return @{ @"type": @"key", @"vk": @0x46, @"mods": @0 };
        case ExfilRoleMode: return @{ @"type": @"key", @"vk": @0x42, @"mods": @0 };
        case ExfilRoleStash: return @{ @"type": @"key", @"vk": @0x52, @"mods": @0 }; // R: rotate
        default: return nil; // SCOPE starts unassigned: Tarkov setups differ
    }
}

static NSString* ExfilLayoutName(NSInteger role) {
    if (role >= kExfilCustomRoleBase) return [@"CUSTOM-" stringByAppendingString:ExfilCustomForRole(role)[@"id"] ?: @"?"];
    switch (role) {
        case ExfilRoleStick: return @"STICK";
        case ExfilRoleFire: return @"FIRE";
        case ExfilRoleFireLeft: return @"FIRE_LEFT";
        case ExfilRoleAds: return @"ADS";
        case ExfilRoleTab: return @"TAB";
        default: return ExfilRoleName(role);
    }
}

static NSString* const kExfilLayoutKey = @"ExfilCombatLayout";

#pragma mark Places that hold on every screen size
//
// A place is {"x", "y" (the middle, as fractions of the screen), "s" (size)} plus the
// screen it was made on: "w", "h" and its safe edges "l", "t", "r", "b". On another
// screen (the Duo folded, a smaller iPad window) it keeps its real distance from the
// edge it's nearest to, as the built-in controls do; only the middle of the screen
// stretches or shrinks. (Stash buttons are drawn smaller there, and closer to match.) "others" holds the places made on other screens.

static NSMutableDictionary* ExfilStamp(NSDictionary* place, CGSize size, UIEdgeInsets safe) {
    NSMutableDictionary* stamped = [(place ?: @{}) mutableCopy];
    [stamped addEntriesFromDictionary:@{ @"w": @(size.width), @"h": @(size.height),
        @"l": @(safe.left), @"t": @(safe.top), @"r": @(safe.right), @"b": @(safe.bottom) }];
    return stamped;
}

static BOOL ExfilMadeOn(NSDictionary* place, CGSize size) {
    return fabs([place[@"w"] doubleValue] - size.width) < 1 && fabs([place[@"h"] doubleValue] - size.height) < 1;
}

/// The largest screen this device has streamed on (on a Duo that's the open one), as it
/// is sideways. One only seen upright so far is turned, its side edges taken to be clear.
static NSDictionary* ExfilLargestScreen(CGSize size, UIEdgeInsets safe) {
    static NSString* const key = @"ExfilLayoutScreen";
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSDictionary* largest = [d dictionaryForKey:key];
    double area = [largest[@"w"] doubleValue] * [largest[@"h"] doubleValue];
    BOOL upright = size.height > size.width;
    BOOL known = !upright && largest[@"turned"] != nil && ExfilMadeOn(largest, size);   // now seen sideways
    if (size.width > 0 && size.height > 0 && (known || size.width * size.height > area * 1.02)) {
        NSMutableDictionary* seen = upright ? ExfilStamp(@{ @"turned": @YES }, CGSizeMake(size.height, size.width), UIEdgeInsetsMake(0, 0, safe.bottom, 0))
            : ExfilStamp(nil, size, safe);
        largest = seen;
        [d setObject:largest forKey:key];
    }
    return largest;
}

/// How big buttons are drawn on a screen: 1 on the largest one, smaller on smaller ones
static CGFloat ExfilScreenScale(CGSize size, NSDictionary* largest) {
    if (largest == nil) return 1;
    CGFloat w = [largest[@"w"] doubleValue], h = [largest[@"h"] doubleValue];
    if (w <= 0 || h <= 0 || size.width <= 0 || size.height <= 0) return 1;
    return MIN(1, MIN(MAX(size.width, size.height) / MAX(w, h), MIN(size.width, size.height) / MIN(w, h)));
}

/// Places saved before the screen was are taken to be made on the largest one
static NSDictionary* ExfilStampOld(NSDictionary* place, CGSize size, UIEdgeInsets safe) {
    if (place[@"w"] != nil) return place;
    NSDictionary* largest = ExfilLargestScreen(size, safe);
    if (largest == nil || ExfilMadeOn(largest, size)) return ExfilStamp(place, size, safe);
    NSMutableDictionary* stamped = [place mutableCopy];
    [stamped addEntriesFromDictionary:largest];
    [stamped removeObjectForKey:@"turned"];
    return stamped;
}

/// One direction: `p` on a screen `from` long with edges a and b, moved to one `to` long
/// where things are `k` times the size
static CGFloat ExfilMoveAlong(CGFloat p, CGFloat from, CGFloat a, CGFloat b, CGFloat to, CGFloat a2, CGFloat b2, CGFloat k) {
    a = MAX(a, 12); b = MAX(b, 12); a2 = MAX(a2, 12); b2 = MAX(b2, 12);
    CGFloat room = from - a - b, room2 = to - a2 - b2;
    if (room <= 0 || room2 <= 0 || k <= 0) return from > 0 ? p / from * to : p;
    CGFloat d = p - a, edge = MIN(room, room2 / k) / 3;
    if (d <= edge) return a2 + d * k;
    if (d >= room - edge) return a2 + room2 - (room - d) * k;
    return a2 + edge * k + (d - edge) * (room2 - 2 * edge * k) / (room - 2 * edge);
}

/// `saved` as it is on this screen: "x" and "y" are fractions of it, and "exact" is set
/// if it was made here. Nil if it was never moved. `shrinks` is for things drawn at
/// ExfilScreenScale: the space around them shrinks as they do.
static NSDictionary* ExfilPlaceHere(NSDictionary* saved, CGSize size, UIEdgeInsets safe, BOOL shrinks) {
    if (saved[@"x"] == nil || size.width <= 0 || size.height <= 0) return nil;
    NSDictionary* spot = ExfilStampOld(saved, size, safe);
    if (!ExfilMadeOn(spot, size)) {
        for (NSDictionary* other in saved[@"others"]) if (ExfilMadeOn(other, size)) { spot = other; break; }
    }
    CGFloat w = [spot[@"w"] doubleValue], h = [spot[@"h"] doubleValue], k = 1;
    if (shrinks) {
        NSDictionary* largest = ExfilLargestScreen(size, safe);
        k = ExfilScreenScale(size, largest) / ExfilScreenScale(CGSizeMake(w, h), largest);
    }
    CGFloat x = ExfilMoveAlong([spot[@"x"] doubleValue] * w, w, [spot[@"l"] doubleValue], [spot[@"r"] doubleValue], size.width, safe.left, safe.right, k);
    CGFloat y = ExfilMoveAlong([spot[@"y"] doubleValue] * h, h, [spot[@"t"] doubleValue], [spot[@"b"] doubleValue], size.height, safe.top, safe.bottom, k);
    return @{ @"x": @(x / size.width), @"y": @(y / size.height), @"s": spot[@"s"] ?: @1, @"exact": @(ExfilMadeOn(spot, size)) };
}

/// `saved` with a new place on this screen; the ones made on other screens stay
static NSDictionary* ExfilPlaceSet(NSDictionary* saved, CGPoint center, CGFloat scale, CGSize size, UIEdgeInsets safe) {
    NSMutableDictionary* place = ExfilStamp(@{ @"x": @(center.x / size.width), @"y": @(center.y / size.height), @"s": @(scale) }, size, safe);
    NSMutableArray* others = [NSMutableArray array];
    if (saved[@"x"] != nil) {
        NSMutableDictionary* last = [ExfilStampOld(saved, size, safe) mutableCopy];
        [last removeObjectForKey:@"others"];
        for (NSDictionary* other in [@[last] arrayByAddingObjectsFromArray:saved[@"others"] ?: @[]]) {
            if (!ExfilMadeOn(other, size) && others.count < 7) [others addObject:other];
        }
    }
    if (others.count > 0) place[@"others"] = others;
    return place;
}

/// The middle of something `box` big at a place on this screen, kept fully on it
static CGPoint ExfilPlaceCenter(NSDictionary* here, CGSize screen, CGSize box) {
    CGFloat x = [here[@"x"] doubleValue] * screen.width, y = [here[@"y"] doubleValue] * screen.height;
    return CGPointMake(MAX(box.width / 2, MIN(x, screen.width - box.width / 2)),
                       MAX(box.height / 2, MIN(y, screen.height - box.height / 2)));
}

static NSString* ExfilBindingKey(NSInteger role) { return [NSString stringWithFormat:@"ExfilBind-%@", ExfilRoleName(role)]; }

static NSDictionary* ExfilBinding(NSInteger role) {
    if (role >= kExfilCustomRoleBase) return ExfilCustomForRole(role)[@"binding"];
    NSDictionary* saved = [[NSUserDefaults standardUserDefaults] dictionaryForKey:ExfilBindingKey(role)];
    return saved ?: ExfilDefaultBinding(role);
}

static void ExfilSetBinding(NSInteger role, NSDictionary* binding) {
    if (role >= kExfilCustomRoleBase) {
        NSMutableArray* list = [ExfilCustomButtons() mutableCopy];
        NSInteger i = role - kExfilCustomRoleBase;
        if (i >= (NSInteger)list.count) return;
        NSMutableDictionary* item = [list[i] mutableCopy];
        if (binding) item[@"binding"] = binding; else [item removeObjectForKey:@"binding"];
        list[i] = item;
        ExfilSaveCustomButtons(list);
        return;
    }
    if (binding) [[NSUserDefaults standardUserDefaults] setObject:binding forKey:ExfilBindingKey(role)];
    else [[NSUserDefaults standardUserDefaults] removeObjectForKey:ExfilBindingKey(role)];
}

/// The mouse wheel and middle click as a single press. Keys are held: see ExfilHeldButtons.
static void ExfilPerformBinding(NSDictionary* b) {
    NSString* type = b[@"type"];
    if ([type isEqualToString:@"wheelUp"]) { LiSendHighResScrollEvent(120); return; }
    if ([type isEqualToString:@"wheelDown"]) { LiSendHighResScrollEvent(-120); return; }
    if ([type isEqualToString:@"mmb"]) {
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_MIDDLE);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_MIDDLE);
        });
    }
}

// Holds down what on-screen buttons press for as long as they're touched, like the
// real key. Two buttons can share a key (SHIFT and Shift + F): it's let go with the last.
@interface ExfilHeldButtons : NSObject
@property (nonatomic, copy) CFTimeInterval (^clickEnds)(void);   // when a mouse click being sent is over
- (void) press:(NSDictionary*)binding for:(id<NSCopying>)button;
- (void) lift:(id<NSCopying>)button;
- (void) releaseAll;
@end

@implementation ExfilHeldButtons {
    NSMutableDictionary<id, NSDictionary*>* _down;   // button -> {"codes", "mods", "at"}
    NSCountedSet<NSNumber*>* _codes;                 // keys held, by how many buttons
}

static const int kExfilMiddleCode = -1;   // among the key codes: the middle mouse button

- (instancetype) init {
    if ((self = [super init])) {
        _down = [NSMutableDictionary dictionary];
        _codes = [NSCountedSet set];
    }
    return self;
}

- (void) send:(int)code down:(BOOL)down mods:(char)mods {
    if (code == kExfilMiddleCode) LiSendMouseButtonEvent(down ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, BUTTON_MIDDLE);
    else LiSendKeyboardEvent((short)code, down ? KEY_ACTION_DOWN : KEY_ACTION_UP, mods);
}

- (void) press:(NSDictionary*)binding for:(id<NSCopying>)button {
    [self finish:button];   // pressed again before the last press was let go
    NSMutableArray<NSNumber*>* codes = [NSMutableArray array];
    char mods = 0;
    if ([binding[@"type"] isEqualToString:@"key"]) {
        // The modifiers go down around the key, like a real key combination
        mods = (char)[binding[@"mods"] intValue];
        if (mods & MODIFIER_ALT) [codes addObject:@0xA4];
        if (mods & MODIFIER_CTRL) [codes addObject:@0xA2];
        if (mods & MODIFIER_SHIFT) [codes addObject:@0xA0];
        [codes addObject:@([binding[@"vk"] intValue])];
    } else if ([binding[@"type"] isEqualToString:@"mmb"]) {
        [codes addObject:@(kExfilMiddleCode)];
    } else {
        ExfilPerformBinding(binding);   // the wheel can't be held
        return;
    }
    _down[button] = @{ @"codes": codes, @"mods": @(mods), @"at": @(CACurrentMediaTime()) };
    for (NSNumber* code in codes) {
        [_codes addObject:code];
        if ([_codes countForObject:code] == 1) [self send:code.intValue down:YES mods:code == codes.lastObject ? mods : 0];
    }
}

/// Lets go, but not so fast that the game misses the press, and not in the middle of a
/// click: lifting both hands together must still be a Ctrl + click.
- (void) lift:(id<NSCopying>)button {
    NSDictionary* press = _down[button];
    if (press == nil) return;
    // Next turn of the run loop: the finger that clicked may lift in this same one
    dispatch_async(dispatch_get_main_queue(), ^{
        CFTimeInterval until = MAX([press[@"at"] doubleValue] + 0.06, self.clickEnds ? self.clickEnds() : 0);
        int64_t wait = (int64_t)(MAX(0, until - CACurrentMediaTime()) * NSEC_PER_SEC);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, wait), dispatch_get_main_queue(), ^{
            if (self->_down[button] == press) [self finish:button];
        });
    });
}

- (void) finish:(id<NSCopying>)button {
    NSDictionary* press = _down[button];
    if (press == nil) return;
    [_down removeObjectForKey:button];
    NSArray<NSNumber*>* codes = press[@"codes"];
    for (NSNumber* code in codes.reverseObjectEnumerator) {
        [_codes removeObject:code];
        if ([_codes countForObject:code] == 0) [self send:code.intValue down:NO mods:code == codes.lastObject ? (char)[press[@"mods"] intValue] : 0];
    }
}

- (void) releaseAll {
    for (id button in _down.allKeys) [self finish:button];
}

@end

@implementation ExfilCombatOverlay {
    UIView* _stickBase;
    UIView* _stickKnob;
    NSMutableDictionary<NSNumber*, UIView*>* _buttons;   // role -> button view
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
    ExfilHeldButtons* _held;                       // what the small buttons hold down, by touch

    // Custom layout: role name -> its place (see ExfilPlaceHere)
    NSMutableDictionary<NSString*, NSDictionary*>* _layout;
    NSMutableDictionary<NSNumber*, NSNumber*>* _baseRadius;
    UIButton* _keyButton;
    UIButton* _deleteButton;
    CGFloat _stickRadius;
    BOOL _editing;
    NSInteger _selected;                           // control being edited (ExfilRoleNone if none)
    UITouch* _editTouch;
    CGPoint _dragOffset;
    UIView* _editBar;
    UISlider* _sizeSlider;
    UILabel* _editHint;
}

static const CGFloat kStickRadius = 72;   // default joystick radius (scaled by the layout)

- (instancetype) initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.multipleTouchEnabled = YES;
    self.backgroundColor = [UIColor clearColor];
    _roles = [NSMapTable strongToStrongObjectsMapTable];
    _lastPoint = [NSMapTable strongToStrongObjectsMapTable];
    _keysDown = [NSMutableSet set];
    _startTime = [NSMapTable strongToStrongObjectsMapTable];
    _startPoint = [NSMapTable strongToStrongObjectsMapTable];
    _held = [[ExfilHeldButtons alloc] init];
    _layout = [([[NSUserDefaults standardUserDefaults] dictionaryForKey:kExfilLayoutKey] ?: @{}) mutableCopy];
    _stickRadius = kStickRadius;
    _selected = ExfilRoleNone;

    _stickBase = ExfilGlassView(kStickRadius);
    _stickBase.translatesAutoresizingMaskIntoConstraints = YES;
    _stickBase.userInteractionEnabled = NO;
    _stickBase.bounds = CGRectMake(0, 0, kStickRadius * 2, kStickRadius * 2);
    [self addSubview:_stickBase];
    _stickKnob = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 62, 62)];
    _stickKnob.backgroundColor = [Utils exfilKhaki];
    _stickKnob.layer.cornerRadius = 31;
    _stickKnob.userInteractionEnabled = NO;
    _stickKnob.layer.shadowColor = UIColor.blackColor.CGColor;
    _stickKnob.layer.shadowOpacity = 0.45;
    _stickKnob.layer.shadowRadius = 10;
    _stickKnob.layer.shadowOffset = CGSizeMake(0, 4);
    _stickKnob.layer.borderWidth = 1;
    _stickKnob.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.35].CGColor;
    [self addSubview:_stickKnob];

    _buttons = [@{
        @(ExfilRoleFire):     [self buttonWithTitle:@"FIRE" symbol:nil radius:52],
        @(ExfilRoleFireLeft): [self buttonWithTitle:@"FIRE" symbol:nil radius:38],
        @(ExfilRoleAds):      [self buttonWithTitle:@"ADS" symbol:nil radius:38],
        @(ExfilRoleJump):     [self buttonWithTitle:nil symbol:@"chevron.up.2" radius:30],
        @(ExfilRoleCrouch):   [self buttonWithTitle:nil symbol:@"chevron.down.2" radius:30],
        @(ExfilRoleReload):   [self buttonWithTitle:nil symbol:@"arrow.triangle.2.circlepath" radius:30],
        @(ExfilRoleInteract): [self buttonWithTitle:nil symbol:@"hand.raised.fill" radius:28],
        @(ExfilRoleTab):      [self buttonWithTitle:@"TAB" symbol:nil radius:28],
        @(ExfilRoleScope):    [self buttonWithTitle:nil symbol:@"plus.magnifyingglass" radius:26],
        @(ExfilRoleMode):     [self buttonWithTitle:@"MODE" symbol:nil radius:26],
    } mutableCopy];
    for (UIView* b in _buttons.allValues) {
        [self addSubview:b];
    }
    NSMutableDictionary* radii = [NSMutableDictionary dictionary];
    for (NSNumber* role in _buttons) radii[role] = @(_buttons[role].bounds.size.width / 2);
    _baseRadius = radii;
    [self buildEditBar];
    [self reloadCustomButtons];
    // Lock badge shown while ADS is locked on
    UIView* ads = _buttons[@(ExfilRoleAds)];
    _adsLock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill" withConfiguration:ExfilSymbolConfig(11)]];
    _adsLock.tintColor = [Utils exfilInk];
    _adsLock.backgroundColor = [Utils exfilFlare];
    _adsLock.contentMode = UIViewContentModeCenter;
    _adsLock.frame = CGRectMake(0, 0, 22, 22);
    _adsLock.layer.cornerRadius = 11;
    _adsLock.clipsToBounds = YES;
    _adsLock.hidden = YES;
    [self addSubview:_adsLock];
    (void)ads;
    // A small key label under every bindable button
    for (NSNumber* role in _buttons) {
        if (ExfilRoleIsBindable(role.integerValue) && role.integerValue < kExfilCustomRoleBase) [self addKeyLabelForRole:role.integerValue];
    }
    [self reloadBindingLabels];
    [self applyExfilLook];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(exfilLookChanged) name:ExfilLookChangedNotification object:nil];
    return self;
}

- (void) dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void) exfilLookChanged {
    [self applyExfilLook];
    [self setNeedsLayout];
}

/// Glass (the default), solid, or outline buttons, in the chosen accent
- (void) applyExfilLook {
    NSInteger style = [Utils exfilPadStyle];
    NSMutableArray<UIVisualEffectView*>* views = [NSMutableArray array];
    for (UIView* b in _buttons.allValues) if ([b isKindOfClass:[UIVisualEffectView class]]) [views addObject:(UIVisualEffectView*)b];
    if ([_stickBase isKindOfClass:[UIVisualEffectView class]]) [views addObject:(UIVisualEffectView*)_stickBase];
    for (UIVisualEffectView* v in views) {
        UIView* sheen = nil;
        for (UIView* sub in v.contentView.subviews) if ([sub isKindOfClass:[ExfilSheenView class]]) sheen = sub;
        switch (style) {
            case 1:   // solid
                v.effect = nil;
                v.backgroundColor = [Utils exfilShade:1.6];
                v.layer.borderWidth = 1;
                v.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.35].CGColor;
                sheen.hidden = YES;
                break;
            case 2:   // outline
                v.effect = nil;
                v.backgroundColor = [UIColor colorWithWhite:0 alpha:0.12];
                v.layer.borderWidth = 2;
                v.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.85].CGColor;
                sheen.hidden = YES;
                break;
            default: {  // glass
                UIVisualEffect* effect;
                if (@available(iOS 26.0, *)) {
                    UIGlassEffect* glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
                    glass.tintColor = [Utils exfilSurfaceWithAlpha:0.55];
                    glass.interactive = YES;
                    effect = glass;
                } else {
                    effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark];
                }
                if (v.effect == nil) v.effect = effect;
                v.backgroundColor = UIColor.clearColor;
                v.layer.borderWidth = 0.75;
                v.layer.borderColor = [Utils exfilHairline].CGColor;
                sheen.hidden = NO;
                break;
            }
        }
        if (_editing && v != (UIVisualEffectView*)_stickBase) {
            v.layer.borderWidth = MAX(v.layer.borderWidth, 1);
            v.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.8].CGColor;
        }
        UIView* fill = [v viewWithTag:1];
        fill.backgroundColor = [Utils exfilKhaki];
    }
    _stickKnob.backgroundColor = [Utils exfilKhaki];
}

- (void) addKeyLabelForRole:(NSInteger)role {
    UILabel* label = [[UILabel alloc] init];
    label.font = [Utils exfilFontOfSize:12];
    label.textColor = [[Utils exfilBone] colorWithAlphaComponent:0.85];
    label.textAlignment = NSTextAlignmentCenter;
    label.tag = 7000 + role;
    label.userInteractionEnabled = NO;
    [self addSubview:label];
}

/// Rebuild the buttons you added (after adding, renaming or deleting one)
- (void) reloadCustomButtons {
    for (NSNumber* role in [_buttons.allKeys copy]) {
        if (role.integerValue < kExfilCustomRoleBase) continue;
        [_buttons[role] removeFromSuperview];
        [[self viewWithTag:7000 + role.integerValue] removeFromSuperview];
        [_buttons removeObjectForKey:role];
        [_baseRadius removeObjectForKey:role];
    }
    NSArray* list = ExfilCustomButtons();
    for (NSUInteger i = 0; i < list.count; i++) {
        NSInteger role = kExfilCustomRoleBase + i;
        NSString* label = [list[i][@"label"] uppercaseString];
        UIView* b = [self buttonWithTitle:label symbol:nil radius:28];
        UILabel* ink = [b viewWithTag:2];
        if ([ink isKindOfClass:[UILabel class]]) {
            ink.adjustsFontSizeToFitWidth = YES;
            ink.minimumScaleFactor = 0.5;
        }
        [self addSubview:b];
        _buttons[@(role)] = b;
        _baseRadius[@(role)] = @28;
        [self addKeyLabelForRole:role];
        if (_editing) {
            b.layer.borderWidth = 1;
            b.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.8].CGColor;
        }
    }
    if (_editBar) [self bringSubviewToFront:_editBar];
    [self reloadBindingLabels];
    if (_stickKnob != nil) [self applyExfilLook];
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
        label.attributedText = [[NSAttributedString alloc] initWithString:title attributes:@{ NSKernAttributeName: @1.2 }];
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
    _buttons[@(ExfilRoleScope)].center    = CGPointMake(right - 310, bottom - 150);
    _buttons[@(ExfilRoleMode)].center     = CGPointMake(right - 130, bottom - 375);
    // Left FIRE sits above the joystick so the right thumb is free to look
    _buttons[@(ExfilRoleFireLeft)].center = CGPointMake(MAX(safe.left, 12) + 70, bottom - 330);

    // Buttons you added start in a row across the upper middle
    for (NSNumber* role in _buttons) {
        NSInteger i = role.integerValue - kExfilCustomRoleBase;
        if (i < 0) continue;
        _buttons[role].center = CGPointMake(W * 0.5 - 105 + (i % 4) * 70, H * 0.3 + (i / 4) * 72);
    }

    // Your layout: saved positions and sizes override the defaults
    for (NSNumber* role in _buttons) {
        [self applySizeForRole:role.integerValue];
        NSDictionary* here = ExfilPlaceHere(_layout[ExfilLayoutName(role.integerValue)], self.bounds.size, safe, NO);
        if (here != nil) _buttons[role].center = ExfilPlaceCenter(here, self.bounds.size, _buttons[role].bounds.size);
    }
    [self applySizeForRole:ExfilRoleStick];

    for (NSNumber* role in _buttons) {
        UILabel* label = [self viewWithTag:7000 + role.integerValue];
        if (![label isKindOfClass:[UILabel class]]) continue;
        UIView* b = _buttons[role];
        [label sizeToFit];
        label.center = CGPointMake(b.center.x, b.center.y + b.bounds.size.height / 2 + 9);
    }
    UIView* ads = _buttons[@(ExfilRoleAds)];
    _adsLock.center = CGPointMake(ads.center.x + ads.bounds.size.width * 0.37, ads.center.y - ads.bounds.size.height * 0.37);
    [self layoutEditBar];
    if (![_roles.objectEnumerator.allObjects containsObject:@(ExfilRoleStick)]) {
        [self restStick];
    }
}

// Where the joystick waits when nobody is touching it
- (void) restStick {
    UIEdgeInsets safe = self.safeAreaInsets;
    NSDictionary* here = ExfilPlaceHere(_layout[ExfilLayoutName(ExfilRoleStick)], self.bounds.size, safe, NO);
    if (here != nil) {
        _stickCenter = ExfilPlaceCenter(here, self.bounds.size, _stickBase.bounds.size);
    } else {
        _stickCenter = CGPointMake(MAX(safe.left, 12) + 150, self.bounds.size.height - MAX(safe.bottom, 12) - 150);
    }
    _stickBase.center = _stickCenter;
    _stickKnob.center = _stickCenter;
    CGFloat look = _editing ? 1 : [Utils exfilPadOpacity];
    _stickBase.alpha = _editing ? 1 : 0.55 * look;
    _stickKnob.alpha = _editing ? 1 : 0.72 * look;
    for (UIView* b in _buttons.allValues) b.alpha = look;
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

- (void) setButton:(ExfilCombatRole)role pressed:(BOOL)pressed {
    UIView* b = _buttons[@(role)];
    UIView* fill = [b viewWithTag:1];
    UIView* ink = [b viewWithTag:2];
    UIColor* color = pressed ? [Utils exfilInk] : [Utils exfilBone];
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
    CGFloat clamped = MIN(dist, _stickRadius);
    CGFloat ux = dist > 0 ? dx / dist : 0, uy = dist > 0 ? dy / dist : 0;
    _stickKnob.center = CGPointMake(_stickCenter.x + ux * clamped, _stickCenter.y + uy * clamped);

    BOOL active = clamped > _stickRadius * 0.22;
    [self key:kVK_W down:active && uy < -0.38];
    [self key:kVK_S down:active && uy > 0.38];
    [self key:kVK_A down:active && ux < -0.38];
    [self key:kVK_D down:active && ux > 0.38];

    // Push the stick fully forward to sprint
    BOOL sprint = dist > _stickRadius * 1.05 && uy < -0.85;
    if (sprint != _sprinting) {
        _sprinting = sprint;
        [self key:kVK_SHIFT down:sprint];
        [Utils exfilImpact:UIImpactFeedbackStyleMedium];
        _stickBase.layer.borderColor = (sprint ? [Utils exfilFlare] : [Utils exfilHairline]).CGColor;
        _stickBase.layer.borderWidth = sprint ? 2 : 0.5;
    }
}

- (void) releaseStick {
    for (NSNumber* k in @[@(kVK_W), @(kVK_A), @(kVK_S), @(kVK_D), @(kVK_SHIFT)]) {
        [self key:k.shortValue down:NO];
    }
    _sprinting = NO;
    [self applyExfilLook];   // back to the chosen style's border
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
    if (_editing) {
        [self editTouchBegan:touches.anyObject];
        return;
    }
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
        if (role >= kExfilCustomRoleBase) {
            [self pressBound:role touch:t];
            continue;
        }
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
            case ExfilRoleJump:
            case ExfilRoleReload:
            case ExfilRoleInteract:
            case ExfilRoleScope:
            case ExfilRoleMode:
                [self pressBound:role touch:t];
                break;
            case ExfilRoleTab:
                [Utils exfilImpact:UIImpactFeedbackStyleMedium];
                [self setButton:role pressed:YES];
                break;
            default:
                break;
        }
    }
}

- (void) touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (_editing) {
        if ([touches containsObject:_editTouch]) [self editTouchMoved:_editTouch];
        return;
    }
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

/// The small buttons and your own: held down for as long as they're touched
- (void) pressBound:(NSInteger)role touch:(UITouch*)t {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self setButton:role pressed:YES];
    NSDictionary* binding = ExfilBinding(role);
    if (binding != nil) [_held press:binding for:[NSValue valueWithNonretainedObject:t]];
    else if (self.onToast) self.onToast([NSString stringWithFormat:@"%@ HAS NO KEY · USE THE LAYOUT BUTTON", ExfilRoleName(role)]);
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
        if (role >= kExfilCustomRoleBase) {
            [self setButton:role pressed:NO];
            [_held lift:[NSValue valueWithNonretainedObject:t]];
            continue;
        }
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
            case ExfilRoleJump:
            case ExfilRoleReload:
            case ExfilRoleInteract:
            case ExfilRoleScope:
            case ExfilRoleMode:
                [self setButton:role pressed:NO];
                [_held lift:[NSValue valueWithNonretainedObject:t]];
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

- (void) touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (_editing) { if ([touches containsObject:_editTouch]) { _editTouch = nil; [self saveLayout]; } return; }
    [self endTouches:touches];
}
- (void) touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (_editing) { _editTouch = nil; [self saveLayout]; return; }
    [self endTouches:touches];
}

#pragma mark Layout editing

- (CGFloat) scaleForRole:(NSInteger)role {
    NSNumber* scale = _layout[ExfilLayoutName(role)][@"s"];
    // Your size for this control, times the size picked for the whole controller
    return (scale ? MIN(MAX(scale.doubleValue, 0.6), 1.8) : 1.0) * [Utils exfilPadScale];
}

- (UIView*) viewForRole:(NSInteger)role {
    return role == ExfilRoleStick ? _stickBase : _buttons[@(role)];
}

/// Resize a control to its base size x its layout scale
- (void) applySizeForRole:(NSInteger)role {
    CGFloat scale = [self scaleForRole:role];
    if (role == ExfilRoleStick) {
        _stickRadius = kStickRadius * scale;
        _stickBase.bounds = CGRectMake(0, 0, _stickRadius * 2, _stickRadius * 2);
        _stickBase.layer.cornerRadius = _stickRadius;
        CGFloat knob = 62 * scale;
        _stickKnob.bounds = CGRectMake(0, 0, knob, knob);
        _stickKnob.layer.cornerRadius = knob / 2;
        return;
    }
    UIVisualEffectView* b = (UIVisualEffectView*)_buttons[@(role)];
    CGFloat r = [_baseRadius[@(role)] doubleValue] * scale;
    if (fabs(b.bounds.size.width - r * 2) < 0.5) return;
    CGAffineTransform t = b.transform;
    b.transform = CGAffineTransformIdentity;
    b.bounds = CGRectMake(0, 0, r * 2, r * 2);
    b.layer.cornerRadius = r;
    UIView* fill = [b viewWithTag:1];
    UIView* ink = [b viewWithTag:2];
    fill.frame = b.bounds;
    ink.frame = b.bounds;
    if ([ink isKindOfClass:[UILabel class]]) {
        CGFloat base = [_baseRadius[@(role)] doubleValue] > 45 ? 24 : 19;
        ((UILabel*)ink).font = [Utils exfilFontOfSize:base * scale];
    } else if ([ink isKindOfClass:[UIImageView class]]) {
        UIImageView* icon = (UIImageView*)ink;
        icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:17 * scale weight:UIImageSymbolWeightSemibold];
    }
    b.transform = t;
}

- (void) buildEditBar {
    UIVisualEffectView* bar = ExfilPanelView();
    bar.translatesAutoresizingMaskIntoConstraints = YES;
    bar.hidden = YES;

    _editHint = [[UILabel alloc] init];
    _editHint.font = [Utils exfilFontOfSize:17];
    _editHint.textColor = [Utils exfilKhaki];
    _editHint.text = @"DRAG TO MOVE · TAP ONE TO RESIZE";

    _sizeSlider = [[UISlider alloc] init];
    _sizeSlider.minimumValue = 0.6;
    _sizeSlider.maximumValue = 1.8;
    _sizeSlider.value = 1;
    _sizeSlider.enabled = NO;
    _sizeSlider.minimumValueImage = [UIImage systemImageNamed:@"circle.fill" withConfiguration:ExfilSymbolConfig(7)];
    _sizeSlider.maximumValueImage = [UIImage systemImageNamed:@"circle.fill" withConfiguration:ExfilSymbolConfig(15)];
    _sizeSlider.tintColor = [Utils exfilKhaki];
    [_sizeSlider addTarget:self action:@selector(sizeChanged:) forControlEvents:UIControlEventValueChanged];
    [_sizeSlider.widthAnchor constraintEqualToConstant:170].active = YES;

    UIButton* (^pill)(NSString*, SEL, BOOL) = ^UIButton* (NSString* title, SEL action, BOOL primary) {
        UIButton* button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setTitle:title forState:UIControlStateNormal];
        button.titleLabel.font = [Utils exfilFontOfSize:18];
        [button setTitleColor:primary ? [Utils exfilInk] : [Utils exfilBone] forState:UIControlStateNormal];
        button.backgroundColor = primary ? [Utils exfilKhaki] : [UIColor colorWithWhite:1 alpha:0.08];
        button.layer.cornerRadius = [Utils exfilSmallCorner];
        button.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
        [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
        return button;
    };
    _keyButton = pill(@"KEY", @selector(rebindSelected), NO);
    _deleteButton = pill(@"DELETE", @selector(deleteSelected), NO);
    [_deleteButton setTitleColor:[UIColor colorWithRed:0.95 green:0.45 blue:0.4 alpha:1] forState:UIControlStateNormal];
    _keyButton.hidden = YES;
    _deleteButton.hidden = YES;
    UIStackView* top = [[UIStackView alloc] initWithArrangedSubviews:@[_editHint, _sizeSlider]];
    top.spacing = 14;
    top.alignment = UIStackViewAlignmentCenter;
    UIStackView* bottom = [[UIStackView alloc] initWithArrangedSubviews:@[
        _keyButton, _deleteButton, pill(@"+ ADD BUTTON", @selector(addTapped), NO),
        pill(@"RESET", @selector(resetLayout), NO), pill(@"DONE", @selector(doneEditing), YES),
    ]];
    bottom.spacing = 10;
    bottom.alignment = UIStackViewAlignmentCenter;
    UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[top, bottom]];
    row.axis = UILayoutConstraintAxisVertical;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [bar.contentView addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:bar.contentView.topAnchor constant:8],
        [row.bottomAnchor constraintEqualToAnchor:bar.contentView.bottomAnchor constant:-8],
        [row.leadingAnchor constraintEqualToAnchor:bar.contentView.leadingAnchor constant:18],
        [row.trailingAnchor constraintEqualToAnchor:bar.contentView.trailingAnchor constant:-10],
    ]];
    _editBar = bar;
    [self addSubview:bar];
}

- (void) layoutEditBar {
    if (_editBar.hidden) return;
    CGSize size = [_editBar systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    _editBar.bounds = CGRectMake(0, 0, size.width, size.height);
    _editBar.center = CGPointMake(self.bounds.size.width / 2, self.safeAreaInsets.top + 16 + size.height / 2);
    [self bringSubviewToFront:_editBar];
}

- (void) setEditingLayout:(BOOL)editing {
    if (editing == _editing) return;
    if (editing) [self releaseAll];
    _editing = editing;
    _editBar.hidden = !editing;
    [self selectRole:ExfilRoleNone];
    [self applyExfilLook];   // the chosen style, with an accent outline while editing
    if (editing) {
        _stickBase.layer.borderWidth = MAX(_stickBase.layer.borderWidth, 1);
        _stickBase.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.8].CGColor;
    }
    [self restStick];
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

- (void) selectRoleForEditing:(NSInteger)role { [self selectRole:role]; }

- (CGRect) viewFrameForRole:(NSInteger)role {
    UIView* v = [self viewForRole:role];
    return v ? v.frame : CGRectMake(self.bounds.size.width / 2, self.bounds.size.height / 3, 1, 1);
}

- (void) addTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    if (self.onAddButton) self.onAddButton();
}

- (void) rebindSelected {
    if (_selected == ExfilRoleNone || !ExfilRoleIsBindable(_selected) || !self.onBind) return;
    self.onBind(_selected, ExfilRoleName(_selected), [self viewForRole:_selected].frame);
}

- (void) deleteSelected {
    if (_selected < kExfilCustomRoleBase) return;
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    NSMutableArray* list = [ExfilCustomButtons() mutableCopy];
    NSInteger i = _selected - kExfilCustomRoleBase;
    if (i < (NSInteger)list.count) {
        [_layout removeObjectForKey:ExfilLayoutName(_selected)];
        [list removeObjectAtIndex:i];
        ExfilSaveCustomButtons(list);
        [self saveLayout];
    }
    _selected = ExfilRoleNone;
    [self reloadCustomButtons];
    [self selectRole:ExfilRoleNone];
    [self setNeedsLayout];
}

- (void) selectRole:(NSInteger)role {
    if (_selected != ExfilRoleNone && [self viewForRole:_selected] != nil) {
        UIView* old = [self viewForRole:_selected];
        old.layer.borderWidth = 1;
        old.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.8].CGColor;
    }
    _selected = role;
    _keyButton.hidden = !(role != ExfilRoleNone && ExfilRoleIsBindable(role));
    _deleteButton.hidden = role < kExfilCustomRoleBase;
    if (role == ExfilRoleNone) {
        _sizeSlider.enabled = NO;
        _editHint.text = @"DRAG TO MOVE · TAP ONE TO RESIZE";
        [self setNeedsLayout];
        return;
    }
    UIView* view = [self viewForRole:role];
    [self bringSubviewToFront:view];
    if (role == ExfilRoleStick) [self bringSubviewToFront:_stickKnob];
    UIView* keyLabel = [self viewWithTag:7000 + role];
    if (keyLabel != nil) [self bringSubviewToFront:keyLabel];
    [self bringSubviewToFront:_editBar];
    view.layer.borderWidth = 2.5;
    view.layer.borderColor = [Utils exfilFlare].CGColor;
    _sizeSlider.enabled = YES;
    _sizeSlider.value = [self scaleForRole:role];
    NSString* name = role == ExfilRoleStick ? @"JOYSTICK"
        : role >= kExfilCustomRoleBase ? ExfilRoleName(role)
        : [ExfilLayoutName(role) stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    _editHint.text = [NSString stringWithFormat:@"%@ · SIZE", name];
    [self setNeedsLayout];
}

- (NSInteger) editRoleAtPoint:(CGPoint)p {
    NSInteger best = ExfilRoleNone;
    CGFloat bestDistance = CGFLOAT_MAX;
    for (NSNumber* role in _buttons) {
        UIView* b = _buttons[role];
        CGFloat d = hypot(p.x - b.center.x, p.y - b.center.y);
        if (d <= b.bounds.size.width / 2 + 8 && d < bestDistance) { best = role.integerValue; bestDistance = d; }
    }
    if (best == ExfilRoleNone && hypot(p.x - _stickBase.center.x, p.y - _stickBase.center.y) <= _stickRadius + 8) {
        best = ExfilRoleStick;
    }
    return best;
}

- (void) editTouchBegan:(UITouch*)t {
    CGPoint p = [t locationInView:self];
    NSInteger role = [self editRoleAtPoint:p];
    [self selectRole:role];
    if (role == ExfilRoleNone) return;
    [Utils exfilSelectionTick];
    _editTouch = t;
    UIView* view = [self viewForRole:role];
    _dragOffset = CGPointMake(view.center.x - p.x, view.center.y - p.y);
}

- (void) editTouchMoved:(UITouch*)t {
    if (_selected == ExfilRoleNone) return;
    CGPoint p = [t locationInView:self];
    UIView* view = [self viewForRole:_selected];
    CGFloat r = view.bounds.size.width / 2;
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    CGPoint c = CGPointMake(MIN(MAX(p.x + _dragOffset.x, r), W - r), MIN(MAX(p.y + _dragOffset.y, r), H - r));
    NSMutableDictionary* entry = ExfilStamp(_layout[ExfilLayoutName(_selected)], self.bounds.size, self.safeAreaInsets);
    entry[@"x"] = @(c.x / W);
    entry[@"y"] = @(c.y / H);
    _layout[ExfilLayoutName(_selected)] = entry;
    if (_selected == ExfilRoleStick) [self restStick];
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

- (void) sizeChanged:(UISlider*)slider {
    if (_selected == ExfilRoleNone) return;
    NSMutableDictionary* entry = [(_layout[ExfilLayoutName(_selected)] ?: @{}) mutableCopy];
    entry[@"s"] = @(round(slider.value * 20) / 20.0);
    _layout[ExfilLayoutName(_selected)] = entry;
    [self applySizeForRole:_selected];
    if (_selected == ExfilRoleStick) [self restStick];
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [self saveLayout];
}

- (void) saveLayout {
    [[NSUserDefaults standardUserDefaults] setObject:_layout forKey:kExfilLayoutKey];
}

- (void) resetLayout {
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [_layout removeAllObjects];
    [self saveLayout];
    [self selectRole:ExfilRoleNone];
    [UIView animateWithDuration:0.3 animations:^{
        [self setNeedsLayout];
        [self layoutIfNeeded];
        [self restStick];
    }];
}

- (void) doneEditing {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self saveLayout];
    [self setEditingLayout:NO];
    if (self.onEditDone) self.onEditDone();
}

- (void) reloadBindingLabels {
    for (NSNumber* role in _buttons) {
        UILabel* label = [self viewWithTag:7000 + role.integerValue];
        if (![label isKindOfClass:[UILabel class]]) continue;
        NSDictionary* b = ExfilBinding(role.integerValue);
        label.text = ExfilBindingLabel(b);
        label.textColor = b ? [[Utils exfilBone] colorWithAlphaComponent:0.85] : [Utils exfilFlare];
    }
    [self setNeedsLayout];
}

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
    [_held releaseAll];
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

#pragma mark - Exfil shared editor helpers (stream and Settings)

/// Present once any alert that's still closing has gone, from the top-most screen
static void ExfilPresent(UIViewController* host, UIViewController* vc, int attempt) {
    UIViewController* top = host;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    if ((top.presentedViewController || top.isBeingPresented || top.isBeingDismissed) && attempt < 20) {
        __weak UIViewController* weakHost = host;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (weakHost) ExfilPresent(weakHost, vc, attempt + 1);
        });
        return;
    }
    [top presentViewController:vc animated:YES completion:nil];
}

static void ExfilAskKey(UIViewController* host, int mods, NSString* name, void (^done)(NSDictionary*), void (^toast)(NSString*)) {
    NSString* prefix = (mods & MODIFIER_ALT) ? @"Alt + " : (mods & MODIFIER_CTRL) ? @"Ctrl + " : (mods & MODIFIER_SHIFT) ? @"Shift + " : @"";
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@%@", prefix, name]
                                                                   message:@"Type a letter or number, or a key name: SPACE, TAB, ESC, ENTER, CTRL, SHIFT, ALT, CAPS, F1–F12."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.placeholder = @"e.g. B, 4, F5, SPACE";
        field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
        int vk = ExfilParseKeyName(alert.textFields.firstObject.text ?: @"");
        if (vk == 0) {
            if (toast) toast(@"UNKNOWN KEY · TRY AGAIN");
            return;
        }
        done(@{ @"type": @"key", @"vk": @(vk), @"mods": @(mods) });
    }]];
    ExfilPresent(host, alert, 0);
}

/// What a button should press. `canReset` adds "Reset to default", which saves nil.
static void ExfilPresentBindSheet(UIViewController* host, UIView* source, CGRect frame, NSString* name, NSString* message, BOOL canReset,
                                  void (^save)(NSDictionary*), void (^toast)(NSString*)) {
    UIAlertController* sheet = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"BIND %@", name]
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak UIViewController* weakHost = host;
    void (^askKey)(int) = ^(int mods) {
        if (weakHost) ExfilAskKey(weakHost, mods, name, save, toast);
    };
    [sheet addAction:[UIAlertAction actionWithTitle:@"Key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(0); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Alt + key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(MODIFIER_ALT); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Ctrl + key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(MODIFIER_CTRL); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Shift + key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(MODIFIER_SHIFT); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Mouse wheel up" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(@{ @"type": @"wheelUp" }); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Mouse wheel down" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(@{ @"type": @"wheelDown" }); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Middle mouse button" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(@{ @"type": @"mmb" }); }]];
    if (canReset) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Reset to default" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* a) { save(nil); }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = source;
    sheet.popoverPresentationController.sourceRect = frame;
    ExfilPresent(host, sheet, 0);
}

static void ExfilPresentBindPicker(UIViewController* host, UIView* source, NSInteger role, CGRect frame, void (^toast)(NSString*)) {
    NSString* name = ExfilRoleName(role);
    NSString* message = role == ExfilRoleScope
        ? @"Pick what this button presses. Use the key you set for scope magnification in Tarkov's Settings → Controls."
        : @"Pick what this button presses in Tarkov.";
    ExfilPresentBindSheet(host, source, frame, name, message, role < kExfilCustomRoleBase, ^(NSDictionary* binding) {
        ExfilSetBinding(role, binding);
        if ([source isKindOfClass:[ExfilCombatOverlay class]]) [(ExfilCombatOverlay*)source reloadBindingLabels];
        if (toast) toast([NSString stringWithFormat:@"%@ → %@", name, ExfilBindingLabel(ExfilBinding(role))]);
    }, toast);
}

/// "+ ADD BUTTON": name it, then pick what it presses
static void ExfilPresentAddButton(UIViewController* host, ExfilCombatOverlay* overlay, void (^toast)(NSString*)) {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"NEW BUTTON"
                                                                   message:@"A short name for the button (up to 6 letters), e.g. HEAL, NADE, LEAN."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.placeholder = @"NAME";
        field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak UIViewController* weakHost = host;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Next" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
        NSString* label = [[alert.textFields.firstObject.text ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] uppercaseString];
        if (label.length == 0) label = @"BTN";
        if (label.length > 6) label = [label substringToIndex:6];
        NSMutableArray* list = [ExfilCustomButtons() mutableCopy];
        [list addObject:@{ @"id": NSUUID.UUID.UUIDString, @"label": label }];
        ExfilSaveCustomButtons(list);
        [overlay reloadCustomButtons];
        NSInteger role = kExfilCustomRoleBase + list.count - 1;
        [overlay selectRoleForEditing:role];
        [overlay setNeedsLayout];
        [overlay layoutIfNeeded];
        if (weakHost) {
            // Straight on to choosing its key, once the name alert has closed
            ExfilPresentBindPicker(weakHost, overlay, role, [overlay viewFrameForRole:role], toast);
        }
    }]];
    [host presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Combat Controls editor (Settings)

@implementation ExfilCombatEditorViewController {
    ExfilCombatOverlay* _overlay;
    UILabel* _note;
    UIView* _turnPrompt; // iPad in portrait: the layout is for landscape, so ask to turn it
}

- (void) viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    [Utils applyExfilBackgroundToView:self.view];

    _note = [[UILabel alloc] init];
    _note.text = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad
        ? @"COMBAT CONTROLS · USED IN LANDSCAPE · IN A RAID, USE THE LAYOUT BUTTON"
        : @"COMBAT CONTROLS · USED UNFOLDED, IN LANDSCAPE · IN A RAID, USE THE LAYOUT BUTTON";
    _note.font = [Utils exfilFontOfSize:15];
    _note.textColor = [[Utils exfilBone] colorWithAlphaComponent:0.45];
    _note.textAlignment = NSTextAlignmentCenter;
    _note.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_note];
    [NSLayoutConstraint activateConstraints:@[
        [_note.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_note.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-6],
    ]];

    _overlay = [[ExfilCombatOverlay alloc] initWithFrame:self.view.bounds];
    _overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_overlay];

    __weak typeof(self) weakSelf = self;
    __weak ExfilCombatOverlay* weakOverlay = _overlay;
    _overlay.onBind = ^(NSInteger role, NSString* name, CGRect frame) {
        if (weakSelf) ExfilPresentBindPicker(weakSelf, weakOverlay, role, frame, nil);
    };
    _overlay.onAddButton = ^{
        if (weakSelf) ExfilPresentAddButton(weakSelf, weakOverlay, nil);
    };
    _overlay.onEditDone = ^{
        [weakSelf dismissViewControllerAnimated:YES completion:nil];
    };

    // iPads don't lock this screen to landscape (they rotate freely), so in
    // portrait show a prompt instead of a layout that wouldn't match a raid
    _turnPrompt = [[UIView alloc] init];
    _turnPrompt.translatesAutoresizingMaskIntoConstraints = NO;
    _turnPrompt.hidden = YES;
    [self.view addSubview:_turnPrompt];
    UIImageView* icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"rotate.right"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:54 weight:UIImageSymbolWeightLight]]];
    icon.tintColor = [Utils exfilKhaki];
    UILabel* title = [[UILabel alloc] init];
    title.attributedText = [[NSAttributedString alloc] initWithString:@"TURN SIDEWAYS TO EDIT" attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:30], NSForegroundColorAttributeName: [Utils exfilBone], NSKernAttributeName: @2.5 }];
    UILabel* detail = [[UILabel alloc] init];
    detail.text = @"Combat controls are used in landscape, so the layout is edited that way too.";
    detail.font = [Utils exfilBodyFontOfSize:17];
    detail.textColor = [[Utils exfilBone] colorWithAlphaComponent:0.65];
    detail.numberOfLines = 0;
    detail.textAlignment = NSTextAlignmentCenter;
    UIButtonConfiguration* closeConfig = [UIButtonConfiguration filledButtonConfiguration];
    closeConfig.baseBackgroundColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.14];
    closeConfig.baseForegroundColor = [Utils exfilKhaki];
    closeConfig.background.strokeColor = [Utils exfilHairline];
    closeConfig.background.strokeWidth = 0.75;
    closeConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    closeConfig.contentInsets = NSDirectionalEdgeInsetsMake(10, 22, 10, 22);
    closeConfig.attributedTitle = [[NSAttributedString alloc] initWithString:@"CLOSE" attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:18], NSKernAttributeName: @1.2 }];
    UIButton* close = [UIButton buttonWithConfiguration:closeConfig primaryAction:[UIAction actionWithHandler:^(UIAction* a) {
        [weakSelf dismissViewControllerAnimated:YES completion:nil];
    }]];
    UIStackView* stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, title, detail, close]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 14;
    [stack setCustomSpacing:26 afterView:detail];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [_turnPrompt addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [_turnPrompt.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_turnPrompt.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_turnPrompt.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_turnPrompt.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [stack.centerXAnchor constraintEqualToAnchor:_turnPrompt.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:_turnPrompt.centerYAnchor],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:420],
        [detail.widthAnchor constraintLessThanOrEqualToConstant:420],
    ]];
}

- (void) viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [Utils layoutExfilBackgroundInView:self.view];
    BOOL portrait = self.view.bounds.size.height > self.view.bounds.size.width;
    _turnPrompt.hidden = !portrait;
    _overlay.hidden = portrait;
    _note.hidden = portrait;
}

- (void) viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [_overlay setEditingLayout:YES];
}

- (UIInterfaceOrientationMask) supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (UIInterfaceOrientation) preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationLandscapeRight; }
- (BOOL) prefersStatusBarHidden { return YES; }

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

// Showing or hiding the strip gives its room in the tray to the trackpad or takes it back
- (void) setHidden:(BOOL)hidden {
    BOOL changed = hidden != self.hidden;
    [super setHidden:hidden];
    if (changed) [self.superview setNeedsLayout];
}

- (instancetype) init {
    self = [super initWithFrame:CGRectZero];
    _glass = ExfilPanelView();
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
    _track.layer.cornerRadius = [Utils exfilSmallCorner];
    _track.userInteractionEnabled = NO;
    [_glass.contentView addSubview:_track];

    _thumb = [[UIView alloc] init];
    _thumb.backgroundColor = [Utils exfilKhaki];
    _thumb.layer.cornerRadius = [Utils exfilSmallCorner] - 2;
    _thumb.layer.cornerCurve = kCACornerCurveContinuous;
    _thumb.userInteractionEnabled = NO;
    UIImageView* grip = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.up.chevron.down" withConfiguration:ExfilSymbolConfig(13)]];
    grip.tintColor = [[Utils exfilInk] colorWithAlphaComponent:0.9];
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

#pragma mark - Exfil portrait trackpad
//
// A trackpad under the portrait buttons. It only counts the fingers on the
// pad itself, so you can hold CTRL on a button with one thumb and move or
// click with the other. One finger moves the mouse, a tap clicks, hold then
// drag drags, two fingers tap for a right click or slide to scroll.

@interface ExfilTrackpadView : UIView
@end

@implementation ExfilTrackpadView {
    CGPoint _last, _origin;
    CGPoint _remainder;
    CFTimeInterval _lastMoveTime;
    CGFloat _speed;
    BOOL _moved, _dragging;
    NSUInteger _peak;
    NSTimer* _dragTimer;
    UILabel* _label;
    UILabel* _hint;
    ExfilTrackpadBackdrop* _backdrop;   // the theme's artwork, or the photo you chose for it
    UIView* _press;          // tint while dragging
    UITouch* _steering;      // while dragging: the finger that moves the item; another can take over
}

- (instancetype) initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.multipleTouchEnabled = YES;
        [Utils styleExfilPanel:self];
        self.backgroundColor = [UIColor colorWithWhite:1 alpha:0.035];
        _backdrop = [[ExfilTrackpadBackdrop alloc] initWithFrame:CGRectZero];
        [self addSubview:_backdrop];
        _press = [[UIView alloc] init];
        _press.alpha = 0;
        _press.userInteractionEnabled = NO;
        [self addSubview:_press];
        _label = [[UILabel alloc] init];
        _label.attributedText = [[NSAttributedString alloc] initWithString:@"TRACKPAD" attributes:@{
            NSFontAttributeName: [Utils exfilFontOfSize:15], NSKernAttributeName: @3,
            NSForegroundColorAttributeName: [[Utils exfilKhaki] colorWithAlphaComponent:0.35] }];
        _label.textAlignment = NSTextAlignmentCenter;
        _label.userInteractionEnabled = NO;
        [self addSubview:_label];
        _hint = [[UILabel alloc] init];
        _hint.text = @"TAP CLICK · HOLD + DRAG · 2 FINGERS RIGHT-CLICK / SCROLL";
        _hint.font = [Utils exfilBodyFontOfSize:11];
        _hint.textColor = [[Utils exfilBone] colorWithAlphaComponent:0.3];
        _hint.textAlignment = NSTextAlignmentCenter;
        _hint.adjustsFontSizeToFitWidth = YES;
        _hint.minimumScaleFactor = 0.7;
        _hint.userInteractionEnabled = NO;
        [self addSubview:_hint];
        self.accessibilityLabel = @"Trackpad";
        [self applyExfilLook];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applyExfilLook) name:ExfilLookChangedNotification object:nil];
    }
    return self;
}

- (void) dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void) applyExfilLook {
    [_backdrop reload];
    BOOL photo = _backdrop.hasPhoto;
    _press.backgroundColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.14];
    BOOL labels = [Utils exfilTrackpadLabels];
    _label.hidden = !labels;
    // On a picture the words need to be brighter to read
    _label.attributedText = [[NSAttributedString alloc] initWithString:@"TRACKPAD" attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:15], NSKernAttributeName: @3,
        NSForegroundColorAttributeName: [[Utils exfilKhaki] colorWithAlphaComponent:photo ? 0.75 : 0.45] }];
    _hint.textColor = [[Utils exfilBone] colorWithAlphaComponent:photo ? 0.6 : 0.4];
    [self setNeedsLayout];
}

- (void) layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    // So the background editor can show this shape
    if (self.window != nil && !self.hidden) [ExfilTrackpadPhotos padIsShown:self.bounds.size on:self.window.bounds.size];
    for (UIView* v in @[_backdrop, _press]) {
        v.frame = self.bounds;
        v.layer.cornerRadius = self.layer.cornerRadius;
        v.layer.cornerCurve = self.layer.cornerCurve;
        v.clipsToBounds = YES;
    }
    _label.frame = CGRectMake(0, h / 2 - 12, w, 20);
    _hint.frame = CGRectMake(10, h - 20, w - 20, 14);
    _hint.hidden = h < 90 || ![Utils exfilTrackpadLabels];
    [Utils layoutExfilBrackets:self];
}

- (NSSet<UITouch*>*) mine:(UIEvent*)event {
    NSMutableSet* set = [NSMutableSet set];
    for (UITouch* t in [event touchesForView:self]) {
        if (t.phase != UITouchPhaseEnded && t.phase != UITouchPhaseCancelled) [set addObject:t];
    }
    return set;
}

- (CGPoint) centerOf:(NSSet<UITouch*>*)touches {
    CGPoint sum = CGPointZero;
    for (UITouch* t in touches) { CGPoint p = [t locationInView:self]; sum.x += p.x; sum.y += p.y; }
    return touches.count ? CGPointMake(sum.x / touches.count, sum.y / touches.count) : CGPointZero;
}

// Same feel as the full-screen trackpad: precise when slow, faster when you swipe
- (void) movePointerBy:(CGPoint)d {
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat distance = hypot(d.x, d.y);
    CFTimeInterval dt = MAX(now - _lastMoveTime, 1.0 / 240.0);
    if (now - _lastMoveTime > 0.1) _speed = 0;
    _speed = _speed * 0.6 + (distance / dt) * 0.4;
    _lastMoveTime = now;
    CGFloat base = 0.55 * (self.window.screen.scale > 0 ? self.window.screen.scale : 3.0) * [Utils exfilPointerSpeed];
    CGFloat t = MIN(MAX((_speed - 120.0) / 1400.0, 0.0), 1.0);
    CGFloat gain = [Utils exfilPointerAcceleration] ? base * (0.75 + 1.15 * t * t * (3 - 2 * t)) : base * 1.1;
    CGFloat outX = d.x * gain + _remainder.x, outY = d.y * gain + _remainder.y;
    int sx = (int)outX, sy = (int)outY;
    _remainder = CGPointMake(outX - sx, outY - sy);
    if (sx != 0 || sy != 0) ExfilSendMouseMove(sx, sy);
}

- (void) startDrag {
    if (!_moved && !_dragging && _peak == 1) {
        _dragging = YES;
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
        [Utils exfilImpact:UIImpactFeedbackStyleMedium];
        _press.alpha = 1;
    }
}

- (void) touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    NSSet* mine = [self mine:event];
    if (_dragging) {
        // The item stays held, and this finger carries it on
        _steering = touches.anyObject;
        _last = [_steering locationInView:self];
        return;
    }
    if (mine.count == 1 && touches.count == mine.count) {
        _steering = touches.anyObject;
        _moved = NO;
        _peak = 1;
        _remainder = CGPointZero;
        _origin = _last = [self centerOf:mine];
        [_dragTimer invalidate];
        _dragTimer = [NSTimer scheduledTimerWithTimeInterval:0.45 target:self selector:@selector(startDrag) userInfo:nil repeats:NO];
    } else {
        _peak = MAX(_peak, mine.count);
        _origin = _last = [self centerOf:mine];
    }
}

- (void) touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    NSSet* mine = [self mine:event];
    if (_dragging) {
        if (_steering == nil || ![touches containsObject:_steering]) return;
        CGPoint p = [_steering locationInView:self];
        [self movePointerBy:CGPointMake(p.x - _last.x, p.y - _last.y)];
        _last = p;
        return;
    }
    CGPoint c = [self centerOf:mine];
    if (mine.count == 1) {
        [self movePointerBy:CGPointMake(c.x - _last.x, c.y - _last.y)];
    } else if (mine.count >= 2 && c.y != _last.y) {
        LiSendHighResScrollEvent((short)((c.y - _last.y) * 10));
    }
    if (hypot(c.x - _origin.x, c.y - _origin.y) >= 5) {
        _moved = YES;
        if (!_dragging) { [_dragTimer invalidate]; _dragTimer = nil; }
    }
    _last = c;
}

- (void) finishTouches:(NSSet<UITouch*>*)touches event:(UIEvent*)event cancelled:(BOOL)cancelled {
    NSSet* mine = [self mine:event];
    if (mine.count > 0 && _dragging) {
        if (_steering == nil || [touches containsObject:_steering]) {
            _steering = mine.anyObject;
            _last = [_steering locationInView:self];
        }
        return;
    }
    if (mine.count > 0) {
        _last = [self centerOf:mine]; // a finger lifted: carry on from the one still down
        _moved = YES;
        return;
    }
    [_dragTimer invalidate];
    _dragTimer = nil;
    if (_dragging) {
        _dragging = NO;
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    } else if (!_moved && !cancelled) {
        int button = _peak >= 2 ? BUTTON_RIGHT : BUTTON_LEFT;
        [Utils exfilImpact:UIImpactFeedbackStyleLight];
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, button);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, button);
        });
    }
    _press.alpha = 0;
    _peak = 0;
    _steering = nil;
}

- (void) touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { [self finishTouches:touches event:event cancelled:NO]; }
- (void) touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { [self finishTouches:touches event:event cancelled:YES]; }

- (void) releaseAll {
    [_dragTimer invalidate];
    _dragTimer = nil;
    if (_dragging) { _dragging = NO; LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT); }
    _press.alpha = 0;
}
@end

#pragma mark - Exfil portrait buttons
//
// In portrait, a tray under the stream holds a few buttons you choose
// (TAB, ESC, CTRL...), not the full combat controls. Each is bound like a
// combat button and is held down for as long as you touch it, so CTRL or
// SHIFT can be held while you click in the stream. The bar on top resizes
// the tray (and with it the stream above).

static NSString* const kExfilPortraitKey = @"ExfilPortraitButtons";

// Make it yours: the keybind buttons' resting look (subtle, filled, outline)
static UIColor* ExfilMacroRestColor(void) {
    switch ([Utils exfilMacroStyle]) {
        case 1:  return [[Utils exfilKhaki] colorWithAlphaComponent:0.2];
        case 2:  return UIColor.clearColor;
        default: return [UIColor colorWithWhite:1 alpha:0.06];
    }
}
static void ExfilStyleMacroBorder(UIButton* b, BOOL editing) {
    switch ([Utils exfilMacroStyle]) {
        case 1:
            b.layer.borderWidth = 1;
            b.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:editing ? 0.9 : 0.45].CGColor;
            break;
        case 2:
            b.layer.borderWidth = 1.5;
            b.layer.borderColor = [[Utils exfilKhaki] colorWithAlphaComponent:editing ? 1 : 0.75].CGColor;
            break;
        default:
            b.layer.borderWidth = 0.75;
            b.layer.borderColor = (editing ? [[Utils exfilKhaki] colorWithAlphaComponent:0.7] : [Utils exfilHairline]).CGColor;
            break;
    }
}
static CGFloat ExfilMacroTextScale(void) {
    return ((NSNumber*)@[@0.82, @1.0, @1.22][[Utils exfilMacroTextSize]]).doubleValue;
}

static NSDictionary* ExfilKeyBinding(int vk) { return @{ @"type": @"key", @"vk": @(vk), @"mods": @0 }; }

static NSArray<NSDictionary*>* ExfilPortraitButtons(void) {
    NSArray* saved = [[NSUserDefaults standardUserDefaults] arrayForKey:kExfilPortraitKey];
    if (saved != nil) return saved;
    return @[
        @{ @"id": @"tab", @"label": @"TAB", @"binding": ExfilKeyBinding(0x09) },
        @{ @"id": @"esc", @"label": @"ESC", @"binding": ExfilKeyBinding(0x1B) },
        @{ @"id": @"ctrl", @"label": @"CTRL", @"binding": ExfilKeyBinding(0xA2) },
        @{ @"id": @"shift", @"label": @"SHIFT", @"binding": ExfilKeyBinding(0xA0) },
        @{ @"id": @"f", @"label": @"F", @"binding": ExfilKeyBinding(0x46) },
    ];
}

static void ExfilSavePortraitButtons(NSArray<NSDictionary*>* list) {
    [[NSUserDefaults standardUserDefaults] setObject:list forKey:kExfilPortraitKey];
}

static const CGFloat kExfilTrayHandle = 28;

// A tray button set to lock stays held after one tap and lets go on the next.
// Only keys and mouse buttons can be held; wheel and middle click stay one-shot.
static BOOL ExfilTrayItemLocks(NSDictionary* item) {
    if (![item[@"lock"] boolValue]) return NO;
    NSString* type = item[@"binding"][@"type"];
    return [type isEqualToString:@"key"] || [type isEqualToString:@"lmb"] || [type isEqualToString:@"rmb"];
}

@implementation ExfilPortraitTray {
    UIView* _grip;
    UIButton* _editButton;
    UIScrollView* _scroll;
    NSMutableArray<UIButton*>* _buttons;
    UIButton* _addButton;
    BOOL _editing;
    NSMutableDictionary<NSNumber*, NSDictionary*>* _held; // button index -> binding being held
    NSMutableSet<NSNumber*>* _locked;                      // lock buttons that are on (held until tapped again)
    CGFloat _dragStart;
    ExfilTrackpadView* _trackpad;
}

- (instancetype) initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [Utils exfilSurfaceWithAlpha:0.97];
        _held = [NSMutableDictionary dictionary];
        _locked = [NSMutableSet set];
        _buttons = [NSMutableArray array];

        UIView* line = [[UIView alloc] init];
        line.backgroundColor = [Utils exfilHairline];
        line.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        line.frame = CGRectMake(0, 0, frame.size.width, 0.75);
        line.tag = 2;
        [self addSubview:line];

        // The bar on top: drag it to give the stream more or less room
        UIView* handle = [[UIView alloc] init];
        handle.tag = 1;
        [self addSubview:handle];
        _grip = [[UIView alloc] init];
        _grip.backgroundColor = [UIColor colorWithWhite:1 alpha:0.32];
        _grip.layer.cornerRadius = 2.5;
        _grip.userInteractionEnabled = NO;
        [handle addSubview:_grip];
        [handle addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)]];
        handle.accessibilityLabel = @"Drag to resize the stream";

        _editButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _editButton.tintColor = [Utils exfilKhaki];
        [_editButton addTarget:self action:@selector(toggleEditing) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_editButton];
        [self updateEditButton];

        _scroll = [[UIScrollView alloc] init];
        _scroll.showsHorizontalScrollIndicator = NO;
        _scroll.alwaysBounceVertical = NO;
        _scroll.delaysContentTouches = NO;
        [self addSubview:_scroll];

        _addButton = [UIButton buttonWithType:UIButtonTypeCustom];
        [_addButton setImage:[UIImage systemImageNamed:@"plus" withConfiguration:ExfilSymbolConfig(17)] forState:UIControlStateNormal];
        _addButton.tintColor = [Utils exfilKhaki];
        _addButton.layer.cornerRadius = [Utils exfilSmallCorner];
        _addButton.layer.cornerCurve = kCACornerCurveContinuous;
        _addButton.layer.borderWidth = 1;
        _addButton.layer.borderColor = [Utils exfilHairline].CGColor;
        _addButton.accessibilityLabel = @"Add a button";
        [_addButton addTarget:self action:@selector(addTapped) forControlEvents:UIControlEventTouchUpInside];
        [_scroll addSubview:_addButton];

        _trackpad = [[ExfilTrackpadView alloc] initWithFrame:CGRectZero];
        [self addSubview:_trackpad];
        self.multipleTouchEnabled = YES;

        [self reloadButtons];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadButtons) name:ExfilLookChangedNotification object:nil];
    }
    return self;
}

// Any change to the reserved space lays the buttons out again
- (void) setTopReserve:(CGFloat)value { if (_topReserve != value) { _topReserve = value; [self setNeedsLayout]; } }
- (void) setBottomInset:(CGFloat)value { if (_bottomInset != value) { _bottomInset = value; [self setNeedsLayout]; } }
- (void) setScrollSlotWidth:(CGFloat)value { if (_scrollSlotWidth != value) { _scrollSlotWidth = value; [self setNeedsLayout]; } }

- (void) updateEditButton {
    NSString* title = _editing ? @"DONE" : @"EDIT";
    UIButtonConfiguration* config = [UIButtonConfiguration plainButtonConfiguration];
    config.image = _editing ? nil : [UIImage systemImageNamed:@"pencil" withConfiguration:ExfilSymbolConfig(12)];
    config.imagePadding = 5;
    config.contentInsets = NSDirectionalEdgeInsetsMake(4, 10, 4, 12);
    config.baseForegroundColor = [Utils exfilKhaki];
    config.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:13], NSKernAttributeName: @1.5 }];
    _editButton.configuration = config;
    _editButton.accessibilityLabel = _editing ? @"Done editing buttons" : @"Edit buttons";
}

- (void) toggleEditing {
    [self releaseAll];
    _editing = !_editing;
    [self updateEditButton];
    [self reloadButtons];
    if (self.onToast) self.onToast(_editing ? @"TAP A BUTTON TO CHANGE IT" : @"BUTTONS SAVED");
}

- (UIButton*) makeButtonForItem:(NSDictionary*)item index:(NSInteger)index {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = index;
    NSString* label = item[@"label"] ?: @"BTN";
    NSString* bound = ExfilBindingLabel(item[@"binding"]);
    CGFloat k = ExfilMacroTextScale();
    NSMutableAttributedString* title = [[NSMutableAttributedString alloc] initWithString:label attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:16 * k], NSKernAttributeName: @1.0,
        NSForegroundColorAttributeName: [Utils exfilBone] }];
    if (_editing || ![bound isEqualToString:label]) {
        [title appendAttributedString:[[NSAttributedString alloc] initWithString:[@"\n" stringByAppendingString:bound] attributes:@{
            NSFontAttributeName: [Utils exfilBodyFontOfSize:10 * MIN(k, 1.1)],
            NSForegroundColorAttributeName: [[Utils exfilKhaki] colorWithAlphaComponent:0.8] }]];
    }
    b.titleLabel.numberOfLines = 2;
    b.titleLabel.textAlignment = NSTextAlignmentCenter;
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.5;
    [b setAttributedTitle:title forState:UIControlStateNormal];
    b.backgroundColor = ExfilMacroRestColor();
    b.layer.cornerRadius = [Utils exfilSmallCorner];
    b.layer.cornerCurve = kCACornerCurveContinuous;
    ExfilStyleMacroBorder(b, _editing);
    b.accessibilityLabel = [NSString stringWithFormat:@"%@, presses %@", label, bound];
    if (ExfilTrayItemLocks(item)) {
        // A lock button: tap to keep it held, tap again to let go
        UIImageView* badge = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill" withConfiguration:ExfilSymbolConfig(8)]];
        badge.tintColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.75];
        badge.tag = 77;
        badge.userInteractionEnabled = NO;
        badge.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
        [b addSubview:badge];
        b.accessibilityLabel = [NSString stringWithFormat:@"%@, locks %@ on", label, bound];
    }
    if (_editing) {
        [b addTarget:self action:@selector(editTapped:) forControlEvents:UIControlEventTouchUpInside];
    } else {
        [b addTarget:self action:@selector(pressDown:) forControlEvents:UIControlEventTouchDown];
        [b addTarget:self action:@selector(pressUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    }
    return b;
}

- (void) reloadButtons {
    [self releaseAll];
    for (UIButton* b in _buttons) [b removeFromSuperview];
    [_buttons removeAllObjects];
    NSArray* list = ExfilPortraitButtons();
    for (NSInteger i = 0; i < (NSInteger)list.count; i++) {
        UIButton* b = [self makeButtonForItem:list[i] index:i];
        [_scroll addSubview:b];
        [_buttons addObject:b];
    }
    _addButton.hidden = !(_editing || list.count == 0);
    [self setNeedsLayout];
}

- (void) layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    UIView* handle = [self viewWithTag:1];
    handle.frame = CGRectMake(0, 0, w, kExfilTrayHandle);
    _grip.frame = CGRectMake((w - 40) / 2, 10, 40, 5);
    CGSize editSize = [_editButton sizeThatFits:CGSizeMake(200, kExfilTrayHandle)];
    _editButton.frame = CGRectMake(w - editSize.width - 6, (kExfilTrayHandle - editSize.height) / 2 + 1, editSize.width, editSize.height);

    // The control bar sits under the resize bar when there's no room off the picture
    const CGFloat headH = kExfilTrayHandle + (self.padMode ? 0 : self.topReserve);
    CGFloat areaH = MAX(0, self.bounds.size.height - headH - self.bottomInset);
    _scroll.frame = CGRectMake(0, headH, w, areaH);
    BOOL padOn = [Utils exfilPortraitTrackpadEnabled] && !self.padMode;
    handle.hidden = self.padMode;
    [self viewWithTag:2].hidden = self.padMode;
    self.backgroundColor = self.padMode ? UIColor.clearColor : [Utils exfilSurfaceWithAlpha:0.97];

    // Buttons fill the row and shrink as you add more; only past the
    // narrowest size do they wrap to a new row (or scroll, if chosen)
    const CGFloat pad = 10, gap = self.padMode ? 10 : 6;
    const CGFloat minW = self.padMode ? 96 : (padOn ? 46 : 54);
    const CGFloat maxW = self.padMode ? 170 : 110; // wide screens (iPad): keep buttons key-sized
    NSMutableArray<UIView*>* tiles = [_buttons mutableCopy];
    if (!_addButton.hidden) [tiles addObject:_addButton];
    NSInteger n = MAX(1, (NSInteger)tiles.count);
    // One sideways-scrolling row: buttons keep a comfortable size (about five
    // across) instead of shrinking to squeeze in, so the row scrolls as soon
    // as there are more than that
    BOOL scrollRow = !self.padMode && [Utils exfilPortraitButtonsScroll];
    NSInteger maxCols = MAX(1, (NSInteger)floor((w - 2 * pad + gap) / (minW + gap)));
    NSInteger cols, rows;
    CGFloat rowW0 = 0;
    if (scrollRow) {
        cols = n; rows = 1;
        rowW0 = MIN(MAX(floor((w - 2 * pad - 4 * gap) / 5), 64), maxW);
    } else {
        cols = MIN(maxCols, n);
        rows = (n + cols - 1) / cols;
        cols = (n + rows - 1) / rows; // even rows: 7 buttons → 4 + 3, not 6 + 1
    }
    CGFloat bw = floor((w - 2 * pad - (cols - 1) * gap) / cols);
    bw = MIN(MAX(bw, minW), maxW);
    if (scrollRow) bw = MAX(bw, rowW0);
    CGFloat bh, used, top;
    if (padOn) {
        // Buttons along the top, the trackpad fills the rest
        // Keep ~80 pt for the pad; shrink the keys a little so whole rows fit,
        // and only past that do the buttons scroll
        CGFloat room = MAX(48, areaH - 86);
        bh = MIN(MAX(floor((room - 8 - (rows - 1) * gap) / rows), 32), 38);
        used = rows * bh + (rows - 1) * gap;
        top = 2;
        CGFloat buttonsH = MIN(used + 8, room);
        _scroll.frame = CGRectMake(0, headH, w, buttonsH);
        CGFloat padTop = headH + buttonsH + 6;
        CGFloat padH = self.bounds.size.height - self.bottomInset - padTop - 8;
        _trackpad.hidden = padH < 56;
        CGFloat slotW = (self.scrollSlotWidth > 0 && padH >= 110) ? self.scrollSlotWidth : 0;
        CGFloat padW = w - 2 * pad - (slotW > 0 ? slotW + gap : 0);
        _trackpad.frame = CGRectMake(pad, padTop, padW, MAX(0, padH));
        _scrollSlot = slotW > 0 && !_trackpad.hidden ? CGRectMake(pad + padW + gap, padTop, slotW, padH) : CGRectZero;
    } else {
        // Taller tray, bigger buttons; any space left over is split evenly
        _trackpad.hidden = YES;
        _scrollSlot = CGRectZero;
        bh = MIN(MAX(floor((areaH - 10 - (rows - 1) * gap) / rows), 40), self.padMode ? 120 : 60);
        used = rows * bh + (rows - 1) * gap;
        top = MAX(2, floor((areaH - used) / 2) - 2);
    }
    CGFloat contentW = w;
    for (NSInteger i = 0; i < (NSInteger)tiles.count; i++) {
        NSInteger r = i / cols, c = i % cols;
        // Center each row, so a short row isn't stuck to the left
        NSInteger inRow = MIN(cols, (NSInteger)tiles.count - r * cols);
        CGFloat rowW = inRow * bw + (inRow - 1) * gap;
        CGFloat left = MAX(pad, floor((w - rowW) / 2));
        tiles[i].frame = CGRectMake(left + c * (bw + gap), top + r * (bh + gap), bw, bh);
        UIView* badge = [tiles[i] viewWithTag:77];
        if (badge) badge.frame = CGRectMake(bw - 13, 4, 9, 9);
        contentW = MAX(contentW, left + rowW + pad);
    }
    _scroll.alwaysBounceHorizontal = scrollRow || contentW > w;
    _scroll.showsHorizontalScrollIndicator = contentW > w;
    _scroll.contentSize = CGSizeMake(contentW, top + used + 8);
}

#pragma mark Pressing

- (void) pressDown:(UIButton*)b {
    NSArray* list = ExfilPortraitButtons();
    if (b.tag >= (NSInteger)list.count) return;
    NSDictionary* binding = list[b.tag][@"binding"];
    if (binding == nil) {
        if (self.onToast) self.onToast(@"NOT SET · TAP EDIT TO CHOOSE A KEY");
        return;
    }
    BOOL locks = ExfilTrayItemLocks(list[b.tag]);
    if (locks && [_locked containsObject:@(b.tag)]) {
        // Second tap on a lock button lets it go
        [Utils exfilImpact:UIImpactFeedbackStyleLight];
        [_locked removeObject:@(b.tag)];
        [self pressUp:b];
        if (self.onToast) self.onToast([NSString stringWithFormat:@"%@ RELEASED", list[b.tag][@"label"]]);
        return;
    }
    [Utils exfilImpact:locks ? UIImpactFeedbackStyleMedium : UIImpactFeedbackStyleLight];
    b.backgroundColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.35];
    if (locks) {
        [_locked addObject:@(b.tag)];
        b.layer.borderColor = [Utils exfilKhaki].CGColor;
        b.layer.borderWidth = 1.5;
        if (self.onToast) self.onToast([NSString stringWithFormat:@"%@ LOCKED ON · TAP AGAIN TO RELEASE", list[b.tag][@"label"]]);
    }
    NSString* type = binding[@"type"];
    if ([type isEqualToString:@"key"]) {
        short vk = [binding[@"vk"] shortValue];
        char mods = (char)[binding[@"mods"] intValue];
        if (mods & MODIFIER_ALT) LiSendKeyboardEvent(0xA4, KEY_ACTION_DOWN, 0);
        if (mods & MODIFIER_CTRL) LiSendKeyboardEvent(0xA2, KEY_ACTION_DOWN, 0);
        if (mods & MODIFIER_SHIFT) LiSendKeyboardEvent(0xA0, KEY_ACTION_DOWN, 0);
        LiSendKeyboardEvent(vk, KEY_ACTION_DOWN, mods);
        _held[@(b.tag)] = binding;
    } else if ([type isEqualToString:@"lmb"] || [type isEqualToString:@"rmb"]) {
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, [type isEqualToString:@"lmb"] ? BUTTON_LEFT : BUTTON_RIGHT);
        _held[@(b.tag)] = binding;
    } else {
        ExfilPerformBinding(binding); // wheel, middle click: one shot
    }
}

- (void) releaseBinding:(NSDictionary*)binding {
    NSString* type = binding[@"type"];
    if ([type isEqualToString:@"key"]) {
        short vk = [binding[@"vk"] shortValue];
        char mods = (char)[binding[@"mods"] intValue];
        LiSendKeyboardEvent(vk, KEY_ACTION_UP, mods);
        if (mods & MODIFIER_SHIFT) LiSendKeyboardEvent(0xA0, KEY_ACTION_UP, 0);
        if (mods & MODIFIER_CTRL) LiSendKeyboardEvent(0xA2, KEY_ACTION_UP, 0);
        if (mods & MODIFIER_ALT) LiSendKeyboardEvent(0xA4, KEY_ACTION_UP, 0);
    } else if ([type isEqualToString:@"lmb"] || [type isEqualToString:@"rmb"]) {
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, [type isEqualToString:@"lmb"] ? BUTTON_LEFT : BUTTON_RIGHT);
    }
}

- (void) pressUp:(UIButton*)b {
    if ([_locked containsObject:@(b.tag)]) return; // lifting your finger keeps a lock button held
    b.backgroundColor = ExfilMacroRestColor();
    b.layer.borderWidth = 0.75;
    b.layer.borderColor = [Utils exfilHairline].CGColor;
    NSDictionary* binding = _held[@(b.tag)];
    if (binding == nil) return;
    [_held removeObjectForKey:@(b.tag)];
    [self releaseBinding:binding];
}

- (void) releaseAll {
    [_trackpad releaseAll];
    for (NSNumber* i in _held.allKeys) {
        [self releaseBinding:_held[i]];
        if (i.integerValue < (NSInteger)_buttons.count) {
            UIButton* b = _buttons[i.integerValue];
            b.backgroundColor = ExfilMacroRestColor();
            b.layer.borderWidth = 0.75;
            b.layer.borderColor = [Utils exfilHairline].CGColor;
        }
    }
    [_held removeAllObjects];
    [_locked removeAllObjects];
}

#pragma mark Resizing

- (void) dragged:(UIPanGestureRecognizer*)pan {
    CGFloat maxH = [Utils exfilPortraitTrayMaxForScreenHeight:self.superview.bounds.size.height];
    if (pan.state == UIGestureRecognizerStateBegan) {
        _dragStart = self.bounds.size.height - self.bottomInset;
        _grip.backgroundColor = [Utils exfilKhaki];
    }
    CGFloat h = MIN(MAX(_dragStart - [pan translationInView:self.superview].y, 78), maxH);
    if (pan.state == UIGestureRecognizerStateChanged) {
        if (self.onDragHeight) self.onDragHeight(h);
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        _grip.backgroundColor = [UIColor colorWithWhite:1 alpha:0.32];
        if (self.onDragEnded) self.onDragEnded(h);
    }
}

#pragma mark Editing

- (void) presentSheet:(UIAlertController*)sheet from:(UIView*)source {
    UIViewController* host = self.host;
    if (host == nil) return;
    sheet.popoverPresentationController.sourceView = source;
    sheet.popoverPresentationController.sourceRect = source.bounds;
    ExfilPresent(host, sheet, 0);
}

- (void) setBinding:(NSDictionary*)binding atIndex:(NSInteger)index {
    NSMutableArray* list = [ExfilPortraitButtons() mutableCopy];
    if (index >= (NSInteger)list.count) return;
    NSMutableDictionary* item = [list[index] mutableCopy];
    item[@"binding"] = binding;
    list[index] = item;
    ExfilSavePortraitButtons(list);
    [self reloadButtons];
    if (self.onToast) self.onToast([NSString stringWithFormat:@"%@ → %@", item[@"label"], ExfilBindingLabel(binding)]);
}

- (void) pickBindingForIndex:(NSInteger)index from:(UIView*)source {
    NSArray* list = ExfilPortraitButtons();
    if (index >= (NSInteger)list.count) return;
    NSString* name = list[index][@"label"];
    UIAlertController* sheet = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ PRESSES…", name]
                                                                   message:@"Keys are held for as long as you touch the button, or until you tap again if it's set to lock on."
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    void (^save)(NSDictionary*) = ^(NSDictionary* b) { [weakSelf setBinding:b atIndex:index]; };
    void (^askKey)(int) = ^(int mods) {
        if (weakSelf.host) ExfilAskKey(weakSelf.host, mods, name, save, weakSelf.onToast);
    };
    [sheet addAction:[UIAlertAction actionWithTitle:@"Key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(0); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Ctrl + key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(MODIFIER_CTRL); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Shift + key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(MODIFIER_SHIFT); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Alt + key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(MODIFIER_ALT); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Hold Ctrl" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(ExfilKeyBinding(0xA2)); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Hold Shift" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(ExfilKeyBinding(0xA0)); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Hold Alt" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(ExfilKeyBinding(0xA4)); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Left click" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(@{ @"type": @"lmb" }); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Right click" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(@{ @"type": @"rmb" }); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Middle click" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(@{ @"type": @"mmb" }); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Mouse wheel up" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(@{ @"type": @"wheelUp" }); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Mouse wheel down" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { save(@{ @"type": @"wheelDown" }); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:sheet from:source];
}

- (void) askName:(NSString*)title current:(NSString*)current done:(void (^)(NSString*))done {
    UIViewController* host = self.host;
    if (host == nil) return;
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:@"A short name, up to 6 letters, e.g. TAB, ESC, CTRL, MAP."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.text = current;
        field.placeholder = @"NAME";
        field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:current ? @"Save" : @"Next" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
        NSString* label = [[alert.textFields.firstObject.text ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] uppercaseString];
        if (label.length == 0) label = @"BTN";
        if (label.length > 6) label = [label substringToIndex:6];
        done(label);
    }]];
    ExfilPresent(host, alert, 0);
}

- (void) addTapped {
    __weak typeof(self) weakSelf = self;
    [self askName:@"NEW BUTTON" current:nil done:^(NSString* label) {
        NSMutableArray* list = [ExfilPortraitButtons() mutableCopy];
        [list addObject:@{ @"id": NSUUID.UUID.UUIDString, @"label": label }];
        ExfilSavePortraitButtons(list);
        [weakSelf reloadButtons];
        [weakSelf layoutIfNeeded];
        // Straight on to choosing what it presses
        typeof(self) me = weakSelf;
        UIButton* added = me ? me->_buttons.lastObject : nil;
        if (added) [me pickBindingForIndex:list.count - 1 from:added];
    }];
}

- (void) moveIndex:(NSInteger)index by:(NSInteger)delta {
    NSMutableArray* list = [ExfilPortraitButtons() mutableCopy];
    NSInteger to = index + delta;
    if (index < 0 || to < 0 || index >= (NSInteger)list.count || to >= (NSInteger)list.count) return;
    [list exchangeObjectAtIndex:index withObjectAtIndex:to];
    ExfilSavePortraitButtons(list);
    [self reloadButtons];
}

- (void) editTapped:(UIButton*)b {
    NSInteger index = b.tag;
    NSArray* list = ExfilPortraitButtons();
    if (index >= (NSInteger)list.count) return;
    NSDictionary* item = list[index];
    UIAlertController* sheet = [UIAlertController alertControllerWithTitle:item[@"label"]
                                                                   message:[@"Presses " stringByAppendingString:ExfilBindingLabel(item[@"binding"])]
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    __weak UIButton* weakButton = b;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Change what it presses…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
        [weakSelf pickBindingForIndex:index from:weakButton ?: weakSelf];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Rename…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
        [weakSelf askName:@"RENAME BUTTON" current:item[@"label"] done:^(NSString* label) {
            NSMutableArray* all = [ExfilPortraitButtons() mutableCopy];
            if (index >= (NSInteger)all.count) return;
            NSMutableDictionary* changed = [all[index] mutableCopy];
            changed[@"label"] = label;
            all[index] = changed;
            ExfilSavePortraitButtons(all);
            [weakSelf reloadButtons];
        }];
    }]];
    NSString* bt = item[@"binding"][@"type"];
    if ([bt isEqualToString:@"key"] || [bt isEqualToString:@"lmb"] || [bt isEqualToString:@"rmb"]) {
        BOOL lock = [item[@"lock"] boolValue];
        NSString* t = lock ? @"Hold while touching (turn lock off)" : @"Lock on: tap to hold, tap again to let go";
        [sheet addAction:[UIAlertAction actionWithTitle:t style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
            NSMutableArray* all = [ExfilPortraitButtons() mutableCopy];
            if (index >= (NSInteger)all.count) return;
            NSMutableDictionary* changed = [all[index] mutableCopy];
            changed[@"lock"] = @(!lock);
            all[index] = changed;
            ExfilSavePortraitButtons(all);
            [weakSelf reloadButtons];
            typeof(self) me = weakSelf;
            if (me.onToast) me.onToast(lock ? [NSString stringWithFormat:@"%@ HOLDS WHILE TOUCHED", item[@"label"]]
                                            : [NSString stringWithFormat:@"%@ NOW LOCKS ON", item[@"label"]]);
        }]];
    }
    if (index > 0) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Move earlier" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { [weakSelf moveIndex:index by:-1]; }]];
    }
    if (index < (NSInteger)list.count - 1) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Move later" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { [weakSelf moveIndex:index by:1]; }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* a) {
        NSMutableArray* all = [ExfilPortraitButtons() mutableCopy];
        if (index < (NSInteger)all.count) [all removeObjectAtIndex:index];
        ExfilSavePortraitButtons(all);
        [weakSelf reloadButtons];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:sheet from:b];
}

@end

#if !TARGET_OS_TV
#pragma mark - Exfil: PC keyboard pad

// Exfil: a full PC keyboard drawn on the phone, for playing on a monitor. Every key
// sends a real press and release, so keys can be held (W to run) and several pressed
// at once; a finger sliding across keys moves the press with it. Shift, Ctrl, Alt and
// Win stay down for the next key when tapped, or act as normal while held.
typedef struct { CGFloat units; short vk; } ExfilPCKeySpec;

@interface ExfilPCKey : NSObject
@property (nonatomic) short vk;               // 0: the TYPE key
@property (nonatomic, copy) NSString* label;
@property (nonatomic, copy) NSString* symbol;
@property (nonatomic) CGFloat units;
@property (nonatomic) CGRect frame;
@property (nonatomic) BOOL modifier;
@property (nonatomic, strong) UIView* cap;
@property (nonatomic, strong) UILabel* text;
@property (nonatomic, strong) UIImageView* icon;
@end
@implementation ExfilPCKey
@end

@implementation ExfilPCKeyboardView {
    NSArray<NSArray<ExfilPCKey*>*>* _rows;   // first row is the F-keys
    NSMapTable<UITouch*, ExfilPCKey*>* _touchKeys;
    NSMutableDictionary<NSNumber*, NSNumber*>* _downCount;  // vk → fingers on it
    NSMutableSet<NSNumber*>* _latched;      // modifiers tapped on for the next key
    NSMutableSet<NSNumber*>* _usedWhileHeld; // modifiers held while another key went down
    UILabel* _hint;
}

static BOOL ExfilIsModifierVK(short vk) { return vk == 0xA0 || vk == 0xA2 || vk == 0xA4 || vk == 0x5B; }

- (instancetype) initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.multipleTouchEnabled = YES;
        self.exclusiveTouch = NO;
        _touchKeys = [NSMapTable weakToStrongObjectsMapTable];
        _downCount = [NSMutableDictionary dictionary];
        _latched = [NSMutableSet set];
        _usedWhileHeld = [NSMutableSet set];

        NSMutableArray* rows = [NSMutableArray array];
        // Esc, F1-F12
        NSMutableArray* f = [NSMutableArray arrayWithObject:[self key:@"ESC" vk:0x1B units:1.5]];
        for (int i = 1; i <= 12; i++) [f addObject:[self key:[NSString stringWithFormat:@"F%d", i] vk:(short)(0x6F + i) units:13.5 / 12]];
        [rows addObject:f];
        // Numbers
        NSMutableArray* n = [NSMutableArray arrayWithObject:[self key:@"`" vk:0xC0 units:1]];
        for (NSString* d in @[@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9", @"0"]) {
            [n addObject:[self key:d vk:(short)[d characterAtIndex:0] units:1]];
        }
        [n addObjectsFromArray:@[[self key:@"-" vk:0xBD units:1], [self key:@"=" vk:0xBB units:1],
                                 [self key:nil symbol:@"delete.left" vk:0x08 units:2]]];
        [rows addObject:n];
        // QWERTY
        NSMutableArray* q = [NSMutableArray arrayWithObject:[self key:@"TAB" vk:0x09 units:1.5]];
        for (NSString* c in @[@"Q", @"W", @"E", @"R", @"T", @"Y", @"U", @"I", @"O", @"P"]) [q addObject:[self key:c vk:(short)[c characterAtIndex:0] units:1]];
        [q addObjectsFromArray:@[[self key:@"[" vk:0xDB units:1], [self key:@"]" vk:0xDD units:1], [self key:@"\\" vk:0xDC units:1.5]]];
        [rows addObject:q];
        // Home row
        NSMutableArray* a = [NSMutableArray arrayWithObject:[self key:@"CAPS" vk:0x14 units:1.75]];
        for (NSString* c in @[@"A", @"S", @"D", @"F", @"G", @"H", @"J", @"K", @"L"]) [a addObject:[self key:c vk:(short)[c characterAtIndex:0] units:1]];
        [a addObjectsFromArray:@[[self key:@";" vk:0xBA units:1], [self key:@"'" vk:0xDE units:1], [self key:@"ENTER" vk:0x0D units:2.25]]];
        [rows addObject:a];
        // Bottom letters; the up arrow sits over the down arrow
        NSMutableArray* z = [NSMutableArray arrayWithObject:[self key:@"SHIFT" vk:0xA0 units:3]];
        for (NSString* c in @[@"Z", @"X", @"C", @"V", @"B", @"N", @"M"]) [z addObject:[self key:c vk:(short)[c characterAtIndex:0] units:1]];
        [z addObjectsFromArray:@[[self key:@"," vk:0xBC units:1], [self key:@"." vk:0xBE units:1], [self key:@"/" vk:0xBF units:1],
                                 [self key:nil symbol:@"arrow.up" vk:0x26 units:1], [self key:@"DEL" vk:0x2E units:1]]];
        [rows addObject:z];
        // Space row
        [rows addObject:@[[self key:@"CTRL" vk:0xA2 units:1.5], [self key:nil symbol:@"squareshape.split.2x2" vk:0x5B units:1.25],
                          [self key:@"ALT" vk:0xA4 units:1.25], [self key:@"" vk:0x20 units:6.75],
                          [self key:nil symbol:@"keyboard" vk:0 units:1.25],
                          [self key:nil symbol:@"arrow.left" vk:0x25 units:1], [self key:nil symbol:@"arrow.down" vk:0x28 units:1],
                          [self key:nil symbol:@"arrow.right" vk:0x27 units:1]]];
        _rows = rows;

        _hint = [[UILabel alloc] init];
        _hint.textAlignment = NSTextAlignmentCenter;
        _hint.adjustsFontSizeToFitWidth = YES;
        _hint.minimumScaleFactor = 0.7;
        _hint.attributedText = [[NSAttributedString alloc] initWithString:@"HOLD KEYS TO KEEP THEM DOWN · TAP SHIFT, CTRL OR ALT FOR THE NEXT KEY" attributes:@{
            NSFontAttributeName: [Utils exfilFontOfSize:11], NSKernAttributeName: @1,
            NSForegroundColorAttributeName: [[Utils exfilKhaki] colorWithAlphaComponent:0.55] }];
        _hint.userInteractionEnabled = NO;
        [self addSubview:_hint];
    }
    return self;
}

- (ExfilPCKey*) key:(NSString*)label vk:(short)vk units:(CGFloat)units {
    return [self key:label symbol:nil vk:vk units:units];
}

- (ExfilPCKey*) key:(NSString*)label symbol:(NSString*)symbol vk:(short)vk units:(CGFloat)units {
    ExfilPCKey* k = [[ExfilPCKey alloc] init];
    k.vk = vk;
    k.label = label;
    k.symbol = symbol;
    k.units = units;
    k.modifier = ExfilIsModifierVK(vk);
    k.cap = [[UIView alloc] init];
    k.cap.userInteractionEnabled = NO;
    k.cap.layer.cornerRadius = 6;
    k.cap.layer.cornerCurve = kCACornerCurveContinuous;
    k.cap.layer.borderWidth = 0.5;
    if (symbol != nil) {
        k.icon = [[UIImageView alloc] init];
        k.icon.contentMode = UIViewContentModeCenter;
        [k.cap addSubview:k.icon];
    } else {
        k.text = [[UILabel alloc] init];
        k.text.textAlignment = NSTextAlignmentCenter;
        k.text.adjustsFontSizeToFitWidth = YES;
        k.text.minimumScaleFactor = 0.5;
        [k.cap addSubview:k.text];
    }
    k.cap.accessibilityLabel = label.length > 0 ? label : (vk == 0x20 ? @"Space" : vk == 0 ? @"Type text" : symbol);
    k.cap.isAccessibilityElement = YES;
    [self addSubview:k.cap];
    [self style:k];
    return k;
}

- (BOOL) isDown:(ExfilPCKey*)k {
    return _downCount[@(k.vk)].integerValue > 0 || [_latched containsObject:@(k.vk)];
}

- (void) style:(ExfilPCKey*)k {
    BOOL latched = [_latched containsObject:@(k.vk)];
    BOOL pressed = _downCount[@(k.vk)].integerValue > 0;
    UIColor* ink = latched ? [Utils exfilInk] : [Utils exfilBone];
    k.cap.backgroundColor = latched ? [Utils exfilKhaki]
        : pressed ? [[Utils exfilKhaki] colorWithAlphaComponent:0.45]
        : (k.modifier || k.label.length > 1 || k.symbol != nil) ? [UIColor colorWithWhite:1 alpha:0.06] : [UIColor colorWithWhite:1 alpha:0.11];
    k.cap.layer.borderColor = (pressed || latched ? [Utils exfilKhaki] : [Utils exfilHairline]).CGColor;
    k.text.textColor = ink;
    k.icon.tintColor = ink;
}

- (void) layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    BOOL roomy = b.size.height >= 260;
    CGFloat hintH = roomy && b.size.width >= 300 ? 18 : 0;
    _hint.hidden = hintH == 0;
    _hint.frame = CGRectMake(0, CGRectGetMaxY(b) - hintH, b.size.width, hintH);
    // Short on height (phone on its side): drop the F-key row
    BOOL fRow = b.size.height - hintH >= 200;
    NSInteger count = _rows.count - (fRow ? 0 : 1);
    CGFloat gap = b.size.width < 500 ? 3 : 5;
    CGFloat avail = b.size.height - hintH - (hintH > 0 ? 6 : 0);
    CGFloat rowH = MIN(72, floor((avail - gap * (count - 1)) / count));
    CGFloat unit = (b.size.width - gap * 14) / 15;   // 15 units across, ~14 gaps
    CGFloat y = floor((avail - (rowH * count + gap * (count - 1))) / 2);
    CGFloat fontSize = MIN(20, MAX(10, MIN(unit, rowH) * 0.42));
    UIImageSymbolConfiguration* sym = [UIImageSymbolConfiguration configurationWithPointSize:fontSize weight:UIImageSymbolWeightSemibold];
    for (NSInteger r = 0; r < (NSInteger)_rows.count; r++) {
        BOOL shown = r > 0 || fRow;
        CGFloat x = 0;
        for (ExfilPCKey* k in _rows[r]) {
            k.cap.hidden = !shown;
            if (!shown) { k.frame = CGRectZero; continue; }
            CGFloat w = k.units * unit + (k.units - 1) * gap;
            CGFloat h = r == 0 ? floor(rowH * 0.8) : rowH;
            k.frame = CGRectMake(round(x), y, round(w), h);
            k.cap.frame = k.frame;
            CGRect inside = CGRectInset(k.cap.bounds, 2, 2);
            k.text.frame = inside;
            k.text.font = [Utils exfilFontOfSize:k.label.length > 2 ? fontSize * 0.7 : fontSize];
            k.text.text = k.label;
            k.icon.frame = inside;
            k.icon.image = [UIImage systemImageNamed:k.symbol withConfiguration:sym];
            x += w + gap;
        }
        if (shown) {
            CGFloat h = r == 0 ? floor(rowH * 0.8) : rowH;
            y += h + gap;
        }
    }
}

- (ExfilPCKey*) keyAt:(CGPoint)p {
    ExfilPCKey* best = nil;
    CGFloat bestD = CGFLOAT_MAX;
    for (NSArray<ExfilPCKey*>* row in _rows) {
        for (ExfilPCKey* k in row) {
            if (CGRectIsEmpty(k.frame)) continue;
            // The gaps between keys belong to the nearest key
            CGRect hit = CGRectInset(k.frame, -4, -4);
            if (!CGRectContainsPoint(hit, p)) continue;
            CGFloat d = hypot(p.x - CGRectGetMidX(k.frame), p.y - CGRectGetMidY(k.frame));
            if (CGRectContainsPoint(k.frame, p)) d -= 1000;
            if (d < bestD) { bestD = d; best = k; }
        }
    }
    return best;
}

- (char) modifierFlags {
    char flags = 0;
    NSMutableSet* on = [_latched mutableCopy];
    for (NSNumber* vk in _downCount) if (_downCount[vk].integerValue > 0) [on addObject:vk];
    if ([on containsObject:@0xA0]) flags |= MODIFIER_SHIFT;
    if ([on containsObject:@0xA2]) flags |= MODIFIER_CTRL;
    if ([on containsObject:@0xA4]) flags |= MODIFIER_ALT;
    if ([on containsObject:@0x5B]) flags |= MODIFIER_META;
    return flags;
}

- (void) send:(short)vk down:(BOOL)down {
    LiSendKeyboardEvent(0x8000 | vk, down ? KEY_ACTION_DOWN : KEY_ACTION_UP, [self modifierFlags]);
}

- (void) press:(ExfilPCKey*)k {
    if (k.vk == 0) {
        [Utils exfilImpact:UIImpactFeedbackStyleLight];
        if (self.onTypeText) self.onTypeText();
        return;
    }
    NSNumber* vk = @(k.vk);
    NSInteger count = _downCount[vk].integerValue;
    _downCount[vk] = @(count + 1);
    if (count == 0 && ![_latched containsObject:vk]) [self send:k.vk down:YES];
    if (!k.modifier) {
        // Any held modifier now counts as used, so letting go releases it
        for (NSNumber* m in _downCount) if (ExfilIsModifierVK(m.shortValue) && _downCount[m].integerValue > 0) [_usedWhileHeld addObject:m];
    } else {
        [_usedWhileHeld removeObject:vk];
    }
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self style:k];
}

- (void) lift:(ExfilPCKey*)k cancelled:(BOOL)cancelled {
    if (k.vk == 0) return;
    NSNumber* vk = @(k.vk);
    NSInteger count = MAX(0, _downCount[vk].integerValue - 1);
    if (count > 0) { _downCount[vk] = @(count); [self style:k]; return; }
    [_downCount removeObjectForKey:vk];
    if (k.modifier) {
        BOOL used = [_usedWhileHeld containsObject:vk];
        [_usedWhileHeld removeObject:vk];
        if ([_latched containsObject:vk]) {
            // Tapped again: let go
            [_latched removeObject:vk];
            [self send:k.vk down:NO];
        } else if (used || cancelled) {
            [self send:k.vk down:NO];
        } else {
            // A tap: keep it down for the next key
            [_latched addObject:vk];
        }
        [self style:k];
        return;
    }
    [self send:k.vk down:NO];
    [self style:k];
    // A latched modifier lasts for one key
    if (_latched.count > 0) {
        for (NSNumber* m in [_latched allObjects]) {
            if (_downCount[m].integerValue > 0) continue;
            [_latched removeObject:m];
            [self send:m.shortValue down:NO];
        }
        [self restyleAll];
    }
}

- (void) restyleAll {
    for (NSArray<ExfilPCKey*>* row in _rows) for (ExfilPCKey* k in row) [self style:k];
}

- (void) touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    for (UITouch* t in touches) {
        ExfilPCKey* k = [self keyAt:[t locationInView:self]];
        if (k == nil) continue;
        [_touchKeys setObject:k forKey:t];
        [self press:k];
    }
}

- (void) touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    for (UITouch* t in touches) {
        ExfilPCKey* was = [_touchKeys objectForKey:t];
        if (was == nil || was.vk == 0 || was.modifier) continue;   // modifiers and TYPE stay put
        ExfilPCKey* now = [self keyAt:[t locationInView:self]];
        if (now == nil || now == was || now.vk == 0 || now.modifier) continue;
        // Slid onto another key: the press moves with the finger
        [_touchKeys setObject:now forKey:t];
        [self press:now];
        [self lift:was cancelled:NO];
    }
}

- (void) endTouches:(NSSet<UITouch*>*)touches cancelled:(BOOL)cancelled {
    for (UITouch* t in touches) {
        ExfilPCKey* k = [_touchKeys objectForKey:t];
        if (k == nil) continue;
        [_touchKeys removeObjectForKey:t];
        [self lift:k cancelled:cancelled];
    }
}

- (void) touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { [self endTouches:touches cancelled:NO]; }
- (void) touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { [self endTouches:touches cancelled:YES]; }

- (void) releaseAll {
    NSMutableSet<NSNumber*>* down = [_latched mutableCopy];
    for (NSNumber* vk in _downCount) [down addObject:vk];
    [_touchKeys removeAllObjects];
    [_downCount removeAllObjects];
    [_latched removeAllObjects];
    [_usedWhileHeld removeAllObjects];
    for (NSNumber* vk in down) LiSendKeyboardEvent(0x8000 | vk.shortValue, KEY_ACTION_UP, 0);
    [self restyleAll];
}

@end
#endif

@implementation ExfilExternalPad {
    UIView* _bar;
    NSArray<UIButton*>* _modeButtons;
    UILabel* _title;
    ExfilTrackpadView* _trackpad;
    ExfilPCKeyboardView* _keyboard;
    UILabel* _sideways;
}

- (instancetype) initWithHost:(UIViewController*)host toast:(void (^)(NSString* text))toast {
    if ((self = [super initWithFrame:CGRectZero])) {
        self.backgroundColor = [Utils exfilBarColor];
        self.multipleTouchEnabled = YES;

        _title = [[UILabel alloc] init];
        _title.attributedText = [[NSAttributedString alloc] initWithString:@"SHOWING ON YOUR DISPLAY" attributes:@{
            NSFontAttributeName: [Utils exfilFontOfSize:12], NSKernAttributeName: @2,
            NSForegroundColorAttributeName: [[Utils exfilKhaki] colorWithAlphaComponent:0.7] }];
        _title.textAlignment = NSTextAlignmentCenter;
        [self addSubview:_title];

        _bar = [[UIView alloc] init];
        [Utils styleExfilPanel:_bar];
        [self addSubview:_bar];
        NSArray* names = @[@"TRACKPAD", @"KEYBINDS", @"CONTROLLER", @"KEYBOARD"];
        NSArray* symbols = @[@"rectangle.and.hand.point.up.left", @"square.grid.3x2", @"gamecontroller", @"keyboard"];
        NSMutableArray* buttons = [NSMutableArray array];
        for (NSInteger i = 0; i < (NSInteger)names.count; i++) {
            UIButtonConfiguration* c = [UIButtonConfiguration plainButtonConfiguration];
            c.image = [UIImage systemImageNamed:symbols[i] withConfiguration:ExfilSymbolConfig(13)];
            c.imagePadding = 4;
            c.contentInsets = NSDirectionalEdgeInsetsMake(4, 2, 4, 2);
            c.titleLineBreakMode = NSLineBreakByClipping;
            c.attributedTitle = [[NSAttributedString alloc] initWithString:names[i] attributes:@{
                NSFontAttributeName: [Utils exfilFontOfSize:12], NSKernAttributeName: @0.5 }];
            UIButton* b = [UIButton buttonWithConfiguration:c primaryAction:nil];
            b.tag = i;
            b.layer.cornerRadius = [Utils exfilSmallCorner];
            b.titleLabel.adjustsFontSizeToFitWidth = YES;
            [b addTarget:self action:@selector(modeTapped:) forControlEvents:UIControlEventTouchUpInside];
            [_bar addSubview:b];
            [buttons addObject:b];
        }
        _modeButtons = buttons;

        _trackpad = [[ExfilTrackpadView alloc] initWithFrame:CGRectZero];
        [self addSubview:_trackpad];

        _keybindPad = [[ExfilPortraitTray alloc] initWithFrame:CGRectMake(0, 0, 300, 300)];
        _keybindPad.padMode = YES;
        _keybindPad.host = host;
        _keybindPad.onToast = toast;
        [self addSubview:_keybindPad];

        _keyboard = [[ExfilPCKeyboardView alloc] initWithFrame:CGRectZero];
        __weak typeof(self) weakSelf = self;
        _keyboard.onTypeText = ^{ if (weakSelf.onTypeText) weakSelf.onTypeText(); };
        [self addSubview:_keyboard];

        _sideways = [[UILabel alloc] init];
        _sideways.numberOfLines = 0;
        _sideways.textAlignment = NSTextAlignmentCenter;
        _sideways.userInteractionEnabled = NO;
        [self addSubview:_sideways];

        _mode = MIN(MAX([[NSUserDefaults standardUserDefaults] integerForKey:@"ExfilExternalPadMode"], 0), 3);
        [self applyMode];
    }
    return self;
}

- (void) modeTapped:(UIButton*)b {
    if (b.tag == _mode) return;
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    self.mode = b.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:b.tag forKey:@"ExfilExternalPadMode"];
    if (self.onMode) self.onMode(b.tag);
}

- (void) setMode:(NSInteger)mode {
    [self releaseAll];
    _mode = mode;
    [self applyMode];
}

- (void) setNeedsSideways:(BOOL)needsSideways {
    _needsSideways = needsSideways;
    [self applyMode];
}

- (void) applyMode {
    for (UIButton* b in _modeButtons) {
        BOOL on = b.tag == _mode;
        b.backgroundColor = on ? [Utils exfilKhaki] : UIColor.clearColor;
        b.tintColor = on ? [Utils exfilInk] : [Utils exfilBone];
    }
    _trackpad.hidden = _mode != 0;
    _keybindPad.hidden = _mode != 1;
    if (_mode == 1) [_keybindPad reloadButtons];
    _keyboard.hidden = _mode != 3;
    _sideways.hidden = _mode != 2;
    NSString* head = _needsSideways ? @"TURN YOUR PHONE SIDEWAYS" : @"CONTROLLER ON";
    NSString* body = _needsSideways ? @"\nThe controller needs the phone on its side" : @"";
    NSMutableAttributedString* t = [[NSMutableAttributedString alloc] initWithString:head attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:18], NSKernAttributeName: @2, NSForegroundColorAttributeName: [Utils exfilKhaki] }];
    [t appendAttributedString:[[NSAttributedString alloc] initWithString:body attributes:@{
        NSFontAttributeName: [Utils exfilBodyFontOfSize:13], NSForegroundColorAttributeName: [[Utils exfilBone] colorWithAlphaComponent:0.6] }]];
    _sideways.attributedText = t;
    [self setNeedsLayout];
}

- (void) layoutSubviews {
    [super layoutSubviews];
    UIEdgeInsets safe = self.safeAreaInsets;
    UIEdgeInsets in = self.contentInsets;
    CGFloat left = MAX(safe.left, 12) + in.left, right = MAX(safe.right, 12) + in.right;
    CGFloat w = self.bounds.size.width - left - right;
    CGFloat top = MAX(safe.top, 8) + in.top;
    _title.frame = CGRectMake(left, top, w, 16);
    CGFloat barW = MIN(w, 520), barH = 36;
    _bar.frame = CGRectMake(left + (w - barW) / 2, top + 20, barW, barH);
    CGFloat bw = (barW - 8) / _modeButtons.count;
    for (UIButton* b in _modeButtons) b.frame = CGRectMake(4 + b.tag * bw, 4, bw, barH - 8);
    CGFloat contentTop = CGRectGetMaxY(_bar.frame) + 10;
    CGFloat bottom = self.bounds.size.height - MAX(safe.bottom, 8) - in.bottom;
    CGRect content = CGRectMake(left, contentTop, w, MAX(0, bottom - contentTop));
    _trackpad.frame = content;
    _keybindPad.frame = CGRectInset(content, -10, 0);
    _sideways.frame = content;
    _keyboard.frame = content;
}

- (void) releaseAll {
    [_trackpad releaseAll];
    [_keybindPad releaseAll];
    [_keyboard releaseAll];
}

@end

#if !TARGET_OS_TV
#pragma mark - Exfil stash buttons
//
// Your own buttons over the stash: R (rotate) to start with, and any more you
// add. In the editor every button, the scroll strip and the TAB button can be
// moved and resized. Buttons are [{"id", "binding", "label" (optional)}]; the layout
// is id -> its place (see ExfilPlaceHere), remembered for each screen it's changed on.

static NSString* const kExfilStashButtonsKey = @"ExfilStashButtons";
static NSString* const kExfilStashLayoutKey = @"ExfilStashLayout";
static NSString* const kExfilStashStrip = @"STRIP";   // ids of the two that aren't your buttons
static NSString* const kExfilStashTab = @"TAB";
static const CGFloat kExfilStashButtonSize = 64;

static NSArray<NSDictionary*>* ExfilStashButtons(void) {
    NSArray* saved = [[NSUserDefaults standardUserDefaults] arrayForKey:kExfilStashButtonsKey];
    return saved ?: @[@{ @"id": @"stash", @"binding": ExfilBinding(ExfilRoleStash) }];
}

/// Where you put one, on this screen; nil if it was never moved
static NSDictionary* ExfilStashPlace(NSString* identifier, UIView* screen) {
    NSDictionary* all = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kExfilStashLayoutKey];
    // The scroll strip and TAB keep their size
    BOOL shrinks = ![identifier isEqualToString:kExfilStashStrip] && ![identifier isEqualToString:kExfilStashTab];
    return ExfilPlaceHere(all[identifier], screen.bounds.size, screen.safeAreaInsets, shrinks);
}

/// How wide a button is on this screen, at the size you gave it: smaller on a smaller
/// screen, but still easy to hit unless you made it smaller than that yourself
static CGFloat ExfilStashWidth(CGFloat scale, UIView* screen) {
    CGSize size = screen.bounds.size;
    CGFloat full = kExfilStashButtonSize * scale;
    return round(MAX(full * ExfilScreenScale(size, ExfilLargestScreen(size, screen.safeAreaInsets)), MIN(full, 44)));
}

/// The gap between a round button's middle and something in its way: round if it's as
/// wide as it's tall, else a box
static CGFloat ExfilStashGap(CGPoint c, CGRect thing) {
    if (fabs(thing.size.width - thing.size.height) < 1) {
        return hypot(c.x - CGRectGetMidX(thing), c.y - CGRectGetMidY(thing)) - thing.size.width / 2;
    }
    return hypot(MAX(0, MAX(CGRectGetMinX(thing) - c.x, c.x - CGRectGetMaxX(thing))),
                 MAX(0, MAX(CGRectGetMinY(thing) - c.y, c.y - CGRectGetMaxY(thing))));
}

static BOOL ExfilStashIsClear(CGPoint c, CGFloat reach, NSArray<NSValue*>* things) {
    for (NSValue* thing in things) if (ExfilStashGap(c, thing.CGRectValue) < reach) return NO;
    return YES;
}

/// `c`, or if something is in the way there, the nearest spot that's clear
static CGPoint ExfilStashClear(CGPoint c, CGFloat d, NSArray<NSValue*>* things, CGRect within) {
    if (ExfilStashIsClear(c, d / 2 - 2, things)) return c;
    CGRect room = CGRectInset(within, d / 2, d / 2);
    for (CGFloat far = 6; far < within.size.width; far += 6) {
        for (NSInteger i = 0; i < 24; i++) {
            CGPoint p = CGPointMake(c.x + far * sin(i * M_PI / 12), c.y - far * cos(i * M_PI / 12));
            if (CGRectContainsPoint(room, p) && ExfilStashIsClear(p, d / 2 + 8, things)) return p;
        }
    }
    return c;
}

/// CTRL, SHIFT, ALT and Windows do nothing when tapped, so a quick tap keeps them held
/// until the next one. Held with a finger they act like any other key.
static BOOL ExfilStashLocks(NSDictionary* binding) {
    return [binding[@"type"] isEqualToString:@"key"] && [binding[@"mods"] intValue] == 0 && ExfilIsModifierVK([binding[@"vk"] shortValue]);
}

@interface ExfilStashPad : UIView
@property (nonatomic, weak) UIViewController* host;
@property (nonatomic, weak) UIView* strip;                // the scroll strip and TAB, arranged here too
@property (nonatomic, weak) UIView* tab;
@property (nonatomic) CGPoint home;                       // where the first button sits until it's moved
@property (nonatomic, copy) NSArray<NSValue*>* inTheWay;  // what buttons you haven't put on this screen keep clear of
@property (nonatomic, readonly) BOOL editing;
@property (nonatomic, copy) BOOL (^itemHeld)(void);       // a finger is dragging an item
@property (nonatomic, copy) void (^onToast)(NSString* text);
@property (nonatomic, copy) void (^onUsed)(void);
@property (nonatomic, copy) NSUInteger (^pictureTouches)(void);   // how often the picture has been touched
@property (nonatomic, copy) CFTimeInterval (^clickEnds)(void);    // when a mouse click being sent is over
@property (nonatomic, copy) void (^onPlaced)(void);       // the strip or TAB has a new place
@property (nonatomic, copy) void (^onEditDone)(void);
- (void) startEditing;
- (void) endEditing;
- (void) releaseAll;
@end

@implementation ExfilStashPad {
    NSArray<NSDictionary*>* _items;
    NSMutableArray<UIVisualEffectView*>* _keys;    // one per item
    ExfilHeldButtons* _held;                       // what the buttons hold down, by id
    NSMutableSet<NSString*>* _locked;              // held without a finger, until tapped again
    NSMutableDictionary<NSString*, NSDictionary*>* _taps; // presses that lock if they turn out to be quick taps
    NSString* _selected;
    UITouch* _touch;
    CGPoint _grab;
    UIView* _outline;
    UIVisualEffectView* _bar;
    UILabel* _hint;
    UISlider* _size;
    UISlider* _buttonsOpacity;
    UISlider* _stripOpacity;
    UIButton* _keyButton;
    UIButton* _nameButton;
    UIButton* _deleteButton;
}

- (instancetype) initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.multipleTouchEnabled = YES;
        _held = [[ExfilHeldButtons alloc] init];
        __weak typeof(self) weakSelf = self;
        _held.clickEnds = ^CFTimeInterval { typeof(self) me = weakSelf; return me.clickEnds ? me.clickEnds() : 0; };
        _locked = [NSMutableSet set];
        _taps = [NSMutableDictionary dictionary];
        _outline = [[UIView alloc] init];
        _outline.userInteractionEnabled = NO;
        _outline.layer.borderWidth = 2.5;
        _outline.layer.borderColor = [Utils exfilFlare].CGColor;
        _outline.hidden = YES;
        [self addSubview:_outline];
        [self reload];
    }
    return self;
}

/// Only the buttons take touches; everything between them goes to the game.
/// While editing, the whole screen belongs to the editor.
- (UIView*) hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    UIView* hit = [super hitTest:point withEvent:event];
    return (hit == self && !_editing) ? nil : hit;
}

#pragma mark Buttons

- (void) reload {
    [self releaseAll];
    for (UIView* old in _keys) [old removeFromSuperview];
    _items = ExfilStashButtons();
    _keys = [NSMutableArray array];
    for (NSUInteger i = 0; i < _items.count; i++) {
        UIVisualEffectView* glass = ExfilGlassView(kExfilStashButtonSize / 2);
        glass.translatesAutoresizingMaskIntoConstraints = YES;
        glass.frame = CGRectMake(0, 0, kExfilStashButtonSize, kExfilStashButtonSize);
        glass.userInteractionEnabled = !_editing;
        UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.tag = i;
        b.frame = glass.bounds;
        b.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        b.accessibilityLabel = [self titleOf:_items[i]];
        if (ExfilStashLocks(_items[i][@"binding"])) b.accessibilityHint = @"Tap to keep it held, tap again to let go";
        [b addTarget:self action:@selector(keyDown:) forControlEvents:UIControlEventTouchDown];
        [b addTarget:self action:@selector(keyUp:) forControlEvents:UIControlEventTouchUpInside];
        [b addTarget:self action:@selector(keyCancelled:) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [glass.contentView addSubview:b];
        UILabel* label = [[UILabel alloc] init];
        label.tag = 900;
        label.text = [self titleOf:_items[i]];
        label.textAlignment = NSTextAlignmentCenter;
        label.textColor = [Utils exfilBone];
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.4;
        [glass.contentView addSubview:label];
        [self insertSubview:glass belowSubview:_outline];
        [_keys addObject:glass];
    }
    [self setNeedsLayout];
}

- (NSString*) titleOf:(NSDictionary*)item {
    NSString* label = item[@"label"];
    return label.length > 0 ? label : ExfilBindingLabel(item[@"binding"]);
}

- (void) setHome:(CGPoint)home {
    if (CGPointEqualToPoint(home, _home)) return;
    _home = home;
    [self setNeedsLayout];
}

- (void) setInTheWay:(NSArray<NSValue*>*)inTheWay {
    if ([inTheWay isEqualToArray:_inTheWay]) return;
    _inTheWay = [inTheWay copy];
    [self setNeedsLayout];
}

- (void) safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    [self setNeedsLayout];
}

/// Each button's frame on this screen
- (NSArray<NSValue*>*) frames {
    CGSize screen = self.bounds.size;
    CGRect within = UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets);
    NSMutableArray<NSValue*>* frames = [NSMutableArray array];
    NSMutableArray<NSValue*>* column = [(_inTheWay ?: @[]) mutableCopy];
    NSMutableArray<NSValue*>* taken = [(_inTheWay ?: @[]) mutableCopy];
    NSMutableIndexSet* brought = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < _items.count; i++) {
        NSDictionary* place = ExfilStashPlace(_items[i][@"id"], self);
        CGFloat d = ExfilStashWidth(place ? [place[@"s"] doubleValue] : 1, self);
        CGPoint c;
        if (place == nil) {
            // Until moved: a column from the first button, one below, one above, and so on,
            // and beside it where a short screen has no more room
            CGFloat step = ((i + 1) / 2) * (d + 12) * (i % 2 ? 1 : -1);
            c = ExfilPlaceCenter(@{ @"x": @(_home.x / screen.width), @"y": @((_home.y + step) / screen.height) }, screen, CGSizeMake(d, d));
            c = ExfilStashClear(c, d, column, within);
        } else {
            c = ExfilPlaceCenter(place, screen, CGSizeMake(d, d));
        }
        NSValue* frame = [NSValue valueWithCGRect:CGRectMake(c.x - d / 2, c.y - d / 2, d, d)];
        [frames addObject:frame];
        if (place == nil) [column addObject:frame];
        if (place == nil || [place[@"exact"] boolValue]) [taken addObject:frame]; else [brought addIndex:i];
    }
    // Arranged on another screen: here they may need to make room for each other
    [brought enumerateIndexesUsingBlock:^(NSUInteger i, BOOL* stop) {
        CGRect frame = frames[i].CGRectValue;
        CGFloat d = frame.size.width;
        CGPoint c = ExfilStashClear(CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame)), d, taken, within);
        frames[i] = [NSValue valueWithCGRect:CGRectMake(c.x - d / 2, c.y - d / 2, d, d)];
        [taken addObject:frames[i]];
    }];
    return frames;
}

- (void) layoutSubviews {
    [super layoutSubviews];
    CGSize screen = self.bounds.size;
    if (screen.width <= 0 || screen.height <= 0) return;
    NSArray<NSValue*>* frames = [self frames];
    for (NSUInteger i = 0; i < _keys.count; i++) {
        CGRect frame = frames[i].CGRectValue;
        CGFloat d = frame.size.width;
        UIVisualEffectView* key = _keys[i];
        key.bounds = CGRectMake(0, 0, d, d);
        key.center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
        key.layer.cornerRadius = d / 2;
        key.alpha = [Utils exfilStashOpacity];
        UILabel* label = [key.contentView viewWithTag:900];
        label.frame = CGRectMake(d * 0.11, 0, d * 0.78, d);
        label.font = [Utils exfilFontOfSize:22 * d / kExfilStashButtonSize];
    }
    CGRect target = [self frameOf:_selected];
    _outline.hidden = !_editing || CGRectIsNull(target);
    if (!_outline.hidden) {
        _outline.frame = CGRectInset(target, -4, -4);
        _outline.layer.cornerRadius = MIN(_outline.bounds.size.width, _outline.bounds.size.height) / 2;
        if ([_selected isEqualToString:kExfilStashStrip]) _outline.layer.cornerRadius = [Utils exfilCorner] + 4;
    }
    if (_bar != nil) {
        CGSize size = [_bar systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
        CGFloat k = MIN(1, (screen.width - 16) / MAX(size.width, 1));
        _bar.bounds = (CGRect){CGPointZero, size};
        _bar.transform = CGAffineTransformMakeScale(k, k);
        _bar.center = CGPointMake(screen.width / 2, self.safeAreaInsets.top + 12 + size.height * k / 2);
        [self bringSubviewToFront:_bar];
    }
}

- (void) style:(NSInteger)i pressed:(BOOL)pressed {
    if (i >= (NSInteger)_keys.count) return;
    UIVisualEffectView* key = _keys[i];
    BOOL locked = [_locked containsObject:_items[i][@"id"]];
    UILabel* label = [key.contentView viewWithTag:900];
    key.layer.borderWidth = locked ? 2 : 0.75;
    key.layer.borderColor = (locked ? [Utils exfilFlare] : [Utils exfilHairline]).CGColor;
    [UIView animateWithDuration:0.08 delay:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        key.transform = pressed ? CGAffineTransformMakeScale(0.93, 0.93) : CGAffineTransformIdentity;
        label.textColor = (pressed || locked) ? [Utils exfilKhaki] : [Utils exfilBone];
    } completion:nil];
}

- (void) keyDown:(UIButton*)b {
    if (b.tag >= (NSInteger)_items.count) return;
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    if (self.onUsed) self.onUsed();
    NSDictionary* item = _items[b.tag];
    NSDictionary* binding = item[@"binding"];
    NSString* identifier = item[@"id"];
    [_taps removeAllObjects];   // a modifier held while another button is pressed is in use, not tapped
    if (binding == nil) {
        if (self.onToast) self.onToast(@"NO KEY YET · USE THE LAYOUT BUTTON");
    } else if ([_locked containsObject:identifier]) {
        [_locked removeObject:identifier];   // already down; let go with the finger
        if (self.onToast) self.onToast([NSString stringWithFormat:@"%@ RELEASED", [self titleOf:item]]);
    } else {
        [_held press:binding for:identifier];
        if (ExfilStashLocks(binding) && !(self.itemHeld && self.itemHeld())) {
            _taps[identifier] = @{ @"at": @(CACurrentMediaTime()), @"touches": @(self.pictureTouches ? self.pictureTouches() : 0) };
        }
    }
    [self style:b.tag pressed:YES];
}

- (void) keyUp:(UIButton*)b {
    if (b.tag >= (NSInteger)_items.count) return;
    NSDictionary* item = _items[b.tag];
    NSString* identifier = item[@"id"];
    NSDictionary* tap = _taps[identifier];
    [_taps removeObjectForKey:identifier];
    // A quick tap that nothing was clicked during
    if (tap != nil && CACurrentMediaTime() - [tap[@"at"] doubleValue] < 0.3
        && [tap[@"touches"] unsignedIntegerValue] == (self.pictureTouches ? self.pictureTouches() : 0)) {
        [_locked addObject:identifier];
        if (self.onToast) self.onToast([NSString stringWithFormat:@"%@ HELD · TAP AGAIN TO RELEASE", [self titleOf:item]]);
    } else {
        [_held lift:identifier];
        // Say once where they're changed
        NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
        if (item[@"binding"] != nil && _locked.count == 0 && ![d boolForKey:@"ExfilStashLayoutExplained"]) {
            [d setBool:YES forKey:@"ExfilStashLayoutExplained"];
            if (self.onToast) self.onToast(@"CHANGE THESE WITH THE LAYOUT BUTTON");
        }
    }
    [self style:b.tag pressed:NO];
}

- (void) keyCancelled:(UIButton*)b {
    if (b.tag >= (NSInteger)_items.count) return;
    NSString* identifier = _items[b.tag][@"id"];
    [_taps removeObjectForKey:identifier];
    [_held lift:identifier];
    [self style:b.tag pressed:NO];
}

- (void) releaseAll {
    [_held releaseAll];
    [_locked removeAllObjects];
    [_taps removeAllObjects];
    for (NSUInteger i = 0; i < _keys.count; i++) [self style:i pressed:NO];
}

#pragma mark Changing buttons

- (NSInteger) indexOf:(NSString*)identifier {
    for (NSUInteger i = 0; i < _items.count; i++) if ([_items[i][@"id"] isEqualToString:identifier]) return i;
    return NSNotFound;
}

- (void) saveItems:(NSArray*)items {
    [[NSUserDefaults standardUserDefaults] setObject:items forKey:kExfilStashButtonsKey];
    [self reload];
    [self select:[self indexOf:_selected] != NSNotFound || [self isExtra:_selected] ? _selected : nil];
}

- (void) set:(id)value for:(NSString*)field on:(NSString*)identifier {
    NSInteger i = [self indexOf:identifier];
    if (i == NSNotFound) return;
    NSMutableArray* items = [_items mutableCopy];
    NSMutableDictionary* item = [items[i] mutableCopy];
    item[field] = value;
    items[i] = item;
    [self saveItems:items];
}

- (void) pickKeyFor:(NSInteger)i {
    if (self.host == nil || i >= (NSInteger)_items.count) return;
    NSString* identifier = _items[i][@"id"];
    __weak typeof(self) weakSelf = self;
    ExfilPresentBindSheet(self.host, self, _keys[i].frame, @"STASH BUTTON",
        @"Pick what this button presses. It's held down for as long as you touch it. A quick tap on CTRL, SHIFT or ALT keeps it held until you tap it again.", NO, ^(NSDictionary* binding) {
        [weakSelf set:binding for:@"binding" on:identifier];
        if (weakSelf.onToast) weakSelf.onToast([NSString stringWithFormat:@"STASH BUTTON → %@", ExfilBindingLabel(binding)]);
    }, self.onToast);
}

- (void) addTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    NSString* identifier = NSUUID.UUID.UUIDString;
    _selected = identifier;
    [self saveItems:[_items arrayByAddingObject:@{ @"id": identifier }]];
    [self layoutIfNeeded];
    [self pickKeyFor:_items.count - 1];
}

- (void) keyTapped {
    NSInteger i = [self indexOf:_selected];
    if (i != NSNotFound) [self pickKeyFor:i];
}

- (void) nameTapped {
    NSInteger i = [self indexOf:_selected];
    if (i == NSNotFound || self.host == nil) return;
    NSString* identifier = _selected;
    NSString* current = _items[i][@"label"];
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"BUTTON NAME"
                                                                   message:@"Up to 8 letters. Leave it empty to show the key."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.text = current;
        field.placeholder = @"e.g. ROTATE";
        field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController* weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
        NSString* name = [[weakAlert.textFields.firstObject.text ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] uppercaseString];
        if (name.length > 8) name = [name substringToIndex:8];
        [weakSelf set:name for:@"label" on:identifier];
    }]];
    ExfilPresent(self.host, alert, 0);
}

- (void) deleteTapped {
    NSInteger i = [self indexOf:_selected];
    if (i == NSNotFound) return;
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [self savePlace:nil for:_selected];
    NSMutableArray* items = [_items mutableCopy];
    [items removeObjectAtIndex:i];
    [self saveItems:items];
}

/// Everything back where it started, at its usual size and opacity. Your buttons and their keys stay.
- (void) resetTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kExfilStashLayoutKey];
    [Utils resetExfilStashOpacities];
    _buttonsOpacity.value = _stripOpacity.value = 1;
    [self select:nil];
    if (self.onPlaced) self.onPlaced();
}

#pragma mark Moving and resizing

- (BOOL) isExtra:(NSString*)identifier {
    return [identifier isEqualToString:kExfilStashStrip] || [identifier isEqualToString:kExfilStashTab];
}

- (UIView*) viewOf:(NSString*)identifier {
    if (identifier == nil) return nil;
    if ([identifier isEqualToString:kExfilStashStrip]) return self.strip.hidden ? nil : self.strip;
    if ([identifier isEqualToString:kExfilStashTab]) return self.tab;
    NSInteger i = [self indexOf:identifier];
    return i == NSNotFound ? nil : _keys[i];
}

- (CGRect) frameOf:(NSString*)identifier {
    UIView* view = [self viewOf:identifier];
    return view == nil ? CGRectNull : [self convertRect:view.bounds fromView:view];
}

- (void) savePlace:(NSDictionary*)place for:(NSString*)identifier {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary* all = [([d dictionaryForKey:kExfilStashLayoutKey] ?: @{}) mutableCopy];
    if (place != nil) all[identifier] = place; else [all removeObjectForKey:identifier];
    [d setObject:all forKey:kExfilStashLayoutKey];
}

- (CGFloat) scaleOf:(NSString*)identifier {
    NSDictionary* place = ExfilStashPlace(identifier, self);
    return place ? [place[@"s"] doubleValue] : 1;
}

- (void) savePlaceOf:(NSString*)identifier at:(CGPoint)center scale:(CGFloat)scale {
    NSDictionary* saved = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kExfilStashLayoutKey][identifier];
    [self savePlace:ExfilPlaceSet(saved, center, scale, self.bounds.size, self.safeAreaInsets) for:identifier];
}

/// Changing one thing makes this screen's layout its own: the rest stays as it's shown,
/// rather than making room while you drag
- (void) keepOthersThan:(NSString*)identifier {
    NSMutableArray<NSString*>* all = [NSMutableArray arrayWithObjects:kExfilStashStrip, kExfilStashTab, nil];
    for (NSDictionary* item in _items) [all addObject:item[@"id"]];
    NSMutableDictionary<NSString*, NSValue*>* shown = [NSMutableDictionary dictionary];
    for (NSString* other in all) {
        NSDictionary* place = ExfilStashPlace(other, self);
        CGRect frame = [self frameOf:other];
        if (place == nil || [place[@"exact"] boolValue] || [other isEqualToString:identifier] || CGRectIsNull(frame)) continue;
        shown[other] = [NSValue valueWithCGPoint:CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame))];
    }
    for (NSString* other in shown) [self savePlaceOf:other at:shown[other].CGPointValue scale:[self scaleOf:other]];
}

- (void) place:(NSString*)identifier at:(CGPoint)center scale:(CGFloat)scale {
    CGSize screen = self.bounds.size;
    if (screen.width <= 0 || screen.height <= 0) return;
    [self keepOthersThan:identifier];
    [self savePlaceOf:identifier at:center scale:scale];
    if ([self isExtra:identifier] && self.onPlaced) self.onPlaced();
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

- (void) select:(NSString*)identifier {
    _selected = identifier;
    BOOL mine = identifier != nil && ![self isExtra:identifier];
    _keyButton.hidden = _nameButton.hidden = _deleteButton.hidden = !mine;
    _size.enabled = identifier != nil;
    _size.value = identifier != nil ? [self scaleOf:identifier] : 1;
    NSString* name = [identifier isEqualToString:kExfilStashStrip] ? @"SCROLL" : [identifier isEqualToString:kExfilStashTab] ? @"TAB"
        : mine ? [self titleOf:_items[[self indexOf:identifier]]] : nil;
    _hint.text = name ? [name stringByAppendingString:@" · SIZE"] : @"DRAG TO MOVE · TAP ONE TO CHANGE IT";
    [self setNeedsLayout];
}

- (void) sizeChanged:(UISlider*)slider {
    CGRect frame = [self frameOf:_selected];
    if (CGRectIsNull(frame)) return;
    [self place:_selected at:CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame)) scale:round(slider.value * 20) / 20];
}

- (void) touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (!_editing || _touch != nil) return;
    UITouch* t = touches.anyObject;
    CGPoint p = [t locationInView:self];
    NSMutableArray<NSString*>* all = [NSMutableArray arrayWithObjects:kExfilStashStrip, kExfilStashTab, nil];
    for (NSDictionary* item in _items) [all addObject:item[@"id"]];
    NSString* best = nil;
    CGFloat bestDistance = CGFLOAT_MAX;
    for (NSString* identifier in all) {
        CGRect frame = [self frameOf:identifier];
        if (CGRectIsNull(frame) || !CGRectContainsPoint(CGRectInset(frame, -8, -8), p)) continue;
        CGFloat d = hypot(p.x - CGRectGetMidX(frame), p.y - CGRectGetMidY(frame));
        if (d < bestDistance) { best = identifier; bestDistance = d; }
    }
    [self select:best];
    if (best == nil) return;
    [Utils exfilSelectionTick];
    CGRect frame = [self frameOf:best];
    _touch = t;
    _grab = CGPointMake(CGRectGetMidX(frame) - p.x, CGRectGetMidY(frame) - p.y);
}

- (void) touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (_touch == nil || ![touches containsObject:_touch]) return;
    CGRect frame = [self frameOf:_selected];
    if (CGRectIsNull(frame)) return;
    CGPoint p = [_touch locationInView:self];
    CGSize screen = self.bounds.size, box = frame.size;
    CGPoint c = CGPointMake(MAX(box.width / 2, MIN(p.x + _grab.x, screen.width - box.width / 2)),
                            MAX(box.height / 2, MIN(p.y + _grab.y, screen.height - box.height / 2)));
    // A tap that only wobbles selects without moving
    if (![ExfilStashPlace(_selected, self)[@"exact"] boolValue] && hypot(c.x - CGRectGetMidX(frame), c.y - CGRectGetMidY(frame)) < 4) return;
    [self place:_selected at:c scale:[self scaleOf:_selected]];
}

- (void) touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { if ([touches containsObject:_touch]) _touch = nil; }
- (void) touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event { if ([touches containsObject:_touch]) _touch = nil; }

#pragma mark The editor's bar

- (UIButton*) barButton:(NSString*)title action:(SEL)action primary:(BOOL)primary {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [Utils exfilFontOfSize:18];
    [b setTitleColor:primary ? [Utils exfilInk] : [Utils exfilBone] forState:UIControlStateNormal];
    b.backgroundColor = primary ? [Utils exfilKhaki] : [UIColor colorWithWhite:1 alpha:0.08];
    b.layer.cornerRadius = [Utils exfilSmallCorner];
    b.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UISlider*) opacitySlider:(double)value label:(NSString*)label {
    UISlider* slider = [[UISlider alloc] init];
    slider.minimumValue = 0.15;
    slider.maximumValue = 1;
    slider.value = value;
    slider.tintColor = [Utils exfilKhaki];
    slider.accessibilityLabel = label;
    [slider addTarget:self action:@selector(opacityChanged:) forControlEvents:UIControlEventValueChanged];
    [slider.widthAnchor constraintEqualToConstant:120].active = YES;
    return slider;
}

- (UILabel*) barLabel:(NSString*)text {
    UILabel* label = [[UILabel alloc] init];
    label.font = [Utils exfilFontOfSize:17];
    label.textColor = [Utils exfilKhaki];
    label.text = text;
    return label;
}

/// Seen right away, and kept: a chosen opacity doesn't fade when idle
- (void) opacityChanged:(UISlider*)slider {
    double value = round(slider.value * 20) / 20;
    if (slider == _buttonsOpacity) [Utils setExfilStashOpacity:value]; else [Utils setExfilStripOpacity:value];
}

- (void) buildBar {
    _bar = ExfilPanelView();
    _bar.translatesAutoresizingMaskIntoConstraints = YES;
    _hint = [[UILabel alloc] init];
    _hint.font = [Utils exfilFontOfSize:17];
    _hint.textColor = [Utils exfilKhaki];
    _size = [[UISlider alloc] init];
    _size.minimumValue = 0.6;
    _size.maximumValue = 2;
    _size.tintColor = [Utils exfilKhaki];
    _size.accessibilityLabel = @"Size";
    [_size addTarget:self action:@selector(sizeChanged:) forControlEvents:UIControlEventValueChanged];
    [_size.widthAnchor constraintEqualToConstant:170].active = YES;
    _keyButton = [self barButton:@"KEY" action:@selector(keyTapped) primary:NO];
    _nameButton = [self barButton:@"NAME" action:@selector(nameTapped) primary:NO];
    _deleteButton = [self barButton:@"DELETE" action:@selector(deleteTapped) primary:NO];
    [_deleteButton setTitleColor:[UIColor colorWithRed:0.95 green:0.45 blue:0.4 alpha:1] forState:UIControlStateNormal];
    UIStackView* top = [[UIStackView alloc] initWithArrangedSubviews:@[_hint, _size]];
    top.spacing = 14;
    top.alignment = UIStackViewAlignmentCenter;
    UIStackView* bottom = [[UIStackView alloc] initWithArrangedSubviews:@[
        _keyButton, _nameButton, _deleteButton,
        [self barButton:@"+ ADD BUTTON" action:@selector(addTapped) primary:NO],
        [self barButton:@"RESET" action:@selector(resetTapped) primary:NO],
        [self barButton:@"DONE" action:@selector(doneTapped) primary:YES],
    ]];
    bottom.spacing = 10;
    bottom.alignment = UIStackViewAlignmentCenter;
    _buttonsOpacity = [self opacitySlider:[Utils exfilStashOpacity] label:@"Buttons opacity"];
    _stripOpacity = [self opacitySlider:[Utils exfilStripOpacity] label:@"Scroll strip opacity"];
    UIStackView* opacity = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self barLabel:@"OPACITY · BUTTONS"], _buttonsOpacity, [self barLabel:@"SCROLL"], _stripOpacity,
    ]];
    opacity.spacing = 12;
    opacity.alignment = UIStackViewAlignmentCenter;
    UIStackView* rows = [[UIStackView alloc] initWithArrangedSubviews:@[top, opacity, bottom]];
    rows.axis = UILayoutConstraintAxisVertical;
    rows.alignment = UIStackViewAlignmentCenter;
    rows.spacing = 8;
    rows.translatesAutoresizingMaskIntoConstraints = NO;
    [_bar.contentView addSubview:rows];
    [NSLayoutConstraint activateConstraints:@[
        [rows.topAnchor constraintEqualToAnchor:_bar.contentView.topAnchor constant:8],
        [rows.bottomAnchor constraintEqualToAnchor:_bar.contentView.bottomAnchor constant:-8],
        [rows.leadingAnchor constraintEqualToAnchor:_bar.contentView.leadingAnchor constant:14],
        [rows.trailingAnchor constraintEqualToAnchor:_bar.contentView.trailingAnchor constant:-14],
    ]];
    [self addSubview:_bar];
}

- (void) startEditing {
    if (_editing) return;
    [self releaseAll];
    _editing = YES;
    [self buildBar];
    for (UIView* key in _keys) key.userInteractionEnabled = NO;
    [self select:nil];
}

- (void) doneTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self endEditing];
}

- (void) endEditing {
    if (!_editing) return;
    _editing = NO;
    _touch = nil;
    _selected = nil;
    [_bar removeFromSuperview];
    _bar = nil;
    for (UIView* key in _keys) key.userInteractionEnabled = YES;
    [self setNeedsLayout];
    if (self.onEditDone) self.onEditDone();
}

@end

#pragma mark - Exfil connecting screen

// Shown while the phone and the PC set up the stream: a dark tactical
// screen with corner brackets, a segmented progress bar for the handshake
// steps, the current step in words, and an elapsed timer.
static const NSInteger kExfilLinkSteps = 6;

@interface ExfilLinkView : UIView
// The part of the screen the picture uses (view coordinates); the panel is
// centered there, clear of the portrait buttons. Empty = the whole safe area.
@property (nonatomic) CGRect contentRect;
- (void) resetWithTitle:(NSString*)title detail:(NSString*)detail;
- (void) setStep:(NSInteger)step text:(NSString*)text;
- (void) finish;
@end

@implementation ExfilLinkView {
    UILabel* _eyebrow;
    UILabel* _title;
    UILabel* _detail;
    NSArray<UIView*>* _segments;
    UILabel* _status;
    UILabel* _timer;
    UILabel* _tip;
    CAShapeLayer* _brackets;
    UIView* _sweep;
    NSTimer* _clock;
    CFTimeInterval _startTime;
    NSInteger _step;
}

static UILabel* ExfilLinkLabel(UIColor* color) {
    UILabel* l = [[UILabel alloc] init];
    l.textColor = color;
    l.textAlignment = NSTextAlignmentCenter;
    l.numberOfLines = 0;
    l.userInteractionEnabled = NO;
    return l;
}

- (void) setText:(NSString*)text on:(UILabel*)label {
    label.text = (text ?: @"").uppercaseString;
    [self setNeedsLayout];   // sized to fit there
}

/// Shows all of a label's text within `width`: on one line, a little smaller if that's enough,
/// else on two, shrinking only as far as it must. Never cuts it off. Returns the height it takes.
- (CGFloat) fit:(UILabel*)label font:(UIFont*)font kern:(CGFloat)kern width:(CGFloat)width {
    NSString* text = label.text ?: @"";
    if (text.length == 0 || width <= 0) return 0;
    NSMutableParagraphStyle* centered = [[NSMutableParagraphStyle alloc] init];
    centered.alignment = NSTextAlignmentCenter;
    NSDictionary* (^style)(CGFloat) = ^NSDictionary*(CGFloat k) {
        return @{ NSFontAttributeName: [font fontWithSize:font.pointSize * k], NSKernAttributeName: @(kern * k),
                  NSForegroundColorAttributeName: label.textColor, NSParagraphStyleAttributeName: centered };
    };
    CGFloat (^line)(NSString*, CGFloat) = ^CGFloat(NSString* t, CGFloat k) { return ceil([t sizeWithAttributes:style(k)].width); };
    CGFloat k = 1;
    while (k > 0.75 && line(text, k) > width) k -= 0.05;
    if (line(text, k) > width) {
        CGFloat (^longestWord)(CGFloat) = ^CGFloat(CGFloat at) {
            CGFloat most = 0;
            for (NSString* word in [text componentsSeparatedByString:@" "]) most = MAX(most, line(word, at));
            return most;
        };
        for (k = 1; k > 0.4; k -= 0.05) {
            CGFloat h = [text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
                                        attributes:style(k) context:nil].size.height;
            if (longestWord(k) <= width && h <= 2.2 * [text sizeWithAttributes:style(k)].height) break;
        }
    }
    label.attributedText = [[NSAttributedString alloc] initWithString:text attributes:style(k)];
    return ceil([label sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height);
}

- (instancetype) initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [Utils exfilBarColor];
        self.userInteractionEnabled = NO;
        self.accessibilityViewIsModal = NO;

        ExfilThemeArtView* art = [[ExfilThemeArtView alloc] initWithStrength:0.4];
        art.frame = self.bounds;
        art.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:art];

        _brackets = [CAShapeLayer layer];
        _brackets.strokeColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.5].CGColor;
        _brackets.fillColor = UIColor.clearColor.CGColor;
        _brackets.lineWidth = 1.5;
        [self.layer addSublayer:_brackets];

        _eyebrow = ExfilLinkLabel([[Utils exfilKhaki] colorWithAlphaComponent:0.75]);
        _title = ExfilLinkLabel([Utils exfilBone]);
        _detail = ExfilLinkLabel([[Utils exfilKhaki] colorWithAlphaComponent:0.85]);
        _status = ExfilLinkLabel([Utils exfilBone]);
        _timer = ExfilLinkLabel([[Utils exfilKhaki] colorWithAlphaComponent:0.7]);
        _timer.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
        _tip = ExfilLinkLabel([[Utils exfilKhaki] colorWithAlphaComponent:0.55]);
        for (UILabel* l in @[_eyebrow, _title, _detail, _status, _timer, _tip]) [self addSubview:l];

        NSMutableArray* segs = [NSMutableArray array];
        for (NSInteger i = 0; i < kExfilLinkSteps; i++) {
            UIView* s = [[UIView alloc] init];
            s.layer.borderWidth = 1;
            s.layer.borderColor = [Utils exfilHairline].CGColor;
            s.clipsToBounds = YES;
            [self addSubview:s];
            [segs addObject:s];
        }
        _segments = segs;

        // A bright sliver that runs across the step in progress
        _sweep = [[UIView alloc] init];
        _sweep.backgroundColor = [[Utils exfilFlare] colorWithAlphaComponent:0.55];

        [self setText:@"Exfil · secure link" on:_eyebrow];
        [self setText:@"Swipe from the left edge to cancel" on:_tip];
    }
    return self;
}

- (void) resetWithTitle:(NSString*)title detail:(NSString*)detail {
    [self.layer removeAllAnimations];
    self.alpha = 1;
    self.hidden = NO;
    [self setText:title on:_title];
    [self setText:detail on:_detail];
    _startTime = CACurrentMediaTime();
    _step = -1;
    [self setStep:0 text:@"Contacting your PC"];
    [self tick];
    [_clock invalidate];
    __weak typeof(self) weakSelf = self;
    _clock = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer* t) { [weakSelf tick]; }];
    [self setNeedsLayout];
}

- (void) tick {
    int secs = (int)(CACurrentMediaTime() - _startTime);
    _timer.text = [NSString stringWithFormat:@"T+%02d:%02d", secs / 60, secs % 60];
}

- (void) setStep:(NSInteger)step text:(NSString*)text {
    step = MIN(MAX(step, 0), kExfilLinkSteps - 1);
    if (step < _step) return;   // stages only move forward
    _step = step;
    [self setText:[@"▸ " stringByAppendingString:text ?: @""] on:_status];
    self.accessibilityLabel = text;
    for (NSInteger i = 0; i < kExfilLinkSteps; i++) {
        UIView* s = _segments[i];
        s.backgroundColor = i < step ? [[Utils exfilKhaki] colorWithAlphaComponent:0.8] : UIColor.clearColor;
        s.layer.borderColor = (i == step ? [[Utils exfilFlare] colorWithAlphaComponent:0.8]
                               : [[Utils exfilKhaki] colorWithAlphaComponent:i < step ? 0.8 : 0.35]).CGColor;
    }
    [_sweep removeFromSuperview];
    [_segments[step] addSubview:_sweep];
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [self startSweep];
}

- (void) startSweep {
    UIView* seg = _sweep.superview;
    if (seg == nil || seg.bounds.size.width <= 0) return;
    CGFloat w = MAX(8, seg.bounds.size.width * 0.35);
    _sweep.frame = CGRectMake(-w, 0, w, seg.bounds.size.height);
    [_sweep.layer removeAllAnimations];
    CABasicAnimation* run = [CABasicAnimation animationWithKeyPath:@"position.x"];
    run.fromValue = @(-w / 2);
    run.toValue = @(seg.bounds.size.width + w / 2);
    run.duration = 0.9;
    run.repeatCount = HUGE_VALF;
    run.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_sweep.layer addAnimation:run forKey:@"sweep"];
}

- (void) finish {
    [_clock invalidate];
    _clock = nil;
    [self setStep:kExfilLinkSteps - 1 text:@"Link established"];
    for (UIView* s in _segments) s.backgroundColor = [[Utils exfilFlare] colorWithAlphaComponent:0.7];
    [UIView animateWithDuration:0.35 delay:0.15 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.alpha = 0;
    } completion:^(BOOL done) {
        if (done) self.hidden = YES;
    }];
}

- (void) setContentRect:(CGRect)contentRect {
    if (CGRectEqualToRect(contentRect, _contentRect)) return;
    _contentRect = contentRect;
    [self setNeedsLayout];
}

- (void) layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    UIEdgeInsets safe = self.safeAreaInsets;
    // Center on the picture's area (above the portrait buttons), kept inside the safe area.
    // Equal margins left and right, so a camera notch on one side doesn't push it off-center.
    CGFloat side = MAX(safe.left, safe.right);
    CGRect area = UIEdgeInsetsInsetRect(b, UIEdgeInsetsMake(safe.top, side, safe.bottom, side));
    if (!CGRectIsEmpty(_contentRect)) {
        CGRect inside = CGRectIntersection(_contentRect, area);
        area = CGRectIsEmpty(inside) ? _contentRect : inside;
    }
    BOOL compact = area.size.height < 300 || area.size.width < 300;
    CGRect frame = CGRectInset(area, compact ? 10 : 18, compact ? 10 : 18);

    // Corner brackets around the picture's area
    CGFloat L = MIN(compact ? 20 : 28, MIN(frame.size.width, frame.size.height) / 5);
    UIBezierPath* p = [UIBezierPath bezierPath];
    CGFloat x0 = CGRectGetMinX(frame), x1 = CGRectGetMaxX(frame), y0 = CGRectGetMinY(frame), y1 = CGRectGetMaxY(frame);
    [p moveToPoint:CGPointMake(x0, y0 + L)]; [p addLineToPoint:CGPointMake(x0, y0)]; [p addLineToPoint:CGPointMake(x0 + L, y0)];
    [p moveToPoint:CGPointMake(x1 - L, y0)]; [p addLineToPoint:CGPointMake(x1, y0)]; [p addLineToPoint:CGPointMake(x1, y0 + L)];
    [p moveToPoint:CGPointMake(x1, y1 - L)]; [p addLineToPoint:CGPointMake(x1, y1)]; [p addLineToPoint:CGPointMake(x1 - L, y1)];
    [p moveToPoint:CGPointMake(x0 + L, y1)]; [p addLineToPoint:CGPointMake(x0, y1)]; [p addLineToPoint:CGPointMake(x0, y1 - L)];
    _brackets.path = p.CGPath;
    _brackets.frame = b;

    // Compact (folded, upright): no eyebrow or tip, a smaller title, tighter rows.
    // Rows are as tall as their text, so nothing is ever cut off.
    CGFloat w = MIN(360, frame.size.width - 24);
    CGFloat left = floor(CGRectGetMidX(frame) - w / 2);
    CGFloat titleGap = 4, detailGap = compact ? 14 : 22, barH = 10, barGap = compact ? 8 : 10, statusGap = 3, timerH = 16;
    CGFloat eyebrowH = 0, titleH = 0, detailH = 0, statusH = 0, total = 0;
    BOOL eyebrow = !compact;
    for (CGFloat size = compact ? 22 : 30; ; size -= 2) {
        eyebrowH = eyebrow ? [self fit:_eyebrow font:[Utils exfilFontOfSize:12] kern:5 width:w] + 6 : 0;
        titleH = [self fit:_title font:[Utils exfilFontOfSize:size] kern:size / 10 width:w];
        detailH = [self fit:_detail font:[Utils exfilBodyFontOfSize:14] kern:1.5 width:w];
        statusH = [self fit:_status font:[Utils exfilFontOfSize:15] kern:2 width:w];
        total = eyebrowH + titleH + titleGap + detailH + detailGap + barH + barGap + statusH + statusGap + timerH;
        if (total <= frame.size.height || size <= 14) break;
        eyebrow = NO;   // short of room: this goes first, then the title shrinks
    }
    _eyebrow.hidden = !eyebrow;
    CGFloat tipH = [self fit:_tip font:[Utils exfilBodyFontOfSize:12] kern:1.5 width:w];
    CGFloat y = floor(CGRectGetMidY(frame) - total / 2);
    _tip.hidden = compact || frame.size.height < 360 || y + total + 12 > y1 - 12 - tipH;
    if (eyebrow) _eyebrow.frame = CGRectMake(left, y, w, eyebrowH - 6);
    y += eyebrowH;
    _title.frame = CGRectMake(left, y, w, titleH); y += titleH + titleGap;
    _detail.frame = CGRectMake(left, y, w, detailH); y += detailH + detailGap;

    CGFloat gap = 4, segW = (w - gap * (kExfilLinkSteps - 1)) / kExfilLinkSteps;
    for (NSInteger i = 0; i < kExfilLinkSteps; i++) {
        _segments[i].frame = CGRectMake(left + i * (segW + gap), y, segW, barH);
    }
    y += barH + barGap;
    // Status and timer centered under the bar, like everything else
    _status.frame = CGRectMake(left, y, w, statusH); y += statusH + statusGap;
    _timer.frame = CGRectMake(left, y, w, timerH);

    _tip.frame = CGRectMake(left, y1 - 12 - tipH, w, tipH);
    if (_sweep.superview != nil && _sweep.layer.animationKeys.count == 0) [self startSweep];
}

- (void) didMoveToWindow {
    [super didMoveToWindow];
    if (self.window == nil) { [_clock invalidate]; _clock = nil; }
}

@end
#endif

#if !TARGET_OS_TV
// Exfil: picture in picture. Swipe home during a stream and it keeps playing in
// a small window, still connected, so coming back needs no reconnect. The window
// only offers close and back-to-app: tapping its play/pause does nothing, since a
// paused live stream would just fall behind.
@interface StreamFrameViewController () <AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate> {
    AVPictureInPictureController* _exfilPip;
    BOOL _exfilPipActive;
    BOOL _exfilPipStarting;
    BOOL _exfilPipStopping;   // already on its way back to the full screen
    // Picture in picture closed (or another app's video took it) while Exfil is
    // in the background: the stream is kept for a short while, without sound,
    // so switching straight back resumes it instead of reconnecting
    UIBackgroundTaskIdentifier _exfilHoldTask;
    NSTimer* _exfilHoldTimer;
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
#if !TARGET_OS_TV
    ExfilLinkView *_linkView;
#endif
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    CGSize _keyboardSize;

    // Exfil: restarting the stream to follow a screen size change
    BOOL _restarting;
    BOOL _exfilAwaitingPicture;    // a resize restart hasn't shown a picture yet
    CFTimeInterval _exfilStartedAt; // when the current start began talking to the PC
    NSInteger _exfilRestartRetries; // quiet retries used for the current restart
    NSInteger _exfilDropReconnects; // reconnects after a mid-stream drop, in the current window
    NSDate* _exfilDropWindowStart;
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
    UIButton *_exfilLayoutButton;
    UIButton *_exfilWindowsButton;
    UIButton *_exfilLookButton;       // combat look sensitivity, right from the dock
    UIView *_exfilLookPanel;
    UIButton *_exfilLookDismiss;
    UILabel *_exfilLookValue;
    UISlider *_exfilLookSlider;
    BOOL _exfilPanelIsVolume;         // the same panel, showing the stream volume instead
    BOOL _exfilInventory;          // combat controls set aside while the inventory is open
    UIView *_exfilBackToCombat;     // the TAB button kept on screen while the inventory is open
    ExfilStashPad *_exfilStash;     // your own buttons over the stash (R to rotate, unless changed)
    NSLayoutConstraint *_exfilStripCenterY;
    ExfilPortraitTray *_exfilTray;             // portrait buttons under the stream
    UILayoutGuide *_exfilStreamGuide;          // the part of the screen the stream picture gets
    NSLayoutConstraint *_exfilStreamGuideBottom;
    NSLayoutConstraint *_exfilDockOnStream;    // dock's bottom against the stream area
    NSLayoutConstraint *_exfilDockSafeBottom;  // how low the dock may go
    NSLayoutConstraint *_exfilStripTrailing;
    NSLayoutConstraint *_exfilStripLeading;      // used instead when the strip is set to the left
    NSLayoutConstraint *_exfilStripHeight;
    NSLayoutConstraint *_exfilHudLeft;         // the monitor can be dragged anywhere
    NSLayoutConstraint *_exfilHudTop;
    CGPoint _exfilHudDragStart;
    BOOL _exfilHudDragging;
    NSMutableArray<NSLayoutConstraint*> *_exfilDockSizes;
    UIView *_exfilExternalView;        // the picture on a plugged-in monitor
    ExfilExternalPad *_exfilExternalPad; // the phone's controls while the picture is on the monitor
    BOOL _exfilOnExternal;
    NSLayoutConstraint *_exfilGrabberOnStream;
    CGFloat _exfilTrayLiveHeight;
    NSLayoutConstraint *_exfilGrabberCenterX;  // the show button moves into the tray's top bar upright
    BOOL _exfilTraySnapped;                    // the bar being dragged sits at the fitted height
    BOOL _exfilTrayOnlyChange;                 // the pending resize check comes from the tray's bar alone
    NSString* _exfilRestartText;
    BOOL _exfilResumeOnRestart;
    BOOL _exfilLastStartResumed;               // the current start only picks the stream back up: its retries must too
    BOOL _exfilReconnecting;                   // looking for a way back to the PC
    BOOL _exfilReconnectSure;                  // the stream has ended, so reconnect whatever the search finds
    ExfilLink _exfilLink;                      // the connection, second by second
    NSInteger _exfilLinkQuiet;                 // seconds left to not judge it (a speed test fills the link)
    int _exfilFullKbps;                        // the bitrate before quality was lowered by itself, 0 if it wasn't
    NSInteger _exfilStallTicks;
    UIButton* _exfilOutputButton;
    UIButton* _exfilClipboardButton;
    BOOL _exfilSpeedTestRunning;              // while the bar is being dragged, else 0
    UIButton* _exfilScreensButton;             // pick which PC monitor the stream shows
    NSInteger _exfilShownScreen;               // 1-based monitor picked this session, 0 = Apollo's default
    NSString* _exfilShownScreenID;             // the same one's name on the PC, when Exfil PC told us
    ExfilScreenPicker* _exfilScreenPicker;     // the PC screens panel, while it's open
    UIButton* _exfilScreenPickerDismiss;
    UIView* _exfilWeakBanner;                  // "Weak connection" with lighter-stream choices
    UIView* _exfilSoundBanner;                 // "No sound from your PC" with a retry
    CFTimeInterval _exfilPictureSince;         // when this stream's first picture showed, 0 before
    BOOL _exfilSoundWarned;                    // shown once per stream
    BOOL _exfilSoundRecovered;                 // quiet audio rebuild tried this stream
    NSInteger _exfilSoundRetries;              // retries this visit, to change the advice
    NSString* _exfilSoundOfferID;              // the other PC output the banner is asking about, nil when it isn't
    BOOL _exfilSoundOfferDeclined;             // closed with ✕: don't ask again this visit
    NSDate* _exfilSoundOfferAskedAt;
    NSInteger _exfilSoundOfferTicks;           // seconds since Exfil PC was last asked
    BOOL _exfilSoundOfferUnsupported;          // no such thing on this PC (an older Exfil PC)
    NSDate* _exfilWeakShownAt;
    BOOL _exfilWeakDismissed;                  // closed with ✕: don't ask again for 5 minutes
    NSDate* _exfilWeakDismissedAt;
    NSInteger _exfilJitterySeconds;            // seconds in a row the round trip has been unsteady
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
    
#if !TARGET_OS_TV
    __weak typeof(self) weakPadSelf = self;
    [ExfilGamepad shared].onStatus = ^(NSString* text) { [weakPadSelf showExfilToast:text]; };
#endif
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    CGRect streamRect = [self exfilStreamRect];
#if TARGET_OS_TV
    BOOL useScrollView = _settings.absoluteTouchMode;
#else
    BOOL useScrollView = YES;   // pinch to zoom: touch mode, and upright in either mode
#endif
    _streamView = [[StreamView alloc] initWithFrame:useScrollView ? (CGRect){CGPointZero, streamRect.size} : streamRect];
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
                                            renderView:[self exfilRenderView]
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
#if !TARGET_OS_TV
    _exfilStartedAt = CACurrentMediaTime();
    // A monitor plugged in or out mid-stream: move the picture (resizes the PC's display)
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(scheduleResizeCheck)
                                                 name:ExfilExternalDisplayChangedNotification object:nil];
#endif
    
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
    
    // Scroll and zoom: absolute touch mode (and, on iOS, upright with Pinch to Zoom on)
    if (useScrollView) {
        _scrollView = [[UIScrollView alloc] initWithFrame:streamRect];
#if !TARGET_OS_TV
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:2];
        _scrollView.delaysContentTouches = NO;   // the mouse mustn't lag behind the finger
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        [_scrollView setMaximumZoomScale:10.0f];
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
#if !TARGET_OS_TV
        __weak typeof(self) weakSelf = self;
        _streamView.exfilOnDragHeld = ^{ [weakSelf exfilUpdateZoom]; };
#endif
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
#if !TARGET_OS_TV
    // Exfil's own connecting screen replaces Moonlight's spinner and stage text
    _linkView = [[ExfilLinkView alloc] initWithFrame:self.view.bounds];
    _linkView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_linkView];
    _linkView.contentRect = streamRect;
    [_linkView resetWithTitle:@"Establishing link" detail:[self exfilLinkDetail]];
    [self addExfilControls];
#else
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
    [self.view addSubview:_tipLabel];
#endif
}

#if !TARGET_OS_TV
// "Home network · Native 1348×830": where the stream runs and how sharp it is
- (NSString*) exfilLinkDetail {
    NSString* where = [Utils exfilOnCellular] ? @"Cellular" : [Utils exfilAway] ? @"Via Tailscale" : @"Home network";
    NSString* size = [NSString stringWithFormat:@"%d×%d", self.streamConfig.width, self.streamConfig.height];
    if ([ExfilExternalDisplay renderHost] != nil) return [NSString stringWithFormat:@"%@ · Display %@", where, size];
    if ([Utils exfilMirrorPCScreen]) return [NSString stringWithFormat:@"%@ · Mirror %@", where, size];
    if ([Utils matchScreenEnabled]) {
        NSString* choice = @[@"720p", @"1080p", @"Native"][[Utils exfilResolutionChoice]];
        return [NSString stringWithFormat:@"%@ · %@ %@", where, choice, size];
    }
    return [NSString stringWithFormat:@"%@ · %@", where, size];
}
#endif

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
        ExfilPointerFollowEnd();
#if !TARGET_OS_TV
        [_exfilTray releaseAll];
        [_exfilStash releaseAll];
#endif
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
    [self exfilTearDownPictureInPicture];
    [_exfilExternalView removeFromSuperview];
    _exfilExternalView = nil;
    [_exfilExternalPad releaseAll];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:ExfilExternalDisplayChangedNotification object:nil];
    [_exfilCombat releaseAll];
    [_exfilStash releaseAll];
    [_exfilFadeTimer invalidate];
    _exfilFadeTimer = nil;
    [_exfilHudTimer invalidate];
    _exfilHudTimer = nil;
#endif
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    // Away from the app, leave at once: iOS can freeze it partway through an
    // animation, and this screen would still be there, dead, on the way back
    BOOL animated = [UIApplication sharedApplication].applicationState == UIApplicationStateActive;
    [self.navigationController popToRootViewControllerAnimated:animated];
    if (!animated) [self.navigationController.view layoutIfNeeded];
}

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
#if !TARGET_OS_TV
    // Never leave a key or mouse button held while the app isn't in front
    [_exfilCombat releaseAll];
    [_exfilTray releaseAll];
    [_exfilStash releaseAll];
    // The controller mapper keeps steering from the last stick values it saw, and an inactive app
    // gets no new controller events, so let go of everything now
    [[ExfilGamepad shared] releaseAll];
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
#if !TARGET_OS_TV
    if (_exfilPipActive) {
        // Playing in picture in picture: in use, not inactive
        _inactivityTimer = nil;
        return;
    }
#endif
    Log(LOG_I, @"Terminating stream after inactivity");

    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
#if !TARGET_OS_TV
    if (_exfilHoldTimer != nil && _streamMan != nil) {
        // Back during the hold: the picture was off screen with nowhere to
        // draw, so start it again from a full frame
        [_streamMan.exfilRenderer exfilResetDisplayLayer];
    }
    [self exfilEndHold];
    [self exfilReturnFromPictureInPicture];
#endif
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
#if !TARGET_OS_TV
    if (_exfilPipActive || _exfilPipStarting) {
        Log(LOG_I, @"Backgrounded into picture in picture: keeping the stream");
        return;
    }
    if (_exfilPip.isPictureInPicturePossible && _streamMan != nil && !_restarting) {
        // Picture in picture may still be on its way in: hold briefly, and the
        // hold ends the stream if it never starts
        Log(LOG_I, @"Backgrounded: holding the stream briefly");
        [self exfilBeginHold];
        return;
    }
#endif
    Log(LOG_I, @"Terminating stream immediately for backgrounding");

    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    [self returnToMainFrame];
}

#if !TARGET_OS_TV
#pragma mark - Picture in picture

- (void) exfilSetUpPictureInPicture {
    if (![AVPictureInPictureController isPictureInPictureSupported] || ![Utils exfilPictureInPicture]) return;
    VideoDecoderRenderer* renderer = _streamMan.exfilRenderer;
    AVSampleBufferDisplayLayer* layer = renderer.exfilDisplayLayer;
    if (layer == nil) return;
    AVPictureInPictureControllerContentSource* source =
        [[AVPictureInPictureControllerContentSource alloc] initWithSampleBufferDisplayLayer:layer playbackDelegate:self];
    if (_exfilPip == nil) {
        _exfilPip = [[AVPictureInPictureController alloc] initWithContentSource:source];
        _exfilPip.delegate = self;
        _exfilPip.canStartPictureInPictureAutomaticallyFromInline = YES;
        _exfilPip.requiresLinearPlayback = YES;   // no skip buttons
        // Hide play/pause too, leaving only back-to-app and close. iOS has no
        // public switch for this; this undocumented one is what other apps use.
        // If a future iOS drops it, the window just keeps its usual buttons.
        @try {
            [_exfilPip setValue:@1 forKey:@"controlsStyle"];
        } @catch (NSException* e) {
            Log(LOG_W, @"Couldn't hide the picture in picture controls: %@", e.reason);
        }
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(exfilDisplayLayerChanged:)
                                                     name:ExfilDisplayLayerChangedNotification object:nil];
    } else {
        _exfilPip.contentSource = source;
    }
    [_exfilPip invalidatePlaybackState];
}

- (void) exfilDisplayLayerChanged:(NSNotification*)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (note.object == self->_streamMan.exfilRenderer) [self exfilSetUpPictureInPicture];
    });
}

- (void) exfilTearDownPictureInPicture {
    [self exfilEndHold];
    if (_exfilPip == nil) return;
    [[NSNotificationCenter defaultCenter] removeObserver:self name:ExfilDisplayLayerChangedNotification object:nil];
    if (_exfilPip.isPictureInPictureActive) [_exfilPip stopPictureInPicture];
    _exfilPip.delegate = nil;
    _exfilPip = nil;
    _exfilPipActive = _exfilPipStarting = _exfilPipStopping = NO;
}

/// Back in the app by any route (its icon, the app switcher): the small window
/// flies back into the stream's place, as if its back-to-app button was tapped
- (void) exfilReturnFromPictureInPicture {
    if (!_exfilPipActive || _exfilPipStopping) return;
    Log(LOG_I, @"Back in the app: returning picture in picture to the stream");
    [_exfilPip stopPictureInPicture];
}

- (void) exfilBeginHold {
    if (_exfilHoldTimer != nil) return;
    ExfilAudioHeld = YES;
    __weak typeof(self) weakSelf = self;
    _exfilHoldTask = [[UIApplication sharedApplication] beginBackgroundTaskWithName:@"Exfil stream hold" expirationHandler:^{
        [weakSelf exfilHoldExpired];
    }];
    // Apollo keeps the session for 20 s of silence; stay a little under that
    _exfilHoldTimer = [NSTimer scheduledTimerWithTimeInterval:18 repeats:NO block:^(NSTimer* t) {
        [weakSelf exfilHoldExpired];
    }];
}

- (void) exfilHoldExpired {
    if (_exfilHoldTimer == nil && _exfilHoldTask == UIBackgroundTaskInvalid) return;
    if (_exfilPipActive || _exfilPipStarting) {   // picture in picture came up after all
        [self exfilEndHold];
        return;
    }
    Log(LOG_I, @"Ending the held stream: the app stayed in the background");
    // Keep the background time until the stream is closed and its screen is
    // gone: giving it back first lets iOS freeze the app halfway through
    UIBackgroundTaskIdentifier task = _exfilHoldTask;
    _exfilHoldTask = UIBackgroundTaskInvalid;
    [self exfilEndHold];
    [[NSNotificationCenter defaultCenter] postNotificationName:ExfilStreamHoldEndedNotification object:nil];
    [self returnToMainFrame];
    if (task != UIBackgroundTaskInvalid) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [[UIApplication sharedApplication] endBackgroundTask:task];
        });
    }
}

- (void) exfilEndHold {
    ExfilAudioHeld = NO;
    [_exfilHoldTimer invalidate];
    _exfilHoldTimer = nil;
    if (_exfilHoldTask != UIBackgroundTaskInvalid) {
        UIBackgroundTaskIdentifier task = _exfilHoldTask;
        _exfilHoldTask = UIBackgroundTaskInvalid;
        [[UIApplication sharedApplication] endBackgroundTask:task];
    }
}

- (void) pictureInPictureControllerWillStartPictureInPicture:(AVPictureInPictureController*)controller {
    _exfilPipStarting = YES;
    _exfilPipStopping = NO;
    [_streamMan.exfilRenderer exfilSetOffScreen:YES];
    // Never leave a key or button held while the picture is in a small window
    [_exfilCombat releaseAll];
    [_exfilTray releaseAll];
    [_exfilStash releaseAll];
    [[ExfilGamepad shared] releaseAll];
}

- (void) pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController*)controller {
    _exfilPipStarting = NO;
    _exfilPipActive = YES;
    [self exfilEndHold];
    Log(LOG_I, @"Picture in picture started");
    // Left and came straight back before the window had finished opening
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateActive) [self exfilReturnFromPictureInPicture];
}

- (void) pictureInPictureControllerWillStopPictureInPicture:(AVPictureInPictureController*)controller {
    _exfilPipStopping = YES;
}

- (void) pictureInPictureController:(AVPictureInPictureController*)controller failedToStartPictureInPictureWithError:(NSError*)error {
    Log(LOG_W, @"Picture in picture failed to start: %@", error);
    _exfilPipStarting = NO;
    [_streamMan.exfilRenderer exfilSetOffScreen:NO];
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) [self exfilBeginHold];
}

- (void) pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController*)controller {
    _exfilPipActive = _exfilPipStarting = _exfilPipStopping = NO;
    [_streamMan.exfilRenderer exfilSetOffScreen:NO];
    Log(LOG_I, @"Picture in picture stopped");
    // The layer comes back from the small window frozen on its last frame:
    // swap in a fresh one and ask the PC for a full frame to start it
    [_streamMan.exfilRenderer exfilResetDisplayLayer];
    // Closed with its X, or another app's video took the window: keep the
    // stream a short while in case the person comes straight back
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) [self exfilBeginHold];
}

- (void) pictureInPictureController:(AVPictureInPictureController*)controller
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:(void (^)(BOOL))completionHandler {
    _exfilPipStopping = YES;
    completionHandler(YES);
}

// Playback: a live stream that is always playing and can't be paused or skipped
- (void) pictureInPictureController:(AVPictureInPictureController*)controller setPlaying:(BOOL)playing {
    [controller invalidatePlaybackState];   // stays playing; redraw the button
}

- (CMTimeRange) pictureInPictureControllerTimeRangeForPlayback:(AVPictureInPictureController*)controller {
    return CMTimeRangeMake(kCMTimeNegativeInfinity, kCMTimePositiveInfinity);   // live
}

- (BOOL) pictureInPictureControllerIsPlaybackPaused:(AVPictureInPictureController*)controller {
    return NO;
}

- (void) pictureInPictureController:(AVPictureInPictureController*)controller didTransitionToRenderSize:(CMVideoDimensions)newRenderSize {
}

- (void) pictureInPictureController:(AVPictureInPictureController*)controller skipByInterval:(CMTime)skipInterval completionHandler:(void (^)(void))completionHandler {
    completionHandler();
}

#pragma mark - Exfil controls

- (UIButton*) exfilButtonWithSymbol:(NSString*)symbol label:(NSString*)label action:(SEL)action {
    UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
    UIImage* image = [[UIImage systemImageNamed:symbol withConfiguration:ExfilSymbolConfig(17)] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    [button setImage:image forState:UIControlStateNormal];
    button.adjustsImageWhenHighlighted = NO;
    button.tintColor = [Utils exfilBone];
    button.accessibilityLabel = label;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button addTarget:self action:@selector(exfilDockButtonDown:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [button addTarget:self action:@selector(exfilDockButtonUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    if (_exfilDockSizes == nil) _exfilDockSizes = [NSMutableArray array];
    for (NSLayoutConstraint* c in @[[button.widthAnchor constraintEqualToConstant:40], [button.heightAnchor constraintEqualToConstant:40]]) {
        c.active = YES;
        [_exfilDockSizes addObject:c];
    }
    return button;
}

/// Sound and screen: where the game's audio plays, and whether the phone gets
/// its own screen or mirrors the PC's (for when someone's playing at the PC)
- (UIButton*) exfilOutputButton {
    _exfilOutputButton = [self exfilButtonWithSymbol:@"speaker.wave.2" label:@"Sound and screen" action:@selector(exfilOutputTapped)];
    _exfilOutputButton.showsMenuAsPrimaryAction = YES;
    [self refreshExfilOutputMenu];
    return _exfilOutputButton;
}

- (void) exfilOutputTapped {
    // The menu opens on its own; this just keeps the controls awake
    [self wakeExfilControls];
}

- (void) refreshExfilOutputMenu {
    NSInteger audio = [Utils exfilAudioOutput];
    BOOL mirror = [Utils exfilMirrorPCScreen];
    __weak typeof(self) weakSelf = self;

    NSArray* names = @[@"Phone", @"PC", @"Phone + PC"];
    NSArray* symbols = @[@"iphone", @"desktopcomputer", @"hifispeaker.2"];
    NSMutableArray* soundItems = [NSMutableArray array];
    for (NSInteger i = 0; i < 3; i++) {
        UIAction* a = [UIAction actionWithTitle:names[i] image:[UIImage systemImageNamed:symbols[i]] identifier:nil handler:^(UIAction* x) {
            [weakSelf exfilSetAudioOutput:i];
        }];
        a.state = audio == i ? UIMenuElementStateOn : UIMenuElementStateOff;
        [soundItems addObject:a];
    }
    UIAction* volume = [UIAction actionWithTitle:@"Stream volume" image:[UIImage systemImageNamed:@"slider.horizontal.3"] identifier:nil handler:^(UIAction* x) {
        [weakSelf exfilVolumeTapped];
    }];
    volume.subtitle = audio == 1 ? @"Sound is set to the PC only" : [NSString stringWithFormat:@"%@, on this device only", [self exfilVolumeText]];
    if (audio == 1) volume.attributes = UIMenuElementAttributesDisabled;
    UIAction* own = [UIAction actionWithTitle:@"Phone-shaped screen" image:[UIImage systemImageNamed:@"rectangle.portrait"] identifier:nil handler:^(UIAction* x) {
        [weakSelf exfilSetMirror:NO];
    }];
    own.subtitle = @"Best away from the PC";
    own.state = mirror ? UIMenuElementStateOff : UIMenuElementStateOn;
    UIAction* mirrorAction = [UIAction actionWithTitle:@"Mirror my PC screen" image:[UIImage systemImageNamed:@"rectangle.on.rectangle"] identifier:nil handler:^(UIAction* x) {
        [weakSelf exfilSetMirror:YES];
    }];
    mirrorAction.subtitle = @"Use while playing at the PC: no stutter";
    mirrorAction.state = mirror ? UIMenuElementStateOn : UIMenuElementStateOff;

    _exfilOutputButton.menu = [UIMenu menuWithTitle:@"" children:@[
        [UIMenu menuWithTitle:@"SOUND PLAYS ON" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:soundItems],
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[volume]],
        [UIMenu menuWithTitle:@"SCREEN" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[own, mirrorAction]],
        [UIAction actionWithTitle:@"PC screens" image:[UIImage systemImageNamed:@"display.2"] identifier:nil handler:^(UIAction* x) { [weakSelf exfilScreensTapped]; }],
        [UIMenu menuWithTitle:@"Clipboard" image:[UIImage systemImageNamed:@"doc.on.clipboard"] identifier:nil options:0 children:[self exfilClipboardMenuItems]],
    ]];
    NSString* symbol = audio == 1 ? @"desktopcomputer" : audio == 2 ? @"hifispeaker.2" : @"speaker.wave.2";
    [_exfilOutputButton setImage:[[UIImage systemImageNamed:symbol withConfiguration:ExfilSymbolConfig(19)] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
}

- (BOOL) exfilCanRestartNow {
    if (_restarting || _streamMan == nil) {
        [self showExfilToast:@"STILL CONNECTING, TRY AGAIN IN A MOMENT"];
        return NO;
    }
    return YES;
}

- (void) exfilSetAudioOutput:(NSInteger)output {
    NSInteger old = [Utils exfilAudioOutput];
    if (old == output) return;
    // PC only <-> both is just the phone muting itself; anything involving
    // "phone only" changes which device the PC plays to, so reconnect
    BOOL reconnect = (old == 0) != (output == 0);
    if (reconnect && ![self exfilCanRestartNow]) return;
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [Utils setExfilAudioOutput:output];
    [self refreshExfilOutputMenu];
    NSString* where = @[@"PHONE", @"PC", @"PHONE + PC"][output];
    if (!reconnect) {
        [self showExfilToast:[NSString stringWithFormat:@"SOUND ON %@", where]];
        return;
    }
    self.streamConfig.playAudioOnPC = output != 0;
    _exfilRestartText = [NSString stringWithFormat:@"Moving sound to the %@...", output == 0 ? @"phone" : @"PC"];
    _exfilResumeOnRestart = YES;
    [self restartStreamWithSize:CGSizeMake(self.streamConfig.width, self.streamConfig.height)];
}

- (void) exfilSetMirror:(BOOL)mirror {
    if ([Utils exfilMirrorPCScreen] == mirror || ![self exfilCanRestartNow]) return;
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [Utils setExfilMirrorPCScreen:mirror];
    [self refreshExfilOutputMenu];
    self.streamConfig.optimizeGameSettings = !mirror;
    UIWindow* window = self.view.window;
    CGSize size = mirror ? [Utils exfilMirrorStreamSize]
        : [Utils matchScreenEnabled] && window != nil
        ? [Utils streamSizeForBounds:[Utils exfilStreamAreaForWindowSize:window.bounds.size safeBottom:window.safeAreaInsets.bottom] scale:window.screen.scale portrait:window.bounds.size.height > window.bounds.size.width]
        : CGSizeMake(self.streamConfig.width, self.streamConfig.height);
    _exfilRestartText = mirror ? @"Switching to your PC's screen..." : @"Back to the phone's screen...";
    [self restartStreamWithSize:size];
}

/// PC screens: for PCs with more than one monitor. Apollo switches which
/// monitor it streams on Ctrl+Alt+Shift+F1…F13 (F1 = its first display), and
/// Windows moves the active window to the next monitor on Win+Shift+Right.
/// Also in Sound and screen, for when the bar is too narrow to show this button.
- (UIButton*) exfilScreensButton {
    _exfilScreensButton = [self exfilButtonWithSymbol:@"display.2" label:@"PC screens" action:@selector(exfilScreensTapped)];
    return _exfilScreensButton;
}

- (void) exfilScreensTapped {
    if (_exfilScreenPicker != nil) { [self exfilCloseScreenPicker]; return; }
    [self exfilCloseLookPanel];
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self wakeExfilControls];
    [_exfilFadeTimer invalidate];   // and they stay lit while the panel is open

    _exfilScreenPickerDismiss = [UIButton buttonWithType:UIButtonTypeCustom];
    _exfilScreenPickerDismiss.frame = self.view.bounds;
    _exfilScreenPickerDismiss.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _exfilScreenPickerDismiss.accessibilityLabel = @"Close PC screens";
    [_exfilScreenPickerDismiss addTarget:self action:@selector(exfilCloseScreenPicker) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_exfilScreenPickerDismiss];

    ExfilScreenPicker* picker = [[ExfilScreenPicker alloc] initWithShownID:_exfilShownScreenID number:_exfilShownScreen];
    __weak typeof(self) weakSelf = self;
    picker.onPick = ^(NSInteger number, NSString* ident, NSString* name) {
        [weakSelf exfilShowScreen:number ident:ident name:name];
    };
    picker.onMoveWindow = ^{ [weakSelf exfilMoveWindowToNextScreen]; };
    [self.view addSubview:picker];
    UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
    // Above the bar, or below it when the bar sits too high for that (upright, over the trackpad)
    CGRect dock = [_exfilDock convertRect:_exfilDock.bounds toView:self.view];
    CGFloat height = [picker systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].height + 30;   // and a line of text
    BOOL above = CGRectGetMinY(dock) - 10 - height >= CGRectGetMinY(safe.layoutFrame) + 8;
    NSLayoutConstraint* byDock = above
        ? [picker.bottomAnchor constraintEqualToAnchor:_exfilDock.topAnchor constant:-10]
        : [picker.topAnchor constraintEqualToAnchor:_exfilDock.bottomAnchor constant:10];
    byDock.priority = UILayoutPriorityDefaultLow;   // never squeezes the panel
    [NSLayoutConstraint activateConstraints:@[
        byDock,
        [picker.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-8],
        [picker.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor constant:8],
        [picker.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [picker.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-24],
    ]];
    _exfilScreenPicker = picker;
    [self.view layoutIfNeeded];
    [picker appearFrom:_exfilScreensButton.hidden ? _exfilOutputButton : _exfilScreensButton below:!above];
    [self exfilLoadScreensFor:picker];
}

- (void) exfilCloseScreenPicker {
    if (_exfilScreenPicker == nil) return;
    ExfilScreenPicker* picker = _exfilScreenPicker;
    _exfilScreenPicker = nil;
    [_exfilScreenPickerDismiss removeFromSuperview];
    _exfilScreenPickerDismiss = nil;
    [picker disappear];
    [self wakeExfilControls];
}

/// Asks Exfil PC which screens there are and what's on each, and again every few
/// seconds for as long as the panel is open.
- (void) exfilLoadScreensFor:(ExfilScreenPicker*)picker {
    if (_exfilScreenPicker != picker) return;
    HttpManager* hMan = [self exfilHttpManager];
    __weak typeof(self) weakSelf = self;
    __weak ExfilScreenPicker* weakPicker = picker;
    void (^again)(void) = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            ExfilScreenPicker* p = weakPicker;
            if (p != nil) [weakSelf exfilLoadScreensFor:p];
        });
    };
    if (hMan == nil || [UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
        if (hMan == nil) [picker showNumbersOnly:@"Still connecting to your PC"];
        again();
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSInteger status = 0;
        NSData* data = [hMan exfilPCGet:@"screens" status:&status];
        id reply = data != nil ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSArray* list = [reply isKindOfClass:[NSDictionary class]] ? reply[@"screens"] : nil;
        NSMutableArray<NSDictionary*>* screens = [NSMutableArray array];
        if ([list isKindOfClass:[NSArray class]]) {
            for (id s in list) {
                if ([s isKindOfClass:[NSDictionary class]] && [s[@"id"] isKindOfClass:[NSString class]]) [screens addObject:s];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (screens.count > 0) {
                [weakPicker showScreens:screens];
            } else {
                [weakPicker showNumbersOnly:status == 403 ? @"Your PC doesn't let this phone view its screens. Allow it in Exfil PC."
                    : status >= 400 || status == 200 ? @"Your PC couldn't list its screens"
                    : @"To see your screens here, open the latest Exfil PC on your PC"];
            }
        });
        for (NSDictionary* s in screens) {
            if (weakPicker == nil) break;   // closed meanwhile
            NSString* ident = s[@"id"];
            NSString* query = [ident stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
            NSInteger got = 0;
            NSData* jpeg = [hMan exfilPCGet:[@"screens/picture?id=" stringByAppendingString:query] status:&got];
            UIImage* image = jpeg != nil ? [UIImage imageWithData:jpeg] : nil;
            // An answer without a picture (the PC is locked) clears the old one; no answer leaves it
            if (image != nil || got > 0) {
                dispatch_async(dispatch_get_main_queue(), ^{ [weakPicker showPicture:image forScreen:ident]; });
            }
        }
        dispatch_async(dispatch_get_main_queue(), again);
    });
}

- (void) updateExfilScreensButton {
    // Upright on a phone the bar has no room for it; Sound and screen has the same items
    _exfilScreensButton.hidden = self.view.bounds.size.width < 400;
    _exfilClipboardButton.hidden = self.view.bounds.size.width < 440;
}

// Presses a key combination on the PC: holds each of `held`, taps `vk`, lets go
static void ExfilSendChord(NSArray<NSNumber*>* held, short vk, char mods) {
    for (NSNumber* k in held) LiSendKeyboardEvent(k.shortValue, KEY_ACTION_DOWN, 0);
    LiSendKeyboardEvent(vk, KEY_ACTION_DOWN, mods);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        LiSendKeyboardEvent(vk, KEY_ACTION_UP, mods);
        for (NSNumber* k in held.reverseObjectEnumerator) LiSendKeyboardEvent(k.shortValue, KEY_ACTION_UP, 0);
    });
}

- (void) exfilShowScreen:(NSInteger)screen ident:(NSString*)ident name:(NSString*)name {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    // Ctrl+Alt+Shift+F<n>: Apollo's shortcut, it never reaches Windows
    ExfilSendChord(@[@0xA2, @0xA4, @0xA0], (short)(0x70 + screen - 1), MODIFIER_CTRL | MODIFIER_ALT | MODIFIER_SHIFT);
    _exfilShownScreen = screen;
    _exfilShownScreenID = ident;
    [self exfilCloseScreenPicker];
    [self showExfilToast:[@"SHOWING " stringByAppendingString:name.uppercaseString]];
}

- (void) exfilMoveWindowToNextScreen {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    ExfilSendChord(@[@0x5B, @0xA0], 0x27, MODIFIER_META | MODIFIER_SHIFT);   // Win+Shift+Right
    [self showExfilToast:@"MOVED WINDOW TO NEXT SCREEN"];
}

#pragma mark - Exfil weak connection

/// When the stream starts losing frames, offer lighter qualities. The person
/// picks; nothing changes on its own. A pick lasts until they leave the stream.
- (void) exfilMaybeShowWeakBanner {
    NSInteger current = [Utils exfilLightMode];
    if (_exfilWeakDismissed && _exfilWeakDismissedAt != nil && [[NSDate date] timeIntervalSinceDate:_exfilWeakDismissedAt] > 300) {
        _exfilWeakDismissed = NO;   // closing it quiets it for 5 minutes, not the whole stream
    }
    if (_exfilWeakDismissed || _restarting || _streamMan == nil || _exfilWeakBanner != nil || current >= 2) return;
    if (_exfilWeakShownAt != nil && [[NSDate date] timeIntervalSinceDate:_exfilWeakShownAt] < 60) return;
    _exfilWeakShownAt = [NSDate date];

    UIVisualEffectView* panel = ExfilPanelView();
    UILabel* title = [[UILabel alloc] init];
    title.attributedText = [[NSAttributedString alloc] initWithString:@"WEAK CONNECTION" attributes:@{
        NSKernAttributeName: @1.5, NSFontAttributeName: [Utils exfilFontOfSize:16], NSForegroundColorAttributeName: [Utils exfilBone] }];
    UILabel* sub = [[UILabel alloc] init];
    sub.text = @"A lighter stream lags less";
    sub.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    sub.textColor = [[Utils exfilBone] colorWithAlphaComponent:0.6];
    UIStackView* text = [[UIStackView alloc] initWithArrangedSubviews:@[title, sub]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 1;

    NSMutableArray* views = [NSMutableArray arrayWithObject:text];
    NSArray* names = @[@"FULL", @"BALANCED", @"LIGHT"];
    for (NSInteger m = current + 1; m <= 2; m++) {
        UIButton* b = [UIButton buttonWithType:UIButtonTypeSystem];
        [b setAttributedTitle:[[NSAttributedString alloc] initWithString:names[m] attributes:@{
            NSKernAttributeName: @1.2, NSFontAttributeName: [Utils exfilFontOfSize:15],
            NSForegroundColorAttributeName: [Utils exfilInk] }] forState:UIControlStateNormal];
        b.backgroundColor = [Utils exfilKhaki];
        b.layer.cornerRadius = [Utils exfilSmallCorner];
        b.tag = m;
        b.accessibilityLabel = [NSString stringWithFormat:@"Switch to %@ stream", [names[m] lowercaseString]];
        [b addTarget:self action:@selector(exfilWeakModeTapped:) forControlEvents:UIControlEventTouchUpInside];
        [b.widthAnchor constraintGreaterThanOrEqualToConstant:84].active = YES;
        [b.heightAnchor constraintEqualToConstant:34].active = YES;
        [views addObject:b];
    }
    UIButton* close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:ExfilSymbolConfig(14)] forState:UIControlStateNormal];
    close.tintColor = [[Utils exfilBone] colorWithAlphaComponent:0.7];
    close.accessibilityLabel = @"Keep this quality";
    [close addTarget:self action:@selector(exfilWeakCloseTapped) forControlEvents:UIControlEventTouchUpInside];
    [close.widthAnchor constraintEqualToConstant:34].active = YES;
    [views addObject:close];

    UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:views];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8;
    [row setCustomSpacing:14 afterView:text];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [panel.contentView addSubview:row];
    [self.view addSubview:panel];
    UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:panel.contentView.topAnchor constant:8],
        [row.bottomAnchor constraintEqualToAnchor:panel.contentView.bottomAnchor constant:-8],
        [row.leadingAnchor constraintEqualToAnchor:panel.contentView.leadingAnchor constant:14],
        [row.trailingAnchor constraintEqualToAnchor:panel.contentView.trailingAnchor constant:-6],
        [panel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [panel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:10],
        [panel.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-20],
    ]];
    _exfilWeakBanner = panel;
    panel.alpha = 0;
    panel.transform = CGAffineTransformMakeTranslation(0, -16);
    [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.5 options:0 animations:^{
        panel.alpha = 1;
        panel.transform = CGAffineTransformIdentity;
    } completion:nil];
    [Utils exfilImpact:UIImpactFeedbackStyleLight];

    // Leaves on its own if ignored
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) me = weakSelf;
        if (me != nil && me->_exfilWeakBanner == panel) [me hideExfilWeakBanner];
    });
}

- (void) hideExfilWeakBanner {
    UIView* banner = _exfilWeakBanner;
    _exfilWeakBanner = nil;
    [UIView animateWithDuration:0.25 animations:^{ banner.alpha = 0; } completion:^(BOOL f) { [banner removeFromSuperview]; }];
}

- (void) exfilWeakCloseTapped {
    _exfilWeakDismissed = YES;
    _exfilWeakDismissedAt = [NSDate date];
    [self hideExfilWeakBanner];
}

- (void) exfilWeakModeTapped:(UIButton*)sender {
    [self hideExfilWeakBanner];
    if (![self exfilCanRestartNow]) return;
    NSInteger mode = sender.tag;
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [Utils setExfilSessionMode:mode];
    _exfilFullKbps = 0;
    self.streamConfig.bitRate = MIN(self.streamConfig.bitRate, [Utils exfilLightBitrateKbps]);
    if ([Utils exfilSpeedCapKbps] > 0) self.streamConfig.bitRate = MIN(self.streamConfig.bitRate, [Utils exfilSpeedCapKbps]);
    self.streamConfig.frameRate = MIN(self.streamConfig.frameRate, 60);
    self.streamConfig.useFramePacing = NO;
    UIWindow* window = self.view.window;
    CGSize size = [Utils exfilMirrorPCScreen] ? [Utils exfilMirrorStreamSize]
        : [Utils matchScreenEnabled] && window != nil
        ? [Utils streamSizeForBounds:[Utils exfilStreamAreaForWindowSize:window.bounds.size safeBottom:window.safeAreaInsets.bottom] scale:window.screen.scale portrait:window.bounds.size.height > window.bounds.size.width]
        : CGSizeMake(self.streamConfig.width, self.streamConfig.height);
    _exfilRestartText = mode == 2 ? @"Switching to a light stream..." : @"Switching to a balanced stream...";
    _exfilResumeOnRestart = (int)size.width == self.streamConfig.width && (int)size.height == self.streamConfig.height;
    [self restartStreamWithSize:size];
}

#pragma mark Sound check

/// Sound is coming from the PC but this phone isn't playing it (its audio
/// output died, or stopped taking sound). A PC that's simply quiet sends
/// nothing, and that is never treated as a problem. First rebuild the phone's
/// audio quietly; only if that doesn't take, say so and offer a retry.
- (void) exfilCheckSound {
    if (_restarting || _streamMan == nil || _exfilPictureSince == 0 || _exfilSoundWarned) return;
    if ([Utils exfilAudioOutput] == 1) return;   // sound set to the PC only: nothing to hear here
    double broken = ExfilAudioSecondsPlaybackBroken();
    if (broken < 2) return;
    if (!_exfilSoundRecovered) {
        _exfilSoundRecovered = YES;
        Log(LOG_W, @"Sound arriving but not playing for %.1f s: rebuilding the phone's audio", broken);
        ExfilAudioRecover();
        return;
    }
    if (broken < 4) return;
    _exfilSoundWarned = YES;
    Log(LOG_W, @"Sound still not playing on the phone after a rebuild (%.1f s)", broken);
    [self showExfilSoundBanner];
}

- (void) showExfilSoundBanner {
    [self showExfilSoundBannerWithTitle:@"SOUND ISN'T PLAYING"
                                   text:_exfilSoundRetries == 0
                                        ? @"Your PC is sending sound but this phone isn't playing it"
                                        : @"Check the phone's volume, or reconnect your headphones"
                                 button:@"RETRY" buttonLabel:@"Retry sound" action:@selector(exfilSoundRetryTapped)
                             closeLabel:@"Dismiss" closeAction:@selector(hideExfilSoundBanner)];
}

- (void) showExfilSoundBannerWithTitle:(NSString*)titleText text:(NSString*)subText
                                button:(NSString*)buttonText buttonLabel:(NSString*)buttonLabel action:(SEL)action
                            closeLabel:(NSString*)closeLabel closeAction:(SEL)closeAction {
    if (_exfilSoundBanner != nil) return;
    UIVisualEffectView* panel = ExfilPanelView();
    UILabel* title = [[UILabel alloc] init];
    title.attributedText = [[NSAttributedString alloc] initWithString:titleText attributes:@{
        NSKernAttributeName: @1.5, NSFontAttributeName: [Utils exfilFontOfSize:16], NSForegroundColorAttributeName: [Utils exfilBone] }];
    UILabel* sub = [[UILabel alloc] init];
    sub.text = subText;
    sub.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    sub.textColor = [[Utils exfilBone] colorWithAlphaComponent:0.6];
    sub.numberOfLines = 4;   // PC output names can be long
    UIStackView* text = [[UIStackView alloc] initWithArrangedSubviews:@[title, sub]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 1;

    UIButton* retry = [UIButton buttonWithType:UIButtonTypeSystem];
    [retry setAttributedTitle:[[NSAttributedString alloc] initWithString:buttonText attributes:@{
        NSKernAttributeName: @1.2, NSFontAttributeName: [Utils exfilFontOfSize:15],
        NSForegroundColorAttributeName: [Utils exfilInk] }] forState:UIControlStateNormal];
    retry.backgroundColor = [Utils exfilKhaki];
    retry.layer.cornerRadius = [Utils exfilSmallCorner];
    retry.accessibilityLabel = buttonLabel;
    [retry addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [retry.widthAnchor constraintGreaterThanOrEqualToConstant:84].active = YES;
    [retry.heightAnchor constraintEqualToConstant:34].active = YES;

    UIButton* close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:ExfilSymbolConfig(14)] forState:UIControlStateNormal];
    close.tintColor = [[Utils exfilBone] colorWithAlphaComponent:0.7];
    close.accessibilityLabel = closeLabel;
    [close addTarget:self action:closeAction forControlEvents:UIControlEventTouchUpInside];
    [close.widthAnchor constraintEqualToConstant:34].active = YES;

    UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[text, retry, close]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8;
    [row setCustomSpacing:14 afterView:text];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [panel.contentView addSubview:row];
    [self.view addSubview:panel];
    UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
    // Under the weak-connection banner if both are up
    CGFloat top = _exfilWeakBanner != nil ? 70 : 10;
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:panel.contentView.topAnchor constant:8],
        [row.bottomAnchor constraintEqualToAnchor:panel.contentView.bottomAnchor constant:-8],
        [row.leadingAnchor constraintEqualToAnchor:panel.contentView.leadingAnchor constant:14],
        [row.trailingAnchor constraintEqualToAnchor:panel.contentView.trailingAnchor constant:-6],
        [panel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [panel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:top],
        [panel.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-20],
    ]];
    _exfilSoundBanner = panel;
    panel.alpha = 0;
    panel.transform = CGAffineTransformMakeTranslation(0, -16);
    [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.5 options:0 animations:^{
        panel.alpha = 1;
        panel.transform = CGAffineTransformIdentity;
    } completion:nil];
    [Utils exfilImpact:UIImpactFeedbackStyleLight];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) me = weakSelf;
        if (me != nil && me->_exfilSoundBanner == panel) [me hideExfilSoundBanner];
    });
}

- (void) hideExfilSoundBanner {
    UIView* banner = _exfilSoundBanner;
    _exfilSoundBanner = nil;
    _exfilSoundOfferID = nil;
    [UIView animateWithDuration:0.25 animations:^{ banner.alpha = 0; } completion:^(BOOL f) { [banner removeFromSuperview]; }];
}

- (void) exfilSoundRetryTapped {
    [self hideExfilSoundBanner];
    if (![self exfilCanRestartNow]) return;
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    _exfilSoundRetries++;
    _exfilRestartText = @"Getting the sound back...";
    _exfilResumeOnRestart = YES;
    [self restartStreamWithSize:CGSizeMake(self.streamConfig.width, self.streamConfig.height)];
}

#pragma mark Silent PC output

/// With a mixer on the PC, Exfil PC sends along one of its outputs. When that one
/// is silent while another one plays, Exfil PC says so, and the person is asked
/// here whether to switch. It never switches without a yes, and nothing playing
/// at all isn't a reason to ask.
- (void) exfilCheckPCSound {
    if (_exfilSoundOfferDeclined || _exfilSoundOfferUnsupported) return;
    if (_restarting || _streamMan == nil || _exfilPictureSince == 0) return;
    if ([Utils exfilAudioOutput] == 1) return;   // sound set to the PC only
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;   // nobody would see it
    if (++_exfilSoundOfferTicks < 5) return;
    _exfilSoundOfferTicks = 0;
    __weak typeof(self) weakSelf = self;
    [self exfilPCSoundRequest:nil completion:^(NSInteger status, NSDictionary* reply) {
        typeof(self) me = weakSelf;
        if (me == nil) return;
        if (status == 404) me->_exfilSoundOfferUnsupported = YES;
        if (status != 200) return;   // Exfil PC isn't running, or a hiccup
        NSDictionary* offer = [reply[@"offer"] isKindOfClass:[NSDictionary class]] ? reply[@"offer"] : nil;
        [me exfilHandleSoundOffer:offer from:reply[@"from"]];
    }];
}

- (void) exfilHandleSoundOffer:(NSDictionary*)offer from:(id)from {
    NSString* ident = offer[@"id"];
    NSString* name = offer[@"name"];
    if (![ident isKindOfClass:[NSString class]] || ![name isKindOfClass:[NSString class]] || ![from isKindOfClass:[NSString class]]) {
        // Sound came back by itself (or the relay stopped): nothing to ask any more
        if (_exfilSoundOfferID != nil) [self hideExfilSoundBanner];
        return;
    }
    if (_exfilSoundOfferID != nil && ![_exfilSoundOfferID isEqualToString:ident]) {
        [self hideExfilSoundBanner];   // a better one turned up: ask about that instead
        _exfilSoundOfferAskedAt = nil;
    }
    if (_exfilSoundBanner != nil || _exfilSoundOfferDeclined || _restarting || _streamMan == nil) return;
    // Left unanswered: ask again, but not straight away
    if (_exfilSoundOfferAskedAt != nil && [[NSDate date] timeIntervalSinceDate:_exfilSoundOfferAskedAt] < 120) return;
    _exfilSoundOfferAskedAt = [NSDate date];
    [self showExfilSoundBannerWithTitle:@"SWITCH SOUND?"
                                   text:[NSString stringWithFormat:@"%@ is silent, but %@ is playing on your PC", from, name]
                                 button:@"SWITCH" buttonLabel:[NSString stringWithFormat:@"Switch sound to %@", name]
                                 action:@selector(exfilSoundOfferAccepted)
                             closeLabel:@"Keep the current sound" closeAction:@selector(exfilSoundOfferClosed)];
    _exfilSoundOfferID = ident;
}

- (void) exfilSoundOfferClosed {
    _exfilSoundOfferDeclined = YES;
    [self hideExfilSoundBanner];
}

- (void) exfilSoundOfferAccepted {
    NSString* ident = _exfilSoundOfferID;
    [self hideExfilSoundBanner];
    if (ident == nil) return;
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    __weak typeof(self) weakSelf = self;
    [self exfilPCSoundRequest:@{ @"use": ident } completion:^(NSInteger status, NSDictionary* reply) {
        [weakSelf showExfilToast:status == 204 ? @"SOUND SWITCHED"
            : status == 409 ? @"THAT SOUND ISN'T PLAYING ANY MORE" : @"COULDN'T REACH EXFIL PC"];
    }];
}

/// Asks Exfil PC about its sound, or with a body, answers it. Completes on the main
/// queue; status 0 means no answer.
- (void) exfilPCSoundRequest:(NSDictionary*)body completion:(void (^)(NSInteger status, NSDictionary* reply))completion {
    [self exfilPCRequest:@"sound" body:body completion:completion];
}

- (void) exfilPCRequest:(NSString*)what body:(NSDictionary*)body completion:(void (^)(NSInteger status, NSDictionary* reply))completion {
    NSString* host = self.streamConfig.host != nil ? [Utils addressPortStringToAddress:self.streamConfig.host] : nil;
    if (host == nil) return;
    if ([host containsString:@":"] && ![host hasPrefix:@"["]) host = [NSString stringWithFormat:@"[%@]", host];
    NSURL* url = [NSURL URLWithString:[NSString stringWithFormat:@"http://%@:47920/exfil/%@", host, what]];
    if (url == nil) return;
    static NSURLSession* session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration* cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 4;
        cfg.timeoutIntervalForResource = 4;
        session = [NSURLSession sessionWithConfiguration:cfg];
    });
    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:url];
    if (body != nil) {
        request.HTTPMethod = @"POST";
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    }
    [[session dataTaskWithRequest:request completionHandler:^(NSData* data, NSURLResponse* resp, NSError* err) {
        NSInteger status = err == nil && [resp isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse*)resp statusCode] : 0;
        id obj = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary* reply = [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(status, reply); });
    }] resume];
}

#pragma mark Clipboard

/// Clipboard: copied text goes between the phone and the PC through Apollo's
/// clipboard sync. Apollo only allows it during a stream, and only for clients
/// given the Clipboard Read / Clipboard Set permissions in its web UI.
- (UIButton*) exfilClipboardButton {
    _exfilClipboardButton = [self exfilButtonWithSymbol:@"doc.on.clipboard" label:@"Clipboard" action:@selector(exfilClipboardTapped)];
    _exfilClipboardButton.showsMenuAsPrimaryAction = YES;
    _exfilClipboardButton.menu = [UIMenu menuWithTitle:@"" children:[self exfilClipboardMenuItems]];
    return _exfilClipboardButton;
}

- (void) exfilClipboardTapped {
    [self wakeExfilControls];
}

- (NSArray<UIMenuElement*>*) exfilClipboardMenuItems {
    __weak typeof(self) weakSelf = self;
    UIAction* paste = [UIAction actionWithTitle:@"Paste on PC" image:[UIImage systemImageNamed:@"arrow.up.doc.on.clipboard"] identifier:nil handler:^(UIAction* x) {
        [weakSelf exfilSendClipboardToPC:YES];
    }];
    paste.subtitle = @"Types what you copied on the phone into the PC";
    UIAction* send = [UIAction actionWithTitle:@"Send phone clipboard to PC" image:[UIImage systemImageNamed:@"iphone.and.arrow.forward"] identifier:nil handler:^(UIAction* x) {
        [weakSelf exfilSendClipboardToPC:NO];
    }];
    send.subtitle = @"Then paste it on the PC with Ctrl+V";
    UIAction* get = [UIAction actionWithTitle:@"Copy PC clipboard to phone" image:[UIImage systemImageNamed:@"arrow.down.doc"] identifier:nil handler:^(UIAction* x) {
        [weakSelf exfilGetClipboardFromPC];
    }];
    get.subtitle = @"Copy on the PC first (Ctrl+C)";
    return @[
        [UIMenu menuWithTitle:@"PHONE → PC" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[paste, send]],
        [UIMenu menuWithTitle:@"PC → PHONE" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[get]],
    ];
}

- (HttpManager*) exfilHttpManager {
    StreamConfiguration* config = self.streamConfig;
    if (config.host == nil || config.serverCert == nil) return nil;
    return [[HttpManager alloc] initWithAddress:config.host httpsPort:config.httpsPort serverCert:config.serverCert];
}

- (NSString*) exfilClipboardError:(NSInteger)status {
    switch (status) {
        case 401: return @"ALLOW CLIPBOARD FOR THIS PHONE IN APOLLO";
        case 403: return @"CLIPBOARD WORKS ONLY WHILE STREAMING";
        case 404: return @"CLIPBOARD NEEDS APOLLO ON THE PC";
        case 400: return @"PC COULDN'T READ ITS CLIPBOARD";
        default:  return status >= 500 ? @"PC COULDN'T SET ITS CLIPBOARD" : @"COULDN'T REACH THE PC";
    }
}

- (void) exfilSendClipboardToPC:(BOOL)pasteToo {
    [self wakeExfilControls];
    UIPasteboard* board = UIPasteboard.generalPasteboard;
    if (!board.hasStrings) {
        [self showExfilToast:@"NOTHING TO SEND · COPY SOME TEXT FIRST"];
        return;
    }
    NSString* text = board.string;
    HttpManager* hMan = [self exfilHttpManager];
    if (text.length == 0 || hMan == nil) {
        [self showExfilToast:text.length == 0 ? @"NOTHING TO SEND · COPY SOME TEXT FIRST" : @"STILL CONNECTING, TRY AGAIN IN A MOMENT"];
        return;
    }
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSInteger status = [hMan exfilClipboardSetText:text result:NULL];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) me = weakSelf;
            if (me == nil) return;
            if (status != 200) {
                [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeError];
                [me showExfilToast:[me exfilClipboardError:status]];
                return;
            }
            if (pasteToo) {
                ExfilSendChord(@[@0xA2], 0x56, MODIFIER_CTRL);   // Ctrl+V
                [me showExfilToast:@"PASTED ON PC"];
            } else {
                [me showExfilToast:@"SENT · PRESS CTRL+V ON THE PC"];
            }
        });
    });
}

- (void) exfilGetClipboardFromPC {
    [self wakeExfilControls];
    HttpManager* hMan = [self exfilHttpManager];
    if (hMan == nil) {
        [self showExfilToast:@"STILL CONNECTING, TRY AGAIN IN A MOMENT"];
        return;
    }
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString* text = nil;
        NSInteger status = [hMan exfilClipboardSetText:nil result:&text];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) me = weakSelf;
            if (me == nil) return;
            if (status != 200) {
                [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeError];
                [me showExfilToast:[me exfilClipboardError:status]];
            } else if (text.length == 0) {
                [me showExfilToast:@"PC CLIPBOARD IS EMPTY · COPY TEXT ON THE PC FIRST"];
            } else {
                UIPasteboard.generalPasteboard.string = text;
                [me showExfilToast:[NSString stringWithFormat:@"COPIED %lu CHARACTERS FROM PC", (unsigned long)text.length]];
            }
        });
    });
}

/// Disconnect: a small red-tinted disc so it never reads like the others
- (UIButton*) exfilExitButton {
    UIButton* exit = [self exfilButtonWithSymbol:@"xmark" label:@"Disconnect" action:@selector(exfilExitTapped)];
    [exit setImage:[[UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightBold]] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
    UIColor* red = [UIColor colorWithRed:0.96 green:0.42 blue:0.36 alpha:1];
    exit.tintColor = red;
    UIView* disc = [[UIView alloc] init];
    disc.backgroundColor = [red colorWithAlphaComponent:0.16];
    disc.layer.cornerRadius = [Utils exfilSmallCorner];
    disc.layer.borderWidth = 0.75;
    disc.layer.borderColor = [red colorWithAlphaComponent:0.35].CGColor;
    disc.userInteractionEnabled = NO;
    disc.translatesAutoresizingMaskIntoConstraints = NO;
    [exit insertSubview:disc atIndex:0];
    [NSLayoutConstraint activateConstraints:@[
        [disc.centerXAnchor constraintEqualToAnchor:exit.centerXAnchor],
        [disc.centerYAnchor constraintEqualToAnchor:exit.centerYAnchor],
        [disc.widthAnchor constraintEqualToConstant:34],
        [disc.heightAnchor constraintEqualToConstant:34],
    ]];
    return exit;
}

- (void) exfilDockButtonDown:(UIButton*)button {
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        button.transform = CGAffineTransformMakeScale(0.86, 0.86);
        button.alpha = 0.75;
    } completion:nil];
}

- (void) exfilDockButtonUp:(UIButton*)button {
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0.8
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        button.transform = CGAffineTransformIdentity;
        button.alpha = 1;
    } completion:nil];
}

- (UIView*) exfilDivider {
    UIView* line = [[UIView alloc] init];
    line.backgroundColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.18];
    line.layer.cornerRadius = 0.5;
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [line.widthAnchor constraintEqualToConstant:1].active = YES;
    [line.heightAnchor constraintEqualToConstant:22].active = YES;
    return line;
}

- (void) addExfilControls {
    UILayoutGuide* safe = self.view.safeAreaLayoutGuide;

    // The stream's part of the screen: everything above the portrait tray
    _exfilStreamGuide = [[UILayoutGuide alloc] init];
    [self.view addLayoutGuide:_exfilStreamGuide];
    _exfilStreamGuideBottom = [_exfilStreamGuide.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor];
    [NSLayoutConstraint activateConstraints:@[
        [_exfilStreamGuide.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_exfilStreamGuide.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_exfilStreamGuide.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        _exfilStreamGuideBottom,
    ]];

    // Portrait buttons
    _exfilTray = [[ExfilPortraitTray alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 150)];
    _exfilTray.host = self;
    __weak typeof(self) weakTraySelf = self;
    _exfilTray.onToast = ^(NSString* text) { [weakTraySelf showExfilToast:text]; };
    _exfilTray.onDragHeight = ^(CGFloat h) {
        typeof(self) me = weakTraySelf;
        if (me == nil) return;
        me->_exfilTrayLiveHeight = [me exfilSnapTrayHeight:h];
        [me layoutExfilTray];
    };
    _exfilTray.onDragEnded = ^(CGFloat h) {
        typeof(self) me = weakTraySelf;
        if (me == nil) return;
        h = [me exfilSnapTrayHeight:h];
        me->_exfilTrayLiveHeight = 0;
        if (me->_exfilTraySnapped) {
            // Back at the fitted height: keep fitting the picture on every screen
            [Utils clearExfilPortraitTrayHeight];
            [me showExfilToast:@"BUTTONS FIT THE PICTURE"];
        } else {
            [Utils setExfilPortraitTrayHeight:h];
        }
        me->_exfilTraySnapped = NO;
        [me layoutExfilTray];
        // Only a change to the picture's own shape needs the PC to resize;
        // otherwise the picture just moves or scales into its new space
        if ([me exfilTrayCoversPicture]) {
            [me showExfilToast:@"RESIZING STREAM"];
        }
        [me scheduleResizeCheck];
        me->_exfilTrayOnlyChange = YES;
    };
    [self.view addSubview:_exfilTray];

    // Dock along the bottom: keyboard | touch / trackpad | hide, disconnect
    UIVisualEffectView* dock = ExfilPanelView();
    _exfilTouchButton = [self exfilButtonWithSymbol:@"hand.point.up.left" label:@"Touchscreen mode" action:@selector(exfilTouchTapped)];
    _exfilTrackpadButton = [self exfilButtonWithSymbol:@"rectangle.and.hand.point.up.left" label:@"Trackpad mode" action:@selector(exfilTrackpadTapped)];

    UIStackView* modes = [[UIStackView alloc] initWithArrangedSubviews:@[_exfilTouchButton, _exfilTrackpadButton]];
    modes.spacing = 0;
    _exfilModeHighlight = [[UIView alloc] init];
    _exfilModeHighlight.backgroundColor = [Utils exfilKhaki];
    _exfilModeHighlight.layer.cornerRadius = [Utils exfilSmallCorner];
    _exfilModeHighlight.layer.cornerCurve = kCACornerCurveContinuous;
    _exfilModeHighlight.layer.cornerCurve = kCACornerCurveContinuous;
    _exfilModeHighlight.layer.shadowColor = [Utils exfilKhaki].CGColor;
    _exfilModeHighlight.layer.shadowOpacity = 0.35;
    _exfilModeHighlight.layer.shadowRadius = 8;
    _exfilModeHighlight.layer.shadowOffset = CGSizeZero;
    _exfilModeHighlight.userInteractionEnabled = NO;
    [modes insertSubview:_exfilModeHighlight atIndex:0];

    _exfilCombatButton = [self exfilButtonWithSymbol:@"scope" label:@"Combat controls" action:@selector(exfilCombatTapped)];
    _exfilCombatButton.layer.cornerRadius = [Utils exfilSmallCorner];
    _exfilCombatButton.layer.cornerCurve = kCACornerCurveContinuous;
    UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self exfilButtonWithSymbol:@"keyboard" label:@"Keyboard" action:@selector(exfilKeyboardTapped)],
        (_exfilMonitorButton = [self exfilButtonWithSymbol:@"gauge.with.dots.needle.67percent" label:@"Connection monitor" action:@selector(exfilMonitorTapped)]),
        [self exfilOutputButton],
        [self exfilScreensButton],
        [self exfilClipboardButton],
        (_exfilWindowsButton = [self exfilButtonWithSymbol:@"squareshape.split.2x2" label:@"Windows key" action:@selector(exfilWindowsTapped)]),
        [self exfilDivider],
        modes,
        [self exfilDivider],
        _exfilCombatButton,
        (_exfilLayoutButton = [self exfilButtonWithSymbol:@"rectangle.3.group" label:@"Edit combat layout" action:@selector(exfilEditLayoutTapped)]),
        (_exfilLookButton = [self exfilButtonWithSymbol:@"dial.medium" label:@"Combat look sensitivity" action:@selector(exfilLookTapped)]),
        [self exfilButtonWithSymbol:@"chevron.down" label:@"Hide controls" action:@selector(exfilHideTapped)],
        [self exfilExitButton],
    ]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 2;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [dock.contentView addSubview:row];
    [self.view addSubview:dock];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:dock.contentView.topAnchor constant:3],
        [row.bottomAnchor constraintEqualToAnchor:dock.contentView.bottomAnchor constant:-3],
        [row.leadingAnchor constraintEqualToAnchor:dock.contentView.leadingAnchor constant:6],
        [row.trailingAnchor constraintEqualToAnchor:dock.contentView.trailingAnchor constant:-6],
        [dock.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        (_exfilDockSafeBottom = [dock.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-10]),
    ]];
    // Sit just above the portrait tray when it's showing
    NSLayoutConstraint* dockOnStream = [dock.bottomAnchor constraintEqualToAnchor:_exfilStreamGuide.bottomAnchor constant:-10];
    dockOnStream.priority = UILayoutPriorityDefaultHigh;
    dockOnStream.active = YES;
    _exfilDockOnStream = dockOnStream;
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
        (_exfilStripTrailing = [_exfilScrollStrip.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-10]),
        (_exfilStripCenterY = [_exfilScrollStrip.centerYAnchor constraintEqualToAnchor:_exfilStreamGuide.centerYAnchor constant:-30]),
        [_exfilScrollStrip.widthAnchor constraintEqualToConstant:40],
        (_exfilStripHeight = [_exfilScrollStrip.heightAnchor constraintEqualToConstant:210]),
    ]];
    _exfilStripLeading = [_exfilScrollStrip.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:10];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(exfilApplyLook) name:ExfilLookChangedNotification object:nil];

    // Small grabber that brings everything back when hidden
    UIVisualEffectView* grabber = ExfilPanelView();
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
        [grabber.widthAnchor constraintEqualToConstant:54],
        [grabber.heightAnchor constraintEqualToConstant:24],
        (_exfilGrabberCenterX = [grabber.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor]),
        [grabber.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-6],
    ]];
    NSLayoutConstraint* grabberOnStream = [grabber.bottomAnchor constraintEqualToAnchor:_exfilStreamGuide.bottomAnchor constant:-6];
    grabberOnStream.priority = UILayoutPriorityDefaultHigh;
    grabberOnStream.active = YES;
    _exfilGrabberOnStream = grabberOnStream;
    UISwipeGestureRecognizer* swipeUp = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(exfilShowTapped)];
    swipeUp.direction = UISwipeGestureRecognizerDirectionUp;
    [grabber addGestureRecognizer:swipeUp];
    grabber.alpha = 0;
    grabber.hidden = YES;
    _exfilGrabber = grabber;

    // Toast for mode changes
    _exfilToast = [[ExfilPaddedLabel alloc] init];
    _exfilToast.font = [Utils exfilFontOfSize:18];
    _exfilToast.textColor = [Utils exfilBone];
    _exfilToast.backgroundColor = [Utils exfilSurfaceWithAlpha:0.88];
    _exfilToast.textAlignment = NSTextAlignmentCenter;
    _exfilToast.numberOfLines = 0;   // wraps on a narrow screen
    _exfilToast.layer.cornerRadius = [Utils exfilCorner];
    _exfilToast.layer.cornerCurve = kCACornerCurveContinuous;
    _exfilToast.layer.borderWidth = 0.75;
    _exfilToast.layer.borderColor = [Utils exfilHairline].CGColor;
    _exfilToast.clipsToBounds = YES;
    _exfilToast.alpha = 0;
    _exfilToast.userInteractionEnabled = NO;
    _exfilToast.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_exfilToast];
    [NSLayoutConstraint activateConstraints:@[
        [_exfilToast.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_exfilToast.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16],
        [_exfilToast.heightAnchor constraintGreaterThanOrEqualToConstant:34],
        [_exfilToast.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-24],
    ]];

    // Connection monitor, top left (the Duo's camera is top right)
    _exfilHud = ExfilPanelView();
    _exfilHudLabel = [[UILabel alloc] init];
    _exfilHudLabel.numberOfLines = 2;
    _exfilHudLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_exfilHud.contentView addSubview:_exfilHudLabel];
    [self.view addSubview:_exfilHud];
    [NSLayoutConstraint activateConstraints:@[
        [_exfilHudLabel.topAnchor constraintEqualToAnchor:_exfilHud.contentView.topAnchor constant:3],
        [_exfilHudLabel.bottomAnchor constraintEqualToAnchor:_exfilHud.contentView.bottomAnchor constant:-3],
        [_exfilHudLabel.leadingAnchor constraintEqualToAnchor:_exfilHud.contentView.leadingAnchor constant:7],
        [_exfilHudLabel.trailingAnchor constraintEqualToAnchor:_exfilHud.contentView.trailingAnchor constant:-7],
        (_exfilHudLeft = [_exfilHud.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12]),
        [_exfilHud.widthAnchor constraintLessThanOrEqualToAnchor:self.view.widthAnchor constant:-24],
        (_exfilHudTop = [_exfilHud.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:8]),
    ]];
    // Tapping the monitor opens its menu: compact / detailed, and the speed test
    UIButton* hudMenu = [UIButton buttonWithType:UIButtonTypeCustom];
    hudMenu.translatesAutoresizingMaskIntoConstraints = NO;
    hudMenu.showsMenuAsPrimaryAction = YES;
    hudMenu.accessibilityLabel = @"Connection monitor";
    __weak typeof(self) weakHudSelf = self;
    hudMenu.menu = [UIMenu menuWithTitle:@"" children:@[[UIDeferredMenuElement elementWithUncachedProvider:^(void (^provide)(NSArray<UIMenuElement*>*)) {
        provide([weakHudSelf exfilHudMenuItems] ?: @[]);
    }]]];
    [_exfilHud.contentView addSubview:hudMenu];
    [NSLayoutConstraint activateConstraints:@[
        [hudMenu.topAnchor constraintEqualToAnchor:_exfilHud.contentView.topAnchor],
        [hudMenu.bottomAnchor constraintEqualToAnchor:_exfilHud.contentView.bottomAnchor],
        [hudMenu.leadingAnchor constraintEqualToAnchor:_exfilHud.contentView.leadingAnchor],
        [hudMenu.trailingAnchor constraintEqualToAnchor:_exfilHud.contentView.trailingAnchor],
    ]];
    // Drag the monitor to move it; a tap still opens its menu
    [_exfilHud addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(exfilHudPanned:)]];
    [self updateExfilHud];

    // Tuck the dock and scroll strip away while the keyboard is up
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(exfilKeyboardWillShow:) name:UIKeyboardWillShowNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(exfilNetworkChanged:) name:@"ExfilNetworkChanged" object:nil];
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
    if (_exfilStash.editing) return;   // naming a button: the layout stays in view
    _exfilKeyboardUp = YES;
    [_exfilFadeTimer invalidate];
    [UIView animateWithDuration:0.2 animations:^{
        self->_exfilDock.alpha = 0;
        self->_exfilScrollStrip.alpha = 0;
        self->_exfilStash.alpha = 0;
    }];
}

- (void) exfilKeyboardWillHide:(NSNotification*)note {
    _exfilKeyboardUp = NO;
    if (!_exfilHidden) {
        [self wakeExfilControls];
    }
}

#pragma mark - Exfil make it yours

/// The control bar's size (compact / regular / large), scaled from its
/// bottom edge so it stays where it was
- (CGAffineTransform) exfilDockRestTransform {
    CGFloat k = ((NSNumber*)@[@0.86, @1.0, @1.16][[Utils exfilDockSize]]).doubleValue;
    if (k == 1.0 || _exfilDock == nil) return CGAffineTransformIdentity;
    CGFloat h = _exfilDock.bounds.size.height;
    return CGAffineTransformConcat(CGAffineTransformMakeScale(k, k), CGAffineTransformMakeTranslation(0, h * (1 - k) / 2));
}

/// Settings changed how the controls look: restyle what's on screen
- (void) exfilApplyLook {
    if (_exfilDock == nil) return;
    if (!_exfilHidden) {
        _exfilDock.transform = [self exfilDockRestTransform];
        if (_exfilDock.alpha > 0.5 * [Utils exfilDockOpacity] || _exfilDock.alpha >= 0.99) _exfilDock.alpha = [Utils exfilDockOpacity];
    }
    if (!_exfilHud.hidden && _exfilHud.alpha > 0) _exfilHud.alpha = [Utils exfilHudOpacity];
    if (_exfilScrollStrip.alpha > 0) _exfilScrollStrip.alpha = [Utils exfilStripOpacity];
    _exfilBackToCombat.alpha = [Utils exfilStashOpacity];
    [_exfilStash setNeedsLayout];
    _exfilModeHighlight.backgroundColor = [Utils exfilKhaki];
    _exfilHudLabel.attributedText = nil;   // rebuilt at the new size on the next tick
    [self updateExfilHud];
    [self layoutExfilHud];
    [self.view setNeedsLayout];
}

#pragma mark - Exfil connection monitor

- (void) startExfilHudTimer {
    [_exfilHudTimer invalidate];
    _exfilHudTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(updateExfilHud) userInfo:nil repeats:YES];
}

- (NSAttributedString*) exfilHudText {
    CGFloat k = ((NSNumber*)@[@0.85, @1.0, @1.3][[Utils exfilHudTextSize]]).doubleValue;
    UIFont* big = [Utils exfilFontOfSize:12 * k];
    UIFont* small = [UIFont monospacedDigitSystemFontOfSize:9 * k weight:UIFontWeightMedium];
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
    double latency = stats[@"latencyMs"] != nil ? [stats[@"latencyMs"] doubleValue] : rtt;
    double loss = [stats[@"lossPercent"] doubleValue];
    double fps = [stats[@"fps"] doubleValue];
    double target = MAX(1, self.streamConfig.frameRate);
    UIColor* dot;
    if (stats[@"rttMs"] != nil && latency <= 45 && loss < 1 && fps >= target * 0.9) {
        dot = [Utils exfilFlare];                                         // great
    } else if ((stats[@"rttMs"] == nil || latency <= 90) && loss < 5 && fps >= target * 0.6) {
        dot = [UIColor colorWithRed:0.95 green:0.75 blue:0.25 alpha:1]; // okay
    } else {
        dot = [UIColor colorWithRed:0.95 green:0.33 blue:0.28 alpha:1]; // poor
    }
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"● " attributes:@{ NSFontAttributeName: big, NSForegroundColorAttributeName: dot }]];

    void (^add)(NSString*, NSString*) = ^(NSString* value, NSString* unit) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:value attributes:bone]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:unit attributes:dim]];
    };
    // Estimated input-to-screen latency (network round trip + PC + phone)
    add(stats[@"rttMs"] != nil ? [NSString stringWithFormat:@"%.0f", latency] : @"–", @" MS LATENCY   ");
    add([NSString stringWithFormat:@"%.0f", fps], @" FPS   ");
    add([NSString stringWithFormat:@"%.1f", [stats[@"mbps"] doubleValue]], @" MBPS   ");
    add([NSString stringWithFormat:@"%.1f%%", loss], @" LOSS");
    if ([Utils exfilOnCellular] || [Utils exfilAway]) {
        NSString* where = [Utils exfilOnCellular] ? @"CELL" : @"AWAY";
        NSString* mode = @[@"FULL", @"BALANCED", @"LIGHT"][[Utils exfilLightMode]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"   %@ · %@", where, mode]
            attributes:@{ NSFontAttributeName: big, NSForegroundColorAttributeName: [Utils exfilKhaki] }]];
    }
    // Things on the phone that cost frames: Low Power Mode caps the screen at 60 Hz,
    // and a hot phone slows down
    NSString* warning = nil;
    if ([NSProcessInfo processInfo].lowPowerModeEnabled && self.streamConfig.frameRate > 60) {
        warning = @"LOW POWER MODE: 60 HZ";
    } else if ([NSProcessInfo processInfo].thermalState >= NSProcessInfoThermalStateSerious) {
        warning = @"PHONE IS HOT";
    }
    if (warning != nil) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@"   " stringByAppendingString:warning]
            attributes:@{ NSFontAttributeName: big, NSForegroundColorAttributeName: [UIColor colorWithRed:0.95 green:0.33 blue:0.28 alpha:1] }]];
    }

    if ([Utils exfilConnectionMonitor] == 2) {
        NSMutableArray* parts = [NSMutableArray array];
        if ([stats[@"codec"] length] > 0) [parts addObject:stats[@"codec"]];
        [parts addObject:[NSString stringWithFormat:@"%@×%@", stats[@"width"], stats[@"height"]]];
        if (stats[@"rttMs"] != nil) [parts addObject:[NSString stringWithFormat:@"network %.0f ms", rtt]];
        if (stats[@"jitterMs"] != nil) [parts addObject:[NSString stringWithFormat:@"jitter %@ ms", stats[@"jitterMs"]]];
        const ExfilLinkSample* last = ExfilLinkBack(&_exfilLink, 0);
        if (last != NULL && last->queueMs >= 20) [parts addObject:[NSString stringWithFormat:@"queued %.0f ms", last->queueMs]];
        if (stats[@"hostMs"] != nil) [parts addObject:[NSString stringWithFormat:@"PC %.1f ms", [stats[@"hostMs"] doubleValue]]];
        if (stats[@"receiveMs"] != nil) [parts addObject:[NSString stringWithFormat:@"receive %.1f ms", [stats[@"receiveMs"] doubleValue]]];
        if (stats[@"phoneMs"] != nil) [parts addObject:[NSString stringWithFormat:@"phone %.1f ms", [stats[@"phoneMs"] doubleValue]]];
        // Sound that arrives with the picture is heard this much later
        double waiting = ExfilAudioBufferedMs();
        if (waiting > 0) [parts addObject:[NSString stringWithFormat:@"sound %.0f ms + %.0f ms %@", waiting, ExfilAudioOutputMs(), [self exfilOnBluetoothSound] ? @"Bluetooth" : @"speaker"]];
        [parts addObject:[NSString stringWithFormat:@"target %d Mbps", self.streamConfig.bitRate / 1000]];
        NSString* line = [@"\n" stringByAppendingString:[parts componentsJoinedByString:@"  ·  "]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:line attributes:@{ NSFontAttributeName: small, NSForegroundColorAttributeName: [[Utils exfilBone] colorWithAlphaComponent:0.7] }]];
    }
    return text;
}

- (BOOL) exfilOnBluetoothSound {
    for (AVAudioSessionPortDescription* port in [AVAudioSession sharedInstance].currentRoute.outputs) {
        if ([@[AVAudioSessionPortBluetoothA2DP, AVAudioSessionPortBluetoothLE, AVAudioSessionPortBluetoothHFP] containsObject:port.portType]) return YES;
    }
    return NO;
}

// Frame loss alone (CONN_STATUS_POOR) misses the lag that hurts most on cellular: a round trip
// that swings or spikes without packets being lost. If it stays unsteady for 3 seconds, offer
// a lighter stream (the banner has its own once-a-minute limit)
- (void) exfilCheckLinkSteadiness {
    if (_restarting || _streamMan == nil || _exfilAwaitingPicture) {
        _exfilJitterySeconds = 0;
        return;
    }
    uint32_t rtt = 0, variance = 0;
    if (!LiGetEstimatedRttInfo(&rtt, &variance)) return;
    BOOL away = [Utils exfilOnCellular] || [Utils exfilAway];
    BOOL unsteady = variance >= 40 || (away && rtt >= 160);
    _exfilJitterySeconds = unsteady ? _exfilJitterySeconds + 1 : 0;
    if (_exfilJitterySeconds >= 3) {
        Log(LOG_W, @"Unsteady link: rtt %u ms, variance %u ms", rtt, variance);
        _exfilJitterySeconds = 0;
        if (![self exfilLowersByItself]) [self exfilMaybeShowWeakBanner];
    }
}

/// Quality still has room to come down by itself, so there's no need to ask
- (BOOL) exfilLowersByItself {
    return [Utils exfilAutoQuality] && _exfilLink.steps < EXFIL_LINK_MAX_STEPS
        && self.streamConfig.bitRate > EXFIL_LINK_FLOOR_KBPS * 4 / 3;
}

/// Once a second: reads how long frames are queueing on the way, lowers the bitrate if the
/// connection has fallen behind, and gets a stream that went dead back quickly.
- (void) exfilCheckLink {
    ExfilFrameWindow window = ExfilTakeFrameWindow();
    if (_restarting || _streamMan == nil || _exfilAwaitingPicture || _exfilPictureSince == 0 || _exfilReconnecting ||
        _exfilPipActive || _exfilPipStarting || _exfilHoldTimer != nil ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        _exfilStallTicks = 0;
        return;
    }
    if (_exfilSpeedTestRunning) _exfilLinkQuiet = 5;
    if (_exfilLinkQuiet > 0) {
        _exfilLinkQuiet--;
        return;
    }
    NSDictionary* stats = [_streamMan exfilConnectionStats];
    uint32_t rtt = 0, variance = 0;
    BOOL haveRtt = LiGetEstimatedRttInfo(&rtt, &variance);
    ExfilLinkSample sample = ExfilLinkTick(&_exfilLink, window, haveRtt ? (float)rtt : -1.0f,
                                           [stats[@"hostMs"] floatValue], [stats[@"phoneMs"] floatValue]);

    // Nothing for 3 seconds. The PC always sends some frames, so either the signal is gone or
    // the phone changed network and the old path is dead, which used to take 10 s to notice
    _exfilStallTicks = sample.stalled ? _exfilStallTicks + 1 : 0;
    if (_exfilStallTicks >= 3 && ExfilSecondsSinceLastFrame() >= 3) {
        _exfilStallTicks = 0;
        [self exfilReconnectIfDead];
        return;
    }

    if (![Utils exfilAutoQuality]) return;
    int lower = ExfilLinkLowerTo(&_exfilLink, self.streamConfig.bitRate);
    if (lower == 0) return;
    Log(LOG_W, @"Connection behind (queue %.0f ms, rtt %u ms, loss %.0f%%, %.0f kbps arriving): %d -> %d kbps",
        sample.queueMs, rtt, sample.lossPct, sample.kbps, self.streamConfig.bitRate, lower);
    ExfilLinkStepped(&_exfilLink);
    if (_exfilFullKbps == 0) _exfilFullKbps = self.streamConfig.bitRate;
    [self exfilRestartAtKbps:lower text:[NSString stringWithFormat:@"Lowering to %d Mbps...", MAX(1, lower / 1000)]];
}

/// Apollo can't change a running stream's bitrate, so this picks the same session back up
/// at the new one. The game and the PC's screen aren't touched.
- (void) exfilRestartAtKbps:(int)kbps text:(NSString*)text {
    if (_exfilWeakBanner != nil) [self hideExfilWeakBanner];
    self.streamConfig.bitRate = kbps;
    _exfilRestartText = text;
    _exfilResumeOnRestart = YES;
    [self restartStreamWithSize:CGSizeMake(self.streamConfig.width, self.streamConfig.height)];
}

- (void) exfilRestoreQuality {
    if (_exfilFullKbps == 0 || ![self exfilCanRestartNow]) return;
    int kbps = _exfilFullKbps;
    _exfilFullKbps = 0;
    _exfilLink.steps = 0;
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [self exfilRestartAtKbps:kbps text:[NSString stringWithFormat:@"Back to %d Mbps...", kbps / 1000]];
}

/// At most 3 quiet reconnects in 2 minutes, then the stream ends with an explanation.
- (BOOL) exfilTakeDropReconnect {
    if (_exfilDropWindowStart == nil || [[NSDate date] timeIntervalSinceDate:_exfilDropWindowStart] > 120) {
        _exfilDropWindowStart = [NSDate date];
        _exfilDropReconnects = 0;
    }
    if (_exfilDropReconnects >= 3) return NO;
    _exfilDropReconnects++;
    return YES;
}

/// The first of the PC's addresses that answers, the current one first. Blocks: not on the main thread.
static NSString* ExfilFindPC(NSString* current, NSArray<NSString*>* others) {
    for (NSString* address in [@[current ?: @""] arrayByAddingObjectsFromArray:others ?: @[]]) {
        if ([Utils exfilCanReach:address timeoutMs:1000]) return address;
    }
    return nil;
}

/// No frames are arriving. If the PC answers a new connection and frames still don't come,
/// the old path is dead: reconnect. If the PC doesn't answer either, there's no signal, and
/// waiting for it beats a reconnect that would fail.
- (void) exfilReconnectIfDead {
    if (_exfilReconnecting || _restarting) return;
    _exfilReconnecting = YES;
    _exfilReconnectSure = NO;
    NSString* current = self.streamConfig.host;
    NSArray* others = self.streamConfig.exfilOtherHosts;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString* found = ExfilFindPC(current, others);
        // Signal coming back answers this too: give the stream a second to resume by itself
        if (found != nil) [NSThread sleepForTimeInterval:1.0];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_exfilReconnecting = NO;
            BOOL sure = self->_exfilReconnectSure;   // it ended while we looked
            if (!sure && (found == nil || ExfilSecondsSinceLastFrame() < 3 || ![self exfilTakeDropReconnect])) return;
            [self exfilResumeAt:found];
        });
    });
}

/// The stream has ended by itself: pick it back up, at whichever address answers now.
- (void) exfilReconnectAfterDrop {
    if (_restarting || self.navigationController == nil) return;
    if (_exfilReconnecting) {
        _exfilReconnectSure = YES;   // already looking: go ahead when that's done
        return;
    }
    _exfilReconnecting = YES;
    NSString* current = self.streamConfig.host;
    NSArray* others = self.streamConfig.exfilOtherHosts;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString* found = ExfilFindPC(current, others);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_exfilReconnecting = NO;
            [self exfilResumeAt:found];
        });
    });
}

- (void) exfilResumeAt:(NSString*)address {
    if (_restarting || self.navigationController == nil) return;
    if (address != nil && ![address isEqualToString:self.streamConfig.host]) {
        Log(LOG_W, @"The PC answers at %@ now, not %@", address, self.streamConfig.host);
        NSMutableArray* others = [NSMutableArray arrayWithArray:self.streamConfig.exfilOtherHosts ?: @[]];
        [others removeObject:address];
        if (self.streamConfig.host != nil) [others insertObject:self.streamConfig.host atIndex:0];
        self.streamConfig.exfilOtherHosts = others;
        self.streamConfig.host = address;
        [Utils exfilSetStreamAddress:address];
        // Another network: start within what it's allowed, as a new stream would. The size stays,
        // so the PC's screen and the game are left alone
        int cap = [Utils exfilLightBitrateKbps], tested = [Utils exfilSpeedCapKbps];
        if (cap > 0) self.streamConfig.bitRate = MIN(self.streamConfig.bitRate, cap);
        if (tested > 0) self.streamConfig.bitRate = MIN(self.streamConfig.bitRate, tested);
        // What was normal on the old network says nothing about this one
        memset(&_exfilLink, 0, sizeof(_exfilLink));
        _exfilFullKbps = 0;
    }
    _exfilRestartText = @"Reconnecting...";
    _exfilResumeOnRestart = YES;   // same game, same screen: just pick it back up
    [self restartStreamWithSize:CGSizeMake(self.streamConfig.width, self.streamConfig.height)];
}

/// A restart that failed before showing a picture, at whatever step: the launch, the handshake,
/// or a drop right after. Right after a resize the PC may still be tearing down its old screen,
/// and on a bad connection the first try often fails, so try a few more times before ending the
/// stream. NO when there are no tries left, or for the first start (that error is worth seeing).
- (BOOL) exfilRetryFailedStart {
    __block BOOL retrying = NO, resumed = NO;
    void (^check)(void) = ^{
        resumed = self->_exfilLastStartResumed;
        if (self->_restarting || !self->_exfilAwaitingPicture || self.navigationController == nil ||
            self->_exfilRestartRetries >= (resumed ? 4 : 3)) return;
        self->_exfilRestartRetries++;
        retrying = YES;
        Log(LOG_W, @"Restart failed before the picture came back; retry %ld", (long)self->_exfilRestartRetries);
    };
    if (NSThread.isMainThread) check(); else dispatch_sync(dispatch_get_main_queue(), check);
    if (retrying) dispatch_async(dispatch_get_main_queue(), ^{
        // Picking a stream back up must never quit what's running on the PC, retries included
        if (resumed) { [self exfilReconnectAfterDrop]; return; }
        if (self->_restarting || self.navigationController == nil) return;
        self->_exfilRestartText = @"Trying again...";
        self->_exfilResumeOnRestart = NO;
        [self restartStreamWithSize:CGSizeMake(self.streamConfig.width, self.streamConfig.height)];
    });
    return retrying;
}

// Moved onto cellular mid-stream: the stream is still sized for the old network, so offer a
// lighter one now instead of waiting for it to start dropping frames
- (void) exfilNetworkChanged:(NSNotification*)note {
    if (![Utils exfilOnCellular] || _streamMan == nil || _restarting) return;
    int cap = [Utils exfilLightBitrateKbps];
    if (cap > 0 && self.streamConfig.bitRate <= cap) return;   // already light enough
    Log(LOG_W, @"Switched to cellular mid-stream at %d kbps", self.streamConfig.bitRate);
    _exfilWeakShownAt = nil;      // this is news: skip the once-a-minute limit
    _exfilWeakDismissed = NO;
    [self exfilMaybeShowWeakBanner];
}

- (void) updateExfilHud {
    [self exfilCheckLink];
    [self exfilCheckLinkSteadiness];
    [self exfilCheckSound];
    [self exfilCheckPCSound];
    NSInteger mode = [Utils exfilConnectionMonitor];
    _exfilHud.hidden = mode == 0 || _exfilPictureSince == 0;   // the connecting screen says it better
    _exfilMonitorButton.tintColor = (mode == 0) ? [[Utils exfilBone] colorWithAlphaComponent:0.45] : [Utils exfilKhaki];
    if (mode != 0) {
        NSAttributedString* text = [self exfilHudText];
        if (![text isEqualToAttributedString:_exfilHudLabel.attributedText]) {
            _exfilHudLabel.attributedText = text;
        }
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

- (NSArray<UIMenuElement*>*) exfilHudMenuItems {
    __weak typeof(self) weakSelf = self;
    NSInteger mode = [Utils exfilConnectionMonitor];
    UIAction* compact = [UIAction actionWithTitle:@"Compact" image:[UIImage systemImageNamed:@"rectangle.compress.vertical"] identifier:nil handler:^(UIAction* a) {
        [Utils setExfilConnectionMonitor:1];
        [weakSelf updateExfilHud];
    }];
    compact.state = mode == 1 ? UIMenuElementStateOn : UIMenuElementStateOff;
    UIAction* detailed = [UIAction actionWithTitle:@"Detailed" image:[UIImage systemImageNamed:@"list.bullet.rectangle"] identifier:nil handler:^(UIAction* a) {
        [Utils setExfilConnectionMonitor:2];
        [weakSelf updateExfilHud];
    }];
    detailed.subtitle = @"Where the latency comes from";
    detailed.state = mode == 2 ? UIMenuElementStateOn : UIMenuElementStateOff;
    UIAction* speed = [UIAction actionWithTitle:_exfilSpeedTestRunning ? @"Speed test running…" : @"Run speed test"
                                          image:[UIImage systemImageNamed:@"speedometer"] identifier:nil handler:^(UIAction* a) {
        [weakSelf exfilRunSpeedTest];
    }];
    speed.subtitle = @"Checks this connection to your PC";
    if (_exfilSpeedTestRunning) speed.attributes = UIMenuElementAttributesDisabled;
    UIAction* report = [UIAction actionWithTitle:@"Why is it lagging?" image:[UIImage systemImageNamed:@"stethoscope"] identifier:nil handler:^(UIAction* a) {
        [weakSelf exfilShowLinkReport];
    }];
    report.subtitle = @"The last 2 minutes, and what to do";
    NSMutableArray* fixes = [NSMutableArray arrayWithObjects:report, speed, nil];
    if (_exfilFullKbps > self.streamConfig.bitRate) {
        UIAction* restore = [UIAction actionWithTitle:[NSString stringWithFormat:@"Back to %d Mbps", _exfilFullKbps / 1000]
                                                image:[UIImage systemImageNamed:@"arrow.up.circle"] identifier:nil handler:^(UIAction* a) {
            [weakSelf exfilRestoreQuality];
        }];
        restore.subtitle = [NSString stringWithFormat:@"Lowered to %d Mbps for a slow connection", self.streamConfig.bitRate / 1000];
        [fixes insertObject:restore atIndex:0];
    }
    UIAction* off = [UIAction actionWithTitle:@"Hide monitor" image:[UIImage systemImageNamed:@"eye.slash"] identifier:nil handler:^(UIAction* a) {
        [Utils setExfilConnectionMonitor:0];
        [weakSelf updateExfilHud];
    }];
    UIAction* reset = [UIAction actionWithTitle:@"Move back to the corner" image:[UIImage systemImageNamed:@"arrow.up.left"] identifier:nil handler:^(UIAction* a) {
        [weakSelf exfilResetHudPosition];
    }];
    reset.subtitle = @"Drag the monitor to move it";
    return @[
        [UIMenu menuWithTitle:@"MONITOR" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[compact, detailed]],
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:fixes],
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[reset, off]],
    ];
}

#pragma mark Connection report

/// What the last 2 minutes looked like, the likely cause, and what to do about it. Exfil PC
/// adds whether Tailscale is relaying and whether the PC is on Wi-Fi.
- (void) exfilShowLinkReport {
    ExfilLinkReport r = ExfilLinkSummary(&_exfilLink);
    if (r.seconds < 5) {
        [self showExfilToast:@"JUST STARTED, TRY AGAIN IN A MOMENT"];
        return;
    }
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self showExfilToast:@"CHECKING THE CONNECTION"];
    __weak typeof(self) weakSelf = self;
    [self exfilPCRequest:@"link" body:nil completion:^(NSInteger status, NSDictionary* reply) {
        [weakSelf exfilPresentLinkReport:r pc:status == 200 ? reply : nil];
    }];
}

- (void) exfilPresentLinkReport:(ExfilLinkReport)r pc:(NSDictionary*)pc {
    if (self.navigationController == nil || self.presentedViewController != nil) return;
    BOOL relayed = [pc[@"path"] isEqual:@"relay"];
    BOOL pcWireless = [pc[@"wireless"] isEqual:@YES];
    NSString* relay = [pc[@"relay"] isKindOfClass:[NSString class]] ? pc[@"relay"] : @"";
    NSString* title = @"CONNECTION LOOKS GOOD";
    NSString* advice = @"Nothing stood out in the last 2 minutes.";
    switch (r.cause) {
        case ExfilCauseNone: break;
        case ExfilCauseStalls:
            title = @"THE SIGNAL CUTS OUT";
            advice = @"Nothing arrived for whole seconds. Move closer to the router or to better signal. A smaller stream won't fix this one.";
            break;
        case ExfilCauseFull:
            title = @"MORE STREAM THAN THE LINK CARRIES";
            advice = [Utils exfilAutoQuality]
                ? @"Frames are queueing on the way. Quality lowers by itself when this lasts. A download on the same network can cause it too."
                : @"Frames are queueing on the way. Run the speed test for a bitrate that fits, or turn on automatic quality in Settings → Connection.";
            break;
        case ExfilCauseLoss:
            title = @"PACKETS ARE GETTING LOST";
            advice = @"Usually weak or crowded Wi-Fi, or weak cellular signal. Use 5 GHz Wi-Fi and get closer to the router. In Exfil PC, the Mobile data profile sends extra repair data.";
            break;
        case ExfilCauseUpload:
            title = @"SLOW FROM THE PHONE TO THE PC";
            advice = @"The picture arrives on time but your presses are held up. Something on the phone's network may be uploading, such as a photo backup.";
            break;
        case ExfilCausePC:
            title = @"THE PC IS SLOW TO SEND";
            advice = @"The network is fine. The PC's graphics card is busy: cap the game's frame rate or lower its graphics settings.";
            break;
        case ExfilCausePhone:
            title = @"THE PHONE IS FALLING BEHIND";
            advice = @"The network is fine. Let the phone cool down, turn off Low Power Mode, or lower the resolution.";
            break;
        case ExfilCauseJitter:
            title = @"SHORT LAG SPIKES";
            advice = @"The connection keeps pausing for a moment. On Wi-Fi, use 5 GHz and turn off AirDrop. On cellular, it's the signal.";
            break;
        case ExfilCauseFar:
            title = @"STEADY, BUT A LONG WAY";
            advice = @"Every press takes this long to get to the PC and back. A smaller stream won't change it.";
            break;
    }
    NSMutableArray<NSString*>* lines = [NSMutableArray arrayWithObject:advice];
    if (relayed) {
        // Whatever else is going on, this is the thing to fix
        title = @"GOING THROUGH A TAILSCALE RELAY";
        [lines insertObject:[NSString stringWithFormat:@"Tailscale couldn't connect straight to your PC, so the stream goes through its relay%@, which is slow. Turn on UPnP on the PC's router, or forward UDP port 41641 to the PC.",
                             relay.length > 0 ? [@" in " stringByAppendingString:relay] : @""] atIndex:0];
    }
    if (pcWireless && r.cause != ExfilCauseNone && r.cause != ExfilCausePC && r.cause != ExfilCausePhone) {
        [lines addObject:@"Your PC is on Wi-Fi. A cable from the PC to the router is the biggest single improvement."];
    }
    NSMutableArray<NSString*>* facts = [NSMutableArray array];
    if (r.rttMs >= 0) [facts addObject:[NSString stringWithFormat:@"Round trip %.0f ms", r.rttMs]];
    [facts addObject:[NSString stringWithFormat:@"Worst spike %.0f ms", r.worstSpikeMs]];
    [facts addObject:[NSString stringWithFormat:@"Loss %.1f%%", r.lossPct]];
    [facts addObject:[NSString stringWithFormat:@"%d of %d s backed up, %d s with nothing arriving", r.congestedSeconds, r.seconds, r.stalledSeconds]];
    [facts addObject:[NSString stringWithFormat:@"Stream set to %d Mbps", self.streamConfig.bitRate / 1000]];
    [lines addObject:[facts componentsJoinedByString:@"\n"]];
    [self exfilPresentSpeedAlert:title message:[lines componentsJoinedByString:@"\n\n"]];
}

#pragma mark Speed test

- (void) exfilRunSpeedTest {
    if (_exfilSpeedTestRunning) return;
    StreamConfiguration* config = self.streamConfig;
    if (config.host == nil) {
        [self showExfilToast:@"STILL CONNECTING, TRY AGAIN IN A MOMENT"];
        return;
    }
    // What the stream itself is using right now, so the result counts the whole link
    double streamMbps = [[_streamMan exfilConnectionStats][@"mbps"] doubleValue];
    _exfilSpeedTestRunning = YES;
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self showExfilToast:@"SPEED TEST · ABOUT 8 SECONDS, THE STREAM MAY STUTTER"];
    __weak typeof(self) weakSelf = self;
    [ExfilSpeedTest runWithAddress:config.host httpsPort:config.httpsPort completion:^(ExfilSpeedResult* result) {
        typeof(self) me = weakSelf;
        if (me == nil) return;
        me->_exfilSpeedTestRunning = NO;
        [me exfilShowSpeedResult:result streamMbps:streamMbps];
    }];
}

- (void) exfilShowSpeedResult:(ExfilSpeedResult*)r streamMbps:(double)streamMbps {
    if (r.pingMs < 0) {
        [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeError];
        [self exfilPresentSpeedAlert:@"SPEED TEST" message:@"Your PC didn't answer. Check it's on and that Tailscale is connected on both."];
        return;
    }
    [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
    NSMutableArray<NSString*>* lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"Ping %.0f ms · jitter %.0f ms", r.pingMs, MAX(0, r.jitterMs)]];

    // The stream's own traffic shared the link while testing, so add it back
    double capacity = r.downloadMbps >= 0 ? r.downloadMbps + streamMbps : -1;
    if (capacity >= 0) {
        [lines addObject:[NSString stringWithFormat:@"Download %.0f Mbps (PC → phone)", capacity]];
    } else {
        [lines addObject:@"Download: needs Exfil PC on your PC to measure"];
    }

    // What to expect: stream at ~60% of the link so packets never queue up
    int maxFps = [UIScreen mainScreen].maximumFramesPerSecond > 62 ? 120 : 60;
    BOOL steady = r.jitterMs <= 8 && r.pingMs <= 60;
    int fps = (steady && (capacity < 0 || capacity >= 25)) ? maxFps : 60;
    double latency = r.pingMs + 4 + 1.5 * 1000.0 / [UIScreen mainScreen].maximumFramesPerSecond + 2;
    NSString* verdict;
    if (r.pingMs <= 15 && r.jitterMs <= 4 && (capacity < 0 || capacity >= 60)) verdict = @"EXCELLENT";
    else if (r.pingMs <= 35 && r.jitterMs <= 8 && (capacity < 0 || capacity >= 30)) verdict = @"GOOD";
    else if (r.pingMs <= 70 && r.jitterMs <= 20 && (capacity < 0 || capacity >= 12)) verdict = @"PLAYABLE";
    else verdict = @"WEAK";

    [lines addObject:@""];
    if (capacity >= 0) {
        int bitrate = (int)floor(capacity * 0.6);
        [lines addObject:[NSString stringWithFormat:@"Expect about %.0f ms latency at %d FPS, with the stream up to %d Mbps.", latency, fps, MAX(bitrate, 1)]];
        int target = self.streamConfig.bitRate / 1000;
        if (target > bitrate) {
            [lines addObject:[NSString stringWithFormat:@"The stream asks for %d Mbps, more than this connection carries smoothly. Lower it in Settings, or pick Balanced or Light for away from home.", target]];
        }
    } else {
        [lines addObject:[NSString stringWithFormat:@"Expect about %.0f ms latency at %d FPS.", latency, fps]];
    }
    if (r.jitterMs > 8) {
        [lines addObject:@"Jitter is high: other devices or a busy Wi-Fi can cause hitches. 5 GHz Wi-Fi or a cable to the PC helps."];
    }
    NSString* title = [NSString stringWithFormat:@"CONNECTION: %@", verdict];
    NSString* message = [lines componentsJoinedByString:@"\n"];
    int suggested = capacity >= 0 ? MAX((int)floor(capacity * 0.6), 2) : 0;
    // Away from home, offer to stream at what this link carries smoothly, now and for the next
    // 12 hours on this kind of network
    if (suggested > 0 && ([Utils exfilOnCellular] || [Utils exfilAway]) && suggested * 1000 < self.streamConfig.bitRate) {
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"Use %d Mbps", suggested] style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
            [weakSelf exfilUseSpeedCapKbps:suggested * 1000];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Not now" style:UIAlertActionStyleCancel handler:nil]];
        alert.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    [self exfilPresentSpeedAlert:title message:message];
}

- (void) exfilUseSpeedCapKbps:(int)kbps {
    [Utils setExfilSpeedCapKbps:kbps];
    if (![self exfilCanRestartNow]) return;
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    self.streamConfig.bitRate = MIN(self.streamConfig.bitRate, kbps);
    _exfilFullKbps = 0;
    _exfilRestartText = [NSString stringWithFormat:@"Switching to %d Mbps...", kbps / 1000];
    _exfilResumeOnRestart = YES;   // same size, so there's no need to end the session on the PC
    [self restartStreamWithSize:CGSizeMake(self.streamConfig.width, self.streamConfig.height)];
}

- (void) exfilPresentSpeedAlert:(NSString*)title message:(NSString*)message {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    alert.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [self presentViewController:alert animated:YES completion:nil];
}

- (void) exfilHudTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [Utils setExfilConnectionMonitor:[Utils exfilConnectionMonitor] == 2 ? 1 : 2];
    [self updateExfilHud];
}

- (void) exfilBringControlsToFront {
    if (_exfilCombat != nil) [self.view bringSubviewToFront:_exfilCombat];
    if (_exfilTray != nil) [self.view bringSubviewToFront:_exfilTray];
    [self.view bringSubviewToFront:_exfilHud];
    [self.view bringSubviewToFront:_exfilScrollStrip];
    [self.view bringSubviewToFront:_exfilDock];
    [self.view bringSubviewToFront:_exfilGrabber];
    [self.view bringSubviewToFront:_exfilToast];
    if (_exfilBackToCombat != nil) [self.view bringSubviewToFront:_exfilBackToCombat];
    if (_exfilStash != nil) [self.view bringSubviewToFront:_exfilStash];
}

// Full strength while in use, then fade so they don't cover the game
- (void) wakeExfilControls {
    if (_exfilHidden || _exfilKeyboardUp || _exfilStash.editing) {
        return;
    }
    // Still touchable while they fade: a key pressed right then must not be lost
    UIViewAnimationOptions touchable = UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState;
    [UIView animateWithDuration:0.2 delay:0 options:touchable animations:^{
        self->_exfilDock.alpha = [Utils exfilDockOpacity];
        self->_exfilScrollStrip.alpha = [Utils exfilStripOpacity];
        self->_exfilStash.alpha = 1.0;   // its buttons have their own opacity
    } completion:nil];
    [_exfilFadeTimer invalidate];
    if (![Utils exfilAutoFadeControls]) {
        return;
    }
    _exfilFadeTimer = [NSTimer scheduledTimerWithTimeInterval:4.0 repeats:NO block:^(NSTimer* timer) {
        if (self->_exfilHidden || self->_exfilKeyboardUp || self->_exfilScrollStrip.isTracking || self->_exfilStash.editing) {
            return;
        }
        [UIView animateWithDuration:0.6 delay:0 options:touchable animations:^{
            self->_exfilDock.alpha = 0.45 * [Utils exfilDockOpacity];
            // An opacity you chose stays as it is
            if (![Utils exfilStripOpacityChosen]) self->_exfilScrollStrip.alpha = 0.45;
            if (![Utils exfilStashOpacityChosen]) self->_exfilStash.alpha = 0.45;
        } completion:nil];
    }];
}

- (void) showExfilToast:(NSString*)text {
    _exfilToast.attributedText = [[NSAttributedString alloc] initWithString:text
                                                                 attributes:@{ NSKernAttributeName: @1.5,
                                                                               NSFontAttributeName: [Utils exfilFontOfSize:18],
                                                                               NSForegroundColorAttributeName: [Utils exfilBone] }];
    _exfilToast.preferredMaxLayoutWidth = self.view.safeAreaLayoutGuide.layoutFrame.size.width - 24 - 44;
    [_exfilToast invalidateIntrinsicContentSize];
    [self.view bringSubviewToFront:_exfilToast];
    [_exfilToast.layer removeAllAnimations];
    _exfilToast.alpha = 0;
    _exfilToast.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, -10), 0.92, 0.92);
    [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.7 initialSpringVelocity:0.5 options:0 animations:^{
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
        selected.tintColor = [Utils exfilInk];
        other.tintColor = [Utils exfilBone];
    };
    if (animated) {
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0.5 options:0 animations:move completion:nil];
    } else {
        move();
    }

    [self exfilUpdateZoom];
}

// Pinch to zoom: always in touch mode, and in trackpad mode too (upright or
// sideways) when the setting is on, except while the on-screen controller is up,
// where two thumbs on the buttons would zoom by accident. Two fingers pan the
// zoomed picture; at normal size two fingers stay the mouse wheel in trackpad mode.
- (void) exfilUpdateZoom {
    if (_scrollView == nil) return;
    BOOL absolute = [_streamView isAbsoluteTouchMode];
    // (the stash has the combat controls put away, so it zooms like anywhere else)
    BOOL padUp = (_exfilCombat != nil && !_exfilInventory) || [_streamView getCurrentOscState] != OnScreenControlsLevelOff;
    BOOL trackpadZoom = [Utils exfilPortraitZoom] && !_exfilOnExternal && !padUp;
    BOOL pinch = absolute || trackpadZoom;
    // While an item is being dragged, more fingers carry it on instead of zooming
    BOOL dragging = _streamView.exfilDragHeld;
    _scrollView.pinchGestureRecognizer.enabled = pinch && !dragging;
    _scrollView.scrollEnabled = !dragging && (absolute || (trackpadZoom && _scrollView.zoomScale > 1.01));
    if (!pinch && _scrollView.zoomScale != 1.0f) {
        [_scrollView setZoomScale:1.0f animated:YES];
    }
    [self exfilUpdatePointerFollow];
}

- (void) scrollViewDidEndZooming:(UIScrollView*)scrollView withView:(UIView*)view atScale:(CGFloat)scale {
    [self exfilUpdateZoom];
}

- (void) scrollViewDidZoom:(UIScrollView*)scrollView {
    if (!ExfilPointerFollowing()) return;
    if (scrollView.zoomScale <= 1.01 && !scrollView.isZooming) ExfilPointerFollowEnd();   // reset to normal size
    else ExfilPointerFollowSetZoom(scrollView.zoomScale);
}

/// Zoomed in with the trackpad: the pointer is placed where the view is looking,
/// moved by position from then on, and the view slides along to keep it in sight,
/// so the whole PC can still be used while zoomed. Back at normal size the mouse
/// goes back to plain nudges (what games want).
- (void) exfilUpdatePointerFollow {
    BOOL want = _scrollView != nil && _streamView != nil && ![_streamView isAbsoluteTouchMode]
        && _scrollView.zoomScale > 1.01 && !_restarting;
    if (!want) {
        if (ExfilPointerFollowing()) ExfilPointerFollowEnd();
        return;
    }
    if (ExfilPointerFollowing()) {
        ExfilPointerFollowSetZoom(_scrollView.zoomScale);
        return;
    }
    // Start at the middle of what's on screen
    CGRect visible = [_scrollView convertRect:_scrollView.bounds toView:_streamView];
    CGPoint start = [self exfilPictureFractionForPoint:CGPointMake(CGRectGetMidX(visible), CGRectGetMidY(visible))];
    __weak typeof(self) weakSelf = self;
    ExfilPointerFollowBegin(self.streamConfig.width, self.streamConfig.height, start, _scrollView.zoomScale, ^(CGPoint position) {
        [weakSelf exfilKeepPointerInView:position];
    });
}

/// The video's rectangle inside the stream view (it's letterboxed to fit)
- (CGRect) exfilPictureRect {
    CGSize b = _streamView.bounds.size;
    double aspect = self.streamConfig.height > 0 ? (double)self.streamConfig.width / self.streamConfig.height : 16.0 / 9.0;
    CGSize v = b.width > b.height * aspect ? CGSizeMake(b.height * aspect, b.height) : CGSizeMake(b.width, b.width / aspect);
    return CGRectMake((b.width - v.width) / 2, (b.height - v.height) / 2, v.width, v.height);
}

- (CGPoint) exfilPictureFractionForPoint:(CGPoint)point {
    CGRect r = [self exfilPictureRect];
    if (r.size.width <= 0 || r.size.height <= 0) return CGPointMake(0.5, 0.5);
    return CGPointMake(MIN(MAX((point.x - r.origin.x) / r.size.width, 0), 1),
                       MIN(MAX((point.y - r.origin.y) / r.size.height, 0), 1));
}

/// Slide the zoomed view just enough to keep the pointer away from its edges
- (void) exfilKeepPointerInView:(CGPoint)position {
    if (_scrollView == nil || _scrollView.zoomScale <= 1.01 || _scrollView.isZooming) return;
    CGRect r = [self exfilPictureRect];
    CGFloat z = _scrollView.zoomScale;
    CGPoint p = CGPointMake((r.origin.x + position.x * r.size.width) * z, (r.origin.y + position.y * r.size.height) * z);
    CGRect view = (CGRect){_scrollView.contentOffset, _scrollView.bounds.size};
    CGFloat mx = view.size.width * 0.18, my = view.size.height * 0.18;
    CGPoint offset = _scrollView.contentOffset;
    if (p.x < view.origin.x + mx) offset.x = p.x - mx;
    else if (p.x > CGRectGetMaxX(view) - mx) offset.x = p.x + mx - view.size.width;
    if (p.y < view.origin.y + my) offset.y = p.y - my;
    else if (p.y > CGRectGetMaxY(view) - my) offset.y = p.y + my - view.size.height;
    CGSize content = _scrollView.contentSize;
    offset.x = MIN(MAX(offset.x, 0), MAX(content.width - view.size.width, 0));
    offset.y = MIN(MAX(offset.y, 0), MAX(content.height - view.size.height, 0));
    if (!CGPointEqualToPoint(offset, _scrollView.contentOffset)) {
        _scrollView.contentOffset = offset;
    }
}

- (void) viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _linkView.contentRect = [self exfilStreamRect];
    ExfilLargestScreen(self.view.bounds.size, self.view.safeAreaInsets);   // also seen upright
    [self exfilPlaceTab];
    [self layoutExfilTray];
    [self exfilSyncStash];
    [self layoutExfilDockOffVideo];
    [self layoutExfilHud];
    [self layoutExfilExternalPad];
    if (_exfilModeHighlight != nil) {
        [self applyExfilTouchMode:[_streamView isAbsoluteTouchMode] animated:NO];
        [self updateExfilCombatAvailability];
    }
}

#pragma mark - Exfil portrait tray

- (BOOL) exfilTrayShownForSize:(CGSize)size {
    return [Utils exfilPortraitTrayEnabled] && size.height > size.width && !_exfilOnExternal;
}

- (CGFloat) exfilSafeBottom {
    UIWindow* window = self.view.window ?: UIApplication.sharedApplication.windows.firstObject;
    return window.safeAreaInsets.bottom;
}

/// Where the stream picture goes: the whole screen, or, upright with the tray,
/// the picture itself sitting right on top of the tray's resize bar so the two
/// slide up and down together (it follows the bar live while it's dragged)
- (CGRect) exfilStreamRect {
    CGSize size = self.view.bounds.size;
    if (_exfilOnExternal) return (CGRect){CGPointZero, size};
    CGFloat safeBottom = [self exfilSafeBottom];
    if (![self exfilTrayShownForSize:size]) {
        CGSize area = [Utils exfilStreamAreaForWindowSize:size safeBottom:safeBottom];
        return CGRectMake(0, 0, area.width, area.height);
    }
    CGFloat tray = _exfilTrayLiveHeight > 0 ? _exfilTrayLiveHeight
        : [Utils exfilPortraitTrayHeightForWindowSize:size safeBottom:safeBottom];
    CGFloat areaH = MAX(1, size.height - tray - safeBottom);
    CGFloat aspect = (self.streamConfig.width > 0 && self.streamConfig.height > 0)
        ? (CGFloat)self.streamConfig.width / self.streamConfig.height : 16.0 / 9.0;
    CGSize pic = size.width > areaH * aspect
        ? CGSizeMake(round(areaH * aspect), areaH)
        : CGSizeMake(size.width, round(size.width / aspect));
    return CGRectMake(round((size.width - pic.width) / 2), areaH - pic.height, pic.width, pic.height);
}

- (void) layoutExfilTray {
    if (_exfilTray == nil) return;
    CGSize size = self.view.bounds.size;
    BOOL shown = [self exfilTrayShownForSize:size];
    CGFloat safeBottom = [self exfilSafeBottom];
    CGFloat h = _exfilTrayLiveHeight > 0 ? _exfilTrayLiveHeight : [Utils exfilPortraitTrayHeightForWindowSize:size safeBottom:safeBottom];
    if (!shown) [_exfilTray releaseAll];
    _exfilTray.hidden = !shown;
    _exfilTray.bottomInset = safeBottom;
    _exfilTray.topReserve = [self exfilDockInTray] ? [self exfilDockHeight] + 4 : 0;
    _exfilTray.frame = CGRectMake(0, size.height - h - safeBottom, size.width, h + safeBottom);
    _exfilStreamGuideBottom.constant = shown ? -(h + safeBottom) : 0;

    // Controls hidden: the strip shows upright (in the tray) and hides sideways
    if (_exfilHidden && _exfilCombat == nil && !_exfilInventory && _exfilScrollStrip != nil && _exfilScrollStrip.hidden == shown) {
        _exfilScrollStrip.hidden = !shown;
        _exfilScrollStrip.alpha = [Utils exfilStripOpacity];
        _exfilScrollStrip.transform = CGAffineTransformIdentity;
    }

    // Upright: the scroll strip sits in the tray beside the trackpad, off the picture
    // (the trackpad takes the room back while the strip is hidden)
    _exfilTray.scrollSlotWidth = (_exfilScrollStrip == nil || _exfilScrollStrip.hidden) ? 0 : 40;
    [_exfilTray layoutIfNeeded];
    [self exfilRefitPicture];
    CGRect slot = shown ? [self.view convertRect:_exfilTray.scrollSlot fromView:_exfilTray] : CGRectZero;
    NSDictionary* place = CGRectIsEmpty(slot) ? ExfilStashPlace(kExfilStashStrip, self.view) : nil;
    if (_exfilStripTrailing != nil) {
        CGFloat trailing = -10, height = ((NSNumber*)@[@150, @210, @290][[Utils exfilStripLength]]).doubleValue, centerY = -30;
        // Not taller than the room between the top and the control bar
        height = MIN(height, MAX(120, size.height - 150));
        BOOL left = [Utils exfilStripSide] == 1;
        if (!CGRectIsEmpty(slot)) {
            trailing = CGRectGetMaxX(slot) - size.width;
            height = slot.size.height;
            centerY = CGRectGetMidY(slot) - (size.height - (h + safeBottom)) / 2;
            left = NO;   // upright it lives in the tray, beside the trackpad
        } else if (place != nil) {
            // Where you put it, at the size you gave it
            height = MIN(MAX(120, height * [place[@"s"] doubleValue]), size.height - 16);
            CGPoint c = ExfilPlaceCenter(place, size, CGSizeMake(40, height));
            trailing = c.x + 20 - size.width;
            centerY = c.y - (size.height - (shown ? h + safeBottom : 0)) / 2;
            left = NO;
        } else if (_exfilInventory && _exfilBackToCombat != nil) {
            // The stash: moved down clear of TAB
            CGFloat top = CGRectGetMaxY(_exfilBackToCombat.frame) + 14;
            height = MIN(height, MAX(120, size.height - 8 - top));
            centerY = MAX(-30, top + height / 2 - size.height / 2);
        }
        if (_exfilStripLeading != nil && _exfilStripLeading.active != left) {
            _exfilStripTrailing.active = !left;
            _exfilStripLeading.active = left;
        }
        CGFloat leading = MAX(10, self.view.safeAreaInsets.left + 4);
        if (_exfilStripLeading.constant != leading) _exfilStripLeading.constant = leading;
        if (_exfilStripTrailing.constant != trailing) _exfilStripTrailing.constant = trailing;
        if (_exfilStripHeight.constant != height) _exfilStripHeight.constant = height;
        if (_exfilStripCenterY.constant != centerY) _exfilStripCenterY.constant = centerY;
    }

    // Smaller bar buttons upright on a phone, where every point of picture counts
    CGFloat button = (shown || size.width < 500) ? 34 : 40;
    for (NSLayoutConstraint* c in _exfilDockSizes) if (c.constant != button) c.constant = button;
}

#pragma mark - Exfil movable connection monitor

- (NSString*) exfilHudPositionKey {
    CGSize size = self.view.bounds.size;
    return size.height > size.width ? @"exfilHudPositionUpright" : @"exfilHudPositionSideways";
}

/// Places the monitor where it was dragged to (saved as a fraction of the screen, per
/// orientation), kept fully on screen; top left by default.
- (void) layoutExfilHud {
    if (_exfilHudLeft == nil || _exfilHudDragging) return;
    CGSize size = self.view.bounds.size;
    CGSize hud = _exfilHud.bounds.size;
    if (hud.width <= 0) hud = [_exfilHud systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat x = 12, y = safe.top + 8;
    switch ([Utils exfilHudCorner]) {
        case 1: x = (size.width - hud.width) / 2; break;                       // top middle
        case 2: x = size.width - MAX(12, safe.right + 6) - hud.width; break;   // top right
        default: x = MAX(12, safe.left + 6); break;                            // top left
    }
    NSArray* saved = [[NSUserDefaults standardUserDefaults] arrayForKey:[self exfilHudPositionKey]];
    if (saved.count == 2) {
        x = [saved[0] doubleValue] * size.width;
        y = [saved[1] doubleValue] * size.height;
    }
    CGPoint p = [self exfilClampHud:CGPointMake(x, y) size:hud];
    if (_exfilHudLeft.constant != p.x) _exfilHudLeft.constant = p.x;
    if (_exfilHudTop.constant != p.y) _exfilHudTop.constant = p.y;
}

- (CGPoint) exfilClampHud:(CGPoint)p size:(CGSize)hud {
    CGSize size = self.view.bounds.size;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat minX = MAX(6, safe.left), maxX = MAX(minX, size.width - MAX(6, safe.right) - hud.width);
    CGFloat minY = MAX(4, safe.top), maxY = MAX(minY, size.height - MAX(4, safe.bottom) - hud.height);
    return CGPointMake(round(MIN(MAX(p.x, minX), maxX)), round(MIN(MAX(p.y, minY), maxY)));
}

- (void) exfilHudPanned:(UIPanGestureRecognizer*)pan {
    CGPoint t = [pan translationInView:self.view];
    switch (pan.state) {
        case UIGestureRecognizerStateBegan:
            _exfilHudDragging = YES;
            _exfilHudDragStart = CGPointMake(_exfilHudLeft.constant, _exfilHudTop.constant);
            [Utils exfilImpact:UIImpactFeedbackStyleLight];
            [self wakeExfilControls];
            break;
        case UIGestureRecognizerStateChanged: {
            CGPoint p = [self exfilClampHud:CGPointMake(_exfilHudDragStart.x + t.x, _exfilHudDragStart.y + t.y) size:_exfilHud.bounds.size];
            _exfilHudLeft.constant = p.x;
            _exfilHudTop.constant = p.y;
            break;
        }
        default: {
            _exfilHudDragging = NO;
            CGSize size = self.view.bounds.size;
            if (size.width > 0 && size.height > 0) {
                [[NSUserDefaults standardUserDefaults] setObject:@[@(_exfilHudLeft.constant / size.width), @(_exfilHudTop.constant / size.height)]
                                                          forKey:[self exfilHudPositionKey]];
            }
            break;
        }
    }
}

- (void) exfilResetHudPosition {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:[self exfilHudPositionKey]];
    [UIView animateWithDuration:0.2 animations:^{
        [self layoutExfilHud];
        [self.view layoutIfNeeded];
    }];
}

- (CGFloat) exfilDockHeight {
    CGFloat dockH = _exfilDock.bounds.size.height;
    if (dockH <= 0) dockH = [_exfilDock systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].height;
    return dockH;
}

/// Upright with the buttons tray, the picture fills its whole area, so the
/// control bar moves into the tray, just under its resize bar.
- (BOOL) exfilDockInTray {
    return _exfilDock != nil && !_exfilDock.hidden && [self exfilTrayShownForSize:self.view.bounds.size];
}

/// Keep the control bar off the picture when there's room: a 16:9 stream in a
/// taller area leaves an empty band under the picture, so the bar goes there.
/// The band is only a little taller than the bar on the unfolded Duo, so there the
/// bar may go into the home indicator's space, which is hidden while you play.
/// Without a band it sits at the bottom of the picture, as before.
- (void) layoutExfilDockOffVideo {
    if (_exfilDockOnStream == nil || self.streamConfig.width <= 0 || self.streamConfig.height <= 0) return;
    CGRect area = _exfilStreamGuide.layoutFrame;
    CGFloat aspect = (CGFloat)self.streamConfig.width / self.streamConfig.height;
    CGFloat videoH = MIN(area.size.height, area.size.width / aspect);
    CGFloat band = (area.size.height - videoH) / 2;   // the picture is centred
    CGFloat dockH = _exfilDock.bounds.size.height;
    if (dockH <= 0) dockH = [_exfilDock systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].height;
    CGFloat dockGap = -10, grabberGap = -6, grabberX = 0, safeGap = -10;
    if ([self exfilTrayShownForSize:self.view.bounds.size]) {
        // Upright, the show button sits at the left of the tray's top bar,
        // clear of the picture and of the bar's drag handle
        grabberGap = kExfilTrayHandle - (kExfilTrayHandle - 24) / 2;
        grabberX = 10 + 27 - self.view.bounds.size.width / 2;
    }
    if (_exfilGrabberCenterX != nil && _exfilGrabberCenterX.constant != grabberX) _exfilGrabberCenterX.constant = grabberX;
    if ([self exfilDockInTray] && dockH > 0) {
        dockGap = kExfilTrayHandle + dockH;
    } else if (grabberX != 0) {
        // (tray showing, control bar hidden: nothing to place)
    } else if (dockH > 0 && band >= dockH / 2) {
        // As drawn: the bar's size setting scales it up from its bottom edge
        CGFloat drawnH = dockH * [self exfilDockRestTransform].a;
        CGFloat safeBottom = self.view.safeAreaInsets.bottom;
        // Clear of the home indicator if that also clears the picture, else as low as it takes
        CGFloat gap = MAX(4, MIN(safeBottom + 4, band - drawnH - 8));
        dockGap = -gap;
        safeGap = safeBottom - gap;
        grabberGap = -MAX(2, (band - 24) / 2);
    }
    if (_exfilDockSafeBottom.constant != safeGap) _exfilDockSafeBottom.constant = safeGap;
    if (_exfilDockOnStream.constant != dockGap) _exfilDockOnStream.constant = dockGap;
    if (_exfilGrabberOnStream.constant != grabberGap) _exfilGrabberOnStream.constant = grabberGap;
}

#pragma mark - Exfil key binding picker

- (void) showExfilBindPickerForRole:(NSInteger)role name:(NSString*)name frame:(CGRect)frame {
    if (self.presentedViewController != nil) return;
    [_exfilCombat releaseAll];
    __weak typeof(self) weakSelf = self;
    ExfilPresentBindPicker(self, _exfilCombat, role, frame, ^(NSString* text) { [weakSelf showExfilToast:text]; });
}

#pragma mark - Exfil combat controls

// TAB: open the inventory, put the combat controls away and hand touches back
// to the normal mouse (touch or trackpad mode). "Back to combat" closes it.
- (void) setExfilInventory:(BOOL)open {
    [self setExfilInventory:open sendTab:YES];
}

- (void) setExfilInventory:(BOOL)open sendTab:(BOOL)sendTab {
    if (open == _exfilInventory || _exfilCombat == nil) {
        if (!open) { [_exfilBackToCombat removeFromSuperview]; _exfilBackToCombat = nil; _exfilInventory = NO; _exfilStripCenterY.constant = -30; [self exfilSyncStash]; }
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
        fill.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [tab.contentView addSubview:fill];
        UIButton* back = [UIButton buttonWithType:UIButtonTypeCustom];
        back.frame = tab.bounds;
        back.tag = 1;
        back.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [back setTitle:@"TAB" forState:UIControlStateNormal];
        back.titleLabel.font = [Utils exfilFontOfSize:19];
        [back setTitleColor:[Utils exfilInk] forState:UIControlStateNormal];
        back.accessibilityLabel = @"Close inventory";
        [back addTarget:self action:@selector(exfilBackToCombatTapped) forControlEvents:UIControlEventTouchUpInside];
        [tab.contentView addSubview:back];
        [self.view addSubview:tab];
        tab.alpha = 0;
        [UIView animateWithDuration:0.2 animations:^{ tab.alpha = [Utils exfilStashOpacity]; }];
        _exfilBackToCombat = tab;
        _exfilLookButton.hidden = YES;
        if (!_exfilPanelIsVolume) [self exfilCloseLookPanel];

        // Scroll strip for the stash, always shown here
        [self exfilPlaceTab];
        _exfilScrollStrip.hidden = NO;
        _exfilScrollStrip.transform = CGAffineTransformIdentity;
        _exfilScrollStrip.alpha = [Utils exfilStripOpacity];
        [self layoutExfilTray];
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
    [self exfilSyncStash];
    [self exfilUpdateZoom];
}

// Your own buttons for the stash: one to start with, on the side away from the
// scroll strip, pressing R to rotate an item while another finger holds it.
// The toolbar's layout button changes, moves, resizes and adds them.
// They show wherever the strip floats over the picture (the app can't tell which
// game screen is up), so also with the combat controls off. Upright, the tray
// has your own buttons instead.
- (BOOL) exfilStashWanted {
    if (_exfilScrollStrip == nil || _exfilOnExternal || [self exfilTrayShownForSize:self.view.bounds.size]) return NO;
    return _exfilCombat != nil ? _exfilInventory : !_exfilHidden;
}

/// Where a view is laid out, whatever it's being moved or scaled to right now
- (CGRect) exfilRestingFrameOf:(UIView*)view {
    CGSize size = view.bounds.size;
    return CGRectMake(view.center.x - size.width * view.layer.anchorPoint.x, view.center.y - size.height * view.layer.anchorPoint.y, size.width, size.height);
}

- (void) exfilSyncStash {
    if (![self exfilStashWanted]) {
        [self exfilRemoveStash];
        return;
    }
    if (_exfilStash == nil) [self exfilAddStash];
    _exfilStash.tab = _exfilBackToCombat;
    if (!CGRectEqualToRect(_exfilStash.frame, self.view.bounds)) _exfilStash.frame = self.view.bounds;
    CGFloat size = ExfilStashWidth(1, self.view);
    CGRect bounds = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat x = [Utils exfilStripSide] == 1 ? bounds.size.width - MAX(16, safe.right + 6) - size : MAX(16, safe.left + 6);
    CGRect frame = CGRectMake(x, round(bounds.size.height / 2 - size / 2), size, size);
    CGRect tab = _exfilBackToCombat != nil ? _exfilBackToCombat.frame : CGRectNull;
    if (!CGRectIsNull(tab) && CGRectIntersectsRect(CGRectInset(tab, -12, -12), frame)) {
        frame.origin.y = CGRectGetMaxY(tab) + 14;
        if (CGRectGetMaxY(frame) > bounds.size.height - safe.bottom - 8) frame.origin.y = CGRectGetMinY(tab) - 14 - size;
    }
    _exfilStash.home = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    NSMutableArray<NSValue*>* inTheWay = [NSMutableArray array];
    if (!CGRectIsNull(tab)) [inTheWay addObject:[NSValue valueWithCGRect:tab]];
    if (!_exfilScrollStrip.hidden) [inTheWay addObject:[NSValue valueWithCGRect:[self exfilRestingFrameOf:_exfilScrollStrip]]];
    // The control bar's place, also while it's hidden, so nothing shifts as it comes and goes
    if (_exfilDock.bounds.size.width > 0) [inTheWay addObject:[NSValue valueWithCGRect:[self exfilRestingFrameOf:_exfilDock]]];
    _exfilStash.inTheWay = inTheWay;
    [self exfilUpdateLayoutButton];
}

- (void) exfilAddStash {
    ExfilStashPad* pad = [[ExfilStashPad alloc] initWithFrame:self.view.bounds];
    pad.host = self;
    pad.strip = _exfilScrollStrip;
    __weak typeof(self) weakSelf = self;
    pad.itemHeld = ^BOOL { typeof(self) me = weakSelf; return me != nil && me->_streamView.exfilDragHeld; };
    pad.onToast = ^(NSString* text) { [weakSelf showExfilToast:text]; };
    pad.onUsed = ^{ [weakSelf wakeExfilControls]; };
    pad.pictureTouches = ^NSUInteger { typeof(self) me = weakSelf; return me != nil ? me->_streamView.exfilTouchCount : 0; };
    pad.clickEnds = ^CFTimeInterval { typeof(self) me = weakSelf; return me != nil ? me->_streamView.exfilClickEnds : 0; };
    pad.onPlaced = ^{
        typeof(self) me = weakSelf;
        [me exfilPlaceTab];
        [me layoutExfilTray];
        [me.view layoutIfNeeded];
    };
    pad.onEditDone = ^{ [weakSelf exfilStashEditingEnded]; };
    [self.view addSubview:pad];
    _exfilStash = pad;
    pad.alpha = 0;
    // Faded along with an idle strip, unless either one's opacity was chosen
    BOOL idle = _exfilScrollStrip.alpha < 0.5 && ![Utils exfilStripOpacityChosen] && ![Utils exfilStashOpacityChosen];
    CGFloat alpha = _exfilKeyboardUp ? 0 : idle ? _exfilScrollStrip.alpha : 1;
    [UIView animateWithDuration:0.2 animations:^{ pad.alpha = alpha; }];
}

- (void) exfilRemoveStash {
    ExfilStashPad* old = _exfilStash;
    if (old == nil) return;
    [old endEditing];
    [old releaseAll];
    old.userInteractionEnabled = NO;
    _exfilStash = nil;
    [self exfilUpdateLayoutButton];
    [UIView animateWithDuration:0.2 animations:^{ old.alpha = 0; } completion:^(BOOL f) { [old removeFromSuperview]; }];
}

/// The dock's layout button arranges whichever buttons are on screen. A narrow screen
/// has no room for one more, so there it takes the Windows key's place (the keyboard
/// has that key too).
- (void) exfilUpdateLayoutButton {
    BOOL combat = _exfilCombat != nil && !_exfilInventory;
    BOOL hidden = !combat && _exfilStash == nil;
    BOOL noWindows = !hidden && self.view.bounds.size.width < 560;
    if (_exfilLayoutButton.hidden != hidden) _exfilLayoutButton.hidden = hidden;
    if (_exfilWindowsButton.hidden != noWindows) _exfilWindowsButton.hidden = noWindows;
    _exfilLayoutButton.accessibilityLabel = combat ? @"Edit combat layout" : @"Edit stash buttons";
}

- (void) exfilEditStash {
    if (_exfilStash == nil || _exfilStash.editing) return;
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [_exfilFadeTimer invalidate];
    [self exfilCloseLookPanel];
    [_exfilStash startEditing];
    _exitSwipeRecognizer.enabled = NO;   // dragging a button in from the edge isn't leaving
    [self.view bringSubviewToFront:_exfilStash];
    [UIView animateWithDuration:0.2 animations:^{
        self->_exfilDock.alpha = 0;
        self->_exfilHud.alpha = 0;
        self->_exfilStash.alpha = 1;
        self->_exfilScrollStrip.alpha = [Utils exfilStripOpacity];
    } completion:^(BOOL f) { if (self->_exfilStash.editing) self->_exfilDock.hidden = YES; }];
}

- (void) exfilStashEditingEnded {
    _exfilDock.hidden = _exfilHidden;
    _exitSwipeRecognizer.enabled = (_exfilCombat == nil || _exfilInventory);
    [self exfilBringControlsToFront];
    [UIView animateWithDuration:0.2 animations:^{ self->_exfilHud.alpha = [Utils exfilHudOpacity]; }];
    [self wakeExfilControls];
    [self showExfilToast:@"STASH LAYOUT SAVED"];
}

/// The TAB button over the open stash: where the combat one is, unless you moved it
- (void) exfilPlaceTab {
    if (_exfilBackToCombat == nil || _exfilCombat == nil) return;
    CGRect frame = [self.view convertRect:[_exfilCombat tabButtonFrame] fromView:_exfilCombat];
    NSDictionary* place = ExfilStashPlace(kExfilStashTab, self.view);
    if (place != nil) {
        CGFloat d = frame.size.width * [place[@"s"] doubleValue];
        CGPoint c = ExfilPlaceCenter(place, self.view.bounds.size, CGSizeMake(d, d));
        frame = CGRectMake(c.x - d / 2, c.y - d / 2, d, d);
    }
    if (CGRectEqualToRect(_exfilBackToCombat.frame, frame)) return;
    _exfilBackToCombat.frame = frame;
    _exfilBackToCombat.layer.cornerRadius = frame.size.width / 2;
    UIButton* button = [((UIVisualEffectView*)_exfilBackToCombat).contentView viewWithTag:1];
    button.titleLabel.font = [Utils exfilFontOfSize:19 * frame.size.width / 56];
}

- (void) exfilBackToCombatTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [self setExfilInventory:NO];
    [self updateExfilCombatAvailability];
}

// Only on the big inner screen, in landscape
- (BOOL) exfilCombatAvailable {
    CGSize size = self.view.bounds.size;
    return (size.width >= 700 || _exfilOnExternal) && size.width > size.height;
}

- (void) updateExfilCombatAvailability {
    BOOL available = [self exfilCombatAvailable];
    _exfilCombatButton.hidden = !available;
    [self updateExfilScreensButton];
    [self exfilUpdateLayoutButton];
    _exfilLookButton.hidden = (_exfilCombat == nil || _exfilInventory);
    if (_exfilLookButton.hidden && !_exfilPanelIsVolume) [self exfilCloseLookPanel];
    if (!available && _exfilCombat != nil) {
        [self setExfilCombat:NO];
    }
}

#pragma mark Combat look sensitivity

// A small panel above the dock: how fast the combat look pad turns the view.
// Only the on-screen combat controls use it; the mouse speed in Settings and
// the game's own sensitivity stay as they are. It applies right away.
- (void) exfilLookTapped {
    if (_exfilLookPanel != nil) { [self exfilCloseLookPanel]; return; }
    _exfilPanelIsVolume = NO;
    [self exfilOpenSliderPanel:@"LOOK SENSITIVITY" label:@"Combat look sensitivity" min:0.3 max:3.0
                          note:@"ON-SCREEN COMBAT LOOK ONLY · MOUSE AND GAME UNCHANGED"];
}

// How loud the PC's sound is on this phone, past 100% too, so a quiet game can be
// heard over the phone's own music. The PC and the music stay as they are.
- (void) exfilVolumeTapped {
    if (_exfilLookPanel != nil) [self exfilCloseLookPanel];
    _exfilPanelIsVolume = YES;
    [self exfilOpenSliderPanel:@"STREAM VOLUME" label:@"Stream volume" min:0 max:5
                          note:@"PC SOUND ON THIS DEVICE ONLY · PC AND MUSIC UNCHANGED"];
}

- (void) exfilOpenSliderPanel:(NSString*)name label:(NSString*)label min:(float)min max:(float)max note:(NSString*)noteText {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [_exfilFadeTimer invalidate];

    _exfilLookDismiss = [UIButton buttonWithType:UIButtonTypeCustom];
    _exfilLookDismiss.frame = self.view.bounds;
    _exfilLookDismiss.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _exfilLookDismiss.accessibilityLabel = [@"Close " stringByAppendingString:label.lowercaseString];
    [_exfilLookDismiss addTarget:self action:@selector(exfilCloseLookPanel) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_exfilLookDismiss];

    UIVisualEffectView* panel = ExfilPanelView();
    CGFloat w = MIN(340, self.view.bounds.size.width - 32), h = 118;
    CGRect dock = [_exfilDock convertRect:_exfilDock.bounds toView:self.view];
    CGFloat y = CGRectGetMinY(dock) - h - 10;
    if (y < self.view.safeAreaInsets.top + 8) y = CGRectGetMaxY(dock) + 10;
    panel.frame = CGRectMake(round(CGRectGetMidX(dock) - w / 2), y, w, h);
    UIView* c = panel.contentView;

    UILabel* title = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, w - 110, 22)];
    title.attributedText = [[NSAttributedString alloc] initWithString:name attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:16], NSKernAttributeName: @1.5, NSForegroundColorAttributeName: [Utils exfilBone] }];
    [c addSubview:title];
    _exfilLookValue = [[UILabel alloc] initWithFrame:CGRectMake(w - 96, 12, 80, 22)];
    _exfilLookValue.textAlignment = NSTextAlignmentRight;
    _exfilLookValue.font = [Utils exfilFontOfSize:18];
    _exfilLookValue.textColor = [Utils exfilKhaki];
    [c addSubview:_exfilLookValue];

    UIButton* minus = [self exfilLookStepButton:@"minus" label:@"Lower" action:@selector(exfilLookMinus)];
    UIButton* plus = [self exfilLookStepButton:@"plus" label:@"Higher" action:@selector(exfilLookPlus)];
    minus.frame = CGRectMake(10, 42, 40, 40);
    plus.frame = CGRectMake(w - 50, 42, 40, 40);
    [c addSubview:minus];
    [c addSubview:plus];
    _exfilLookSlider = [[UISlider alloc] initWithFrame:CGRectMake(56, 47, w - 112, 30)];
    _exfilLookSlider.minimumValue = min;
    _exfilLookSlider.maximumValue = max;
    _exfilLookSlider.value = [self exfilPanelValue];
    _exfilLookSlider.minimumTrackTintColor = [Utils exfilKhaki];
    _exfilLookSlider.maximumTrackTintColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.25];
    _exfilLookSlider.thumbTintColor = [Utils exfilBone];
    _exfilLookSlider.accessibilityLabel = label;
    [_exfilLookSlider addTarget:self action:@selector(exfilLookSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:_exfilLookSlider];

    UILabel* note = [[UILabel alloc] initWithFrame:CGRectMake(16, 88, w - 32, 18)];
    note.attributedText = [[NSAttributedString alloc] initWithString:noteText attributes:@{
        NSFontAttributeName: [Utils exfilBodyFontOfSize:11], NSKernAttributeName: @0.8,
        NSForegroundColorAttributeName: [[Utils exfilKhaki] colorWithAlphaComponent:0.7] }];
    note.adjustsFontSizeToFitWidth = YES;
    note.minimumScaleFactor = 0.7;
    [c addSubview:note];

    [self.view addSubview:panel];
    _exfilLookPanel = panel;
    [self exfilUpdateLookValue];
    panel.alpha = 0;
    panel.transform = CGAffineTransformMakeScale(0.96, 0.96);
    [UIView animateWithDuration:0.18 animations:^{ panel.alpha = 1; panel.transform = CGAffineTransformIdentity; }];
}

- (UIButton*) exfilLookStepButton:(NSString*)symbol label:(NSString*)label action:(SEL)action {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b setImage:[[UIImage systemImageNamed:symbol withConfiguration:ExfilSymbolConfig(15)] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
    b.tintColor = [Utils exfilBone];
    b.layer.cornerRadius = [Utils exfilCorner];
    b.layer.borderWidth = 0.75;
    b.layer.borderColor = [Utils exfilHairline].CGColor;
    b.accessibilityLabel = label;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (double) exfilPanelValue { return _exfilPanelIsVolume ? [Utils exfilStreamVolume] : [Utils exfilLookSensitivity]; }

- (NSString*) exfilVolumeText { return [NSString stringWithFormat:@"%.0f%%", [Utils exfilStreamVolume] * 100]; }

- (void) exfilSetStreamVolume:(double)value {
    double snapped = MIN(MAX(round(value * 10) / 10.0, 0), 5);
    if (snapped != [Utils exfilStreamVolume]) [Utils exfilSelectionTick];
    [Utils setExfilStreamVolume:snapped];
    [self exfilUpdateLookValue];
}

- (void) exfilSetPanelValue:(double)value {
    if (_exfilPanelIsVolume) [self exfilSetStreamVolume:value]; else [self exfilSetLookSensitivity:value];
}

- (void) exfilSetLookSensitivity:(double)value {
    double snapped = MIN(MAX(round(value * 10) / 10.0, 0.3), 3.0);
    if (snapped != [Utils exfilLookSensitivity]) [Utils exfilSelectionTick];
    [Utils setExfilLookSensitivity:snapped];
    [self exfilUpdateLookValue];
}

- (void) exfilUpdateLookValue {
    double v = [self exfilPanelValue];
    _exfilLookValue.text = _exfilPanelIsVolume ? [self exfilVolumeText] : [NSString stringWithFormat:@"%.1f×", v];
    if (!_exfilLookSlider.isTracking) _exfilLookSlider.value = v;
    _exfilLookSlider.accessibilityValue = _exfilLookValue.text;
}

- (void) exfilLookSliderChanged:(UISlider*)slider { [self exfilSetPanelValue:slider.value]; }
- (void) exfilLookMinus { [self exfilSetPanelValue:[self exfilPanelValue] - 0.1]; }
- (void) exfilLookPlus { [self exfilSetPanelValue:[self exfilPanelValue] + 0.1]; }

- (void) exfilCloseLookPanel {
    if (_exfilLookPanel == nil) return;
    UIView* panel = _exfilLookPanel;
    _exfilLookPanel = nil;
    _exfilLookSlider = nil;
    _exfilLookValue = nil;
    [_exfilLookDismiss removeFromSuperview];
    _exfilLookDismiss = nil;
    [UIView animateWithDuration:0.15 animations:^{ panel.alpha = 0; } completion:^(BOOL f) { [panel removeFromSuperview]; }];
    if (self.isViewLoaded) [self showExfilToast:_exfilPanelIsVolume ? [@"STREAM VOLUME " stringByAppendingString:[self exfilVolumeText]]
        : [NSString stringWithFormat:@"LOOK %.1f×", [Utils exfilLookSensitivity]]];
    if (_exfilPanelIsVolume) [self refreshExfilOutputMenu];
    _exfilPanelIsVolume = NO;
    [self wakeExfilControls];
}

- (void) exfilEditLayoutTapped {
    if (_exfilCombat == nil || _exfilInventory) { [self exfilEditStash]; return; }
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [_exfilFadeTimer invalidate];
    [UIView animateWithDuration:0.2 animations:^{
        self->_exfilDock.alpha = 0;
        self->_exfilHud.alpha = 0;
    } completion:^(BOOL f) { self->_exfilDock.hidden = YES; }];
    [self.view bringSubviewToFront:_exfilCombat];
    [_exfilCombat setEditingLayout:YES];
}

- (void) exfilLayoutEditingEnded {
    _exfilDock.hidden = _exfilHidden;
    [self exfilBringControlsToFront];
    [UIView animateWithDuration:0.2 animations:^{ self->_exfilHud.alpha = [Utils exfilHudOpacity]; }];
    [self wakeExfilControls];
    [self showExfilToast:@"LAYOUT SAVED"];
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
        _exfilCombat.onBind = ^(NSInteger role, NSString* name, CGRect frame) {
            [weakSelf showExfilBindPickerForRole:role name:name frame:frame];
        };
        _exfilCombat.onToast = ^(NSString* text) { [weakSelf showExfilToast:text]; };
        _exfilCombat.onEditDone = ^{ [weakSelf exfilLayoutEditingEnded]; };
        __weak ExfilCombatOverlay* weakOverlay = _exfilCombat;
        _exfilCombat.onAddButton = ^{
            if (weakSelf) ExfilPresentAddButton(weakSelf, weakOverlay, ^(NSString* text) { [weakSelf showExfilToast:text]; });
        };
        _exfilCombat.alpha = 0;
        [self.view addSubview:_exfilCombat];
        [self exfilBringControlsToFront];
        [UIView animateWithDuration:0.25 animations:^{ self->_exfilCombat.alpha = 1; }];
        _exfilScrollStrip.hidden = YES;
        _exitSwipeRecognizer.enabled = NO; // the joystick sits near the left edge
        _exfilCombatButton.backgroundColor = [Utils exfilKhaki];
        _exfilCombatButton.tintColor = [Utils exfilInk];
        [self showExfilToast:@"COMBAT CONTROLS ON"];
        [self updateExfilCombatAvailability];
        [self exfilSyncStash];
        [self exfilUpdateZoom];
    }
    else if (!on && _exfilCombat != nil) {
        [_exfilStash endEditing];
        [_exfilCombat setEditingLayout:NO];
        _exfilDock.hidden = _exfilHidden;
        _exfilHud.alpha = [Utils exfilHudOpacity];
        [self setExfilInventory:NO sendTab:NO];
        [_exfilCombat releaseAll];
        ExfilCombatOverlay* overlay = _exfilCombat;
        _exfilCombat = nil;
        [UIView animateWithDuration:0.2 animations:^{ overlay.alpha = 0; } completion:^(BOOL finished) { [overlay removeFromSuperview]; }];
        _exfilScrollStrip.hidden = _exfilHidden && ![self exfilStripKeptWhenHidden];
        _exitSwipeRecognizer.enabled = YES;
        _exfilCombatButton.backgroundColor = [UIColor clearColor];
        _exfilCombatButton.tintColor = [Utils exfilBone];
        [self showExfilToast:@"COMBAT CONTROLS OFF"];
        [self updateExfilCombatAvailability];
        [self exfilSyncStash];
        [self exfilUpdateZoom];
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

// Tap the Windows key: opens Start on the PC
- (void) exfilWindowsTapped {
    [self wakeExfilControls];
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    LiSendKeyboardEvent(0x5B, KEY_ACTION_DOWN, MODIFIER_META);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(40 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        LiSendKeyboardEvent(0x5B, KEY_ACTION_UP, 0);
    });
    [self showExfilToast:@"WINDOWS KEY"];
}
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
    // Upright, the scroll strip lives in the tray, so it stays put
    BOOL keepStrip = [self exfilStripKeptWhenHidden];
    if (keepStrip) self->_exfilScrollStrip.alpha = [Utils exfilStripOpacity];
    [self exfilSyncStash];
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0 options:0 animations:^{
        self->_exfilDock.alpha = 0;
        self->_exfilDock.transform = CGAffineTransformConcat([self exfilDockRestTransform], CGAffineTransformMakeTranslation(0, 40));
        if (!keepStrip) {
            self->_exfilScrollStrip.alpha = 0;
            self->_exfilScrollStrip.transform = CGAffineTransformMakeTranslation(self->_exfilStripLeading.active ? -40 : 40, 0);
        }
        self->_exfilGrabber.alpha = 0.6;
    } completion:^(BOOL finished) {
        if (self->_exfilHidden) {
            self->_exfilDock.hidden = YES;
            if (![self exfilStripKeptWhenHidden]) self->_exfilScrollStrip.hidden = YES;
            [self.view setNeedsLayout]; // the tray takes back the control bar's row
        }
    }];
}

/// Upright with the tray showing, hiding the controls leaves the scroll strip
- (BOOL) exfilStripKeptWhenHidden {
    return _exfilCombat == nil && [self exfilTrayShownForSize:self.view.bounds.size];
}

- (void) exfilShowTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    _exfilHidden = NO;
    _exfilDock.hidden = NO;
    _exfilScrollStrip.hidden = (_exfilCombat != nil);
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0 options:0 animations:^{
        self->_exfilDock.alpha = [Utils exfilDockOpacity];
        self->_exfilDock.transform = [self exfilDockRestTransform];
        self->_exfilScrollStrip.alpha = [Utils exfilStripOpacity];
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
#if !TARGET_OS_TV
        [self exfilSetUpPictureInPicture];
        [self->_linkView setStep:5 text:@"Waiting for the first frame"];
        // If the first frame never reports in, don't leave the screen covered
        ExfilLinkView* link = self->_linkView;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!link.hidden && link.alpha > 0) [link finish];
        });
#endif
        
        [self->_streamView showOnScreenControls];
        
        [self->_controllerSupport connectionEstablished];
        
#if !TARGET_OS_TV
        [self startExfilHudTimer];
        // A new session starts on Apollo's default monitor again
        self->_exfilShownScreen = 0;
        self->_exfilShownScreenID = nil;
        [self exfilCloseScreenPicker];
        self->_exfilWeakShownAt = [NSDate date];   // give a new stream a moment to settle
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
#pragma mark - Exfil: external display

/// Where the stream draws: a plugged-in monitor when there is one, else this screen.
/// With a monitor, the phone keeps its touch surface and controls for playing.
- (UIView*) exfilRenderView {
    UIView* host = [ExfilExternalDisplay renderHost];
    [_exfilExternalView removeFromSuperview];
    _exfilExternalView = nil;
    _exfilOnExternal = host != nil;
    if (host != nil) {
        _exfilExternalView = [[UIView alloc] initWithFrame:host.bounds];
        _exfilExternalView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _exfilExternalView.backgroundColor = UIColor.blackColor;
        [host addSubview:_exfilExternalView];
        // The external screen can run at its own refresh rate
        self.streamConfig.frameRate = MIN(self.streamConfig.frameRate, [ExfilExternalDisplay maxFramesPerSecond]);
    }
    if (_exfilOnExternal && _exfilExternalPad == nil) {
        __weak typeof(self) weakSelf = self;
        _exfilExternalPad = [[ExfilExternalPad alloc] initWithHost:self toast:^(NSString* text) { [weakSelf showExfilToast:text]; }];
        _exfilExternalPad.onMode = ^(NSInteger mode) { [weakSelf exfilApplyExternalPadMode]; };
        _exfilExternalPad.onTypeText = ^{ [weakSelf exfilKeyboardTapped]; };
    }
    if (!_exfilOnExternal && _exfilExternalPad != nil) {
        [_exfilExternalPad releaseAll];
        [_exfilExternalPad removeFromSuperview];
        _exfilExternalPad = nil;
    }
    if (_exfilExternalPad != nil) {
        _exfilExternalPad.frame = self.view.bounds;
        _exfilExternalPad.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        UIView* picture = _scrollView ?: _streamView;
        if (picture.superview == self.view) [self.view insertSubview:_exfilExternalPad aboveSubview:picture];
        else [self.view insertSubview:_exfilExternalPad atIndex:0];
        dispatch_async(dispatch_get_main_queue(), ^{ [self exfilApplyExternalPadMode]; });
    }
    return _exfilOnExternal ? _exfilExternalView : _streamView;
}

/// Controller mode turns the combat controls on (they need the phone on its side);
/// the other modes put them away. Also keeps the pad clear of the dock and monitor.
- (void) exfilApplyExternalPadMode {
    if (_exfilExternalPad == nil) return;
    CGSize size = self.view.bounds.size;
    BOOL sideways = size.width > size.height;
    BOOL controller = _exfilExternalPad.mode == 2;
    _exfilExternalPad.needsSideways = controller && !sideways;
    if (controller && sideways && _exfilCombat == nil) [self setExfilCombat:YES];
    if (!controller && _exfilCombat != nil) [self setExfilCombat:NO];
    [self layoutExfilExternalPad];
}

/// Keep the pad clear of the monitor readout, the scroll strip and the control bar
- (void) layoutExfilExternalPad {
    if (_exfilExternalPad == nil) return;
    CGSize size = self.view.bounds.size;
    CGFloat dockTop = _exfilDock.hidden || _exfilDock.alpha < 0.1 ? size.height : CGRectGetMinY(_exfilDock.frame);
    CGFloat bottom = MAX(0, size.height - dockTop + 8 - MAX(self.view.safeAreaInsets.bottom, 8));
    CGFloat top = _exfilHud.hidden ? 0 : MAX(0, CGRectGetMaxY(_exfilHud.frame) - MAX(self.view.safeAreaInsets.top, 8));
    CGFloat right = (_exfilScrollStrip.hidden || _exfilCombat != nil) ? 0 : 50;
    UIEdgeInsets insets = UIEdgeInsetsMake(top, 0, bottom, right);
    if (!UIEdgeInsetsEqualToEdgeInsets(insets, _exfilExternalPad.contentInsets)) {
        _exfilExternalPad.contentInsets = insets;
        [_exfilExternalPad setNeedsLayout];
    }
}

#pragma mark - Exfil: follow the screen size

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self scheduleResizeCheck];
        [self exfilApplyExternalPadMode];
    }];
}

- (void)scheduleResizeCheck {
    // Wait for the fold or rotation to settle before reconnecting
    _exfilTrayOnlyChange = NO;
    [_resizeTimer invalidate];
    _resizeTimer = [NSTimer scheduledTimerWithTimeInterval:0.8
                                                    target:self
                                                  selector:@selector(resizeTimerFired:)
                                                  userInfo:nil
                                                   repeats:NO];
}

- (void)resizeTimerFired:(NSTimer*)timer {
    _resizeTimer = nil;
    BOOL trayOnly = _exfilTrayOnlyChange;
    _exfilTrayOnlyChange = NO;
    UIWindow* window = self.view.window;
    if (window == nil) {
        return;
    }
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        // Folded shut, locked or away: iOS may refuse the new stream its sound and video, and
        // the screen may change again on the way back. Restart once the app is in front
        [self scheduleResizeCheck];
        _exfilTrayOnlyChange = trayOnly;
        return;
    }
    if (_restarting) {
        // Still reconnecting from the last change: look again once that's done
        [self scheduleResizeCheck];
        _exfilTrayOnlyChange = trayOnly;
        return;
    }
    if (_exfilPictureSince == 0 && _exfilStartedAt > 0 && CACurrentMediaTime() - _exfilStartedAt < 12) {
        // A start is under way. Ending it halfway leaves the PC cleaning up one session while
        // it's asked for the next, and that handshake fails: let it finish first
        [self scheduleResizeCheck];
        _exfilTrayOnlyChange = trayOnly;
        return;
    }

    // Match the screen (minus the portrait tray), or keep the chosen
    // resolution and only rebuild the picture for its new space
    CGSize area = [Utils exfilStreamAreaForWindowSize:window.bounds.size safeBottom:window.safeAreaInsets.bottom];
    BOOL external = [ExfilExternalDisplay renderHost] != nil;
    if (external != _exfilOnExternal) {
        _exfilRestartText = external ? @"Moving to your display..." : @"Back to this screen...";
        CGSize size = external ? [ExfilExternalDisplay streamSize]
            : [Utils exfilMirrorPCScreen] ? [Utils exfilMirrorStreamSize]
            : [Utils matchScreenEnabled] ? [Utils streamSizeForBounds:area scale:window.screen.scale portrait:window.bounds.size.height > window.bounds.size.width]
            : CGSizeMake(self.streamConfig.width, self.streamConfig.height);
        [self restartStreamWithSize:size];
        return;
    }
    if (external) return;   // the phone turning or folding doesn't change the monitor
    CGSize want = [self exfilWantedStreamSize];
    if (trayOnly && ![self exfilTrayCoversPicture]) {
        // Only the buttons/trackpad changed size and the picture still fits
        // above them: keep the stream going and just move the picture
        [self exfilRefitPicture];
        return;
    }
    if ([self exfilPictureSuits:want area:area scale:window.screen.scale]) {
        // The PC's picture still works here: just fit it to its new space, no reconnect
        [self exfilRefitPicture];
        return;
    }
    [self restartStreamWithSize:want];
}

/// Whether the PC's current picture can stay for a screen that would ask for `want`: it's the
/// same shape, with at least as many pixels as the screen can show of it. Most turns only
/// change the pixel count, and keeping the stream beats several seconds of reconnecting.
- (BOOL) exfilPictureSuits:(CGSize)want area:(CGSize)area scale:(CGFloat)scale {
    CGFloat w = self.streamConfig.width, h = self.streamConfig.height;
    if (w <= 0 || h <= 0 || want.width <= 0 || want.height <= 0) return NO;
    if ((int)want.width == (int)w && (int)want.height == (int)h) return YES;
    CGFloat shape = w / h;
    if (fabs(shape - want.width / want.height) > 0.01 * shape) return NO;
    CGFloat shown = MIN(area.width, area.height * shape) * scale;   // pixels across, on this screen
    return w >= MIN(want.width, shown) * 0.95;
}

/// After the tray's bar moved: does the tray now cover part of the PC's current
/// picture (at full width)? If not, the stream never needs to restart.
- (BOOL) exfilTrayCoversPicture {
    CGSize want = [self exfilWantedStreamSize];
    if ((int)want.width == self.streamConfig.width && (int)want.height == self.streamConfig.height) return NO;
    UIWindow* window = self.view.window;
    if (window == nil || _exfilOnExternal || self.streamConfig.width <= 0 || self.streamConfig.height <= 0) return NO;
    CGSize area = [Utils exfilStreamAreaForWindowSize:window.bounds.size safeBottom:window.safeAreaInsets.bottom];
    // The current picture across the full width: does it still fit above the tray?
    CGFloat h = area.width * self.streamConfig.height / self.streamConfig.width;
    return h > area.height + 1;
}

/// The size the PC's picture should be for the screen as it is now
- (CGSize) exfilWantedStreamSize {
    UIWindow* window = self.view.window;
    if (window == nil || _exfilOnExternal) return CGSizeMake(self.streamConfig.width, self.streamConfig.height);
    CGSize area = [Utils exfilStreamAreaForWindowSize:window.bounds.size safeBottom:window.safeAreaInsets.bottom];
    return [Utils exfilMirrorPCScreen] ? [Utils exfilMirrorStreamSize]
        : [Utils matchScreenEnabled]
        ? [Utils streamSizeForBounds:area scale:window.screen.scale portrait:window.bounds.size.height > window.bounds.size.width]
        : CGSizeMake(self.streamConfig.width, self.streamConfig.height);
}

/// Fits the picture to the stream's part of the screen without restarting it:
/// the view takes the new space and the video keeps its shape inside it.
- (void) exfilRefitPicture {
    if (_streamView == nil || _restarting || _exfilOnExternal) return;
    CGRect rect = [self exfilStreamRect];
    if (rect.size.width <= 0 || rect.size.height <= 0) return;
    CGRect have = _scrollView != nil ? _scrollView.frame : _streamView.frame;
    if (CGRectEqualToRect(have, rect)) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (_scrollView != nil) {
        if (_scrollView.zoomScale != 1.0f) [_scrollView setZoomScale:1.0f animated:NO];
        _scrollView.frame = rect;
        _streamView.frame = (CGRect){CGPointZero, rect.size};
        _scrollView.contentSize = rect.size;
    } else {
        _streamView.frame = rect;
    }
    // The video layer keeps the stream's shape, centred (as the renderer sets it up)
    CGSize bounds = _streamView.bounds.size;
    CGFloat aspect = self.streamConfig.height > 0 ? (CGFloat)self.streamConfig.width / self.streamConfig.height : 16.0 / 9.0;
    CGSize video = bounds.width > bounds.height * aspect
        ? CGSizeMake(bounds.height * aspect, bounds.height)
        : CGSizeMake(bounds.width, bounds.width / aspect);
    for (CALayer* layer in _streamView.layer.sublayers) {
        if (![layer isKindOfClass:[AVSampleBufferDisplayLayer class]]) continue;
        layer.position = CGPointMake(bounds.width / 2, bounds.height / 2);
        layer.bounds = (CGRect){CGPointZero, video};
    }
    [CATransaction commit];
    _linkView.contentRect = rect;
}

/// While dragging the tray's bar: catch it at the height that fits the picture
- (CGFloat) exfilSnapTrayHeight:(CGFloat)h {
    CGFloat fit = [Utils exfilPortraitTrayFitForWindowSize:self.view.bounds.size safeBottom:[self exfilSafeBottom]];
    BOOL snap = fit > 0 && fabs(h - fit) < 14;
    if (snap && !_exfilTraySnapped) [Utils exfilSelectionTick];
    _exfilTraySnapped = snap;
    return snap ? fit : h;
}

- (void)restartStreamWithSize:(CGSize)size {
    Log(LOG_I, @"Screen changed: restarting stream at %dx%d (was %dx%d)",
        (int)size.width, (int)size.height, self.streamConfig.width, self.streamConfig.height);
    _restarting = YES;
    _exfilPictureSince = 0;
    _exfilSoundWarned = NO;
    _exfilSoundRecovered = NO;
    if (_exfilSoundBanner != nil) [self hideExfilSoundBanner];
    [self exfilCloseScreenPicker];
    [_exfilStash releaseAll];   // a locked key isn't held in the new session

    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;

    [_streamMan stopStream];
    _streamMan = nil;
    [_streamView removeFromSuperview];
    _streamView = nil;

    self.streamConfig.width = (int)size.width;
    self.streamConfig.height = (int)size.height;

    CGRect bounds = self.view.bounds;
#if !TARGET_OS_TV
    NSString* restartTitle = _exfilRestartText != nil
        ? [_exfilRestartText stringByReplacingOccurrencesOfString:@"..." withString:@""] : @"Fitting your screen";
    [_linkView resetWithTitle:restartTitle detail:[self exfilLinkDetail]];
    _linkView.contentRect = [self exfilStreamRect];
    [self.view bringSubviewToFront:_linkView];
    _exfilHud.hidden = YES;   // back with the picture
    [self exfilBringControlsToFront];
#endif
    [_stageLabel setText:_exfilRestartText ?: [NSString stringWithFormat:@"Resizing to %d×%d...", (int)size.width, (int)size.height]];
    _exfilRestartText = nil;
    [_stageLabel sizeToFit];
    _stageLabel.center = CGPointMake(bounds.size.width / 2, bounds.size.height / 2);
    _stageLabel.hidden = NO;
    _spinner.center = CGPointMake(bounds.size.width / 2, bounds.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    _spinner.hidden = NO;
    [_spinner startAnimating];
    [self.view bringSubviewToFront:_stageLabel];
    [self.view bringSubviewToFront:_spinner];

    // Give the PC a moment to end the old session before resuming at the new size. Picking the
    // same stream back up has no screen to rebuild, so it can start sooner
    double wait = _exfilResumeOnRestart ? 0.5 : 1.5 + _exfilRestartRetries;   // longer each time it fails
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self startStreamAfterResize];
    });
}

- (void)startStreamAfterResize {
    if (self.navigationController == nil) {
        // The person left the stream while we were waiting
        _restarting = NO;
        return;
    }

    // Turned or folded again while waiting: start at that size right away, not once more after
    if (_resizeTimer != nil && !_exfilTrayOnlyChange && !_exfilResumeOnRestart && [ExfilExternalDisplay renderHost] == nil) {
        CGSize want = [self exfilWantedStreamSize];
        self.streamConfig.width = (int)want.width;
        self.streamConfig.height = (int)want.height;
    }

    CGRect streamRect = [self exfilStreamRect];
    _streamView = [[StreamView alloc] initWithFrame:_scrollView != nil ? (CGRect){CGPointZero, streamRect.size} : streamRect];
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];

    if (_scrollView != nil) {
        ExfilPointerFollowEnd();
        [_scrollView setZoomScale:1.0f animated:NO];
        _scrollView.frame = streamRect;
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
    _exfilAwaitingPicture = YES;
    _exfilStartedAt = CACurrentMediaTime();

    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:[self exfilRenderView]
                                   connectionCallbacks:self];
    // Rebuild the PC's screen at the new size; a sound change just resumes
    _streamMan.freshSession = !_exfilResumeOnRestart;
    _streamMan.exfilResumeOnly = _exfilResumeOnRestart;
    _exfilLastStartResumed = _exfilResumeOnRestart;
    ExfilLinkNewStream(&_exfilLink);
    _exfilResumeOnRestart = NO;
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
}
#endif

/// The stream's part of a report
- (NSString*) exfilReportDetails {
    NSMutableArray<NSString*>* lines = [NSMutableArray array];
    StreamConfiguration* c = self.streamConfig;
    [lines addObject:[NSString stringWithFormat:@"Stream: %d×%d at %d FPS, %d kbps", c.width, c.height, c.frameRate, c.bitRate]];
    NSString* codec = [_streamMan exfilConnectionStats][@"codec"];
    if (codec.length > 0) [lines addObject:[@"Codec: " stringByAppendingString:codec]];
    [lines addObject:[@"Sound: " stringByAppendingString:ExfilAudioSessionState()]];
#if !TARGET_OS_TV
    [lines addObject:[NSString stringWithFormat:@"Restart: %@, %ld tries, %ld drops", _exfilAwaitingPicture ? @"under way" : @"no",
                      (long)_exfilRestartRetries, (long)_exfilDropReconnects]];
#endif
    return [lines componentsJoinedByString:@"\n"];
}

- (void)connectionTerminated:(int)errorCode {
    Log(LOG_I, @"Connection terminated: %d", errorCode);

    if (_restarting) {
        // The old session ending because we're resizing: not an error
        return;
    }
#if !TARGET_OS_TV
    if (errorCode != ML_ERROR_GRACEFUL_TERMINATION) {
        if ([self exfilRetryFailedStart]) return;
    }
    // A stream that was playing and dropped (a cellular dead spot, a tower handoff, Wi-Fi to
    // cellular): reconnect to the same game quietly, up to 3 times in 2 minutes, before giving up
    if (errorCode != ML_ERROR_GRACEFUL_TERMINATION && errorCode != ML_ERROR_PROTECTED_CONTENT) {
        __block BOOL reconnect = NO;
        void (^check)(void) = ^{
            if (self->_exfilAwaitingPicture || self->_restarting || self.navigationController == nil ||
                UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
            reconnect = [self exfilTakeDropReconnect];
        };
        if (NSThread.isMainThread) check(); else dispatch_sync(dispatch_get_main_queue(), check);
        if (reconnect) {
            Log(LOG_W, @"Stream dropped (%d) while playing; reconnect %ld", errorCode, (long)_exfilDropReconnects);
            dispatch_async(dispatch_get_main_queue(), ^{ [self exfilReconnectAfterDrop]; });
            return;
        }
    }
#endif

    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* title;
        NSString* message;
        
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            title = @"Connection Error";
            message = @"Your device's network connection is blocking Exfil. Streaming may not work while connected to this network.";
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
        [Utils addReportOptionToDialog:conTermAlert details:[self exfilReportDetails] done:^{ [self returnToMainFrame]; }];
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
#if !TARGET_OS_TV
        NSString* name = [NSString stringWithUTF8String:stageName];
        if ([name hasSuffix:@"establishment"]) [self->_linkView setStep:4 text:@"Opening the video feed"];
        else if ([name hasSuffix:@"stream initialization"] && ![name hasPrefix:@"audio"]) [self->_linkView setStep:3 text:@"Securing the channels"];
        else if ([name hasPrefix:@"audio"] || [name hasPrefix:@"RTSP"]) [self->_linkView setStep:2 text:@"Handshake with your PC"];
        else [self->_linkView setStep:1 text:@"Locating your PC"];
#endif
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
#if !TARGET_OS_TV
    if ([self exfilRetryFailedStart]) return;
#endif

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
            message = [message stringByAppendingString:@"\n\nYour device's network connection is blocking Exfil. Streaming may not work while connected to this network."];
        }
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Failed"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addReportOptionToDialog:alert details:[self exfilReportDetails] done:^{ [self returnToMainFrame]; }];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
    
    [_streamMan stopStream];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);
#if !TARGET_OS_TV
    if ([message rangeOfString:@"Permission denied" options:NSCaseInsensitiveSearch].location == NSNotFound &&
        [self exfilRetryFailedStart]) return;
#endif
    // Apollo gives only the first device paired full control; others can only watch
    // until they're allowed more, and launching then fails with "Permission denied"
    if ([message rangeOfString:@"Permission denied" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        message = [NSString stringWithFormat:@"Your PC hasn't allowed this %@ to start games or control the PC yet. Your PC only gives full control to the first device paired with it.\n\n"
                   "To fix it on the PC: open Exfil PC and update it (it now allows your devices automatically), or open Apollo's settings page, go to Clients, find this %@, and turn on Launch Apps, Mouse Input, Keyboard Input, Touch Input and both Clipboard options.",
                   [UIDevice currentDevice].localizedModel, [UIDevice currentDevice].localizedModel];
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Error"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addReportOptionToDialog:alert details:[self exfilReportDetails] done:^{ [self returnToMainFrame]; }];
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
#if !TARGET_OS_TV
    if (status == CONN_STATUS_POOR) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (![self exfilLowersByItself]) [self exfilMaybeShowWeakBanner]; });
    }
#endif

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
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_exfilPictureSince == 0) self->_exfilPictureSince = CACurrentMediaTime();
        self->_exfilAwaitingPicture = NO;
        self->_exfilRestartRetries = 0;
    });
    [_spinner stopAnimating];
#if !TARGET_OS_TV
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_linkView finish];
        self->_exfilHud.hidden = [Utils exfilConnectionMonitor] == 0;
    });
#endif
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
