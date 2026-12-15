//
//  ExfilGamepad.m
//  Exfil
//

#import "ExfilGamepad.h"
#import "Utils.h"
#include "Limelight.h"

#pragma mark - Shared binding helpers

NSString* ExfilKeyName(int vk) {
    if (vk >= 0x41 && vk <= 0x5A) return [NSString stringWithFormat:@"%c", vk];
    if (vk >= 0x30 && vk <= 0x39) return [NSString stringWithFormat:@"%c", vk];
    if (vk >= 0x70 && vk <= 0x7B) return [NSString stringWithFormat:@"F%d", vk - 0x6F];
    switch (vk) {
        case 0x20: return @"SPACE"; case 0x09: return @"TAB"; case 0x1B: return @"ESC";
        case 0x0D: return @"ENTER"; case 0xC0: return @"`"; case 0x14: return @"CAPS";
        case 0xA0: return @"SHIFT"; case 0xA2: return @"CTRL"; case 0xA4: return @"ALT";
        default: return [NSString stringWithFormat:@"0x%02X", vk];
    }
}

/// "F", "SPACE", "F5", "TAB"... -> Windows virtual key, or 0
int ExfilParseKeyName(NSString* raw) {
    NSString* s = [[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] uppercaseString];
    if (s.length == 1) {
        unichar c = [s characterAtIndex:0];
        if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) return c;
        if (c == '`' || c == '~') return 0xC0;
        if (c == ' ') return 0x20;
    }
    if ([s hasPrefix:@"F"] && s.length <= 3) {
        int n = [[s substringFromIndex:1] intValue];
        if (n >= 1 && n <= 12) return 0x6F + n;
    }
    NSDictionary* names = @{ @"SPACE": @0x20, @"TAB": @0x09, @"ESC": @0x1B, @"ESCAPE": @0x1B,
                             @"ENTER": @0x0D, @"RETURN": @0x0D, @"CAPS": @0x14, @"CAPSLOCK": @0x14,
                             @"SHIFT": @0xA0, @"CTRL": @0xA2, @"CONTROL": @0xA2, @"ALT": @0xA4 };
    return [names[s] intValue];
}

NSString* ExfilBindingLabel(NSDictionary* b) {
    if (b == nil) return @"SET";
    NSString* type = b[@"type"];
    if ([type isEqualToString:@"none"]) return @"—";
    if ([type isEqualToString:@"wheelUp"]) return @"WHEEL ↑";
    if ([type isEqualToString:@"wheelDown"]) return @"WHEEL ↓";
    if ([type isEqualToString:@"mmb"]) return @"MMB";
    if ([type isEqualToString:@"lmb"]) return @"LEFT CLICK";
    if ([type isEqualToString:@"rmb"]) return @"RIGHT CLICK";
    if ([type isEqualToString:@"sprint"]) return @"SPRINT (SHIFT)";
    if ([type isEqualToString:@"inventory"]) return @"TAB · INVENTORY";
    if ([type isEqualToString:@"ctrlClick"]) return @"CTRL + CLICK";
    int mods = [b[@"mods"] intValue];
    NSMutableString* out = [NSMutableString string];
    if (mods & MODIFIER_ALT) [out appendString:@"ALT+"];
    if (mods & MODIFIER_CTRL) [out appendString:@"CTRL+"];
    if (mods & MODIFIER_SHIFT) [out appendString:@"SHIFT+"];
    [out appendString:ExfilKeyName([b[@"vk"] intValue])];
    return out;
}

#pragma mark - Buttons and default bindings

// Triggers act as buttons too; they get flags above Moonlight's
static const uint32_t kPadLT = 0x1000000;
static const uint32_t kPadRT = 0x2000000;

typedef struct {
    NSString* __unsafe_unretained id;
    NSString* __unsafe_unretained name;
    uint32_t flag;
} ExfilPadButton;

