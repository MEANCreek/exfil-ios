//
//  Utils.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "Utils.h"
#import <Network/Network.h>
#if !TARGET_OS_TV
#import <MessageUI/MessageUI.h>
#import "Moonlight-Swift.h"
#endif

#include <arpa/inet.h>
#include <netinet/in.h>
#include <netdb.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/utsname.h>

volatile BOOL ExfilPhoneAudioMuted = NO;
volatile float ExfilPhoneVolume = 1;
volatile BOOL ExfilAudioHeld = NO;
NSNotificationName const ExfilStreamHoldEndedNotification = @"ExfilStreamHoldEnded";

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

+ (NSInteger) exfilResolutionChoice {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:@"ExfilResolutionChoice"];
    return v == nil ? 2 : MIN(MAX([v integerValue], 0), 2);
}
+ (void) setExfilResolutionChoice:(NSInteger)choice { [[NSUserDefaults standardUserDefaults] setInteger:choice forKey:@"ExfilResolutionChoice"]; }

+ (CGSize) streamSizeForBounds:(CGSize)points scale:(CGFloat)scale portrait:(BOOL)portrait {
    // Encoders need even dimensions
    int width = ((int)lround(points.width * scale)) & ~1;
    int height = ((int)lround(points.height * scale)) & ~1;

#if !TARGET_OS_TV
    // The most the picture may be: the chosen resolution, and lower on
    // cellular or away from home (fewer pixels to encode, send and decode)
    int capLong = INT_MAX, capShort = INT_MAX;
    NSInteger choice = [self exfilResolutionChoice];
    if (choice == 0) { capLong = 1280; capShort = 720; }
    else if (choice == 1) { capLong = 1920; capShort = 1080; }
    if ([self exfilLightModeActive]) {
        capLong = MIN(capLong, [self exfilLightMode] == 2 ? 1280 : 1920);
        capShort = MIN(capShort, [self exfilLightMode] == 2 ? 720 : 1080);
    }
    BOOL landscape = width > height;
    int maxW = landscape ? capLong : capShort, maxH = landscape ? capShort : capLong;

    // Games are made for 16:9. In landscape, use the largest standard 16:9
    // resolution that fits the screen instead of the screen's own odd shape
    // (the unfolded Duo is ~1.42:1), so the game isn't stretched; the phone
    // shows thin black bars instead.
    // Upright, the PC's picture is 16:9 too, across the full width of the
    // screen. It's small there, and upright is mostly for reading the desktop,
    // so it gets more pixels than the screen has: 1440p for Native, 1080p
    // otherwise (720p only if that's what was picked), so small text stays sharp
    // and holds up when zoomed in. Light modes don't lower it: a still desktop
    // costs little to send even at their lower bitrate. It doesn't depend on
    // the buttons under it, so resizing them never restarts the stream.
    if (portrait && [self exfilLandscape169]) {
        int w = choice == 0 ? 1280 : choice == 1 ? 1920 : 2560;
        w = MAX(w, MIN(width, 3840));
        int h = (int)lround(w * 9.0 / 16.0);
        return CGSizeMake(MAX(w & ~1, 2), MAX(h & ~1, 2));
    }

    if (landscape && !portrait && [self exfilLandscape169]) {
        static const int sizes[][2] = { {3840, 2160}, {2560, 1440}, {1920, 1080}, {1600, 900}, {1280, 720} };
        for (int i = 0; i < 5; i++) {
            if (sizes[i][0] <= MIN(width, maxW) && sizes[i][1] <= MIN(height, maxH)) {
                return CGSizeMake(sizes[i][0], sizes[i][1]);
            }
        }
        // Smaller than 720p: keep 16:9 at whatever fits
        int w = MIN(width, (int)(height * 16 / 9)) & ~1;
        return CGSizeMake(MAX(w, 2), MAX((w * 9 / 16) & ~1, 2));
    }

    if (width > maxW || height > maxH) {
        double k = MIN((double)maxW / width, (double)maxH / height);
        width = ((int)(width * k)) & ~1;
        height = ((int)(height * k)) & ~1;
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
NSString* const ExfilSkinChangedNotification = @"ExfilSkinChanged";
static NSString* const kExfilSkinKey = @"ExfilSkin";

static UIColor* ExfilRGB(CGFloat r, CGFloat g, CGFloat b) { return [UIColor colorWithRed:r green:g blue:b alpha:1]; }

static NSInteger exfilSessionSkin = -1;
+ (ExfilSkin) exfilSkin {
    if (exfilSessionSkin >= 0 && exfilSessionSkin < [self exfilSkinCount]) return (ExfilSkin)exfilSessionSkin;
    return [self exfilHomeSkin];
}
+ (ExfilSkin) exfilHomeSkin {
    NSInteger s = [[NSUserDefaults standardUserDefaults] integerForKey:kExfilSkinKey];
    return (s >= 0 && s < [self exfilSkinCount]) ? (ExfilSkin)s : ExfilSkinTactical;
}
+ (void) setExfilSessionSkin:(NSInteger)skin {
    exfilSessionSkin = skin;
}
+ (BOOL) exfilSkinMatchGames {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:@"ExfilSkinMatchGames"];
    return v == nil ? YES : [v boolValue];
}
+ (void) setExfilSkinMatchGames:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"ExfilSkinMatchGames"];
}
+ (NSString*) exfilSkinKeyForApp:(NSString*)appName {
    return [appName.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
}
+ (NSInteger) exfilChosenSkinForApp:(NSString*)appName {
    NSNumber* n = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"ExfilAppSkins"][[self exfilSkinKeyForApp:appName]];
    return (n != nil && n.integerValue >= 0 && n.integerValue < [self exfilSkinCount]) ? n.integerValue : -1;
}
+ (void) setExfilChosenSkin:(NSInteger)skin forApp:(NSString*)appName {
    NSMutableDictionary* all = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"ExfilAppSkins"] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString* key = [self exfilSkinKeyForApp:appName];
    if (skin < 0) [all removeObjectForKey:key]; else all[key] = @(skin);
    [[NSUserDefaults standardUserDefaults] setObject:all forKey:@"ExfilAppSkins"];
}
// Rough guesses from the tile's name. Single words must match a whole word
// ("rust" isn't "trust"); phrases match anywhere.
+ (NSInteger) exfilGuessedSkinForApp:(NSString*)appName {
    NSString* name = appName.lowercaseString ?: @"";
    NSMutableSet* words = [NSMutableSet set];
    for (NSString* w in [name componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]) {
        if (w.length) [words addObject:w];
    }
    BOOL (^has)(NSArray<NSString*>*) = ^BOOL(NSArray<NSString*>* keys) {
        for (NSString* k in keys) {
            if ([k containsString:@" "] || [k containsString:@"-"] || [k containsString:@":"]) { if ([name containsString:k]) return YES; }
            else if ([words containsObject:k]) return YES;
        }
        return NO;
    };
    if (has(@[@"desktop", @"virtual display", @"remote", @"work", @"office", @"mstsc"])) return ExfilSkinClean;
    if (has(@[@"tarkov", @"dayz", @"rust", @"arma", @"pubg", @"battlefield", @"call of duty", @"warzone", @"counter-strike", @"cs2",
              @"valorant", @"rainbow six", @"siege", @"squad", @"ready or not", @"stalker", @"s.t.a.l.k.e.r", @"gray zone", @"arena breakout",
              @"insurgency", @"hell let loose", @"metro", @"hunt: showdown", @"delta force", @"escape from", @"sniper", @"ghost recon", @"division"]))
        return ExfilSkinTactical;
    if (has(@[@"forza", @"gran turismo", @"need for speed", @"racing", @"racer", @"rocket league", @"f1", @"assetto", @"dirt", @"trackmania",
              @"the crew", @"iracing", @"fortnite", @"overwatch", @"apex", @"street fighter", @"tekken", @"mortal kombat", @"cyberpunk",
              @"beat saber", @"marvel rivals", @"splitgate", @"the finals", @"tetris", @"pac-man", @"hades"]))
        return ExfilSkinNeon;
    if (has(@[@"baldur", @"elden ring", @"dark souls", @"souls", @"skyrim", @"elder scrolls", @"oblivion", @"witcher", @"dragon", @"diablo",
              @"path of exile", @"final fantasy", @"hogwarts", @"divinity", @"pillars of eternity", @"monster hunter", @"valheim",
              @"lord of the rings", @"kingdom come", @"lies of p", @"bloodborne", @"sekiro", @"black myth", @"enshrouded", @"zelda",
              @"assassin's creed", @"ghost of tsushima", @"red dead", @"god of war", @"horizon", @"fable"]))
        return ExfilSkinEmber;
    return -1;
}
+ (ExfilSkin) exfilSkinForApp:(NSString*)appName {
    NSInteger chosen = [self exfilChosenSkinForApp:appName];
    if (chosen >= 0) return (ExfilSkin)chosen;
    if ([self exfilSkinMatchGames]) {
        NSInteger guess = [self exfilGuessedSkinForApp:appName];
        if (guess >= 0) return (ExfilSkin)guess;
    }
    return [self exfilHomeSkin];
}
+ (void) setExfilSkin:(ExfilSkin)skin {
    [[NSUserDefaults standardUserDefaults] setInteger:skin forKey:kExfilSkinKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:ExfilSkinChangedNotification object:nil];
}
+ (NSInteger) exfilSkinCount { return 4; }
+ (NSString*) exfilSkinName:(ExfilSkin)skin {
    return @[@"Tactical", @"Clean", @"Neon", @"Ember"][skin];
}
+ (NSString*) exfilSkinDetail:(ExfilSkin)skin {
    return @[@"Tarkov, shooters, survival", @"Remote work, everyday PC", @"Racing, arcade, competitive", @"RPGs, fantasy, adventure"][skin];
}
+ (UIColor*) exfilAccentForSkin:(ExfilSkin)skin {
    switch (skin) {
        case ExfilSkinClean: return ExfilRGB(0.42, 0.64, 1.00);
        case ExfilSkinNeon:  return ExfilRGB(0.22, 0.90, 1.00);
        case ExfilSkinEmber: return ExfilRGB(0.96, 0.69, 0.36);
        default:             return ExfilRGB(0.74, 0.69, 0.54);
    }
}
+ (UIColor*) exfilTextForSkin:(ExfilSkin)skin {
    switch (skin) {
        case ExfilSkinClean: return ExfilRGB(0.92, 0.93, 0.95);
        case ExfilSkinNeon:  return ExfilRGB(0.90, 0.89, 1.00);
        case ExfilSkinEmber: return ExfilRGB(0.94, 0.88, 0.80);
        default:             return ExfilRGB(0.82, 0.80, 0.71);
    }
}
+ (UIColor*) exfilSurfaceForSkin:(ExfilSkin)skin {
    switch (skin) {
        case ExfilSkinClean: return ExfilRGB(0.075, 0.08, 0.09);
        case ExfilSkinNeon:  return ExfilRGB(0.065, 0.05, 0.12);
        case ExfilSkinEmber: return ExfilRGB(0.09, 0.065, 0.05);
        default:             return ExfilRGB(0.07, 0.072, 0.06);
    }
}
+ (UIColor*) exfilKhaki { return [self exfilCustomAccent] ?: [self exfilAccentForSkin:[self exfilSkin]]; }
+ (UIColor*) exfilBone  { return [self exfilTextForSkin:[self exfilSkin]]; }
+ (UIColor*) exfilFlare {
    switch ([self exfilSkin]) {
        case ExfilSkinClean: return ExfilRGB(0.36, 0.86, 0.56);
        case ExfilSkinNeon:  return ExfilRGB(0.45, 1.00, 0.62);
        default:             return ExfilRGB(0.47, 1.00, 0.43);
    }
}
+ (UIColor*) exfilInk {
    switch ([self exfilSkin]) {
        case ExfilSkinClean: return UIColor.whiteColor;
        case ExfilSkinNeon:  return ExfilRGB(0.03, 0.03, 0.09);
        case ExfilSkinEmber: return ExfilRGB(0.12, 0.07, 0.03);
        default:             return ExfilRGB(0.08, 0.08, 0.06);
    }
}
+ (UIColor*) exfilSurface { return [self exfilSurfaceForSkin:[self exfilSkin]]; }
+ (UIColor*) exfilSurfaceWithAlpha:(CGFloat)alpha { return [[self exfilSurface] colorWithAlphaComponent:alpha]; }
+ (UIColor*) exfilBarColor { return [self exfilShade:0.78]; }
/// The skin's surface, darker (k < 1) or lighter (k > 1)
+ (UIColor*) exfilShade:(CGFloat)k {
    CGFloat r, g, b, a;
    [[self exfilSurface] getRed:&r green:&g blue:&b alpha:&a];
    return [UIColor colorWithRed:MIN(1, r * k) green:MIN(1, g * k) blue:MIN(1, b * k) alpha:1];
}
+ (CGFloat) exfilCorner { return 14; }
+ (CGFloat) exfilSmallCorner { return 9; }
+ (UIColor*) exfilHairline { return [UIColor colorWithWhite:1 alpha:0.10]; }
+ (UIColor*) exfilPanelColor { return [[self exfilShade:1.2] colorWithAlphaComponent:0.94]; }
+ (UIColor*) exfilLineColor { return [UIColor colorWithWhite:1 alpha:0.09]; }

