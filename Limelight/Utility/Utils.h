//
//  Utils.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>

// Set while the sound plays on the PC only: the phone drops the audio it receives
extern volatile BOOL ExfilPhoneAudioMuted;
// The stream's volume on this phone (see exfilStreamVolume), read by the audio thread
extern volatile float ExfilPhoneVolume;
// Exfil: the stream is being held in the background (picture in picture closed):
// drop its sound so it doesn't play over whatever the person switched to
extern volatile BOOL ExfilAudioHeld;
// Exfil: a stream held in the background ran out of time and ended; coming back
// to the app rejoins it straight away
extern NSNotificationName const ExfilStreamHoldEndedNotification;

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
// Exfil: a Report button that gathers what's needed to fix the error `dialog` shows, and
// starts an email to us with it (the share sheet if Mail is not set up). `details` adds lines about the stream. `done` runs
// when they're finished, as the dialog's OK would.
+ (void) addReportOptionToDialog:(UIAlertController*)dialog details:(NSString*)details done:(void (^)(void))done;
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
// portrait: the device is upright (the stream area above the tray can still be
// wider than tall, but it isn't a 16:9 game screen, so it keeps its own pixels)
+ (CGSize) streamSizeForBounds:(CGSize)points scale:(CGFloat)scale portrait:(BOOL)portrait;
+ (NSInteger) exfilResolutionChoice;     // 0 = 720p, 1 = 1080p, 2 = native (default)
+ (void) setExfilResolutionChoice:(NSInteger)choice;