static const ExfilPadButton kPadButtons[] = {
    { @"RT", @"RT (right trigger)", 0 },
    { @"LT", @"LT (left trigger)", 0 },
    { @"A", @"A", A_FLAG }, { @"B", @"B", B_FLAG }, { @"X", @"X", X_FLAG }, { @"Y", @"Y", Y_FLAG },
    { @"LB", @"LB", LB_FLAG }, { @"RB", @"RB", RB_FLAG },
    { @"L3", @"L3 (click left stick)", LS_CLK_FLAG }, { @"R3", @"R3 (click right stick)", RS_CLK_FLAG },
    { @"UP", @"D-pad ↑", UP_FLAG }, { @"DOWN", @"D-pad ↓", DOWN_FLAG },
    { @"LEFT", @"D-pad ←", LEFT_FLAG }, { @"RIGHT", @"D-pad →", RIGHT_FLAG },
    { @"VIEW", @"View (tap)", BACK_FLAG }, { @"MENU", @"Menu", PLAY_FLAG },
};
static const int kPadButtonCount = sizeof(kPadButtons) / sizeof(kPadButtons[0]);

static uint32_t ExfilPadFlag(int i) {
    NSString* bid = kPadButtons[i].id;
    if ([bid isEqualToString:@"LT"]) return kPadLT;
    if ([bid isEqualToString:@"RT"]) return kPadRT;
    return kPadButtons[i].flag;
}

static NSDictionary* Key(int vk) { return @{ @"type": @"key", @"vk": @(vk), @"mods": @0 }; }
static NSDictionary* Type(NSString* t) { return @{ @"type": t }; }

/// What each button does out of the box, and what that is in Tarkov
static NSDictionary* ExfilPadDefault(NSString* bid, BOOL layer, NSString* _Nullable * _Nullable hint) {
    NSDictionary* table;
    if (!layer) {
        table = @{
            @"RT": @[Type(@"lmb"), @"Fire"], @"LT": @[Type(@"rmb"), @"Aim down sights"],
            @"A": @[Key(0x20), @"Jump"], @"B": @[Key(0x43), @"Crouch"],
            @"X": @[Key(0x52), @"Reload"], @"Y": @[Key(0x46), @"Interact"],
            @"LB": @[Key(0x51), @"Lean left"], @"RB": @[Key(0x45), @"Lean right"],
            @"L3": @[Type(@"sprint"), @"Sprint"], @"R3": @[Key(0x55), @"Quick melee"],
            @"UP": @[Key(0x42), @"Fire mode"], @"DOWN": @[Key(0x58), @"Prone"],
            @"LEFT": @[Key(0x47), @"Grenade"], @"RIGHT": @[Key(0x34), @"Quick slot 4"],
            @"VIEW": @[Type(@"inventory"), @"Inventory"], @"MENU": @[Key(0x1B), @"Menu"],
        };
    } else {
        table = @{
            @"X": @[Key(0x31), @"Slot 1"], @"Y": @[Key(0x32), @"Slot 2"],
            @"B": @[Key(0x33), @"Slot 3"], @"A": @[Key(0x35), @"Quick slot 5"],
            @"UP": @[Key(0x36), @"Quick slot 6"], @"DOWN": @[Key(0x37), @"Quick slot 7"],
            @"LEFT": @[Key(0x38), @"Quick slot 8"], @"RIGHT": @[Key(0x39), @"Quick slot 9"],
        };
    }
    NSArray* entry = table[bid];
    if (hint) *hint = entry[1];
    return entry ? entry[0] : Type(@"none");
}

static NSString* ExfilPadStoreKey(NSString* bid, BOOL layer) {
    return [NSString stringWithFormat:@"ExfilPad-%@%@", layer ? @"L2-" : @"", bid];
}

static NSDictionary* ExfilPadBinding(NSString* bid, BOOL layer) {
    NSDictionary* saved = [[NSUserDefaults standardUserDefaults] dictionaryForKey:ExfilPadStoreKey(bid, layer)];
    return saved ?: ExfilPadDefault(bid, layer, NULL);
}

static void ExfilPadSetBinding(NSString* bid, BOOL layer, NSDictionary* _Nullable binding) {
    if (binding) [[NSUserDefaults standardUserDefaults] setObject:binding forKey:ExfilPadStoreKey(bid, layer)];
    else [[NSUserDefaults standardUserDefaults] removeObjectForKey:ExfilPadStoreKey(bid, layer)];
}

#pragma mark - The mapper