static NSString* const kExfilBracketsName = @"ExfilBrackets";

+ (void) styleExfilPanel:(UIView*)view {
    view.backgroundColor = [self exfilPanelColor];
    view.layer.cornerRadius = [self exfilCorner];
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.layer.borderWidth = 0.75;
    view.layer.borderColor = [self exfilLineColor].CGColor;
    [self layoutExfilBrackets:view];
}

// Small L-shaped marks on each corner, like a scope or inventory frame
+ (void) layoutExfilBrackets:(UIView*)view {
    // Retired with the softer look: clear any marks left from before
    for (CALayer* layer in [view.layer.sublayers copy]) {
        if ([layer.name isEqualToString:kExfilBracketsName]) [layer removeFromSuperlayer];
    }
}

+ (void) legacyExfilBrackets:(UIView*)view {
    CAShapeLayer* marks = nil;
    for (CALayer* layer in view.layer.sublayers) {
        if ([layer.name isEqualToString:kExfilBracketsName]) marks = (CAShapeLayer*)layer;
    }
    if (marks == nil) {
        marks = [CAShapeLayer layer];
        marks.name = kExfilBracketsName;
        marks.fillColor = UIColor.clearColor.CGColor;
        marks.strokeColor = [[self exfilKhaki] colorWithAlphaComponent:0.75].CGColor;
        marks.lineWidth = 1.5;
        marks.lineCap = kCALineCapSquare;
        [view.layer addSublayer:marks];
    }
    CGRect b = view.bounds;
    CGFloat L = MIN(10, MIN(b.size.width, b.size.height) / 4), i = 0.75;
    UIBezierPath* p = [UIBezierPath bezierPath];
    CGFloat minX = CGRectGetMinX(b) + i, minY = CGRectGetMinY(b) + i, maxX = CGRectGetMaxX(b) - i, maxY = CGRectGetMaxY(b) - i;
    [p moveToPoint:CGPointMake(minX, minY + L)]; [p addLineToPoint:CGPointMake(minX, minY)]; [p addLineToPoint:CGPointMake(minX + L, minY)];
    [p moveToPoint:CGPointMake(maxX - L, minY)]; [p addLineToPoint:CGPointMake(maxX, minY)]; [p addLineToPoint:CGPointMake(maxX, minY + L)];
    [p moveToPoint:CGPointMake(maxX, maxY - L)]; [p addLineToPoint:CGPointMake(maxX, maxY)]; [p addLineToPoint:CGPointMake(maxX - L, maxY)];
    [p moveToPoint:CGPointMake(minX + L, maxY)]; [p addLineToPoint:CGPointMake(minX, maxY)]; [p addLineToPoint:CGPointMake(minX, maxY - L)];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    marks.frame = view.bounds;
    marks.path = p.CGPath;
    [CATransaction commit];
}

