//
//  Utils.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "Utils.h"
#import <Network/Network.h>

#include <arpa/inet.h>
#include <netinet/in.h>
#include <netdb.h>

@implementation Utils
NSString *const deviceName = @"roth";

+ (NSData*) randomBytes:(NSInteger)length {
    char* bytes = malloc(length);
    arc4random_buf(bytes, length);
    NSData* randomData = [NSData dataWithBytes:bytes length:length];
    free(bytes);
    return randomData;
}

+ (NSData*) hexToBytes:(NSString*) hex {
    unsigned long len = [hex length];
    NSMutableData* data = [NSMutableData dataWithCapacity:len / 2];
    char byteChars[3] = {'\0','\0','\0'};
    unsigned long wholeByte;
    
    const char *chars = [hex UTF8String];
    int i = 0;
    while (i < len) {
        byteChars[0] = chars[i++];
        byteChars[1] = chars[i++];
        wholeByte = strtoul(byteChars, NULL, 16);
        [data appendBytes:&wholeByte length:1];
    }
    
    return data;
}

+ (NSString*) bytesToHex:(NSData*)data {
    const unsigned char* bytes = [data bytes];
    NSMutableString *hex = [[NSMutableString alloc] init];
    for (int i = 0; i < [data length]; i++) {
        [hex appendFormat:@"%02X" , bytes[i]];
    }
    return hex;
}

+ (BOOL)isActiveNetworkVPN {
    NSDictionary *dict = CFBridgingRelease(CFNetworkCopySystemProxySettings());
    NSArray *keys = [dict[@"__SCOPED__"] allKeys];
    for (NSString *key in keys) {
        if ([key containsString:@"tap"] ||
            [key containsString:@"tun"] ||
            [key containsString:@"ppp"] ||
            [key containsString:@"ipsec"]) {
            return YES;
        }
    }
    return NO;
}

#if !TARGET_OS_TV
+ (void) launchUrl:(NSString*)urlString {
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:urlString] options:@{} completionHandler:nil];
}
#endif

static NSString* const kMatchScreenKey = @"ExfilMatchScreen";

+ (BOOL) matchScreenEnabled {
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:kMatchScreenKey] == nil) {
        return YES; // on by default
    }
    return [defaults boolForKey:kMatchScreenKey];
}

+ (void) setMatchScreenEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kMatchScreenKey];
}

+ (CGSize) streamSizeForBounds:(CGSize)points scale:(CGFloat)scale {
    // Encoders need even dimensions
    int width = ((int)lround(points.width * scale)) & ~1;
    int height = ((int)lround(points.height * scale)) & ~1;

#if !TARGET_OS_TV
    // On cellular, cap the picture size: fewer pixels to encode, send and decode
    if ([self exfilCellularActive]) {
        int capLong = [self exfilCellularMode] == 2 ? 1280 : 1920;
        int capShort = [self exfilCellularMode] == 2 ? 720 : 1080;
        BOOL landscape = width > height;
        int maxW = landscape ? capLong : capShort, maxH = landscape ? capShort : capLong;
        if (width > maxW || height > maxH) {
            double k = MIN((double)maxW / width, (double)maxH / height);
            width = ((int)(width * k)) & ~1;
            height = ((int)(height * k)) & ~1;
        }
    }

    // Games are made for 16:9. In landscape, use the largest standard 16:9
    // resolution that fits the screen instead of the screen's own odd shape
    // (the unfolded Duo is ~1.42:1), so the game isn't stretched; the phone
    // shows thin black bars instead.
    if (width > height && [self exfilLandscape169]) {
        static const int sizes[][2] = { {3840, 2160}, {2560, 1440}, {1920, 1080}, {1600, 900}, {1280, 720} };
        for (int i = 0; i < 5; i++) {
            if (sizes[i][0] <= width && sizes[i][1] <= height) {
                return CGSizeMake(sizes[i][0], sizes[i][1]);
            }
        }
        // Smaller than 720p: keep 16:9 at whatever fits
        int w = MIN(width, (int)(height * 16 / 9)) & ~1;
        return CGSizeMake(MAX(w, 2), MAX((w * 9 / 16) & ~1, 2));
    }
#endif

    // Most GPUs can't encode beyond 4096 on the long edge
    int longEdge = MAX(width, height);
    if (longEdge > 4096) {
        double k = 4096.0 / longEdge;
        width = ((int)(width * k)) & ~1;
        height = ((int)(height * k)) & ~1;
    }
    return CGSizeMake(MAX(width, 2), MAX(height, 2));
}