#if !TARGET_OS_TV
// Exfil's look: dark olive-black, worn khaki, a green flare accent.
// Skins: the whole look (accent, text, surfaces, lettering) follows the chosen one
typedef NS_ENUM(NSInteger, ExfilSkin) {
    ExfilSkinTactical = 0,   // olive and khaki, stencil lettering: Tarkov, shooters, survival
    ExfilSkinClean,          // graphite and blue, SF lettering: remote work, everyday PC use
    ExfilSkinNeon,           // indigo and cyan, wide lettering: racing, arcade, competitive
    ExfilSkinEmber,          // warm umber and amber, serif lettering: RPGs, fantasy, adventure
};
extern NSString* const ExfilSkinChangedNotification;
+ (ExfilSkin) exfilSkin;                     // the look in effect: the game's while streaming, else the usual one
+ (ExfilSkin) exfilHomeSkin;                 // the usual look, chosen in Settings
+ (void) setExfilSkin:(ExfilSkin)skin;       // sets the usual look and rebuilds the app in it
// Skins per game: a tile can have its own look, picked by hand or matched from its name
+ (BOOL) exfilSkinMatchGames;                // default YES
+ (void) setExfilSkinMatchGames:(BOOL)on;
+ (NSInteger) exfilChosenSkinForApp:(NSString*)appName;           // -1 = automatic
+ (void) setExfilChosenSkin:(NSInteger)skin forApp:(NSString*)appName;
+ (NSInteger) exfilGuessedSkinForApp:(NSString*)appName;          // -1 = no idea
+ (ExfilSkin) exfilSkinForApp:(NSString*)appName;                 // what a stream of this app will look like
+ (void) setExfilSessionSkin:(NSInteger)skin;                     // -1 clears; doesn't rebuild the app
+ (NSInteger) exfilSkinCount;
+ (NSString*) exfilSkinName:(ExfilSkin)skin;
+ (NSString*) exfilSkinDetail:(ExfilSkin)skin;
+ (UIColor*) exfilAccentForSkin:(ExfilSkin)skin;
+ (UIColor*) exfilTextForSkin:(ExfilSkin)skin;
+ (UIColor*) exfilSurfaceForSkin:(ExfilSkin)skin;
+ (UIFont*) exfilFontOfSize:(CGFloat)size skin:(ExfilSkin)skin;
+ (UIColor*) exfilInk;                                     // text and icons on the accent colour
+ (UIColor*) exfilBarColor;                                // darkest bars and backdrops
+ (UIColor*) exfilSurface;                                 // base of trays, sheets and panels
+ (UIColor*) exfilSurfaceWithAlpha:(CGFloat)alpha;
+ (UIColor*) exfilKhaki;                                   // the skin's accent
+ (UIColor*) exfilBone;
+ (UIColor*) exfilFlare;
+ (UIFont*) exfilFontOfSize:(CGFloat)size;      // Rajdhani Bold
+ (UIFont*) exfilBodyFontOfSize:(CGFloat)size;  // Rajdhani SemiBold
+ (void) applyExfilThemeToWindow:(UIWindow*)window;
+ (void) styleExfilNavigationBar:(UINavigationBar*)bar;
+ (void) applyExfilBackgroundToView:(UIView*)view;
+ (void) layoutExfilBackgroundInView:(UIView*)view;
+ (UIImage*) exfilTintedImage:(UIImage*)image;
// Tarkov-style panels: near-square corners, thin hard borders, corner brackets
+ (CGFloat) exfilCorner;                                   // panels and cards
+ (CGFloat) exfilSmallCorner;                              // buttons and chips
+ (UIColor*) exfilHairline;                                // resting button outline
+ (UIColor*) exfilShade:(CGFloat)k;                    // the surface colour, lighter (>1) or darker (<1)
+ (UIColor*) exfilPanelColor;                              // flat dark panel fill
+ (UIColor*) exfilLineColor;                               // thin panel border
+ (void) styleExfilPanel:(UIView*)view;                    // fill, border, corners and brackets
+ (void) layoutExfilBrackets:(UIView*)view;                // call when the panel's size changes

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
+ (BOOL) exfilLandscape169;             // 16:9 standard resolution in landscape; default YES
+ (void) setExfilLandscape169:(BOOL)on;
// Cellular: lighter streams so a cellular link doesn't queue up and lag
+ (void) exfilStartNetworkMonitor;
+ (BOOL) exfilOnCellular;
+ (NSInteger) exfilCellularMode;          // 0 = full quality, 1 = balanced, 2 = light; default 1
// Portrait buttons: a tray of bindable buttons under the stream in portrait
+ (BOOL) exfilPortraitTrayEnabled;         // default YES
+ (void) setExfilPortraitTrayEnabled:(BOOL)value;
// Where the game's sound plays: 0 phone (PC goes quiet), 1 PC only, 2 both
+ (NSInteger) exfilAudioOutput;
+ (double) exfilStreamVolume;            // the PC's sound on this phone only, 0 ... 5, default 1
+ (void) setExfilStreamVolume:(double)value;
+ (void) setExfilAudioOutput:(NSInteger)value;
// Mirror the PC's own screen instead of giving the phone a screen of its
// own: nothing on the PC changes, so a game you're playing there keeps running smoothly
+ (BOOL) exfilMirrorPCScreen;
+ (void) setExfilMirrorPCScreen:(BOOL)value;
+ (CGSize) exfilMirrorStreamSize;
+ (BOOL) exfilPortraitTrackpadEnabled;     // trackpad under the portrait buttons; default YES
+ (void) setExfilPortraitTrackpadEnabled:(BOOL)value;
+ (BOOL) exfilPortraitZoom;               // pinch to zoom the picture when upright, in trackpad mode too; default YES
+ (void) setExfilPortraitZoom:(BOOL)value;
+ (BOOL) exfilPictureInPicture;           // keep the stream in a small window after swiping home; default YES
+ (void) setExfilPictureInPicture:(BOOL)value;
+ (BOOL) exfilPortraitButtonsScroll;      // extra buttons scroll sideways in one row (trackpad keeps its size); default NO = new rows
+ (void) setExfilPortraitButtonsScroll:(BOOL)value;
+ (CGFloat) exfilPortraitTrayHeight;       // height of the button area (excluding the home-indicator inset)
+ (void) setExfilPortraitTrayHeight:(CGFloat)value;
+ (CGFloat) exfilPortraitTrayMaxForScreenHeight:(CGFloat)screenHeight;
/// The tray height that leaves exactly a 16:9 picture above it (0 in "match screen" shape)
+ (CGFloat) exfilPortraitTrayFitForWindowSize:(CGSize)size safeBottom:(CGFloat)safeBottom;
/// The tray height to use: the one dragged to, else the one that fits the picture; clamped
+ (CGFloat) exfilPortraitTrayHeightForWindowSize:(CGSize)size safeBottom:(CGFloat)safeBottom;
+ (BOOL) exfilPortraitTrayCustom;          // the bar was dragged away from the fitted height
+ (void) clearExfilPortraitTrayHeight;     // back to fitting the picture
/// The part of the window the stream picture gets: all of it, minus the tray in portrait
+ (CGSize) exfilStreamAreaForWindowSize:(CGSize)size safeBottom:(CGFloat)safeBottom;
+ (void) setExfilCellularMode:(NSInteger)mode;
// Away from home (streaming to the PC's Tailscale/internet address, not its home address)
+ (void) exfilSetStreamAddress:(NSString*)address;   // call when a stream starts
+ (BOOL) exfilAway;
+ (NSInteger) exfilAwayMode;              // 0 = full quality, 1 = balanced, 2 = light; default 1
+ (void) setExfilAwayMode:(NSInteger)mode;
// The quality in effect for this stream: the weak-connection banner's pick,
// else the cellular choice on cellular, else the away choice away from home
+ (NSInteger) exfilLightMode;
+ (void) setExfilSessionMode:(NSInteger)mode;
+ (BOOL) exfilAutoQuality;                 // lower the bitrate by itself when the connection falls behind; default YES
+ (void) setExfilAutoQuality:(BOOL)on;
+ (BOOL) exfilLightModeActive;            // a lighter mode is in effect
+ (int) exfilLightBitrateKbps;            // cap for that mode (0 = no cap)
+ (int) exfilSpeedCapKbps;                // cap picked from a speed test for this kind of network (0 = none)
+ (void) setExfilSpeedCapKbps:(int)kbps;
+ (BOOL) exfilAutoFadeControls;          // default YES
+ (void) setExfilAutoFadeControls:(BOOL)on;
+ (BOOL) exfilIsTailscaleAddress:(NSString*)address;   // 100.64/10 or fd7a:115c:a1e0::/48, port optional
+ (BOOL) exfilIsHomeAddress:(NSString*)address;        // private home-network IPv4, port optional
/// Whether a TCP connection to the address (default port 47989) opens within the timeout. Blocks.
+ (BOOL) exfilCanReach:(NSString*)addressPort timeoutMs:(int)timeoutMs;
+ (double) exfilMouseSensitivity;        // hardware mouse, 0.2 ... 4.0, default 1.0
+ (void) setExfilMouseSensitivity:(double)value;
+ (double) exfilLookSensitivity;         // combat look, 0.3 ... 3.0, default 1.0
+ (void) setExfilLookSensitivity:(double)value;
+ (void) exfilImpact:(UIImpactFeedbackStyle)style;
+ (void) exfilSelectionTick;