/// 1×1 colour image for square segmented-control backgrounds
+ (UIImage*) exfilSolidImage:(UIColor*)color {
    UIGraphicsImageRenderer* r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(1, 1)];
    return [r imageWithActions:^(UIGraphicsImageRendererContext* ctx) { [color setFill]; UIRectFill(CGRectMake(0, 0, 1, 1)); }];
}

static UIFont* ExfilSerif(CGFloat size, UIFontWeight weight) {
    UIFont* base = [UIFont systemFontOfSize:size weight:weight];
    UIFontDescriptor* d = [base.fontDescriptor fontDescriptorWithDesign:UIFontDescriptorSystemDesignSerif];
    return d ? [UIFont fontWithDescriptor:d size:size] : base;
}

static UIFont* ExfilWide(CGFloat size, UIFontWeight weight) {
    if (@available(iOS 16.0, *)) return [UIFont systemFontOfSize:size weight:weight width:UIFontWidthExpanded];
    return [UIFont systemFontOfSize:size weight:weight];
}

+ (UIFont*) exfilFontOfSize:(CGFloat)size skin:(ExfilSkin)skin {
    switch (skin) {
        case ExfilSkinClean: return [UIFont systemFontOfSize:size * 0.9 weight:UIFontWeightBold];
        case ExfilSkinNeon:  return ExfilWide(size * 0.8, UIFontWeightHeavy);
        case ExfilSkinEmber: return ExfilSerif(size * 0.94, UIFontWeightBold);
        default: {
            // Rajdhani (SIL Open Font License, bundled in Fonts/): narrow, square,
            // technical lettering in the spirit of Tarkov's UI
            UIFont* font = [UIFont fontWithName:@"Rajdhani-Bold" size:size * 1.06];
            return font ?: [UIFont systemFontOfSize:size weight:UIFontWeightHeavy];
        }
    }
}

+ (UIFont*) exfilFontOfSize:(CGFloat)size {
    return [self exfilFontOfSize:size skin:[self exfilSkin]];
}

+ (UIFont*) exfilBodyFontOfSize:(CGFloat)size {
    switch ([self exfilSkin]) {
        case ExfilSkinClean: return [UIFont systemFontOfSize:size * 0.92 weight:UIFontWeightMedium];
        case ExfilSkinNeon:  return [UIFont systemFontOfSize:size * 0.9 weight:UIFontWeightSemibold];
        case ExfilSkinEmber: return ExfilSerif(size * 0.94, UIFontWeightMedium);
        default: {
            UIFont* font = [UIFont fontWithName:@"Rajdhani-SemiBold" size:size * 1.06];
            return font ?: [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
        }
    }
}

+ (void) applyExfilThemeToWindow:(UIWindow*)window {
    window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    window.tintColor = [self exfilKhaki];
    [UINavigationBar appearance].tintColor = [self exfilKhaki];
    [UISwitch appearance].onTintColor = [self exfilKhaki];
    [UISegmentedControl appearance].selectedSegmentTintColor = [self exfilKhaki];
    [[UISegmentedControl appearance] setTitleTextAttributes:@{NSForegroundColorAttributeName: [self exfilInk],
                                                              NSFontAttributeName: [self exfilFontOfSize:16]}
                                                   forState:UIControlStateSelected];
    [[UISegmentedControl appearance] setTitleTextAttributes:@{NSForegroundColorAttributeName: [[self exfilBone] colorWithAlphaComponent:0.78],
                                                              NSFontAttributeName: [self exfilBodyFontOfSize:16]}
                                                   forState:UIControlStateNormal];
    [UISegmentedControl appearance].backgroundColor = UIColor.clearColor; // the square segment images below supply the fill
    // Boxy segments with hard edges instead of the rounded pill
    UISegmentedControl* seg = [UISegmentedControl appearance];
    [seg setBackgroundImage:[self exfilSolidImage:[UIColor colorWithWhite:1 alpha:0.045]] forState:UIControlStateNormal barMetrics:UIBarMetricsDefault];
    [seg setBackgroundImage:[self exfilSolidImage:[self exfilKhaki]] forState:UIControlStateSelected barMetrics:UIBarMetricsDefault];
    [seg setBackgroundImage:[self exfilSolidImage:[UIColor colorWithWhite:1 alpha:0.1]] forState:UIControlStateHighlighted barMetrics:UIBarMetricsDefault];
    [seg setDividerImage:[self exfilSolidImage:[self exfilLineColor]] forLeftSegmentState:UIControlStateNormal rightSegmentState:UIControlStateNormal barMetrics:UIBarMetricsDefault];
    [seg setDividerImage:[self exfilSolidImage:[self exfilLineColor]] forLeftSegmentState:UIControlStateSelected rightSegmentState:UIControlStateNormal barMetrics:UIBarMetricsDefault];
    [seg setDividerImage:[self exfilSolidImage:[self exfilLineColor]] forLeftSegmentState:UIControlStateNormal rightSegmentState:UIControlStateSelected barMetrics:UIBarMetricsDefault];
    [UISlider appearance].minimumTrackTintColor = [self exfilKhaki];
    [UISlider appearance].maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.12];
    // A small square-cornered slider knob instead of the round white pill
    UIGraphicsImageRenderer* thumbR = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(14, 26)];
    UIImage* thumb = [thumbR imageWithActions:^(UIGraphicsImageRendererContext* ctx) {
        UIBezierPath* body = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(1, 1, 12, 24) cornerRadius:2];
        [[self exfilBone] setFill];
        [body fill];
        [[UIColor colorWithWhite:0 alpha:0.35] setFill];
        UIRectFill(CGRectMake(5, 8, 1, 10)); UIRectFill(CGRectMake(8, 8, 1, 10)); // grip lines
    }];
    [[UISlider appearance] setThumbImage:thumb forState:UIControlStateNormal];
    [[UISlider appearance] setThumbImage:thumb forState:UIControlStateHighlighted];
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