static const short kVKW = 0x57, kVKA = 0x41, kVKS = 0x53, kVKD = 0x44;
static const short kVKShift = 0xA0, kVKCtrl = 0xA2, kVKAlt = 0xA4, kVKTab = 0x09, kVKEsc = 0x1B;

@implementation ExfilGamepad {
    dispatch_queue_t _q;
    dispatch_source_t _timer;
    CFTimeInterval _lastTick;

    uint32_t _buttons;          // physical buttons down now (triggers included)
    short _lx, _ly, _rx, _ry;

    NSMutableDictionary<NSNumber*, dispatch_block_t>* _releases;   // per held button: how to let go

    BOOL _viewHeld, _viewUsedAsLayer;
    BOOL _inventory, _sprint, _adsLatched;
    BOOL _w, _a, _s, _d;
    CFTimeInterval _neutralSince, _fullLookTime;
    double _accX, _accY;
    // Settings read by the 120 Hz tick, refreshed once a second instead of every tick
    CFTimeInterval _settingsAt;
    double _dz, _look;
    BOOL _invert;
}

#pragma mark Settings

+ (NSUserDefaults*) d { return [NSUserDefaults standardUserDefaults]; }
+ (BOOL) enabled { return [[self d] objectForKey:@"ExfilPadEnabled"] ? [[self d] boolForKey:@"ExfilPadEnabled"] : YES; }
+ (void) setEnabled:(BOOL)v { [[self d] setBool:v forKey:@"ExfilPadEnabled"]; }
+ (double) lookSensitivity { double v = [[self d] doubleForKey:@"ExfilPadLook"]; return v > 0 ? v : 1.0; }
+ (void) setLookSensitivity:(double)v { [[self d] setDouble:v forKey:@"ExfilPadLook"]; }
+ (BOOL) adsToggle { return [[self d] boolForKey:@"ExfilPadAdsToggle"]; }
+ (void) setAdsToggle:(BOOL)v { [[self d] setBool:v forKey:@"ExfilPadAdsToggle"]; }
+ (BOOL) invertLook { return [[self d] boolForKey:@"ExfilPadInvert"]; }
+ (void) setInvertLook:(BOOL)v { [[self d] setBool:v forKey:@"ExfilPadInvert"]; }
+ (NSInteger) deadzoneIndex { return [[self d] objectForKey:@"ExfilPadDeadzone"] ? [[self d] integerForKey:@"ExfilPadDeadzone"] : 1; }
+ (void) setDeadzoneIndex:(NSInteger)v { [[self d] setInteger:v forKey:@"ExfilPadDeadzone"]; }
+ (double) deadzone { static const double z[] = { 0.08, 0.14, 0.22 }; return z[MAX(0, MIN(2, [self deadzoneIndex]))]; }

+ (NSArray<NSDictionary<NSString*, NSString*>*>*) buttonMapForMode:(NSInteger)mode {
    NSMutableArray* out = [NSMutableArray array];
    void (^add)(NSString*, NSString*, NSString*) = ^(NSString* bid, NSString* action, NSString* key) {
        [out addObject:@{ @"id": bid, @"action": action ?: @"", @"key": key ?: @"" }];
    };
    NSDictionary* inventory = @{
        @"A": @[@"Take / drag", @"LEFT CLICK"], @"X": @[@"Item menu", @"RIGHT CLICK"],
        @"Y": @[@"Quick move", @"CTRL + CLICK"], @"B": @[@"Close inventory", @"TAB"],
        @"UP": @[@"Scroll up", @"WHEEL ↑"], @"DOWN": @[@"Scroll down", @"WHEEL ↓"],
    };
    BOOL layer = mode == 1;
    for (int i = 0; i < kPadButtonCount; i++) {
        NSString* bid = kPadButtons[i].id;
        if (mode == 2 && inventory[bid]) { add(bid, inventory[bid][0], inventory[bid][1]); continue; }
        if (layer && [bid isEqualToString:@"VIEW"]) { add(bid, @"Hold for these keys", @""); continue; }
        if (mode == 2 && [bid isEqualToString:@"VIEW"]) { add(bid, @"Close inventory", @"TAB"); continue; }
        NSString* hint = nil;
        NSDictionary* def = ExfilPadDefault(bid, layer, &hint);
        NSDictionary* current = ExfilPadBinding(bid, layer);
        if ([current[@"type"] isEqualToString:@"none"]) { add(bid, @"", @"—"); continue; }
        BOOL isDefault = [current isEqualToDictionary:def];
        if (!layer && [bid isEqualToString:@"LT"] && [ExfilGamepad adsToggle] && isDefault) hint = @"Aim down sights (tap to toggle)";
        add(bid, isDefault ? hint : @"Your key", ExfilBindingLabel(current));
    }
    if (mode == 2) {
        add(@"LS", @"", @"—");
        add(@"RS", @"Move cursor", @"MOUSE");
    } else {
        add(@"LS", @"Walk", @"W A S D");
        add(@"RS", @"Look", @"MOUSE");
    }
    return out;
}