#if !TARGET_OS_TV
+ (UIColor*) exfilKhaki { return [UIColor colorWithRed:0.77 green:0.71 blue:0.52 alpha:1]; }
+ (UIColor*) exfilBone  { return [UIColor colorWithRed:0.84 green:0.80 blue:0.67 alpha:1]; }
+ (UIColor*) exfilFlare { return [UIColor colorWithRed:0.47 green:1.00 blue:0.43 alpha:1]; }
+ (UIColor*) exfilBarColor { return [UIColor colorWithRed:0.075 green:0.08 blue:0.06 alpha:1]; }

+ (UIFont*) exfilFontOfSize:(CGFloat)size {
    // DIN Condensed ships with iOS and gives the stencilled, military feel
    UIFont* font = [UIFont fontWithName:@"DINCondensed-Bold" size:size];
    return font ?: [UIFont systemFontOfSize:size weight:UIFontWeightHeavy width:UIFontWidthCondensed];
}

+ (void) applyExfilThemeToWindow:(UIWindow*)window {
    window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    window.tintColor = [self exfilKhaki];
    [UINavigationBar appearance].tintColor = [self exfilKhaki];
    [UISwitch appearance].onTintColor = [self exfilKhaki];
    [UISegmentedControl appearance].selectedSegmentTintColor = [self exfilKhaki];
    [[UISegmentedControl appearance] setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithRed:0.08 green:0.08 blue:0.06 alpha:1],
                                                              NSFontAttributeName: [UIFont systemFontOfSize:14 weight:UIFontWeightBold]}
                                                   forState:UIControlStateSelected];
    [[UISegmentedControl appearance] setTitleTextAttributes:@{NSForegroundColorAttributeName: [[self exfilBone] colorWithAlphaComponent:0.78],
                                                              NSFontAttributeName: [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]}
                                                   forState:UIControlStateNormal];
    [UISegmentedControl appearance].backgroundColor = [UIColor colorWithWhite:1 alpha:0.05];
    [UISlider appearance].minimumTrackTintColor = [self exfilKhaki];
    [UISlider appearance].maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.12];
    [UIActivityIndicatorView appearance].color = [self exfilKhaki];
}

+ (void) styleExfilNavigationBar:(UINavigationBar*)bar {
    UINavigationBarAppearance* look = [[UINavigationBarAppearance alloc] init];
    [look configureWithOpaqueBackground];
    look.backgroundColor = [self exfilBarColor];
    look.shadowColor = [[self exfilKhaki] colorWithAlphaComponent:0.25];
    look.titleTextAttributes = @{
        NSForegroundColorAttributeName: [self exfilKhaki],
        NSFontAttributeName: [self exfilFontOfSize:22],
        NSKernAttributeName: @2,
    };
    UIBarButtonItemAppearance* buttons = [[UIBarButtonItemAppearance alloc] init];
    buttons.normal.titleTextAttributes = @{
        NSForegroundColorAttributeName: [self exfilKhaki],
        NSFontAttributeName: [self exfilFontOfSize:19],
    };
    look.buttonAppearance = buttons;
    look.backButtonAppearance = buttons;
    bar.standardAppearance = look;
    bar.scrollEdgeAppearance = look;
    bar.compactAppearance = look;
    bar.compactScrollEdgeAppearance = look;
    bar.tintColor = [self exfilKhaki];
    bar.barStyle = UIBarStyleBlack;
}

