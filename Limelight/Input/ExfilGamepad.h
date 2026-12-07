//
//  ExfilGamepad.h
//  Exfil
//
//  Controller mode: plays mouse-and-keyboard games (Tarkov) with a
//  Bluetooth controller by turning its sticks, triggers and buttons into
//  mouse movement, clicks and key presses on the phone, before anything
//  reaches the PC. The PC never sees a gamepad.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Shared by the combat buttons and the controller.
// A binding is {"type": "key"|"lmb"|"rmb"|"mmb"|"wheelUp"|"wheelDown"|"sprint"|"inventory"|"ctrlClick"|"none",
//               "vk": int, "mods": int}
FOUNDATION_EXPORT NSString* ExfilKeyName(int vk);
FOUNDATION_EXPORT int ExfilParseKeyName(NSString* raw);
FOUNDATION_EXPORT NSString* ExfilBindingLabel(NSDictionary* _Nullable binding);

@interface ExfilGamepad : NSObject

// Settings
+ (BOOL) enabled;                    // YES: mouse & keyboard. NO: pass the controller through as a gamepad
+ (void) setEnabled:(BOOL)enabled;
+ (double) lookSensitivity;          // 0.3 - 3.0
+ (void) setLookSensitivity:(double)value;
+ (BOOL) adsToggle;                  // LT tap toggles ADS instead of hold
+ (void) setAdsToggle:(BOOL)value;
+ (BOOL) invertLook;
+ (void) setInvertLook:(BOOL)value;
+ (NSInteger) deadzoneIndex;         // 0 small, 1 medium, 2 large
+ (void) setDeadzoneIndex:(NSInteger)value;

/// What every control does, for the controller map. mode 0: combat, 1: holding View, 2: inventory.
/// Each entry: id (RT LT RB LB A B X Y L3 R3 LS RS UP DOWN LEFT RIGHT VIEW MENU),
/// action (what it does in the game, may be empty) and key (what the PC gets).
+ (NSArray<NSDictionary<NSString*, NSString*>*>*) buttonMapForMode:(NSInteger)mode;

+ (instancetype) shared;

/// The controller's whole state, in Moonlight's units (sticks ±32767, up is +; triggers 0-255)
- (void) updateButtons:(uint32_t)buttons leftTrigger:(uint8_t)lt rightTrigger:(uint8_t)rt
                 leftX:(short)lx leftY:(short)ly rightX:(short)rx rightY:(short)ry;

/// Let go of every key and mouse button (controller gone, stream ended)
- (void) releaseAll;

/// Short status text for the stream ("INVENTORY", ...), called on the main thread
@property (nonatomic, copy, nullable) void (^onStatus)(NSString* text);

@end

/// Settings → Controller → Remap: every button, normal and with View held
@interface ExfilGamepadMapViewController : UITableViewController
@end

NS_ASSUME_NONNULL_END