+ (instancetype) shared {
    static ExfilGamepad* shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[ExfilGamepad alloc] init]; });
    return shared;
}

- (instancetype) init {
    if ((self = [super init])) {
        _q = dispatch_queue_create("exfil.gamepad", DISPATCH_QUEUE_SERIAL);
        _releases = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void) status:(NSString*)text {
    dispatch_async(dispatch_get_main_queue(), ^{ if (self.onStatus) self.onStatus(text); });
}

#pragma mark Input

- (void) updateButtons:(uint32_t)buttons leftTrigger:(uint8_t)lt rightTrigger:(uint8_t)rt
                 leftX:(short)lx leftY:(short)ly rightX:(short)rx rightY:(short)ry {
    dispatch_async(_q, ^{
        // Triggers: press past 40%, let go under 25%
        uint32_t b = buttons & 0xFFFFFF;
        BOOL ltDown = (self->_buttons & kPadLT) ? lt > 64 : lt > 102;
        BOOL rtDown = (self->_buttons & kPadRT) ? rt > 64 : rt > 102;
        if (ltDown) b |= kPadLT;
        if (rtDown) b |= kPadRT;

        uint32_t pressed = b & ~self->_buttons, released = self->_buttons & ~b;
        self->_buttons = b;
        self->_lx = lx; self->_ly = ly; self->_rx = rx; self->_ry = ry;

        // View: tap = its own binding, hold = second layer for the other buttons
        if (pressed & BACK_FLAG) { self->_viewHeld = YES; self->_viewUsedAsLayer = NO; }
        for (int i = 0; i < kPadButtonCount; i++) {
            uint32_t flag = ExfilPadFlag(i);
            if (flag == BACK_FLAG) continue;
            if (released & flag) [self releaseButton:flag];
            if (pressed & flag) [self pressButton:i];
        }
        if (released & BACK_FLAG) {
            self->_viewHeld = NO;
            if (!self->_viewUsedAsLayer) {
                [self tapBinding:ExfilPadBinding(@"VIEW", NO)];
            }
        }
        [self startTimerIfNeeded];
    });
}

- (void) pressButton:(int)i {
    NSString* bid = kPadButtons[i].id;
    uint32_t flag = ExfilPadFlag(i);
    NSDictionary* binding;

    if (_viewHeld) {
        _viewUsedAsLayer = YES;
        binding = ExfilPadBinding(bid, YES);
    } else if (_inventory && [bid isEqualToString:@"A"]) {
        binding = Type(@"lmb");
    } else if (_inventory && [bid isEqualToString:@"X"]) {
        binding = Type(@"rmb");
    } else if (_inventory && [bid isEqualToString:@"Y"]) {
        binding = Type(@"ctrlClick");
    } else if (_inventory && [bid isEqualToString:@"B"]) {
        binding = Type(@"inventory");
    } else if (_inventory && [bid isEqualToString:@"UP"]) {
        binding = Type(@"wheelUp");
    } else if (_inventory && [bid isEqualToString:@"DOWN"]) {
        binding = Type(@"wheelDown");
    } else {
        binding = ExfilPadBinding(bid, NO);
    }

    // Toggle ADS: a tap holds right click, the next tap lets go
    if (flag == kPadLT && [ExfilGamepad adsToggle] && !_inventory && [binding[@"type"] isEqualToString:@"rmb"]) {
        _adsLatched = !_adsLatched;
        LiSendMouseButtonEvent(_adsLatched ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
        return;
    }
    // One press, one action: buttons never repeat or chain input on their own
    dispatch_block_t release = [self pressBinding:binding];
    if (release) _releases[@(flag)] = release;
}

- (void) releaseButton:(uint32_t)flag {
    dispatch_block_t release = _releases[@(flag)];
    [_releases removeObjectForKey:@(flag)];
    if (release) release();
}

static void ExfilModsDown(int mods, BOOL down) {
    char action = down ? KEY_ACTION_DOWN : KEY_ACTION_UP;
    if (mods & MODIFIER_ALT) LiSendKeyboardEvent(kVKAlt, action, 0);
    if (mods & MODIFIER_CTRL) LiSendKeyboardEvent(kVKCtrl, action, 0);
    if (mods & MODIFIER_SHIFT) LiSendKeyboardEvent(kVKShift, action, 0);
}

/// Press a binding and return what lets it go (nil for one-shot actions)
- (nullable dispatch_block_t) pressBinding:(NSDictionary*)b {
    NSString* type = b[@"type"];
    if ([type isEqualToString:@"key"]) {
        short vk = [b[@"vk"] shortValue];
        int mods = [b[@"mods"] intValue];
        if (vk == kVKEsc && _inventory) { _inventory = NO; [self status:@"CONTROLLER · COMBAT"]; }
        ExfilModsDown(mods, YES);
        LiSendKeyboardEvent(vk, KEY_ACTION_DOWN, (char)mods);
        return ^{
            LiSendKeyboardEvent(vk, KEY_ACTION_UP, (char)mods);
            ExfilModsDown(mods, NO);
        };
    }
    if ([type isEqualToString:@"lmb"] || [type isEqualToString:@"rmb"] || [type isEqualToString:@"mmb"]) {
        int button = [type isEqualToString:@"lmb"] ? BUTTON_LEFT : [type isEqualToString:@"rmb"] ? BUTTON_RIGHT : BUTTON_MIDDLE;
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, button);
        return ^{ LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, button); };
    }
    if ([type isEqualToString:@"ctrlClick"]) {
        LiSendKeyboardEvent(kVKCtrl, KEY_ACTION_DOWN, 0);
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
        return ^{
            LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
            LiSendKeyboardEvent(kVKCtrl, KEY_ACTION_UP, 0);
        };
    }
    if ([type isEqualToString:@"wheelUp"]) { LiSendHighResScrollEvent(120); return nil; }
    if ([type isEqualToString:@"wheelDown"]) { LiSendHighResScrollEvent(-120); return nil; }
    if ([type isEqualToString:@"sprint"]) { [self setSprint:!_sprint]; return nil; }
    if ([type isEqualToString:@"inventory"]) {
        LiSendKeyboardEvent(kVKTab, KEY_ACTION_DOWN, 0);
        LiSendKeyboardEvent(kVKTab, KEY_ACTION_UP, 0);
        _inventory = !_inventory;
        if (_inventory) [self releaseMovement];
        [self status:_inventory ? @"CONTROLLER · INVENTORY" : @"CONTROLLER · COMBAT"];
        return nil;
    }
    return nil;
}