static NSString* const kExfilGradientName = @"ExfilGradient";

+ (UIImage*) exfilGrain {
    static UIImage* grain;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGSize size = CGSizeMake(96, 96);
        UIGraphicsImageRenderer* r = [[UIGraphicsImageRenderer alloc] initWithSize:size];
        grain = [r imageWithActions:^(UIGraphicsImageRendererContext* ctx) {
            for (int y = 0; y < size.height; y++) {
                for (int x = 0; x < size.width; x++) {
                    CGFloat a = (arc4random_uniform(100) / 100.0) * 0.06;
                    [[UIColor colorWithWhite:(arc4random_uniform(2) ? 1 : 0) alpha:a] setFill];
                    UIRectFill(CGRectMake(x, y, 1, 1));
                }
            }
        }];
    });
    return grain;
}

+ (void) applyExfilBackgroundToView:(UIView*)view {
    // Dark olive at the top fading to near-black, with fine grain over it.
    // The grain sits on a pass-through view at the very back; the gradient goes behind it.
    UIView* grainView = [[UIView alloc] initWithFrame:view.bounds];
    grainView.backgroundColor = [UIColor colorWithPatternImage:[self exfilGrain]];
    grainView.userInteractionEnabled = NO;
    grainView.tag = 7799; // Exfil background grain
    grainView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [view insertSubview:grainView atIndex:0];
    view.backgroundColor = [UIColor blackColor];

    CAGradientLayer* gradient = [CAGradientLayer layer];
    gradient.name = kExfilGradientName;
    gradient.colors = @[
        (id)[UIColor colorWithRed:0.14 green:0.15 blue:0.11 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.07 green:0.075 blue:0.055 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.03 green:0.03 blue:0.025 alpha:1].CGColor,
    ];
    gradient.locations = @[@0, @0.55, @1];
    gradient.frame = view.bounds;
    [view.layer insertSublayer:gradient atIndex:0];
}

+ (void) layoutExfilBackgroundInView:(UIView*)view {
    for (CALayer* layer in view.layer.sublayers) {
        if ([layer.name isEqualToString:kExfilGradientName]) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            layer.frame = view.bounds;
            [CATransaction commit];
        }
    }
}