// Exfil "Make it yours": how the stream controls look. A change posts
// ExfilLookChangedNotification; controls already on screen restyle themselves.
+ (UIColor*) exfilCustomAccent;                     // nil = the skin's own colour
+ (void) setExfilCustomAccent:(UIColor*)color;      // nil to go back to the skin's
+ (double) exfilPadOpacity;          // on-screen controller, 0.25 ... 1, default 1
+ (void) setExfilPadOpacity:(double)value;
+ (double) exfilPadScale;            // on-screen controller size, 0.7 ... 1.4, default 1
+ (void) setExfilPadScale:(double)value;
+ (NSInteger) exfilPadStyle;         // 0 glass, 1 solid, 2 outline
+ (void) setExfilPadStyle:(NSInteger)style;
+ (double) exfilDockOpacity;         // control bar, 0.35 ... 1, default 1
+ (void) setExfilDockOpacity:(double)value;
+ (NSInteger) exfilDockSize;         // 0 compact, 1 regular, 2 large
+ (void) setExfilDockSize:(NSInteger)size;
+ (NSInteger) exfilHudTextSize;      // connection monitor text: 0 small, 1 regular, 2 large
+ (void) setExfilHudTextSize:(NSInteger)size;
+ (double) exfilHudOpacity;          // connection monitor, 0.35 ... 1, default 1
+ (void) setExfilHudOpacity:(double)value;
+ (double) exfilStashOpacity;        // your buttons over the stash, 0.15 ... 1, default 1
+ (void) setExfilStashOpacity:(double)value;
+ (BOOL) exfilStashOpacityChosen;    // chosen: they stay at it. Not: they fade when idle
+ (double) exfilStripOpacity;        // scroll strip, likewise
+ (void) setExfilStripOpacity:(double)value;
+ (BOOL) exfilStripOpacityChosen;
+ (void) resetExfilStashOpacities;
+ (NSInteger) exfilHudCorner;        // where it starts: 0 top left, 1 top middle, 2 top right
+ (void) setExfilHudCorner:(NSInteger)corner;  // also forgets where it was dragged to
+ (NSInteger) exfilStripSide;        // scroll strip: 0 right, 1 left
+ (void) setExfilStripSide:(NSInteger)side;
+ (NSInteger) exfilStripLength;      // scroll strip: 0 short, 1 regular, 2 tall
+ (void) setExfilStripLength:(NSInteger)length;
+ (NSInteger) exfilMacroStyle;       // portrait keybind buttons: 0 subtle, 1 filled, 2 outline
+ (void) setExfilMacroStyle:(NSInteger)style;
+ (NSInteger) exfilMacroTextSize;    // 0 small, 1 regular, 2 large
+ (void) setExfilMacroTextSize:(NSInteger)size;
+ (UIImage*) exfilTrackpadImage;     // nil when none was chosen
+ (void) setExfilTrackpadImage:(UIImage*)image;     // nil removes it
+ (double) exfilTrackpadDim;         // darkening over the picture, 0 ... 0.85, default 0.45
+ (void) setExfilTrackpadDim:(double)value;
+ (BOOL) exfilTrackpadLabels;        // "TRACKPAD" and the gesture hint on the pad
+ (void) setExfilTrackpadLabels:(BOOL)on;
+ (void) resetExfilLook;
#endif