+ (UIImage*) exfilGrid {
    // One stash-style cell: a faint square outline, tiled across the background
    static UIImage* grid;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGFloat cell = 34;
        UIGraphicsImageRenderer* r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(cell, cell)];
        grid = [r imageWithActions:^(UIGraphicsImageRendererContext* ctx) {
            [[UIColor colorWithWhite:1 alpha:0.035] setStroke];
            UIBezierPath* p = [UIBezierPath bezierPathWithRect:CGRectMake(0.5, 0.5, cell - 1, cell - 1)];
            p.lineWidth = 1;
            [p stroke];
            for (int k = 0; k < 40; k++) { // a little grain inside each cell
                [[UIColor colorWithWhite:(arc4random_uniform(2) ? 1 : 0) alpha:(arc4random_uniform(100) / 100.0) * 0.05] setFill];
                UIRectFill(CGRectMake(arc4random_uniform(cell), arc4random_uniform(cell), 1, 1));
            }
        }];
    });
    return grid;
}

+ (void) applyExfilBackgroundToView:(UIView*)view {
    // Clean near-black gradient. An empty pass-through view keeps the old
    // tag at the very back so cards still slot in above it.
    UIView* grainView = [[UIView alloc] initWithFrame:view.bounds];
    grainView.userInteractionEnabled = NO;
    grainView.tag = 7799; // Exfil background grain
    grainView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [view insertSubview:grainView atIndex:0];
    view.backgroundColor = [UIColor blackColor];

    CAGradientLayer* gradient = [CAGradientLayer layer];
    gradient.name = kExfilGradientName;
    gradient.colors = @[
        (id)[self exfilShade:1.4].CGColor,
        (id)[self exfilShade:0.78].CGColor,
        (id)[self exfilShade:0.35].CGColor,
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
// Sound plays on both the phone and the PC unless changed: switching the PC's
// sound away from its speakers surprised people.
+ (NSInteger) exfilAudioOutput {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    if (![d boolForKey:@"ExfilAudioBothDefaultApplied"]) {
        // One time, for everyone: move to "Phone + PC"
        [d setBool:YES forKey:@"ExfilAudioBothDefaultApplied"];
        [d setInteger:2 forKey:@"ExfilAudioOutput"];
    }
    return MIN(MAX([ExfilDefault(@"ExfilAudioOutput", @2) integerValue], 0), 2);
}
+ (void) setExfilAudioOutput:(NSInteger)value {
    [[NSUserDefaults standardUserDefaults] setInteger:value forKey:@"ExfilAudioOutput"];
    ExfilPhoneAudioMuted = value == 1;
}
+ (double) exfilStreamVolume { return MIN(MAX([ExfilDefault(@"ExfilStreamVolume", @1.0) doubleValue], 0), 5); }
+ (void) setExfilStreamVolume:(double)value {
    [[NSUserDefaults standardUserDefaults] setDouble:value forKey:@"ExfilStreamVolume"];
    ExfilPhoneVolume = [self exfilStreamVolume];
}
+ (BOOL) exfilMirrorPCScreen { return [ExfilDefault(@"ExfilMirrorPCScreen", @NO) boolValue]; }
+ (void) setExfilMirrorPCScreen:(BOOL)value { [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"ExfilMirrorPCScreen"]; }
// The PC's monitor is almost always 16:9; the PC scales its picture to fit
+ (CGSize) exfilMirrorStreamSize { return CGSizeMake(1920, 1080); }
+ (BOOL) exfilPortraitTrackpadEnabled { return [ExfilDefault(@"ExfilPortraitTrackpad", @YES) boolValue]; }
+ (void) setExfilPortraitTrackpadEnabled:(BOOL)value { [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"ExfilPortraitTrackpad"]; }
+ (BOOL) exfilPortraitZoom { return [ExfilDefault(@"ExfilPortraitZoom", @YES) boolValue]; }
+ (void) setExfilPortraitZoom:(BOOL)value { [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"ExfilPortraitZoom"]; }
+ (BOOL) exfilPictureInPicture { return [ExfilDefault(@"ExfilPictureInPicture", @YES) boolValue]; }
+ (void) setExfilPictureInPicture:(BOOL)value { [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"ExfilPictureInPicture"]; }
+ (BOOL) exfilPortraitButtonsScroll { return [ExfilDefault(@"ExfilPortraitButtonsScroll", @NO) boolValue]; }
+ (void) setExfilPortraitButtonsScroll:(BOOL)value { [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"ExfilPortraitButtonsScroll"]; }
+ (CGFloat) exfilPortraitTrayHeight {
    // Room for a row of buttons, plus the trackpad under them when it's on
    return [ExfilDefault(@"ExfilPortraitTrayHeight", @([self exfilPortraitTrackpadEnabled] ? 250.0 : 88.0)) doubleValue];
}
+ (void) setExfilPortraitTrayHeight:(CGFloat)value { [[NSUserDefaults standardUserDefaults] setDouble:value forKey:@"ExfilPortraitTrayHeight"]; }
+ (BOOL) exfilPortraitTrayCustom {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    if (![d boolForKey:@"ExfilTrayFitMigrated"]) {
        // One time: heights dragged before the tray learned to fit the picture
        // go, so everyone starts from the fitted size
        [d setBool:YES forKey:@"ExfilTrayFitMigrated"];
        [d removeObjectForKey:@"ExfilPortraitTrayHeight"];
    }
    return [d objectForKey:@"ExfilPortraitTrayHeight"] != nil;
}
+ (void) clearExfilPortraitTrayHeight { [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"ExfilPortraitTrayHeight"]; }
+ (CGFloat) exfilPortraitTrayMaxForScreenHeight:(CGFloat)screenHeight {
    // Leave at least about a quarter of the screen for the picture
    return MAX(78, screenHeight * 0.72);
}
+ (CGFloat) exfilPortraitTrayFitForWindowSize:(CGSize)size safeBottom:(CGFloat)safeBottom {
    if (![self exfilLandscape169] && ![self exfilMirrorPCScreen]) return 0;
    // The PC's picture is 16:9: full width, and the controls get everything under it
    CGFloat picture = ceil(size.width * 9.0 / 16.0);
    CGFloat h = floor(size.height - safeBottom - picture);
    return MIN(MAX(h, 78), [self exfilPortraitTrayMaxForScreenHeight:size.height]);
}
+ (CGFloat) exfilPortraitTrayHeightForWindowSize:(CGSize)size safeBottom:(CGFloat)safeBottom {
    CGFloat h = [self exfilPortraitTrayHeight];
    if (![self exfilPortraitTrayCustom]) {
        CGFloat fit = [self exfilPortraitTrayFitForWindowSize:size safeBottom:safeBottom];
        if (fit > 0) h = fit;
    }
    // At least one row of buttons
    return MIN(MAX(h, 78), [self exfilPortraitTrayMaxForScreenHeight:size.height]);
}
+ (CGSize) exfilStreamAreaForWindowSize:(CGSize)size safeBottom:(CGFloat)safeBottom {
#if !TARGET_OS_TV
    if (size.height > size.width && [self exfilPortraitTrayEnabled]) {
        size.height -= [self exfilPortraitTrayHeightForWindowSize:size safeBottom:safeBottom] + safeBottom;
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
            BOOL nowCellular = !wifi && (cell || nw_path_is_expensive(path));
            static BOOL seen = NO;
            BOOL changed = seen && nowCellular != sExfilCellular;
            seen = YES;
            sExfilCellular = nowCellular;
            if (changed) {
                // Let a running stream know (Wi-Fi to cellular mid-game, for example)
                dispatch_async(dispatch_get_main_queue(), ^{
                    [[NSNotificationCenter defaultCenter] postNotificationName:@"ExfilNetworkChanged" object:nil];
                });
            }
        });
        nw_path_monitor_start(monitor);
    });
}