- (void) tapBinding:(NSDictionary*)b {
    dispatch_block_t release = [self pressBinding:b];
    if (release) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), _q, release);
    }
}

- (void) setSprint:(BOOL)on {
    if (on == _sprint) return;
    _sprint = on;
    LiSendKeyboardEvent(kVKShift, on ? KEY_ACTION_DOWN : KEY_ACTION_UP, 0);
}

- (void) setKey:(short)vk held:(BOOL)held flag:(BOOL*)flag {
    if (*flag == held) return;
    *flag = held;
    LiSendKeyboardEvent(vk, held ? KEY_ACTION_DOWN : KEY_ACTION_UP, 0);
}

- (void) releaseMovement {
    [self setKey:kVKW held:NO flag:&_w];
    [self setKey:kVKA held:NO flag:&_a];
    [self setKey:kVKS held:NO flag:&_s];
    [self setKey:kVKD held:NO flag:&_d];
    [self setSprint:NO];
    if (_adsLatched) {
        _adsLatched = NO;
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
    }
}

- (void) releaseAll {
    dispatch_async(_q, ^{
        for (NSNumber* flag in self->_releases.allKeys) [self releaseButton:flag.unsignedIntValue];
        [self releaseMovement];
        self->_buttons = 0;
        self->_lx = self->_ly = self->_rx = self->_ry = 0;
        self->_viewHeld = NO;
        self->_inventory = NO;
        if (self->_timer) {
            dispatch_source_cancel(self->_timer);
            self->_timer = nil;
        }
    });
}

