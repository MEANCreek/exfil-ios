//
//  Utils.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@interface Utils : NSObject

typedef NS_ENUM(int, PairState) {
    PairStateUnknown,
    PairStateUnpaired,
    PairStatePaired
};

typedef NS_ENUM(int, State) {
    StateUnknown,
    StateOffline,
    StateOnline
};

FOUNDATION_EXPORT NSString *const deviceName;

+ (NSData*) randomBytes:(NSInteger)length;
+ (NSString*) bytesToHex:(NSData*)data;
+ (NSData*) hexToBytes:(NSString*) hex;
+ (void) addHelpOptionToDialog:(UIAlertController*)dialog;
+ (BOOL) isActiveNetworkVPN;
+ (BOOL) parseAddressPortString:(NSString*)addressPort address:(NSRange*)address port:(NSRange*)port;
+ (NSString*) addressPortStringToAddress:(NSString*)addressPort;
+ (unsigned short) addressPortStringToPort:(NSString*)addressPort;
+ (NSString*) addressAndPortToAddressPortString:(NSString*)address port:(unsigned short)port;

#if !TARGET_OS_TV
+ (void) launchUrl:(NSString*)urlString;
#endif

// Exfil: stream at the size of the screen in use (and follow it when
// the iPhone Duo folds or unfolds, or the device rotates).
+ (BOOL) matchScreenEnabled;
+ (void) setMatchScreenEnabled:(BOOL)enabled;
+ (CGSize) streamSizeForBounds:(CGSize)points scale:(CGFloat)scale;

#if !TARGET_OS_TV
// Exfil's look: dark olive-black, worn khaki, a green flare accent.
+ (UIColor*) exfilKhaki;
+ (UIColor*) exfilBone;
+ (UIColor*) exfilFlare;
+ (UIFont*) exfilFontOfSize:(CGFloat)size;
+ (void) applyExfilThemeToWindow:(UIWindow*)window;
+ (void) styleExfilNavigationBar:(UINavigationBar*)bar;
+ (void) applyExfilBackgroundToView:(UIView*)view;
+ (void) layoutExfilBackgroundInView:(UIView*)view;
+ (UIImage*) exfilTintedImage:(UIImage*)image;

// Exfil preferences (Settings → Exfil rows)
+ (double) exfilPointerSpeed;            // 0.5 ... 2.0, default 1.0
+ (void) setExfilPointerSpeed:(double)speed;
+ (BOOL) exfilPointerAcceleration;       // default YES
+ (void) setExfilPointerAcceleration:(BOOL)on;
+ (NSInteger) exfilScrollSpeedIndex;     // 0 = ½×, 1 = 1×, 2 = 2×, 3 = 3×; default 1
+ (void) setExfilScrollSpeedIndex:(NSInteger)index;
+ (NSInteger) exfilConnectionMonitor;    // 0 = off, 1 = compact, 2 = detailed; default 1
+ (void) setExfilConnectionMonitor:(NSInteger)mode;
+ (BOOL) exfilHapticsEnabled;            // default YES
+ (void) setExfilHapticsEnabled:(BOOL)on;
+ (BOOL) exfilAutoFadeControls;          // default YES
+ (void) setExfilAutoFadeControls:(BOOL)on;
+ (double) exfilLookSensitivity;         // combat look, 0.3 ... 3.0, default 1.0
+ (void) setExfilLookSensitivity:(double)value;
+ (void) exfilImpact:(UIImpactFeedbackStyle)style;
+ (void) exfilSelectionTick;
#endif

@end

@interface NSString (NSStringWithTrim)

- (NSString*) trim;

@end