+ (BOOL) exfilOnCellular { return sExfilCellular; }
+ (NSInteger) exfilCellularMode { return MIN(MAX([ExfilDefault(@"ExfilCellularMode", @1) integerValue], 0), 2); }
+ (void) setExfilCellularMode:(NSInteger)mode { [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:@"ExfilCellularMode"]; }

// Away from home: the stream goes to the PC's Tailscale (or internet) address
// rather than its address on the home network, e.g. on someone else's Wi-Fi
static volatile BOOL sExfilAway = NO;
static NSInteger sExfilSessionMode = -1;   // picked from the weak-connection banner, -1 = none

static BOOL ExfilIsHomeAddress(const struct sockaddr* sa) {
    if (sa->sa_family == AF_INET) {
        uint32_t a = ntohl(((const struct sockaddr_in*)sa)->sin_addr.s_addr);
        return (a & 0xFF000000) == 0x0A000000      // 10/8
            || (a & 0xFFF00000) == 0xAC100000      // 172.16/12
            || (a & 0xFFFF0000) == 0xC0A80000      // 192.168/16
            || (a & 0xFFFF0000) == 0xA9FE0000      // 169.254/16
            || (a & 0xFF000000) == 0x7F000000;     // 127/8
        // 100.64/10 is Tailscale (or a carrier's NAT): away
    }
    if (sa->sa_family == AF_INET6) {
        const uint8_t* b = ((const struct sockaddr_in6*)sa)->sin6_addr.s6_addr;
        static const uint8_t tailscale[6] = { 0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0 };   // fd7a:115c:a1e0::/48
        if (memcmp(b, tailscale, 6) == 0) return NO;
        return (b[0] & 0xFE) == 0xFC                     // fc00::/7 unique local
            || (b[0] == 0xFE && (b[1] & 0xC0) == 0x80);   // fe80::/10 link local
    }
    return NO;
}

+ (void) exfilSetStreamAddress:(NSString*)address {
    sExfilSessionMode = -1;
    NSString* host = address;
    // Strip a port: "[v6]:port" or "v4-or-name:port"
    if ([host hasPrefix:@"["]) {
        NSRange end = [host rangeOfString:@"]"];
        if (end.location != NSNotFound) host = [host substringWithRange:NSMakeRange(1, end.location - 1)];
    } else if ([host componentsSeparatedByString:@":"].count == 2) {
        host = [host componentsSeparatedByString:@":"][0];
    }
    if (host.length == 0 || [host.lowercaseString hasSuffix:@".local"]) {
        sExfilAway = NO;
        return;
    }
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host.UTF8String, NULL, &hints, &res) != 0 || res == NULL) {
        sExfilAway = NO;   // can't tell: keep full quality
        return;
    }
    sExfilAway = !ExfilIsHomeAddress(res->ai_addr);
    freeaddrinfo(res);
}

+ (BOOL) exfilAway { return sExfilAway; }

+ (BOOL) exfilIsTailscaleAddress:(NSString*)address {
    if (address.length == 0) return NO;
    NSString* host = [self addressPortStringToAddress:address] ?: address;
    struct in_addr v4;
    if (inet_pton(AF_INET, host.UTF8String, &v4) == 1) {
        return (ntohl(v4.s_addr) & 0xFFC00000) == 0x64400000;   // 100.64.0.0/10
    }
    return [host.lowercaseString hasPrefix:@"fd7a:115c:a1e0:"];
}

+ (BOOL) exfilIsHomeAddress:(NSString*)address {
    if (address.length == 0) return NO;
    NSString* host = [self addressPortStringToAddress:address] ?: address;
    struct in_addr v4;
    if (inet_pton(AF_INET, host.UTF8String, &v4) != 1) return NO;
    uint32_t a = ntohl(v4.s_addr);
    return (a & 0xFF000000) == 0x0A000000 || (a & 0xFFF00000) == 0xAC100000 || (a & 0xFFFF0000) == 0xC0A80000;
}

+ (BOOL) exfilCanReach:(NSString*)addressPort timeoutMs:(int)timeoutMs {
    NSString* host = [self addressPortStringToAddress:addressPort];
    unsigned short port = [self addressPortStringToPort:addressPort] ?: 47989;
    if (host.length == 0) return NO;
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_flags = AI_NUMERICHOST;
    if (getaddrinfo(host.UTF8String, [NSString stringWithFormat:@"%u", port].UTF8String, &hints, &res) != 0 || res == NULL) return NO;
    BOOL ok = NO;
    int fd = socket(res->ai_family, SOCK_STREAM, 0);
    if (fd >= 0) {
        int on = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
        int r = connect(fd, res->ai_addr, res->ai_addrlen);
        if (r == 0) {
            ok = YES;
        } else if (errno == EINPROGRESS) {
            struct pollfd p = { .fd = fd, .events = POLLOUT };
            if (poll(&p, 1, timeoutMs) == 1) {
                int err = 0; socklen_t len = sizeof(err);
                ok = getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0 && err == 0;
            }
        }
        close(fd);
    }
    freeaddrinfo(res);
    return ok;
}

+ (double) exfilMouseSensitivity { return MIN(MAX([ExfilDefault(@"ExfilMouseSensitivity", @1.0) doubleValue], 0.2), 4.0); }
+ (void) setExfilMouseSensitivity:(double)value { [[NSUserDefaults standardUserDefaults] setDouble:value forKey:@"ExfilMouseSensitivity"]; }
+ (NSInteger) exfilAwayMode { return MIN(MAX([ExfilDefault(@"ExfilAwayMode", @1) integerValue], 0), 2); }
+ (void) setExfilAwayMode:(NSInteger)mode { [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:@"ExfilAwayMode"]; }
+ (void) setExfilSessionMode:(NSInteger)mode { sExfilSessionMode = mode; }