#pragma mark Sticks (120 times a second)

- (void) startTimerIfNeeded {
    if (_timer) return;
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _q);
    dispatch_source_set_timer(_timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 120, NSEC_PER_MSEC);
    _lastTick = CACurrentMediaTime();
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{ [weakSelf tick]; });
    dispatch_resume(_timer);
}

/// Radial deadzone, then rescaled to 0...1
static double ExfilStick(short x, short y, double dz, double* ux, double* uy) {
    double fx = x / 32767.0, fy = y / 32767.0;
    double mag = sqrt(fx * fx + fy * fy);
    if (mag <= dz) { *ux = 0; *uy = 0; return 0; }
    *ux = fx / mag; *uy = fy / mag;
    return MIN(1.0, (mag - dz) / (1.0 - dz));
}

- (void) tick {
    CFTimeInterval now = CACurrentMediaTime();
    double dt = MIN(0.05, now - _lastTick);
    _lastTick = now;
    if (now - _settingsAt > 1.0) {
        _settingsAt = now;
        _dz = [ExfilGamepad deadzone];
        _look = [ExfilGamepad lookSensitivity];
        _invert = [ExfilGamepad invertLook];
    }
    double dz = _dz;

    // Left stick: WASD in a raid, nothing in the inventory (the D-pad scrolls there)
    double lux, luy;
    double lm = ExfilStick(_lx, _ly, dz, &lux, &luy);
    if (_inventory) {
        [self releaseMovement];
    } else {
        // 8 directions; a little hysteresis so the keys don't chatter
        double px = lm * lux, py = lm * luy;
        double on = 0.30, off = 0.20;
        [self setKey:kVKW held:py > (_w ? off : on) flag:&_w];
        [self setKey:kVKS held:py < -(_s ? off : on) flag:&_s];
        [self setKey:kVKD held:px > (_d ? off : on) flag:&_d];
        [self setKey:kVKA held:px < -(_a ? off : on) flag:&_a];
        // Sprint ends when you stop moving
        if (lm == 0) {
            if (_neutralSince == 0) _neutralSince = now;
            if (_sprint && now - _neutralSince > 0.25) [self setSprint:NO];
        } else {
            _neutralSince = 0;
        }
    }

    // Right stick: look (or move the cursor in the inventory)
    double rux, ruy;
    double rm = ExfilStick(_rx, _ry, dz, &rux, &ruy);
    if (rm > 0) {
        double speed;
        if (_inventory) {
            speed = pow(rm, 1.6) * 1100.0;                          // pixels a second
            _fullLookTime = 0;
        } else {
            // Gentle near the centre for aiming, ramps up when held all the way to turn
            _fullLookTime = rm > 0.95 ? _fullLookTime + dt : 0;
            double boost = 1.0 + 0.8 * MIN(1.0, MAX(0.0, (_fullLookTime - 0.2) / 0.4));
            speed = pow(rm, 2.0) * 1500.0 * _look * boost;
        }
        double invert = (!_inventory && _invert) ? -1 : 1;
        _accX += rux * speed * dt;
        _accY += -ruy * speed * dt * invert;
        short dx = (short)_accX, dy = (short)_accY;
        if (dx != 0 || dy != 0) {
            _accX -= dx; _accY -= dy;
            LiSendMouseMoveEvent(dx, dy);
        }
    } else {
        _fullLookTime = 0;
        _accX = _accY = 0;
    }
}

@end

#pragma mark - Remap screen

/// Present once any sheet that's still closing has gone
static void ExfilPadPresent(UIViewController* host, UIViewController* vc, int attempt) {
    UIViewController* top = host;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    if ((top.presentedViewController || top.isBeingPresented || top.isBeingDismissed) && attempt < 30) {
        __weak UIViewController* weakHost = host;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (weakHost) ExfilPadPresent(weakHost, vc, attempt + 1);
        });
        return;
    }
    [top presentViewController:vc animated:YES completion:nil];
}

