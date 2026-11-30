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

    UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self exfilButtonWithSymbol:@"keyboard" label:@"Keyboard" action:@selector(exfilKeyboardTapped)],
        (_exfilMonitorButton = [self exfilButtonWithSymbol:@"gauge.with.dots.needle.67percent" label:@"Connection monitor" action:@selector(exfilMonitorTapped)]),
        [self exfilDivider],
        modes,
        [self exfilDivider],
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
        [_exfilScrollStrip.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor constant:-30],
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
    [self.view bringSubviewToFront:_exfilHud];
    [self.view bringSubviewToFront:_exfilScrollStrip];
    [self.view bringSubviewToFront:_exfilDock];
    [self.view bringSubviewToFront:_exfilGrabber];
    [self.view bringSubviewToFront:_exfilToast];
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
    _exfilScrollStrip.hidden = NO;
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