+ (NSInteger) exfilLightMode {
    if (sExfilSessionMode >= 0) return sExfilSessionMode;
    if (sExfilCellular) return [self exfilCellularMode];
    if (sExfilAway) return [self exfilAwayMode];
    return 0;
}
+ (BOOL) exfilAutoQuality { return [ExfilDefault(@"ExfilAutoQuality", @YES) boolValue]; }
+ (void) setExfilAutoQuality:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"ExfilAutoQuality"]; }
+ (BOOL) exfilLightModeActive { return [self exfilLightMode] > 0; }
+ (int) exfilLightBitrateKbps {
    // Cellular gets lower caps than Wi-Fi away from home: a phone's uplink and the carrier's
    // buffers turn a 20 Mbps burst of frames into latency spikes long before the link is "full"
    switch ([self exfilLightMode]) {
        case 1: return sExfilCellular ? 12000 : 20000;  // balanced
        case 2: return sExfilCellular ? 6000 : 10000;   // light
        default: return 0;
    }
}

// A cap the user chose from a speed test ("Use this"), kept for 12 hours and only for the
// kind of network it was measured on (cellular, or Wi-Fi away from home)
static NSString* ExfilSpeedCapKey(void) { return sExfilCellular ? @"ExfilSpeedCapCell" : @"ExfilSpeedCapAway"; }
+ (int) exfilSpeedCapKbps {
    if (!sExfilCellular && !sExfilAway) return 0;
    NSDictionary* saved = [[NSUserDefaults standardUserDefaults] dictionaryForKey:ExfilSpeedCapKey()];
    NSDate* at = saved[@"at"];
    int kbps = [saved[@"kbps"] intValue];
    if (![at isKindOfClass:[NSDate class]] || -[at timeIntervalSinceNow] > 12 * 3600 || kbps <= 0) return 0;
    return MAX(kbps, 2000);
}
+ (void) setExfilSpeedCapKbps:(int)kbps {
    if (!sExfilCellular && !sExfilAway) return;
    [[NSUserDefaults standardUserDefaults] setObject:@{ @"kbps": @(kbps), @"at": [NSDate date] } forKey:ExfilSpeedCapKey()];
}

+ (BOOL) exfilLandscape169 { return [ExfilDefault(@"ExfilLandscape169", @YES) boolValue]; }
+ (void) setExfilLandscape169:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"ExfilLandscape169"]; }
+ (BOOL) exfilAutoFadeControls { return [ExfilDefault(@"ExfilAutoFade", @YES) boolValue]; }
+ (void) setExfilAutoFadeControls:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"ExfilAutoFade"]; }

+ (double) exfilLookSensitivity { return MIN(MAX([ExfilDefault(@"ExfilLookSensitivity", @1.0) doubleValue], 0.3), 3.0); }
+ (void) setExfilLookSensitivity:(double)value { [[NSUserDefaults standardUserDefaults] setDouble:value forKey:@"ExfilLookSensitivity"]; }

+ (void) exfilImpact:(UIImpactFeedbackStyle)style {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self exfilImpact:style]; });
        return;
    }
    if ([self exfilHapticsEnabled]) {
        // One prepared generator per style: making a new one for every fire or aim press
        // costs main-thread time and leaves the Taptic Engine cold, so the tap lands late
        static NSMutableDictionary<NSNumber*, UIImpactFeedbackGenerator*>* generators;
        if (generators == nil) generators = [NSMutableDictionary dictionary];
        UIImpactFeedbackGenerator* g = generators[@(style)];
        if (g == nil) {
            g = [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
            generators[@(style)] = g;
        }
        [g impactOccurred];
        [g prepare];
    }
}

#pragma mark Make it yours

NSString* const ExfilLookChangedNotification = @"ExfilLookChanged";

static void ExfilLookChanged(void) {
    [[NSNotificationCenter defaultCenter] postNotificationName:ExfilLookChangedNotification object:nil];
}
static void ExfilSetDouble(NSString* key, double v) { [[NSUserDefaults standardUserDefaults] setDouble:v forKey:key]; ExfilLookChanged(); }
static void ExfilSetInteger(NSString* key, NSInteger v) { [[NSUserDefaults standardUserDefaults] setInteger:v forKey:key]; ExfilLookChanged(); }
static double ExfilClampedDouble(NSString* key, double fallback, double lo, double hi) {
    return MIN(MAX([ExfilDefault(key, @(fallback)) doubleValue], lo), hi);
}
static NSInteger ExfilClampedInteger(NSString* key, NSInteger fallback, NSInteger lo, NSInteger hi) {
    return MIN(MAX([ExfilDefault(key, @(fallback)) integerValue], lo), hi);
}

+ (UIColor*) exfilCustomAccent {
    NSArray* rgb = [[NSUserDefaults standardUserDefaults] arrayForKey:@"ExfilCustomAccent"];
    if (rgb.count != 3) return nil;
    return [UIColor colorWithRed:[rgb[0] doubleValue] green:[rgb[1] doubleValue] blue:[rgb[2] doubleValue] alpha:1];
}
+ (void) setExfilCustomAccent:(UIColor*)color {
    CGFloat r, g, b, a;
    if (color != nil && [color getRed:&r green:&g blue:&b alpha:&a]) {
        [[NSUserDefaults standardUserDefaults] setObject:@[@(MIN(MAX(r, 0), 1)), @(MIN(MAX(g, 0), 1)), @(MIN(MAX(b, 0), 1))] forKey:@"ExfilCustomAccent"];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"ExfilCustomAccent"];
    }
    ExfilLookChanged();
}
+ (double) exfilPadOpacity { return ExfilClampedDouble(@"ExfilPadOpacity", 1.0, 0.25, 1.0); }
+ (void) setExfilPadOpacity:(double)v { ExfilSetDouble(@"ExfilPadOpacity", v); }
+ (double) exfilPadScale { return ExfilClampedDouble(@"ExfilPadScale", 1.0, 0.7, 1.4); }
+ (void) setExfilPadScale:(double)v { ExfilSetDouble(@"ExfilPadScale", v); }
+ (NSInteger) exfilPadStyle { return ExfilClampedInteger(@"ExfilPadStyle", 0, 0, 2); }
+ (void) setExfilPadStyle:(NSInteger)v { ExfilSetInteger(@"ExfilPadStyle", v); }
+ (double) exfilDockOpacity { return ExfilClampedDouble(@"ExfilDockOpacity", 1.0, 0.35, 1.0); }
+ (void) setExfilDockOpacity:(double)v { ExfilSetDouble(@"ExfilDockOpacity", v); }
+ (NSInteger) exfilDockSize { return ExfilClampedInteger(@"ExfilDockSize", 1, 0, 2); }
+ (void) setExfilDockSize:(NSInteger)v { ExfilSetInteger(@"ExfilDockSize", v); }
+ (NSInteger) exfilHudTextSize { return ExfilClampedInteger(@"ExfilHudTextSize", 1, 0, 2); }
+ (void) setExfilHudTextSize:(NSInteger)v { ExfilSetInteger(@"ExfilHudTextSize", v); }
+ (double) exfilStashOpacity { return ExfilClampedDouble(@"ExfilStashOpacity", 1.0, 0.15, 1.0); }
+ (void) setExfilStashOpacity:(double)v { ExfilSetDouble(@"ExfilStashOpacity", v); }
+ (BOOL) exfilStashOpacityChosen { return [[NSUserDefaults standardUserDefaults] objectForKey:@"ExfilStashOpacity"] != nil; }
+ (double) exfilStripOpacity { return ExfilClampedDouble(@"ExfilStripOpacity", 1.0, 0.15, 1.0); }
+ (void) setExfilStripOpacity:(double)v { ExfilSetDouble(@"ExfilStripOpacity", v); }
+ (BOOL) exfilStripOpacityChosen { return [[NSUserDefaults standardUserDefaults] objectForKey:@"ExfilStripOpacity"] != nil; }
+ (void) resetExfilStashOpacities {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"ExfilStashOpacity"];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"ExfilStripOpacity"];
    ExfilLookChanged();
}
+ (double) exfilHudOpacity { return ExfilClampedDouble(@"ExfilHudOpacity", 1.0, 0.35, 1.0); }
+ (void) setExfilHudOpacity:(double)v { ExfilSetDouble(@"ExfilHudOpacity", v); }
+ (NSInteger) exfilHudCorner { return ExfilClampedInteger(@"ExfilHudCorner", 0, 0, 2); }
+ (void) setExfilHudCorner:(NSInteger)v {
    // A corner pick replaces wherever it was dragged to
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"exfilHudPositionUpright"];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"exfilHudPositionSideways"];
    ExfilSetInteger(@"ExfilHudCorner", v);
}
+ (NSInteger) exfilStripSide { return ExfilClampedInteger(@"ExfilStripSide", 0, 0, 1); }
+ (void) setExfilStripSide:(NSInteger)v { ExfilSetInteger(@"ExfilStripSide", v); }
+ (NSInteger) exfilStripLength { return ExfilClampedInteger(@"ExfilStripLength", 1, 0, 2); }
+ (void) setExfilStripLength:(NSInteger)v { ExfilSetInteger(@"ExfilStripLength", v); }
+ (NSInteger) exfilMacroStyle { return ExfilClampedInteger(@"ExfilMacroStyle", 0, 0, 2); }
+ (void) setExfilMacroStyle:(NSInteger)v { ExfilSetInteger(@"ExfilMacroStyle", v); }
+ (NSInteger) exfilMacroTextSize { return ExfilClampedInteger(@"ExfilMacroTextSize", 1, 0, 2); }
+ (void) setExfilMacroTextSize:(NSInteger)v { ExfilSetInteger(@"ExfilMacroTextSize", v); }