+ (UIImage*) exfilTintedImage:(UIImage*)image {
    // Multiply by khaki: white parts turn khaki, dark parts stay dark, alpha is kept
    if (image == nil) {
        return nil;
    }
    UIGraphicsImageRendererFormat* format = [UIGraphicsImageRendererFormat formatForTraitCollection:[UITraitCollection traitCollectionWithDisplayScale:image.scale]];
    UIGraphicsImageRenderer* r = [[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format];
    return [r imageWithActions:^(UIGraphicsImageRendererContext* ctx) {
        CGRect rect = CGRectMake(0, 0, image.size.width, image.size.height);
        [image drawInRect:rect];
        [[self exfilKhaki] setFill];
        UIRectFillUsingBlendMode(rect, kCGBlendModeMultiply);
        [image drawInRect:rect blendMode:kCGBlendModeDestinationIn alpha:1];
    }];
}
#endif

#if !TARGET_OS_TV
static id ExfilDefault(NSString* key, id fallback) {
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    return value ?: fallback;
}

+ (double) exfilPointerSpeed { return MIN(MAX([ExfilDefault(@"ExfilPointerSpeed", @1.0) doubleValue], 0.5), 2.0); }
+ (void) setExfilPointerSpeed:(double)speed { [[NSUserDefaults standardUserDefaults] setDouble:speed forKey:@"ExfilPointerSpeed"]; }
+ (BOOL) exfilPointerAcceleration { return [ExfilDefault(@"ExfilPointerAcceleration", @YES) boolValue]; }
+ (void) setExfilPointerAcceleration:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"ExfilPointerAcceleration"]; }
+ (NSInteger) exfilScrollSpeedIndex { return MIN(MAX([ExfilDefault(@"ExfilScrollSpeedIndex", @1) integerValue], 0), 3); }
+ (void) setExfilScrollSpeedIndex:(NSInteger)index { [[NSUserDefaults standardUserDefaults] setInteger:index forKey:@"ExfilScrollSpeedIndex"]; }
+ (BOOL) exfilPortraitTrayEnabled { return [ExfilDefault(@"ExfilPortraitTray", @YES) boolValue]; }
+ (void) setExfilPortraitTrayEnabled:(BOOL)value { [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"ExfilPortraitTray"]; }
+ (CGFloat) exfilPortraitTrayHeight { return [ExfilDefault(@"ExfilPortraitTrayHeight", @88.0) doubleValue]; }
+ (void) setExfilPortraitTrayHeight:(CGFloat)value { [[NSUserDefaults standardUserDefaults] setDouble:value forKey:@"ExfilPortraitTrayHeight"]; }
+ (CGFloat) exfilPortraitTrayHeightForScreenHeight:(CGFloat)screenHeight {
    // At least one row of buttons, at most half the screen
    return MIN(MAX([self exfilPortraitTrayHeight], 78), MAX(78, screenHeight * 0.5));
}
+ (CGSize) exfilStreamAreaForWindowSize:(CGSize)size safeBottom:(CGFloat)safeBottom {
#if !TARGET_OS_TV
    if (size.height > size.width && [self exfilPortraitTrayEnabled]) {
        size.height -= [self exfilPortraitTrayHeightForScreenHeight:size.height] + safeBottom;
    }
#endif
    return size;
}
+ (NSInteger) exfilConnectionMonitor { return MIN(MAX([ExfilDefault(@"ExfilConnectionMonitor", @1) integerValue], 0), 2); }
+ (void) setExfilConnectionMonitor:(NSInteger)mode { [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:@"ExfilConnectionMonitor"]; }
+ (BOOL) exfilHapticsEnabled { return [ExfilDefault(@"ExfilHaptics", @YES) boolValue]; }
+ (void) setExfilHapticsEnabled:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"ExfilHaptics"]; }
static volatile BOOL sExfilCellular = NO;

+ (void) exfilStartNetworkMonitor {
    static nw_path_monitor_t monitor;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        monitor = nw_path_monitor_create();
        nw_path_monitor_set_queue(monitor, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
            BOOL wifi = nw_path_uses_interface_type(path, nw_interface_type_wifi) ||
                        nw_path_uses_interface_type(path, nw_interface_type_wired);
            BOOL cell = nw_path_uses_interface_type(path, nw_interface_type_cellular);
            // Through a VPN like Tailscale the interface can be "other"; an
            // expensive path without Wi-Fi is cellular (or a phone hotspot)
            sExfilCellular = !wifi && (cell || nw_path_is_expensive(path));
        });
        nw_path_monitor_start(monitor);
    });
}

+ (BOOL) exfilOnCellular { return sExfilCellular; }
+ (NSInteger) exfilCellularMode { return MIN(MAX([ExfilDefault(@"ExfilCellularMode", @1) integerValue], 0), 2); }
+ (void) setExfilCellularMode:(NSInteger)mode { [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:@"ExfilCellularMode"]; }
+ (BOOL) exfilCellularActive { return sExfilCellular && [self exfilCellularMode] > 0; }
+ (int) exfilCellularBitrateKbps {
    switch ([self exfilCellularMode]) {
        case 1: return 20000;  // balanced
        case 2: return 10000;  // light
        default: return 0;
    }
}

+ (BOOL) exfilLandscape169 { return [ExfilDefault(@"ExfilLandscape169", @YES) boolValue]; }
+ (void) setExfilLandscape169:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"ExfilLandscape169"]; }
+ (BOOL) exfilAutoFadeControls { return [ExfilDefault(@"ExfilAutoFade", @YES) boolValue]; }
+ (void) setExfilAutoFadeControls:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"ExfilAutoFade"]; }