@implementation ExfilGamepadMapViewController

- (instancetype) init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void) viewDidLoad {
    [super viewDidLoad];
    self.title = @"CONTROLLER BUTTONS";
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.tableView.backgroundColor = [Utils exfilBarColor];
    self.tableView.separatorColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.12];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                           target:self action:@selector(done)];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Reset all" style:UIBarButtonItemStylePlain
                                                                            target:self action:@selector(resetAll)];
    self.navigationItem.leftBarButtonItem.tintColor = [UIColor systemRedColor];
    self.navigationController.navigationBar.tintColor = [Utils exfilKhaki];
    self.navigationController.navigationBar.titleTextAttributes = @{
        NSFontAttributeName: [Utils exfilFontOfSize:20], NSForegroundColorAttributeName: [Utils exfilBone] };
}

- (void) done { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void) resetAll {
    UIAlertController* confirm = [UIAlertController alertControllerWithTitle:@"Reset every controller button?"
                                                                     message:@"They go back to the Tarkov defaults."
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Reset" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* a) {
        for (int i = 0; i < kPadButtonCount; i++) {
            ExfilPadSetBinding(kPadButtons[i].id, NO, nil);
            ExfilPadSetBinding(kPadButtons[i].id, YES, nil);
        }
        [self.tableView reloadData];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

// Section 0: buttons. Section 1: hold View + button. Section 2: inventory (fixed)
- (NSInteger) numberOfSectionsInTableView:(UITableView*)tableView { return 3; }

- (BOOL) isLayerable:(int)i { return ![kPadButtons[i].id isEqualToString:@"VIEW"]; }

- (int) buttonIndexForRow:(NSInteger)row section:(NSInteger)section {
    if (section == 0) return (int)row;
    int n = 0;
    for (int i = 0; i < kPadButtonCount; i++) {
        if (![self isLayerable:i]) continue;
        if (n++ == row) return i;
    }
    return 0;
}

- (NSInteger) tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return kPadButtonCount;
    if (section == 1) return kPadButtonCount - 1;
    return 6;
}

- (NSString*) tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
    return @[@"BUTTONS", @"HOLD VIEW + BUTTON", @"IN THE INVENTORY (AFTER VIEW / TAB)"][section];
}

- (void) tableView:(UITableView*)tableView willDisplayHeaderView:(UIView*)view forSection:(NSInteger)section {
    if (![view isKindOfClass:[UITableViewHeaderFooterView class]]) return;
    UITableViewHeaderFooterView* header = (UITableViewHeaderFooterView*)view;
    UIListContentConfiguration* content = header.defaultContentConfiguration;
    content.attributedText = [[NSAttributedString alloc] initWithString:[self tableView:tableView titleForHeaderInSection:section] attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:15], NSForegroundColorAttributeName: [Utils exfilKhaki], NSKernAttributeName: @2.2 }];
    header.contentConfiguration = content;
}

- (NSString*) tableView:(UITableView*)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) return @"Left stick walks (W A S D), right stick looks. Tap a row to change it. On a PlayStation controller A, B, X, Y are ✕, ○, □, △.";
    if (section == 1) return @"Hold View and press a button for a second set of keys. Tapping View on its own still opens the inventory.";
    return @"Tap View or B again to close the inventory. Menu (Esc) also returns to combat.";
}