static NSURL* ExfilTrackpadImageURL(void) {
    NSURL* dir = [[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"Exfil"];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir URLByAppendingPathComponent:@"trackpad-background.jpg"];
}
static UIImage* sExfilTrackpadImage;
static BOOL sExfilTrackpadImageLoaded;
+ (UIImage*) exfilTrackpadImage {
    if (!sExfilTrackpadImageLoaded) {
        sExfilTrackpadImageLoaded = YES;
        NSData* data = [NSData dataWithContentsOfURL:ExfilTrackpadImageURL()];
        sExfilTrackpadImage = data != nil ? [UIImage imageWithData:data] : nil;
    }
    return sExfilTrackpadImage;
}
+ (void) setExfilTrackpadImage:(UIImage*)image {
    NSURL* url = ExfilTrackpadImageURL();
    if (image == nil) {
        [NSFileManager.defaultManager removeItemAtURL:url error:nil];
        sExfilTrackpadImage = nil;
    } else {
        // Shrink big photos: the pad is at most a few hundred points across
        CGFloat longest = MAX(image.size.width, image.size.height);
        CGFloat k = longest > 1600 ? 1600 / longest : 1;
        CGSize size = CGSizeMake(round(image.size.width * k), round(image.size.height * k));
        UIGraphicsImageRendererFormat* format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = 1;
        UIImage* small = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext* ctx) {
            [image drawInRect:CGRectMake(0, 0, size.width, size.height)];
        }];
        [UIImageJPEGRepresentation(small, 0.85) writeToURL:url atomically:YES];
        sExfilTrackpadImage = small;
    }
    sExfilTrackpadImageLoaded = YES;
    ExfilLookChanged();
}
+ (double) exfilTrackpadDim { return ExfilClampedDouble(@"ExfilTrackpadDim", 0.45, 0, 0.85); }
+ (void) setExfilTrackpadDim:(double)v { ExfilSetDouble(@"ExfilTrackpadDim", v); }
+ (BOOL) exfilTrackpadLabels { return [ExfilDefault(@"ExfilTrackpadLabels", @YES) boolValue]; }
+ (void) setExfilTrackpadLabels:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"ExfilTrackpadLabels"]; ExfilLookChanged(); }

+ (void) resetExfilLook {
    for (NSString* key in @[@"ExfilCustomAccent", @"ExfilPadOpacity", @"ExfilPadScale", @"ExfilPadStyle",
                            @"ExfilDockOpacity", @"ExfilDockSize", @"ExfilHudTextSize", @"ExfilHudOpacity",
                            @"ExfilStashOpacity", @"ExfilStripOpacity",
                            @"ExfilHudCorner", @"ExfilStripSide", @"ExfilStripLength", @"ExfilMacroStyle",
                            @"ExfilMacroTextSize", @"ExfilTrackpadDim", @"ExfilTrackpadLabels"]) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:key];
    }
    [self setExfilTrackpadImage:nil];   // posts the change
}

+ (void) exfilSelectionTick {
    if ([self exfilHapticsEnabled]) {
        [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    }
}
#endif

#if !TARGET_OS_TV
static NSString* const ExfilReportAddress = @"exfilsupport@gmail.com";
static void (^exfilReportMailClosed)(MFMailComposeResult result);

static UIViewController* ExfilTopController(void) {
    UIWindow* found = nil;
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        // Not the external monitor's. By content: a restored session's role is another string object
        if (![scene isKindOfClass:[UIWindowScene class]] ||
            ![scene.session.role isEqualToString:UIWindowSceneSessionRoleApplication]) continue;
        for (UIWindow* window in ((UIWindowScene*)scene).windows) {
            if (window.rootViewController == nil || window.hidden || window.windowLevel != UIWindowLevelNormal) continue;
            if (found == nil || window.isKeyWindow) found = window;
        }
    }
    UIViewController* top = found.rootViewController;
    for (UIViewController* next; (next = top.presentedViewController) != nil && !next.isBeingDismissed; ) top = next;
    return top;
}