@end

#if !TARGET_OS_TV
extern NSString* const ExfilLookChangedNotification;
#endif

@interface NSString (NSStringWithTrim)

- (NSString*) trim;

@end

#if !TARGET_OS_TV
// Exfil: a monitor plugged into the phone or iPad. The stream's picture goes there
// at the monitor's own size (not a mirror of the phone); the phone keeps the controls.
extern NSString* const ExfilExternalDisplayChangedNotification;
@interface ExfilExternalDisplay : NSObject
+ (UIView*) renderHost;      // full-screen view on the monitor, or nil when none is connected
+ (CGSize) streamSize;       // the monitor's size in pixels, for the PC's display
+ (int) maxFramesPerSecond;
@end
#endif

#if !TARGET_OS_TV
// Exfil: zoomed in with the trackpad, the mouse is moved by position instead of
// by nudges, so the phone always knows where the pointer is and the zoomed view
// can follow it. Every trackpad and pointer-stick move goes through here.
// Positions are 0...1 across the picture.
void ExfilPointerFollowBegin(int streamWidth, int streamHeight, CGPoint start, double zoom, void (^moved)(CGPoint position));
void ExfilPointerFollowSetZoom(double zoom);
void ExfilPointerFollowEnd(void);
BOOL ExfilPointerFollowing(void);
// dx/dy in stream pixels. ExfilSendMouseMove slows moves down by the zoom while
// following (a pad off the picture); ...InView is for touches already measured
// on the zoomed picture itself, which are slowed by the zoom on their own.
void ExfilSendMouseMove(int dx, int dy);
void ExfilSendMouseMoveInView(int dx, int dy);
#endif