- (UITableViewCell*) tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    UITableViewCell* cell = [tableView dequeueReusableCellWithIdentifier:@"pad"];
    if (cell == nil) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"pad"];
    cell.backgroundColor = [[Utils exfilBone] colorWithAlphaComponent:0.05];
    UIListContentConfiguration* content = [UIListContentConfiguration valueCellConfiguration];
    content.textProperties.color = [Utils exfilBone];
    content.secondaryTextProperties.color = [Utils exfilKhaki];
    content.textProperties.font = [Utils exfilBodyFontOfSize:17];
    content.secondaryTextProperties.font = [Utils exfilFontOfSize:17];

    if (indexPath.section == 2) {
        NSArray* rows = @[@[@"Right stick", @"MOVE CURSOR"], @[@"D-pad ↑ ↓", @"SCROLL (ONE NOTCH A PRESS)"], @[@"A", @"LEFT CLICK (HOLD TO DRAG)"],
                          @[@"X", @"RIGHT CLICK"], @[@"Y", @"CTRL + CLICK (QUICK MOVE)"], @[@"B", @"CLOSE (TAB)"]];
        content.text = rows[indexPath.row][0];
        content.secondaryText = rows[indexPath.row][1];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else {
        BOOL layer = indexPath.section == 1;
        int i = [self buttonIndexForRow:indexPath.row section:indexPath.section];
        NSString* bid = kPadButtons[i].id;
        NSString* hint = nil;
        NSDictionary* def = ExfilPadDefault(bid, layer, &hint);
        NSDictionary* current = ExfilPadBinding(bid, layer);
        content.text = layer ? [@"View + " stringByAppendingString:kPadButtons[i].name] : kPadButtons[i].name;
        if (hint && [current isEqualToDictionary:def]) {
            content.text = [NSString stringWithFormat:@"%@  ·  %@", content.text, hint];
        }
        content.secondaryText = ExfilBindingLabel(current);
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    cell.contentConfiguration = content;
    return cell;
}

- (void) tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 2) return;
    BOOL layer = indexPath.section == 1;
    int i = [self buttonIndexForRow:indexPath.row section:indexPath.section];
    NSString* bid = kPadButtons[i].id;
    NSString* name = layer ? [@"View + " stringByAppendingString:kPadButtons[i].name] : kPadButtons[i].name;

    void (^save)(NSDictionary*) = ^(NSDictionary* binding) {
        ExfilPadSetBinding(bid, layer, binding);
        [self.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
    };
    __weak typeof(self) weakSelf = self;
    void (^askKey)(int) = ^(int mods) { [weakSelf askKeyFor:name mods:mods done:save]; };

    UIAlertController* sheet = [UIAlertController alertControllerWithTitle:name
                                                                   message:@"What should this button press on the PC?"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(0); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Alt + key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(MODIFIER_ALT); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Ctrl + key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(MODIFIER_CTRL); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Shift + key…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { askKey(MODIFIER_SHIFT); }]];
    NSArray* simple = @[@[@"Left click", @"lmb"], @[@"Right click", @"rmb"], @[@"Middle click", @"mmb"],
                        @[@"Mouse wheel up", @"wheelUp"], @[@"Mouse wheel down", @"wheelDown"],
                        @[@"Sprint toggle (Shift)", @"sprint"], @[@"Inventory (Tab)", @"inventory"], @[@"Nothing", @"none"]];
    for (NSArray* option in simple) {
        [sheet addAction:[UIAlertAction actionWithTitle:option[0] style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
            save(@{ @"type": option[1] });
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Reset to default" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* a) { save(nil); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    UITableViewCell* cell = [tableView cellForRowAtIndexPath:indexPath];
    sheet.popoverPresentationController.sourceView = cell ?: tableView;
    sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectZero;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void) askKeyFor:(NSString*)name mods:(int)mods done:(void (^)(NSDictionary*))done {
    NSString* prefix = (mods & MODIFIER_ALT) ? @"Alt + " : (mods & MODIFIER_CTRL) ? @"Ctrl + " : (mods & MODIFIER_SHIFT) ? @"Shift + " : @"";
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@%@", prefix, name]
                                                                   message:@"Type a letter or number, or a key name: SPACE, TAB, ESC, ENTER, CAPS, F1–F12."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.placeholder = @"e.g. B, 4, F5, SPACE";
        field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
        int vk = ExfilParseKeyName(alert.textFields.firstObject.text ?: @"");
        if (vk == 0) {
            UIAlertController* oops = [UIAlertController alertControllerWithTitle:@"Unknown key" message:@"Try a letter, a number or a key name like SPACE."
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [oops addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            if (weakSelf) ExfilPadPresent(weakSelf, oops, 0);
            return;
        }
        done(@{ @"type": @"key", @"vk": @(vk), @"mods": @(mods) });
    }]];
    // The action sheet may still be closing; wait for it
    ExfilPadPresent(self, alert, 0);
}

@end