+ (double) exfilLookSensitivity { return MIN(MAX([ExfilDefault(@"ExfilLookSensitivity", @1.0) doubleValue], 0.3), 3.0); }
+ (void) setExfilLookSensitivity:(double)value { [[NSUserDefaults standardUserDefaults] setDouble:value forKey:@"ExfilLookSensitivity"]; }

+ (void) exfilImpact:(UIImpactFeedbackStyle)style {
    if ([self exfilHapticsEnabled]) {
        [[[UIImpactFeedbackGenerator alloc] initWithStyle:style] impactOccurred];
    }
}

+ (void) exfilSelectionTick {
    if ([self exfilHapticsEnabled]) {
        [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    }
}
#endif

+ (void) addHelpOptionToDialog:(UIAlertController*)dialog {
#if !TARGET_OS_TV
    // tvOS doesn't have a browser
    [dialog addAction:[UIAlertAction actionWithTitle:@"Help" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"];
    }]];
#endif
}

+ (BOOL) parseAddressPortString:(NSString*)addressPort address:(NSRange*)address port:(NSRange*)port {
    if (![addressPort containsString:@":"]) {
        // If there's no port or IPv6 separator, the whole thing is an address
        *address = NSMakeRange(0, [addressPort length]);
        *port = NSMakeRange(NSNotFound, 0);
        return TRUE;
    }
    
    NSInteger locationOfOpeningBracket = [addressPort rangeOfString:@"["].location;
    NSInteger locationOfClosingBracket = [addressPort rangeOfString:@"]"].location;
    if (locationOfOpeningBracket != NSNotFound || locationOfClosingBracket != NSNotFound) {
        // If we have brackets, it's an IPv6 address
        if (locationOfOpeningBracket == NSNotFound || locationOfClosingBracket == NSNotFound ||
            locationOfClosingBracket < locationOfOpeningBracket) {
            // Invalid address format
            return FALSE;
        }
        
        // Cut at the brackets
        *address = NSMakeRange(locationOfOpeningBracket + 1, locationOfClosingBracket - locationOfOpeningBracket - 1);
    }
    else {
        // It's an IPv4 address, so just cut at the port separator
        *address = NSMakeRange(0, [addressPort rangeOfString:@":"].location);
    }
    
    NSUInteger remainingStringLocation = address->location + address->length;
    NSRange remainingStringRange = NSMakeRange(remainingStringLocation, [addressPort length] - remainingStringLocation);
    NSInteger locationOfPortSeparator = [addressPort rangeOfString:@":" options:0 range:remainingStringRange].location;
    if (locationOfPortSeparator != NSNotFound) {
        *port = NSMakeRange(locationOfPortSeparator + 1, [addressPort length] - locationOfPortSeparator - 1);
    }
    else {
        *port = NSMakeRange(NSNotFound, 0);
    }
    
    return TRUE;
}

+ (NSString*) addressPortStringToAddress:(NSString*)addressPort {
    NSRange addressRange, portRange;
    if (![self parseAddressPortString:addressPort address:&addressRange port:&portRange]) {
        return nil;
    }
    
    return [addressPort substringWithRange:addressRange];
}

+ (unsigned short) addressPortStringToPort:(NSString*)addressPort {
    NSRange addressRange, portRange;
    if (![self parseAddressPortString:addressPort address:&addressRange port:&portRange] || portRange.location == NSNotFound) {
        return 47989;
    }
    
    return [[addressPort substringWithRange:portRange] integerValue];
}

+ (NSString*) addressAndPortToAddressPortString:(NSString*)address port:(unsigned short)port {
    if ([address containsString:@":"]) {
        // IPv6 addresses require escaping
        return [NSString stringWithFormat:@"[%@]:%u", address, port];
    }
    else {
        return [NSString stringWithFormat:@"%@:%u", address, port];
    }
}

@end

@implementation NSString (NSStringWithTrim)

- (NSString *)trim {
    return [self stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@end