/// What goes above the log
+ (NSString*) exfilReportHeader:(NSString*)title message:(NSString*)message details:(NSString*)details {
    NSDictionary* info = [NSBundle mainBundle].infoDictionary;
    struct utsname machine;
    uname(&machine);
    CGSize window = ExfilTopController().view.bounds.size;
    NSMutableArray<NSString*>* lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"%@: %@", title, message]];
    [lines addObject:@""];
    [lines addObject:[NSString stringWithFormat:@"Exfil %@ (%@)", info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"]]];
    [lines addObject:[NSString stringWithFormat:@"%s, %@ %@, app at %.0f×%.0f", machine.machine,
                      [UIDevice currentDevice].systemName, [UIDevice currentDevice].systemVersion, window.width, window.height]];
    [lines addObject:[NSString stringWithFormat:@"Network: %@%@", [Utils exfilOnCellular] ? @"cellular" : @"Wi-Fi or cable",
                      [Utils isActiveNetworkVPN] ? @", VPN on" : @""]];
    if (details.length > 0) [lines addObject:details];
    return ExfilReportRedact([lines componentsJoinedByString:@"\n"]);
}

/// An email to us with the report attached, or the share sheet where Mail isn't set up
+ (void) exfilShareReport:(NSString*)header done:(void (^)(void))done {
    void (^finish)(void) = ^{ if (done != nil) done(); };
    UIViewController* from = ExfilTopController();
    NSURL* file = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:@"Exfil report.txt"];
    NSString* text = [NSString stringWithFormat:@"%@\n\n%@\n", header, [ExfilReportLines() componentsJoinedByString:@"\n"]];
    NSError* error = nil;
    if (from == nil || ![text writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        Log(LOG_E, @"Couldn't offer the report: %@", from == nil ? @"no screen to show it on" : error);
        finish();
        return;
    }
    if (![MFMailComposeViewController canSendMail]) {
        [Utils exfilShareReportFile:file from:from finish:finish];
        return;
    }
    MFMailComposeViewController* mail = [[MFMailComposeViewController alloc] init];
    mail.mailComposeDelegate = (id<MFMailComposeViewControllerDelegate>)self;
    [mail setToRecipients:@[ExfilReportAddress]];
    [mail setSubject:[NSString stringWithFormat:@"Exfil report: %@", [header componentsSeparatedByString:@"\n"].firstObject]];
    [mail setMessageBody:@"What were you doing when it happened?\n\n\n" isHTML:NO];
    [mail addAttachmentData:[text dataUsingEncoding:NSUTF8StringEncoding] mimeType:@"text/plain" fileName:file.lastPathComponent];
    exfilReportMailClosed = ^(MFMailComposeResult result) {
        if (result == MFMailComposeResultFailed) [Utils exfilShareReportFile:file from:from finish:finish];
        else finish();
    };
    [from presentViewController:mail animated:YES completion:nil];
}

+ (void) mailComposeController:(MFMailComposeViewController*)mail didFinishWithResult:(MFMailComposeResult)result error:(NSError*)error {
    if (error != nil) Log(LOG_E, @"Couldn't email the report: %@", error);
    void (^closed)(MFMailComposeResult) = exfilReportMailClosed;
    exfilReportMailClosed = nil;
    [mail dismissViewControllerAnimated:YES completion:^{ if (closed != nil) closed(result); }];
}

+ (void) exfilShareReportFile:(NSURL*)file from:(UIViewController*)from finish:(void (^)(void))finish {
    // The text says where to send it, as the sheet can't fill in an address
    NSString* to = [NSString stringWithFormat:@"Exfil report, for %@", ExfilReportAddress];
    UIActivityViewController* share = [[UIActivityViewController alloc] initWithActivityItems:@[to, file] applicationActivities:nil];
    share.popoverPresentationController.sourceView = from.view;
    share.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(from.view.bounds), CGRectGetMidY(from.view.bounds), 1, 1);
    share.popoverPresentationController.permittedArrowDirections = 0;
    __weak UIActivityViewController* weakShare = share;
    share.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray* items, NSError* shareError) {
        // Backing out of one app leaves the sheet up
        if (type == nil || completed || weakShare.presentingViewController == nil) finish();
    };
    [from presentViewController:share animated:YES completion:nil];
}
#endif

+ (void) addReportOptionToDialog:(UIAlertController*)dialog details:(NSString*)details done:(void (^)(void))done {
#if !TARGET_OS_TV
    // tvOS has nowhere to share to
    NSString* title = dialog.title ?: @"";
    NSString* message = dialog.message ?: @"";
    [dialog addAction:[UIAlertAction actionWithTitle:@"Report" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        NSString* header = [Utils exfilReportHeader:title message:message details:details];
        [Utils exfilShareReport:header done:done];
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

#if !TARGET_OS_TV
#include <Limelight.h>
#include <pthread.h>

static pthread_mutex_t exfilPtrLock = PTHREAD_MUTEX_INITIALIZER;
static BOOL exfilPtrFollow;
static double exfilPtrX, exfilPtrY, exfilPtrZoom = 1;
static int exfilPtrW, exfilPtrH;
static void (^exfilPtrMoved)(CGPoint);

void ExfilPointerFollowBegin(int streamWidth, int streamHeight, CGPoint start, double zoom, void (^moved)(CGPoint position))
{
    if (streamWidth <= 0 || streamHeight <= 0) return;
    pthread_mutex_lock(&exfilPtrLock);
    exfilPtrFollow = YES;
    exfilPtrW = streamWidth;
    exfilPtrH = streamHeight;
    exfilPtrX = MIN(MAX(start.x, 0), 1);
    exfilPtrY = MIN(MAX(start.y, 0), 1);
    exfilPtrZoom = MAX(zoom, 1);
    exfilPtrMoved = [moved copy];
    short sx = (short)lround(exfilPtrX * (exfilPtrW - 1)), sy = (short)lround(exfilPtrY * (exfilPtrH - 1));
    pthread_mutex_unlock(&exfilPtrLock);
    // Put the PC's pointer where the zoomed view is looking
    LiSendMousePositionEvent(sx, sy, (short)streamWidth, (short)streamHeight);
}

void ExfilPointerFollowSetZoom(double zoom)
{
    pthread_mutex_lock(&exfilPtrLock);
    exfilPtrZoom = MAX(zoom, 1);
    pthread_mutex_unlock(&exfilPtrLock);
}

void ExfilPointerFollowEnd(void)
{
    pthread_mutex_lock(&exfilPtrLock);
    exfilPtrFollow = NO;
    exfilPtrMoved = nil;
    pthread_mutex_unlock(&exfilPtrLock);
}

BOOL ExfilPointerFollowing(void)
{
    pthread_mutex_lock(&exfilPtrLock);
    BOOL on = exfilPtrFollow;
    pthread_mutex_unlock(&exfilPtrLock);
    return on;
}

static void ExfilMouseMove(int dx, int dy, BOOL scaleByZoom)
{
    pthread_mutex_lock(&exfilPtrLock);
    if (!exfilPtrFollow) {
        pthread_mutex_unlock(&exfilPtrLock);
        LiSendMouseMoveEvent((short)dx, (short)dy);
        return;
    }
    double k = scaleByZoom ? 1.0 / exfilPtrZoom : 1.0;
    exfilPtrX = MIN(MAX(exfilPtrX + dx * k / exfilPtrW, 0), 1);
    exfilPtrY = MIN(MAX(exfilPtrY + dy * k / exfilPtrH, 0), 1);
    CGPoint p = CGPointMake(exfilPtrX, exfilPtrY);
    int w = exfilPtrW, h = exfilPtrH;
    void (^moved)(CGPoint) = exfilPtrMoved;
    pthread_mutex_unlock(&exfilPtrLock);

    LiSendMousePositionEvent((short)lround(p.x * (w - 1)), (short)lround(p.y * (h - 1)), (short)w, (short)h);
    if (moved != nil) {
        dispatch_async(dispatch_get_main_queue(), ^{ moved(p); });
    }
}

void ExfilSendMouseMove(int dx, int dy) { ExfilMouseMove(dx, dy, YES); }
void ExfilSendMouseMoveInView(int dx, int dy) { ExfilMouseMove(dx, dy, NO); }
#endif
