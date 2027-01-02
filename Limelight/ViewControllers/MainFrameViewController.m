//  MainFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@import ImageIO;

#import "MainFrameViewController.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Connection.h"
#import "StreamManager.h"
#import "Utils.h"
#import "UIComputerView.h"
#import "UIAppView.h"
#import "DataManager.h"
#import "TemporarySettings.h"
#import "WakeOnLanManager.h"
#import "AppListResponse.h"
#import "ServerInfoResponse.h"
#import "StreamFrameViewController.h"
#import "LoadingFrameViewController.h"
#import "ComputerScrollView.h"
#import "TemporaryApp.h"
#import "IdManager.h"
#import "ConnectionHelper.h"

#if !TARGET_OS_TV
#import "SettingsViewController.h"
#else
#import <sys/utsname.h>
#endif

#import <VideoToolbox/VideoToolbox.h>

#include <Limelight.h>


#import "AppAssetManager.h"

#if !TARGET_OS_TV
/// One choice in the app sheet
@interface ExfilSheetAction : NSObject
@property (nonatomic, copy) NSString* title;
@property (nonatomic, copy) NSString* detail;
@property (nonatomic, copy) NSString* symbol;
@property (nonatomic) NSInteger style; // 0 primary, 1 normal, 2 destructive
@property (nonatomic, copy) void (^handler)(void);
@end
@implementation ExfilSheetAction
+ (instancetype) title:(NSString*)title detail:(NSString*)detail symbol:(NSString*)symbol style:(NSInteger)style handler:(void (^)(void))handler {
    ExfilSheetAction* a = [ExfilSheetAction new];
    a.title = title; a.detail = detail; a.symbol = symbol; a.style = style; a.handler = handler;
    return a;
}
@end

/// The card that slides up when you tap a game or the desktop: art, status and
/// one big clear choice, in place of the stock iOS action list
@interface ExfilAppSheet : UIViewController
@property (nonatomic, strong) TemporaryApp* app;
@property (nonatomic, copy) NSString* status;
@property (nonatomic) BOOL running;
@property (nonatomic, strong) NSArray<ExfilSheetAction*>* actions;
@end
@implementation ExfilAppSheet {
    UIStackView* _stack;
    UIButton* _lookRow;
}

- (void) viewDidLoad {
    [super viewDidLoad];
    [Utils applyExfilBackgroundToView:self.view];
    self.view.backgroundColor = [Utils exfilSurface];

    // Header: box art (or a desktop symbol) beside the name and a live status
    UIImageView* art = [[UIImageView alloc] init];
    UIImage* box = [UIImage imageWithContentsOfFile:[AppAssetManager boxArtPathForApp:self.app]];
    BOOL realArt = box != nil && !(box.size.width == 130.f && box.size.height == 180.f) && !(box.size.width == 628.f && box.size.height == 888.f);
    if (realArt) {
        art.image = box;
        art.contentMode = UIViewContentModeScaleAspectFill;
    } else {
        art.image = [UIImage systemImageNamed:@"display" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:26 weight:UIImageSymbolWeightMedium]];
        art.tintColor = [Utils exfilKhaki];
        art.contentMode = UIViewContentModeCenter;
        art.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
    }
    art.layer.cornerRadius = 14;
    art.layer.cornerCurve = kCACornerCurveContinuous;
    art.layer.borderWidth = 0.75;
    art.layer.borderColor = [Utils exfilHairline].CGColor;
    art.clipsToBounds = YES;
    art.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [art.widthAnchor constraintEqualToConstant:realArt ? 58 : 64],
        [art.heightAnchor constraintEqualToConstant:realArt ? 80 : 64],
    ]];

    UILabel* name = [[UILabel alloc] init];
    name.text = self.app.name.uppercaseString;
    name.font = [Utils exfilFontOfSize:26];
    name.textColor = [Utils exfilBone];
    name.adjustsFontSizeToFitWidth = YES;
    name.minimumScaleFactor = 0.6;

    UIView* dot = [[UIView alloc] init];
    dot.backgroundColor = self.running ? [Utils exfilFlare] : [UIColor colorWithWhite:1 alpha:0.3];
    dot.layer.cornerRadius = 3.5;
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[[dot.widthAnchor constraintEqualToConstant:7], [dot.heightAnchor constraintEqualToConstant:7]]];
    if (self.running) {
        dot.layer.shadowColor = [Utils exfilFlare].CGColor;
        dot.layer.shadowOpacity = 0.8;
        dot.layer.shadowRadius = 4;
        dot.layer.shadowOffset = CGSizeZero;
    }
    UILabel* status = [[UILabel alloc] init];
    status.attributedText = [[NSAttributedString alloc] initWithString:self.status.uppercaseString attributes:@{
        NSKernAttributeName: @1.2, NSFontAttributeName: [Utils exfilFontOfSize:14],
        NSForegroundColorAttributeName: self.running ? [Utils exfilFlare] : [UIColor colorWithWhite:1 alpha:0.5] }];
    UIStackView* statusRow = [[UIStackView alloc] initWithArrangedSubviews:@[dot, status]];
    statusRow.spacing = 7;
    statusRow.alignment = UIStackViewAlignmentCenter;

    UIStackView* titles = [[UIStackView alloc] initWithArrangedSubviews:@[name, statusRow]];
    titles.axis = UILayoutConstraintAxisVertical;
    titles.spacing = 4;
    titles.alignment = UIStackViewAlignmentLeading;
    UIStackView* header = [[UIStackView alloc] initWithArrangedSubviews:@[art, titles]];
    header.spacing = 16;
    header.alignment = UIStackViewAlignmentCenter;

    _stack = [[UIStackView alloc] initWithArrangedSubviews:@[header]];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 10;
    [_stack setCustomSpacing:24 afterView:header];
    for (NSUInteger i = 0; i < self.actions.count; i++) {
        UIControl* row = [self rowForAction:self.actions[i] index:i];
        [_stack addArrangedSubview:row];
        if (self.actions[i].style == 0) [_stack setCustomSpacing:14 afterView:row];
    }
    _lookRow = [self lookRow];
    [_stack addArrangedSubview:_lookRow];
    [self updateLookRow];
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_stack];
    UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_stack.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:34],
        [_stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:22],
        [_stack.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-22],
        [_stack.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_stack.widthAnchor constraintLessThanOrEqualToConstant:520],
    ]];
    // As wide as the sheet allows, up to a comfortable reading width
    NSLayoutConstraint* fill = [_stack.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-44];
    fill.priority = UILayoutPriorityRequired - 1;   // beats the labels' own widths, loses only to the 520 cap
    fill.active = YES;
}

- (void) viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [Utils layoutExfilBackgroundInView:self.view];
}

// "Look": the skin this game streams in. Automatic follows the name; any pick sticks to this tile.
- (UIButton*) lookRow {
    UIButton* row = [UIButton buttonWithType:UIButtonTypeCustom];
    row.backgroundColor = UIColor.clearColor;
    row.layer.cornerRadius = 16;
    row.layer.cornerCurve = kCACornerCurveContinuous;
    row.layer.borderWidth = 0.75;
    row.layer.borderColor = [Utils exfilHairline].CGColor;
    row.showsMenuAsPrimaryAction = YES;
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:50].active = YES;
    return row;
}

- (void) updateLookRow {
    NSString* appName = self.app.name;
    NSInteger chosen = [Utils exfilChosenSkinForApp:appName];
    NSInteger guess = [Utils exfilGuessedSkinForApp:appName];
    ExfilSkin skin = [Utils exfilSkinForApp:appName];
    NSString* why = chosen >= 0 ? @"Picked for this game"
                  : ([Utils exfilSkinMatchGames] && guess >= 0) ? @"Matched to this game"
                  : @"Your usual look";

    for (UIView* v in _lookRow.subviews.copy) if (v.tag == 7801) [v removeFromSuperview];
    UIColor* accent = [Utils exfilAccentForSkin:skin];
    UIView* swatch = [[UIView alloc] init];
    swatch.backgroundColor = [Utils exfilSurfaceForSkin:skin];
    swatch.layer.cornerRadius = 9;
    swatch.layer.borderWidth = 4;
    swatch.layer.borderColor = accent.CGColor;
    swatch.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[[swatch.widthAnchor constraintEqualToConstant:18], [swatch.heightAnchor constraintEqualToConstant:18]]];
    UIView* swatchBox = [[UIView alloc] init];
    [swatchBox addSubview:swatch];
    swatchBox.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[[swatchBox.widthAnchor constraintEqualToConstant:26], [swatch.centerXAnchor constraintEqualToAnchor:swatchBox.centerXAnchor],
                                              [swatch.centerYAnchor constraintEqualToAnchor:swatchBox.centerYAnchor], [swatchBox.heightAnchor constraintEqualToConstant:18]]];

    UILabel* title = [[UILabel alloc] init];
    NSMutableAttributedString* t = [[NSMutableAttributedString alloc] initWithString:@"LOOK  " attributes:@{
        NSKernAttributeName: @1.0, NSFontAttributeName: [Utils exfilFontOfSize:16], NSForegroundColorAttributeName: [[Utils exfilBone] colorWithAlphaComponent:0.6] }];
    [t appendAttributedString:[[NSAttributedString alloc] initWithString:[Utils exfilSkinName:skin].uppercaseString attributes:@{
        NSKernAttributeName: @1.0, NSFontAttributeName: [Utils exfilFontOfSize:16 skin:skin], NSForegroundColorAttributeName: accent }]];
    title.attributedText = t;
    UILabel* detail = [[UILabel alloc] init];
    detail.text = why;
    detail.font = [Utils exfilBodyFontOfSize:13];
    detail.textColor = [[Utils exfilBone] colorWithAlphaComponent:0.5];
    UIStackView* text = [[UIStackView alloc] initWithArrangedSubviews:@[title, detail]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 1;
    UIImageView* chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.up.chevron.down" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
    chevron.tintColor = [[Utils exfilBone] colorWithAlphaComponent:0.45];
    [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView* line = [[UIStackView alloc] initWithArrangedSubviews:@[swatchBox, text, chevron]];
    line.spacing = 14;
    line.alignment = UIStackViewAlignmentCenter;
    line.userInteractionEnabled = NO;
    line.tag = 7801;
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [_lookRow addSubview:line];
    [NSLayoutConstraint activateConstraints:@[
        [line.leadingAnchor constraintEqualToAnchor:_lookRow.leadingAnchor constant:18],
        [line.trailingAnchor constraintEqualToAnchor:_lookRow.trailingAnchor constant:-18],
        [line.topAnchor constraintEqualToAnchor:_lookRow.topAnchor constant:10],
        [line.bottomAnchor constraintEqualToAnchor:_lookRow.bottomAnchor constant:-10],
    ]];
    _lookRow.accessibilityLabel = [NSString stringWithFormat:@"Look: %@. %@", [Utils exfilSkinName:skin], why];

    __weak ExfilAppSheet* weakSelf = self;
    void (^pick)(NSInteger) = ^(NSInteger value) {
        [Utils setExfilChosenSkin:value forApp:appName];
        [Utils exfilSelectionTick];
        [weakSelf updateLookRow];
    };
    ExfilSkin automatic = ([Utils exfilSkinMatchGames] && guess >= 0) ? (ExfilSkin)guess : [Utils exfilHomeSkin];
    UIAction* autoAction = [UIAction actionWithTitle:@"Automatic" image:[UIImage systemImageNamed:@"wand.and.stars"] identifier:nil handler:^(UIAction* a) { pick(-1); }];
    autoAction.subtitle = [NSString stringWithFormat:@"%@ for now", [Utils exfilSkinName:automatic]];
    autoAction.state = chosen < 0 ? UIMenuElementStateOn : UIMenuElementStateOff;
    NSMutableArray* skins = [NSMutableArray array];
    for (NSInteger i = 0; i < [Utils exfilSkinCount]; i++) {
        UIAction* a = [UIAction actionWithTitle:[Utils exfilSkinName:(ExfilSkin)i] image:nil identifier:nil handler:^(UIAction* x) { pick(i); }];
        a.subtitle = [Utils exfilSkinDetail:(ExfilSkin)i];
        a.state = chosen == i ? UIMenuElementStateOn : UIMenuElementStateOff;
        [skins addObject:a];
    }
    _lookRow.menu = [UIMenu menuWithTitle:[NSString stringWithFormat:@"How %@ looks while you play", appName] children:@[
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[autoAction]],
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:skins],
    ]];
}

- (CGFloat) fittingHeight {
    [self loadViewIfNeeded];
    CGFloat width = MIN(self.view.bounds.size.width > 0 ? self.view.bounds.size.width : 390, 564) - 44;
    CGSize s = [_stack systemLayoutSizeFittingSize:CGSizeMake(width, 0) withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    return 34 + s.height + 26;
}

- (UIControl*) rowForAction:(ExfilSheetAction*)action index:(NSUInteger)index {
    UIButton* row = [UIButton buttonWithType:UIButtonTypeCustom];
    row.tag = index;
    BOOL primary = action.style == 0, danger = action.style == 2;
    UIColor* ink = [Utils exfilInk];
    UIColor* fg = primary ? ink : (danger ? [UIColor colorWithRed:0.96 green:0.52 blue:0.44 alpha:1] : [Utils exfilBone]);
    row.backgroundColor = primary ? [Utils exfilKhaki] : [UIColor colorWithWhite:1 alpha:0.06];
    row.layer.cornerRadius = 16;
    row.layer.cornerCurve = kCACornerCurveContinuous;
    if (!primary) {
        row.layer.borderWidth = 0.75;
        row.layer.borderColor = [Utils exfilHairline].CGColor;
    } else {
        row.layer.shadowColor = [Utils exfilKhaki].CGColor;
        row.layer.shadowOpacity = 0.25;
        row.layer.shadowRadius = 14;
        row.layer.shadowOffset = CGSizeMake(0, 4);
    }

    UIImageView* icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:action.symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:primary ? 19 : 17 weight:UIImageSymbolWeightSemibold]]];
    icon.tintColor = fg;
    icon.contentMode = UIViewContentModeCenter;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [icon.widthAnchor constraintEqualToConstant:26].active = YES;

    UILabel* title = [[UILabel alloc] init];
    title.attributedText = [[NSAttributedString alloc] initWithString:action.title.uppercaseString attributes:@{
        NSKernAttributeName: @1.0, NSFontAttributeName: [Utils exfilFontOfSize:primary ? 21 : 18], NSForegroundColorAttributeName: fg }];
    UIStackView* text = [[UIStackView alloc] initWithArrangedSubviews:@[title]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 1;
    if (action.detail.length > 0) {
        UILabel* detail = [[UILabel alloc] init];
        detail.text = action.detail;
        detail.font = [Utils exfilBodyFontOfSize:14];
        detail.textColor = [fg colorWithAlphaComponent:primary ? 0.7 : 0.55];
        detail.numberOfLines = 0;
        [text addArrangedSubview:detail];
    }
    UIStackView* line = [[UIStackView alloc] initWithArrangedSubviews:@[icon, text]];
    line.spacing = 14;
    line.alignment = UIStackViewAlignmentCenter;
    line.userInteractionEnabled = NO;
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:line];
    [NSLayoutConstraint activateConstraints:@[
        [line.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:18],
        [line.trailingAnchor constraintLessThanOrEqualToAnchor:row.trailingAnchor constant:-18],
        [line.topAnchor constraintEqualToAnchor:row.topAnchor constant:primary ? 16 : 13],
        [line.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:primary ? -16 : -13],
        [row.heightAnchor constraintGreaterThanOrEqualToConstant:primary ? 64 : 54],
    ]];
    row.accessibilityLabel = action.title;
    [row addTarget:self action:@selector(rowDown:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [row addTarget:self action:@selector(rowUp:) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    [row addTarget:self action:@selector(rowTapped:) forControlEvents:UIControlEventTouchUpInside];
    return row;
}

- (void) rowDown:(UIButton*)row {
    [UIView animateWithDuration:0.12 animations:^{ row.transform = CGAffineTransformMakeScale(0.97, 0.97); row.alpha = 0.85; }];
}
- (void) rowUp:(UIButton*)row {
    [UIView animateWithDuration:0.2 animations:^{ row.transform = CGAffineTransformIdentity; row.alpha = 1; }];
}
- (void) rowTapped:(UIButton*)row {
    [self rowUp:row];
    ExfilSheetAction* action = self.actions[row.tag];
    [Utils exfilImpact:action.style == 2 ? UIImpactFeedbackStyleMedium : UIImpactFeedbackStyleLight];
    [self.presentingViewController dismissViewControllerAnimated:YES completion:^{
        if (action.handler) action.handler();
    }];
}
@end
#endif

static BOOL exfilWearingGameSkin = NO;

@implementation MainFrameViewController {
    BOOL _exfilArranging;          // "Rearrange games": drag tiles into your own order
    UILongPressGestureRecognizer* _exfilArrangeDrag;
    NSArray<UIBarButtonItem*>* _exfilRightItemsBeforeArranging;
    TemporaryApp* _exfilLastApp;   // the game last streamed
    NSDate* _exfilRejoinUntil;     // its stream was dropped in the background: rejoin on return until then
    UILabel* _exfilTitleLabel;     // the bar's title, held in the middle (see setTitle:)
    BOOL _exfilOnScreen;           // between viewWillAppear and viewWillDisappear
    NSOperationQueue* _opQueue;
    TemporaryHost* _selectedHost;
    BOOL _showHiddenApps;
    NSString* _uniqueId;
    NSData* _clientCert;
    DiscoveryManager* _discMan;
    AppAssetManager* _appManager;
    StreamConfiguration* _streamConfig;
    UIAlertController* _pairAlert;
    LoadingFrameViewController* _loadingFrame;
    UIScrollView* hostScrollView;
    FrontViewPosition currentPosition;
    NSArray* _sortedAppList;
    NSCache* _boxArtCache;
    bool _background;
#if TARGET_OS_TV
    UITapGestureRecognizer* _menuRecognizer;
#endif
}
static NSMutableSet* hostList;

- (void)startPairing:(NSString *)PIN {
    // Needs to be synchronous to ensure the alert is shown before any potential
    // failure callback could be invoked.
    dispatch_sync(dispatch_get_main_queue(), ^{
        self->_pairAlert = [UIAlertController alertControllerWithTitle:@"Pairing"
                                                               message:[NSString stringWithFormat:@"Enter the following PIN on the host machine: %@\n\nIf your host PC is running Sunshine, navigate to the Sunshine web UI to enter the PIN.", PIN]
                                                        preferredStyle:UIAlertControllerStyleAlert];
        [self->_pairAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
            self->_pairAlert = nil;
            [self->_discMan startDiscovery];
            [self hideLoadingFrame: ^{
                [self showHostSelectionView];
            }];
        }]];
        [[self activeViewController] presentViewController:self->_pairAlert animated:YES completion:nil];
    });
}

- (void)displayPairingFailureDialog:(NSString *)message {
    UIAlertController* failedDialog = [UIAlertController alertControllerWithTitle:@"Pairing Failed"
                                                                          message:message
                                                                   preferredStyle:UIAlertControllerStyleAlert];
    [Utils addReportOptionToDialog:failedDialog details:nil done:nil];
    [failedDialog addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    
    [_discMan startDiscovery];
    
    [self hideLoadingFrame: ^{
        [self showHostSelectionView];
        [[self activeViewController] presentViewController:failedDialog animated:YES completion:nil];
    }];
}

- (void)pairFailed:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_pairAlert != nil) {
            [self->_pairAlert dismissViewControllerAnimated:YES completion:^{
                [self displayPairingFailureDialog:message];
            }];
            self->_pairAlert = nil;
        }
    });
}

- (void)pairSuccessful:(NSData*)serverCert {
    dispatch_async(dispatch_get_main_queue(), ^{
        // Store the cert from pairing with the host
        self->_selectedHost.serverCert = serverCert;
        
        [self->_pairAlert dismissViewControllerAnimated:YES completion:nil];
        self->_pairAlert = nil;
        
        [self->_discMan startDiscovery];
        [self alreadyPaired];
    });
}

- (void)disableUpButton {
#if !TARGET_OS_TV
    [self->_upButton setTitle:nil];
    self->_upButton.hidden = YES; // Exfil: no empty pill in the top bar
    [self exfilSyncTitle];
#endif
}

- (void)enableUpButton {
#if !TARGET_OS_TV
    [self->_upButton setTitle:@"Select New Host"];
    self->_upButton.hidden = NO;
    [self exfilSyncTitle];
#endif
}

// Exfil: on wide screens (the Duo opened, iPad) iOS 26 sets the bar's title
// next to the left button instead of in the middle. Draw it ourselves, centred
// on the bar, and keep the system one empty.
- (void)setTitle:(NSString*)title {
    [super setTitle:title];
    [self exfilSyncTitle];
}

- (void)exfilSyncTitle {
#if !TARGET_OS_TV
    UINavigationBar* bar = self.navigationController.navigationBar;
    if (bar == nil) return;
    if (_exfilTitleLabel == nil || _exfilTitleLabel.superview != bar) {
        [_exfilTitleLabel removeFromSuperview];
        _exfilTitleLabel = [[UILabel alloc] init];
        _exfilTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _exfilTitleLabel.textAlignment = NSTextAlignmentCenter;
        _exfilTitleLabel.adjustsFontSizeToFitWidth = YES;
        _exfilTitleLabel.minimumScaleFactor = 0.6;
        _exfilTitleLabel.accessibilityTraits = UIAccessibilityTraitHeader;
        [bar addSubview:_exfilTitleLabel];
        [NSLayoutConstraint activateConstraints:@[
            [_exfilTitleLabel.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor],
            [_exfilTitleLabel.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor constant:-5],
            // clear of the Settings button on the left and the host button on the right
            [_exfilTitleLabel.widthAnchor constraintLessThanOrEqualToAnchor:bar.widthAnchor constant:-2 * 150],
        ]];
    }
    NSDictionary* attrs = bar.standardAppearance.titleTextAttributes ?: @{};
    _exfilTitleLabel.attributedText = [[NSAttributedString alloc] initWithString:self.title ?: @"" attributes:attrs];
    // With a host's button on the right ("Select New Host") there isn't room to
    // centre it without overlapping: let iOS place the title then
    BOOL useOwn = _upButton == nil || _upButton.hidden;
    _exfilTitleLabel.hidden = !useOwn || !_exfilOnScreen;
    if (useOwn && self.navigationItem.titleView == nil) {
        self.navigationItem.titleView = [[UIView alloc] initWithFrame:CGRectZero];
    }
    else if (!useOwn && self.navigationItem.titleView != nil) {
        self.navigationItem.titleView = nil;
    }
#endif
}

- (void)updateTitle {
    if (_selectedHost != nil) {
        self.title = _selectedHost.name;
    }
    else if ([hostList count] == 0) {
        self.title = @"SCANNING FOR PCS...";
    }
    else {
        self.title = @"SELECT PC";
    }
}

- (void)alreadyPaired {
    BOOL usingCachedAppList = false;
    
    // Capture the host here because it can change once we
    // leave the main thread
    TemporaryHost* host = _selectedHost;
    if (host == nil) {
        [self hideLoadingFrame: nil];
        return;
    }
    
    if ([host.appList count] > 0) {
        usingCachedAppList = true;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (host != self->_selectedHost) {
                [self hideLoadingFrame: nil];
                return;
            }
            
            [self updateAppsForHost:host];
            [self hideLoadingFrame: nil];
        });
    }
    Log(LOG_I, @"Using cached app list: %d", usingCachedAppList);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // Exempt this host from discovery while handling the applist query
        [self->_discMan pauseDiscoveryForHost:host];
        
        AppListResponse* appListResp = [ConnectionHelper getAppListForHost:host];
        
        [self->_discMan resumeDiscoveryForHost:host];

        if (![appListResp isStatusOk] || [appListResp getAppList] == nil) {
            Log(LOG_W, @"Failed to get applist: %@", appListResp.statusMessage);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Connection Interrupted"
                                                                                      message:appListResp.statusMessage
                                                                               preferredStyle:UIAlertControllerStyleAlert];
                [Utils addReportOptionToDialog:applistAlert details:nil done:nil];
                [applistAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [self hideLoadingFrame: ^{
                    [self showHostSelectionView];
                    [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                }];
                host.state = StateOffline;
            });
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self updateApplist:[appListResp getAppList] forHost:host];

                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                [self updateAppsForHost:host];
                [self->_appManager stopRetrieving];
                [self->_appManager retrieveAssetsFromHost:host];
                [self hideLoadingFrame: nil];
            });
        }
    });
}

- (void) updateAppEntry:(TemporaryApp*)app forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];

    for (TemporaryApp* savedApp in newHostAppList) {
        if ([app.id isEqualToString:savedApp.id]) {
            savedApp.name = app.name;
            savedApp.hdrSupported = app.hdrSupported;
            savedApp.hidden = app.hidden;
            
            host.appList = newHostAppList;

            [database updateAppsForExistingHost:host];
            return;
        }
    }
}
    
- (void) updateApplist:(NSSet*) newList forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];
    
    for (TemporaryApp* app in newList) {
        BOOL appAlreadyInList = NO;
        for (TemporaryApp* savedApp in newHostAppList) {
            if ([app.id isEqualToString:savedApp.id]) {
                savedApp.name = app.name;
                savedApp.hdrSupported = app.hdrSupported;
                // Don't propagate hidden, because we want the local data to prevail
                appAlreadyInList = YES;
                break;
            }
        }
        if (!appAlreadyInList) {
            app.host = host;
            [newHostAppList addObject:app];
        }
    }
    
    BOOL appWasRemoved;
    do {
        appWasRemoved = NO;
        
        for (TemporaryApp* app in newHostAppList) {
            appWasRemoved = YES;
            for (TemporaryApp* mergedApp in newList) {
                if ([mergedApp.id isEqualToString:app.id]) {
                    appWasRemoved = NO;
                    break;
                }
            }
            if (appWasRemoved) {
                // Removing the app mutates the list we're iterating (which isn't legal).
                // We need to jump out of this loop and restart enumeration.
                
                [newHostAppList removeObject:app];
                
                // It's important to remove the app record from the database
                // since we'll have a constraint violation now that appList
                // doesn't have this app in it.
                [database removeApp:app];
                
                break;
            }
        }
        
        // Keep looping until the list is no longer being mutated
    } while (appWasRemoved);
    
    host.appList = newHostAppList;

    [database updateAppsForExistingHost:host];
    
    // This host may be eligible for a shortcut now that the app list
    // has been populated
    [self updateHostShortcuts];
}

- (void)showHostSelectionView {
#if TARGET_OS_TV
    // Remove the menu button intercept to allow the app to exit
    // when at the host selection view.
    [self.navigationController.view removeGestureRecognizer:_menuRecognizer];
#endif
    
    [_appManager stopRetrieving];
    _showHiddenApps = NO;
    _selectedHost = nil;
    _sortedAppList = nil;
    
    [self updateTitle];
    [self disableUpButton];
    
    [self.collectionView reloadData];
    [self.view addSubview:hostScrollView];
}

- (void) receivedAssetForApp:(TemporaryApp*)app {
    // Exfil: the picture may have changed, so drop the one in memory first
    [_boxArtCache removeObjectForKey:app];
    // Update the box art cache now so we don't have to do it
    // on the main thread
    [self updateBoxArtCacheForApp:app];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.collectionView reloadData];
    });
}

- (void)displayDnsFailedDialog {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Network Error"
                                                                   message:@"Failed to resolve host."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [Utils addReportOptionToDialog:alert details:nil done:nil];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

- (void) hostClicked:(TemporaryHost *)host view:(UIView *)view {
    // Treat clicks on offline hosts to be long clicks
    // This shows the context menu with wake, delete, etc. rather
    // than just hanging for a while and failing as we would in this
    // code path.
    if (host.state != StateOnline && view != nil) {
        [self hostLongClicked:host view:view];
        return;
    }
    
    Log(LOG_D, @"Clicked host: %@", host.name);
    _selectedHost = host;
    [self updateTitle];
    [self enableUpButton];
    [self disableNavigation];
    
#if TARGET_OS_TV
    // Intercept the menu key to go back to the host page
    [self.navigationController.view addGestureRecognizer:_menuRecognizer];
#endif
    
    // If we are online, paired, and have a cached app list, skip straight
    // to the app grid without a loading frame. This is the fast path that users
    // should hit most. Check for a valid view because we don't want to hit the fast
    // path after coming back from streaming, since we need to fetch serverinfo too
    // so that our active game data is correct.
    if (host.state == StateOnline && host.pairState == PairStatePaired && host.appList.count > 0 && view != nil) {
        [self alreadyPaired];
        return;
    }
    
    [self showLoadingFrame: ^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            // Wait for the PC's status to be known
            while (host.state == StateUnknown) {
                sleep(1);
            }
            
            // Don't bother polling if the server is already offline
            if (host.state == StateOffline) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        [self showHostSelectionView];
                    }];
                });
                return;
            }
            
            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
            
            // Exempt this host from discovery while handling the serverinfo request
            [self->_discMan pauseDiscoveryForHost:host];
            [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
            [self->_discMan resumeDiscoveryForHost:host];
            
            if (![serverInfoResp isStatusOk]) {
                Log(LOG_W, @"Failed to get server info: %@", serverInfoResp.statusMessage);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (host != self->_selectedHost) {
                        [self hideLoadingFrame:nil];
                        return;
                    }
                    
                    UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Connection Failed"
                                                                            message:serverInfoResp.statusMessage
                                                                                   preferredStyle:UIAlertControllerStyleAlert];
                    [Utils addReportOptionToDialog:applistAlert details:nil done:nil];
                    [applistAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                    
                    // Only display an alert if this was the result of a real
                    // user action, not just passively entering the foreground again
                    [self hideLoadingFrame: ^{
                        [self showHostSelectionView];
                        if (view != nil) {
                            [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                        }
                    }];
                    
                    host.state = StateOffline;
                });
            } else {
                // Update the host object with this data
                [serverInfoResp populateHost:host];
                if (host.pairState == PairStatePaired) {
                    Log(LOG_I, @"Already Paired");
                    [self alreadyPaired];
                }
                // Only pair when this was the result of explicit user action
                else if (view != nil) {
                    Log(LOG_I, @"Trying to pair");
                    // Polling the server while pairing causes the server to screw up
                    [self->_discMan stopDiscoveryBlocking];
                    PairManager* pMan = [[PairManager alloc] initWithManager:hMan clientCert:self->_clientCert callback:self];
                    [self->_opQueue addOperation:pMan];
                }
                else {
                    // Not user action, so just return to host screen
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self hideLoadingFrame:^{
                            [self showHostSelectionView];
                        }];
                    });
                }
            }
        });
    }];
}

- (UIViewController*) activeViewController {
    UIViewController *topController = [UIApplication sharedApplication].keyWindow.rootViewController;

    while (topController.presentedViewController) {
        topController = topController.presentedViewController;
    }

    return topController;
}

- (void)hostLongClicked:(TemporaryHost *)host view:(UIView *)view {
    Log(LOG_D, @"Long clicked host: %@", host.name);
    NSString* message;
    
    switch (host.state) {
        case StateOffline:
            message = @"Offline";
            break;
            
        case StateOnline:
            if (host.pairState == PairStatePaired) {
                message = @"Online - Paired";
            }
            else {
                message = @"Online - Not Paired";
            }
            break;
        
        case StateUnknown:
            message = @"Connecting";
            break;
            
        default:
            break;
    }
    
    UIAlertController* longClickAlert = [UIAlertController alertControllerWithTitle:host.name message:message preferredStyle:UIAlertControllerStyleActionSheet];
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Wake PC" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            UIAlertController* wolAlert = [UIAlertController alertControllerWithTitle:@"Wake-On-LAN" message:@"" preferredStyle:UIAlertControllerStyleAlert];
            [wolAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            if (host.mac == nil || [host.mac isEqualToString:@"00:00:00:00:00:00"]) {
                wolAlert.message = @"Host MAC unknown, unable to send WOL Packet";
            } else {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    [WakeOnLanManager wakeHost:host];
                });
                wolAlert.message = @"Successfully sent wake-up request. It may take a few moments for the PC to wake. If it never wakes up, ensure it's properly configured for Wake-on-LAN.";
            }
            [[self activeViewController] presentViewController:wolAlert animated:YES completion:nil];
        }]];
    }
    else if (host.pairState == PairStatePaired) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"View All Apps" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            self->_showHiddenApps = YES;
            [self hostClicked:host view:view];
        }]];
        
#if !TARGET_OS_TV
        if (host.isNvidiaServerSoftware) {
            [longClickAlert addAction:[UIAlertAction actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
                [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ"];
            }]];
        }
#endif
    }
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Test Network" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self showLoadingFrame:^{
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                // Perform the network test on a GCD worker thread. It may take a while.
                unsigned int portTestResult = LiTestClientConnectivity(CONN_TEST_SERVER, 443, ML_PORT_FLAG_ALL);
                dispatch_sync(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        NSString* message;
                        
                        if (portTestResult == 0) {
                            message = @"This network does not appear to be blocking Exfil. If you still have trouble connecting, check your PC's firewall settings.\n\nVisit the Moonlight Setup Guide on GitHub for additional setup help and troubleshooting steps.";
                        }
                        else if (portTestResult == ML_TEST_RESULT_INCONCLUSIVE) {
                            message = @"The network test could not be performed because none of the connection testing servers were reachable. Check your Internet connection or try again later.";
                        }
                        else {
                            char blockedPorts[512];
                            LiStringifyPortFlags(portTestResult, "\n", blockedPorts, sizeof(blockedPorts));
                            message = [NSString stringWithFormat:@"Your current network connection seems to be blocking Exfil. Streaming may not work while connected to this network.\n\nThe following network ports were blocked:\n%s", blockedPorts];
                        }
                        
                        UIAlertController* netTestAlert = [UIAlertController alertControllerWithTitle:@"Network Test Complete" message:message preferredStyle:UIAlertControllerStyleAlert];
                        [netTestAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        [[self activeViewController] presentViewController:netTestAlert animated:YES completion:nil];
                    }];
                });
            });
        }];
    }]];
#if !TARGET_OS_TV
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ"];
        }]];
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Connection Help" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"];
        }]];
    }
#endif
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Remove Host" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        [self->_discMan removeHostFromDiscovery:host];
        DataManager* dataMan = [[DataManager alloc] init];
        [dataMan removeHost:host];
        @synchronized(hostList) {
            [hostList removeObject:host];
            [self updateAllHosts:[hostList allObjects]];
        }
        
    }]];
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    
    // these two lines are required for iPad support of UIAlertSheet
    longClickAlert.popoverPresentationController.sourceView = view;
    
    longClickAlert.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:longClickAlert animated:YES completion:nil];
}

#if !TARGET_OS_TV
- (void) exfilShowAddPC {
    SWRevealViewController* reveal = self.revealViewController;
    if (reveal != nil && reveal.frontViewPosition != FrontViewPositionLeft) {
        // Settings is open: close it first (this also saves the settings)
        [reveal setFrontViewPosition:FrontViewPositionLeft animated:YES];
    }
    [self exfilShowAddPCWhenFree:0];
}

// Wait until nothing is on screen or still sliding away (the guide sheet,
// the Settings panel), otherwise the Add PC prompt silently fails to appear.
- (void) exfilShowAddPCWhenFree:(int)attempt {
    UIViewController* top = [self activeViewController];
    UIViewController* presented = top.presentedViewController;
    BOOL busy = presented != nil || top.isBeingDismissed || top.isBeingPresented
        || (self.revealViewController != nil && self.revealViewController.frontViewPosition != FrontViewPositionLeft);
    if (busy && attempt < 30) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self exfilShowAddPCWhenFree:attempt + 1];
        });
        return;
    }
    [self addHostClicked];
}

- (void) exfilFirstLaunchSteps {
    UIViewController* top = [self activeViewController];
    if (top.presentedViewController != nil || self.view.window == nil) return;
    if ([ExfilTermsLauncher needsAgreement]) {
        [self hideLoadingFrame:^{
            [[self activeViewController] presentViewController:[ExfilTermsLauncher makeAgreementViewControllerOnAgree:^{
                [self exfilFirstLaunchSteps];
            }] animated:YES completion:nil];
        }];
        return;
    }
    BOOL empty = YES;   // no paired PC yet (one found on the Wi-Fi still needs setting up)
    @synchronized(hostList) {
        for (TemporaryHost* h in hostList) if (h.pairState == PairStatePaired) empty = NO;
    }
    if (empty && [RemotePlayGuideLauncher shouldShowOnFirstLaunch]) {
        [self exfilShowRemotePlayGuide];
    }
}

- (void) exfilShowRemotePlayGuide {
    [[self activeViewController] presentViewController:[RemotePlayGuideLauncher makeViewController] animated:YES completion:nil];
}
#endif

- (void) addHostClicked {
    Log(LOG_D, @"Clicked add host");
    UIAlertController* alertController = [UIAlertController alertControllerWithTitle:@"Add PC" message:@"Enter your PC's Tailscale name or IP address (or its local IP if you're at home)" preferredStyle:UIAlertControllerStyleAlert];
    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
#if !TARGET_OS_TV
    [alertController addAction:[UIAlertAction actionWithTitle:@"Help me set up my PC" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        [self exfilShowRemotePlayGuide];
    }]];
#endif
    [alertController addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        NSString* hostAddress = [((UITextField*)[[alertController textFields] objectAtIndex:0]).text trim];
        [self showLoadingFrame:^{
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                [self->_discMan discoverHost:hostAddress withCallback:^(TemporaryHost* host, NSString* error){
                    if (host != nil) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideLoadingFrame:^{
                                @synchronized(hostList) {
                                    [hostList addObject:host];
                                }
                                [self updateHosts];
                            }];
                        });
                    } else {
                        unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443,
                                                                                ML_PORT_FLAG_TCP_47984 | ML_PORT_FLAG_TCP_47989);
                        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
                            error = [error stringByAppendingString:@"\n\nYour device's network connection is blocking Exfil. Streaming may not work while connected to this network."];
                        }
                        
                        UIAlertController* hostNotFoundAlert = [UIAlertController alertControllerWithTitle:@"Add PC" message:error preferredStyle:UIAlertControllerStyleAlert];
                        [Utils addReportOptionToDialog:hostNotFoundAlert details:nil done:nil];
                        [hostNotFoundAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideLoadingFrame:^{
                                [[self activeViewController] presentViewController:hostNotFoundAlert animated:YES completion:nil];
                            }];
                        });
                    }
                }];
            });
        }];
    }]];
    [alertController addTextFieldWithConfigurationHandler:nil];
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void) prepareToStreamApp:(TemporaryApp *)app {
    _exfilLastApp = app;
    _exfilRejoinUntil = nil;
    _streamConfig = [[StreamConfiguration alloc] init];
    _streamConfig.host = app.host.activeAddress;
#if !TARGET_OS_TV
    // On the home Wi-Fi, always stream straight to the PC, never through Tailscale:
    // if the last check reached it another way but its home address answers now, use that
    NSString* home = app.host.localAddress;
    if (![Utils exfilOnCellular] && [Utils exfilIsHomeAddress:home]
        && ![Utils exfilIsHomeAddress:_streamConfig.host]
        && [Utils exfilCanReach:home timeoutMs:400]) {
        Log(LOG_I, @"Exfil: %@ answers at home address %@, streaming there instead of %@", app.host.name, home, _streamConfig.host);
        _streamConfig.host = home;
        app.host.activeAddress = home;
    }
    // The PC's other addresses, in case the phone leaves this network mid-stream
    NSMutableArray<NSString*>* others = [NSMutableArray array];
    for (NSString* a in @[app.host.localAddress ?: @"", app.host.address ?: @"", app.host.externalAddress ?: @"", app.host.ipv6Address ?: @""]) {
        if (a.length > 0 && ![a isEqualToString:_streamConfig.host] && ![others containsObject:a]) [others addObject:a];
    }
    _streamConfig.exfilOtherHosts = others;
    [Utils exfilSetStreamAddress:_streamConfig.host];   // home or away, before sizing the stream
#endif
    _streamConfig.httpsPort = app.host.httpsPort;
    _streamConfig.appID = app.id;
    _streamConfig.appName = app.name;
    _streamConfig.serverCert = app.host.serverCert;
    
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* streamSettings = [dataMan getSettings];
    
    _streamConfig.frameRate = [streamSettings.framerate intValue];
    if (@available(iOS 10.3, *)) {
        // Don't stream more FPS than the display can show
        if (_streamConfig.frameRate > [UIScreen mainScreen].maximumFramesPerSecond) {
            _streamConfig.frameRate = (int)[UIScreen mainScreen].maximumFramesPerSecond;
            Log(LOG_W, @"Clamping FPS to maximum refresh rate: %d", _streamConfig.frameRate);
        }
    }
    
    _streamConfig.height = [streamSettings.height intValue];
    _streamConfig.width = [streamSettings.width intValue];
#if !TARGET_OS_TV
    if ([ExfilExternalDisplay renderHost] != nil) {
        // A monitor is plugged in: the picture goes there, at its own size and refresh rate
        CGSize size = [ExfilExternalDisplay streamSize];
        _streamConfig.width = (int)size.width;
        _streamConfig.height = (int)size.height;
        _streamConfig.frameRate = MIN([streamSettings.framerate intValue], [ExfilExternalDisplay maxFramesPerSecond]);
        Log(LOG_I, @"Streaming to the external display at %dx%d", _streamConfig.width, _streamConfig.height);
    }
    else if ([Utils exfilMirrorPCScreen]) {
        // Mirroring the PC's own screen: a 16:9 picture, and the PC's display is left alone
        CGSize size = [Utils exfilMirrorStreamSize];
        _streamConfig.width = (int)size.width;
        _streamConfig.height = (int)size.height;
        Log(LOG_I, @"Mirroring the PC's screen at %dx%d", _streamConfig.width, _streamConfig.height);
    }
    else if ([Utils matchScreenEnabled]) {
        // Ask the PC for a display exactly the size of the screen in use
        UIWindow* window = self.view.window ?: UIApplication.sharedApplication.windows.firstObject;
        CGSize size = [Utils streamSizeForBounds:[Utils exfilStreamAreaForWindowSize:window.bounds.size safeBottom:window.safeAreaInsets.bottom] scale:window.screen.scale portrait:window.bounds.size.height > window.bounds.size.width];
        _streamConfig.width = (int)size.width;
        _streamConfig.height = (int)size.height;
        Log(LOG_I, @"Matching the screen: streaming at %dx%d", _streamConfig.width, _streamConfig.height);
    }
#endif
#if TARGET_OS_TV
    // Don't allow streaming 4K on the Apple TV HD
    struct utsname systemInfo;
    uname(&systemInfo);
    if (strcmp(systemInfo.machine, "AppleTV5,3") == 0 && _streamConfig.height >= 2160) {
        Log(LOG_W, @"4K streaming not supported on Apple TV HD");
        _streamConfig.width = 1920;
        _streamConfig.height = 1080;
    }
#endif
    
    _streamConfig.bitRate = [streamSettings.bitrate intValue];
#if !TARGET_OS_TV
    if ([Utils exfilLightModeActive]) {
        // Cellular or away from home: stay well under what the link carries so packets
        // don't queue up (queueing is what makes input feel laggy), and 60 FPS halves the frames
        _streamConfig.bitRate = MIN(_streamConfig.bitRate, [Utils exfilLightBitrateKbps]);
        _streamConfig.frameRate = MIN(_streamConfig.frameRate, 60);
        Log(LOG_I, @"Lighter stream (%@, mode %ld): %dx%d at %d FPS, %d kbps", [Utils exfilOnCellular] ? @"cellular" : @"away",
            (long)[Utils exfilLightMode], _streamConfig.width, _streamConfig.height, _streamConfig.frameRate, _streamConfig.bitRate);
    }
    if ([Utils exfilSpeedCapKbps] > 0 && [Utils exfilSpeedCapKbps] < _streamConfig.bitRate) {
        _streamConfig.bitRate = [Utils exfilSpeedCapKbps];
        Log(LOG_I, @"Using the speed test's cap: %d kbps", _streamConfig.bitRate);
    }
#endif
#if !TARGET_OS_TV
    // Exfil: "sops" is what makes Apollo build a phone-shaped virtual screen and
    // rearrange the PC's displays (a big hitch for a game running there).
    // Mirror mode leaves the PC's screen exactly as it is.
    _streamConfig.optimizeGameSettings = ![Utils exfilMirrorPCScreen];
    // Sound on the PC (alone or with the phone) keeps the PC's own speakers; on the
    // phone alone the PC switches to a silent virtual device
    _streamConfig.playAudioOnPC = [Utils exfilAudioOutput] != 0;
    ExfilPhoneAudioMuted = [Utils exfilAudioOutput] == 1;
    ExfilPhoneVolume = [Utils exfilStreamVolume];
#else
    _streamConfig.optimizeGameSettings = streamSettings.optimizeGames;
    _streamConfig.playAudioOnPC = streamSettings.playAudioOnPC;
#endif
    _streamConfig.useFramePacing = streamSettings.useFramePacing;
#if !TARGET_OS_TV
    // Frame pacing holds back a frame to smooth motion; on a weak link responsiveness matters more
    if ([Utils exfilLightModeActive]) _streamConfig.useFramePacing = NO;
#endif
    _streamConfig.swapABXYButtons = streamSettings.swapABXYButtons;
    
    // multiController must be set before calling getConnectedGamepadMask
    _streamConfig.multiController = streamSettings.multiController;
    _streamConfig.gamepadMask = [ControllerSupport getConnectedGamepadMask:_streamConfig];
    
    // Probe for supported channel configurations
    int physicalOutputChannels = (int)[AVAudioSession sharedInstance].maximumOutputNumberOfChannels;
    Log(LOG_I, @"Audio device supports %d channels", physicalOutputChannels);
    
    int numberOfChannels = MIN([streamSettings.audioConfig intValue], physicalOutputChannels);
    Log(LOG_I, @"Selected number of audio channels %d", numberOfChannels);
    if (numberOfChannels >= 8) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_71_SURROUND;
    }
    else if (numberOfChannels >= 6) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_51_SURROUND;
    }
    else {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    }
    
    _streamConfig.serverCodecModeSupport = app.host.serverCodecModeSupport;
    
    switch (streamSettings.preferredCodec) {
        case CODEC_PREF_AV1:
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN8;
            }
#endif
            // Fall-through
            
        case CODEC_PREF_AUTO:
        case CODEC_PREF_HEVC:
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
            }
            // Fall-through
            
        case CODEC_PREF_H264:
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H264;
            break;
    }
    
    // HEVC is supported if the user wants it (or it's required by the chosen resolution) and the SoC supports it
    if ((_streamConfig.width > 4096 || _streamConfig.height > 4096 || streamSettings.enableHdr) && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
        
        // HEVC Main10 is supported if the user wants it and the display supports it
        if (streamSettings.enableHdr && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265_MAIN10;
        }
    }
    
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
    // Add the AV1 Main10 format if AV1 and HDR are both enabled and supported
    if ((_streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_AV1) && streamSettings.enableHdr &&
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN10;
    }
#endif
}

- (void)appLongClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Long clicked app: %@", app.name);
    
    [_appManager stopRetrieving];
    
#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // This must not be animated because we need the position
        // to change (and notify our callback to save settings data)
        // before we call prepareToStreamApp.
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif

    TemporaryApp* currentApp = [self findRunningApp:app.host];

    BOOL same = currentApp != nil && [app.id isEqualToString:currentApp.id];
    void (^launch)(void) = ^{
        if (currentApp != nil) {
            Log(LOG_I, @"Resuming application: %@", currentApp.name);
            [self prepareToStreamApp:currentApp];
        }
        else {
            Log(LOG_I, @"Launching application: %@", app.name);
            [self prepareToStreamApp:app];
        }

        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    };
    void (^quit)(void) = ^{
                                        Log(LOG_I, @"Quitting application: %@", currentApp.name);
                                        [self showLoadingFrame: ^{
                                            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                                                HttpManager* hMan = [[HttpManager alloc] initWithHost:app.host];
                                                HttpResponse* quitResponse = [[HttpResponse alloc] init];
                                                HttpRequest* quitRequest = [HttpRequest requestForResponse: quitResponse withUrlRequest:[hMan newQuitAppRequest]];
                                                
                                                // Exempt this host from discovery while handling the quit operation
                                                [self->_discMan pauseDiscoveryForHost:app.host];
                                                [hMan executeRequestSynchronously:quitRequest];
                                                if (quitResponse.statusCode == 200) {
                                                    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
                                                    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                                                        fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
                                                    if (![serverInfoResp isStatusOk] || [[serverInfoResp getStringTag:@"state"] hasSuffix:@"_SERVER_BUSY"]) {
                                                        // On newer GFE versions, the quit request succeeds even though the app doesn't
                                                        // really quit if another client tries to kill your app. We'll patch the response
                                                        // to look like the old error in that case, so the UI behaves.
                                                        quitResponse.statusCode = 599;
                                                    }
                                                    else if ([serverInfoResp isStatusOk]) {
                                                        // Update the host object with this info
                                                        [serverInfoResp populateHost:app.host];
                                                    }
                                                }
                                                [self->_discMan resumeDiscoveryForHost:app.host];

                                                // If it fails, display an error and stop the current operation
                                                if (quitResponse.statusCode != 200) {
                                                    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Quitting App Failed"
                                                                                                message:@"Failed to quit app. If this app was started by "
                                                             "another device, you'll need to quit from that device."
                                                                                         preferredStyle:UIAlertControllerStyleAlert];
                                                    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        [self updateAppsForHost:app.host];
                                                        [self hideLoadingFrame: ^{
                                                            [[self activeViewController] presentViewController:alert animated:YES completion:nil];
                                                        }];
                                                    });
                                                }
                                                else {
                                                    app.host.currentGame = @"0";
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        // If it succeeds and we're to start streaming, segue to the stream
                                                        if (![app.id isEqualToString:currentApp.id]) {
                                                            [self prepareToStreamApp:app];
                                                            [self hideLoadingFrame: ^{
                                                                [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
                                                            }];
                                                        }
                                                        else {
                                                            // Otherwise, just hide the loading icon
                                                            [self hideLoadingFrame:nil];
                                                        }
                                                    });
                                                }
                                            });
                                        }];
                                        
    };
    void (^toggleHidden)(void) = ^{
            app.hidden = !app.hidden;
            [self updateAppEntry:app forHost:app.host];
            
            // Don't call updateAppsForHost because that will nuke this
            // app immediately if we're not showing hidden apps.
    };

#if !TARGET_OS_TV
    NSMutableArray<ExfilSheetAction*>* actions = [NSMutableArray array];
    NSString* status;
    if (currentApp == nil) {
        status = app.hidden ? @"Hidden · ready to start" : [NSString stringWithFormat:@"Ready on %@", app.host.name];
        [actions addObject:[ExfilSheetAction title:@"Start" detail:nil symbol:@"play.fill" style:0 handler:launch]];
    } else if (same) {
        status = [NSString stringWithFormat:@"Running on %@", app.host.name];
        [actions addObject:[ExfilSheetAction title:@"Resume" detail:@"Pick up right where you left off" symbol:@"play.fill" style:0 handler:launch]];
        [actions addObject:[ExfilSheetAction title:[NSString stringWithFormat:@"Quit %@", app.name] detail:@"Closes it on the PC" symbol:@"xmark" style:2 handler:quit]];
    } else {
        status = [NSString stringWithFormat:@"%@ is running", currentApp.name];
        [actions addObject:[ExfilSheetAction title:[NSString stringWithFormat:@"Back to %@", currentApp.name] detail:@"Keep playing what's already open" symbol:@"play.fill" style:0 handler:launch]];
        [actions addObject:[ExfilSheetAction title:[NSString stringWithFormat:@"Switch to %@", app.name] detail:[NSString stringWithFormat:@"Quits %@ first", currentApp.name] symbol:@"arrow.left.arrow.right" style:1 handler:quit]];
    }
    if (currentApp == nil || !same || app.hidden) {
        [actions addObject:[ExfilSheetAction title:app.hidden ? @"Show in list" : @"Hide from list" detail:nil symbol:app.hidden ? @"eye" : @"eye.slash" style:1 handler:toggleHidden]];
    }
    if (_sortedAppList.count > 1) {
        __weak typeof(self) weakSelf = self;
        [actions addObject:[ExfilSheetAction title:@"Rearrange games" detail:@"Drag them into your own order, then tap Done" symbol:@"square.grid.3x3.square" style:1 handler:^{
            [weakSelf exfilBeginArranging];
        }]];
    }

    ExfilAppSheet* sheet = [[ExfilAppSheet alloc] init];
    sheet.app = app;
    sheet.status = status;
    sheet.running = same;
    sheet.actions = actions;
    sheet.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController* presenter = sheet.sheetPresentationController;
    if (presenter != nil) {
        if (@available(iOS 16.0, *)) {
            __weak ExfilAppSheet* weakSheet = sheet;
            presenter.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"fit" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                return MIN(context.maximumDetentValue, [weakSheet fittingHeight]);
            }]];
        } else {
            presenter.detents = @[[UISheetPresentationControllerDetent mediumDetent]];
        }
        presenter.prefersGrabberVisible = YES;
        presenter.preferredCornerRadius = 28;
        presenter.prefersEdgeAttachedInCompactHeight = YES;
        presenter.widthFollowsPreferredContentSizeWhenEdgeAttached = YES;
    }
    sheet.preferredContentSize = CGSizeMake(480, 0);
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [[self activeViewController] presentViewController:sheet animated:YES completion:nil];
#else
    UIAlertController* alertController = [UIAlertController alertControllerWithTitle:app.name
        message:currentApp == nil ? (app.hidden ? @"Hidden" : @"") : (same ? @"" : [NSString stringWithFormat:@"%@ is currently running", currentApp.name])
        preferredStyle:UIAlertControllerStyleActionSheet];
    [alertController addAction:[UIAlertAction actionWithTitle:currentApp == nil ? @"Launch App" : (same ? @"Resume App" : @"Resume Running App") style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { launch(); }]];
    if (currentApp != nil) {
        [alertController addAction:[UIAlertAction actionWithTitle:same ? @"Quit App" : @"Quit Running App and Start" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* a) { quit(); }]];
    }
    if (currentApp == nil || !same || app.hidden) {
        [alertController addAction:[UIAlertAction actionWithTitle:app.hidden ? @"Show App" : @"Hide App" style:app.hidden ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive handler:^(UIAlertAction* a) { toggleHidden(); }]];
    }
    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
#endif
}

- (void) appClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Clicked app: %@", app.name);
    
    [_appManager stopRetrieving];
    
#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // This must not be animated because we need the position
        // to change (and notify our callback to save settings data)
        // before we call prepareToStreamApp.
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif
    
    if ([self findRunningApp:app.host]) {
        // If there's a running app, display a menu
        [self appLongClicked:app view:view];
    } else {
        [self prepareToStreamApp:app];
        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    }
}

- (TemporaryApp*) findRunningApp:(TemporaryHost*)host {
    for (TemporaryApp* app in host.appList) {
        if ([app.id isEqualToString:host.currentGame]) {
            return app;
        }
    }
    return nil;
}

#if !TARGET_OS_TV
- (void)revealController:(SWRevealViewController *)revealController didMoveToPosition:(FrontViewPosition)position {
    // If we moved back to the center position, we should save the settings
    if (position == FrontViewPositionLeft) {
        [(SettingsViewController*)[revealController rearViewController] saveSettings];
    }
    
    currentPosition = position;
}
#endif

#if TARGET_OS_TV
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if (_exfilArranging) return;
    [self appClicked:_sortedAppList[indexPath.row] view:nil];
}

#endif

#if !TARGET_OS_TV
#pragma mark Rearranging games

// The order is kept per PC, by game name: a game's id changes when its picture does
- (NSString*) exfilOrderKeyForHost:(TemporaryHost*)host {
    return [@"ExfilAppOrder-" stringByAppendingString:host.uuid ?: @""];
}

- (NSArray*) exfilApplySavedOrder:(NSArray<TemporaryApp*>*)apps forHost:(TemporaryHost*)host {
    NSArray<NSString*>* order = [[NSUserDefaults standardUserDefaults] arrayForKey:[self exfilOrderKeyForHost:host]];
    if (order.count == 0) return apps;
    NSMutableDictionary<NSString*, NSNumber*>* rank = [NSMutableDictionary dictionary];
    [order enumerateObjectsUsingBlock:^(NSString* name, NSUInteger i, BOOL* stop) { rank[name] = @(i); }];
    // Games in the saved order keep their place; new ones go after, A to Z
    return [apps sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(TemporaryApp* a, TemporaryApp* b) {
        NSNumber* ra = rank[a.name ?: @""];
        NSNumber* rb = rank[b.name ?: @""];
        if (ra && rb) return [ra compare:rb];
        if (ra) return NSOrderedAscending;
        if (rb) return NSOrderedDescending;
        return NSOrderedSame;
    }];
}

- (void) exfilSaveOrder {
    if (_selectedHost == nil) return;
    NSMutableArray<NSString*>* names = [NSMutableArray array];
    for (TemporaryApp* app in _sortedAppList) if (app.name) [names addObject:app.name];
    // Hidden games aren't in the list being dragged: keep their old places after the rest
    NSArray<NSString*>* old = [[NSUserDefaults standardUserDefaults] arrayForKey:[self exfilOrderKeyForHost:_selectedHost]];
    for (NSString* name in old) if (![names containsObject:name]) [names addObject:name];
    [[NSUserDefaults standardUserDefaults] setObject:names forKey:[self exfilOrderKeyForHost:_selectedHost]];
}

- (void) exfilBeginArranging {
    if (_exfilArranging || _sortedAppList.count < 2) return;
    _exfilArranging = YES;
    _exfilRightItemsBeforeArranging = self.navigationItem.rightBarButtonItems;
    UIBarButtonItem* done = [[UIBarButtonItem alloc] initWithTitle:@"Done" style:UIBarButtonItemStyleDone target:self action:@selector(exfilEndArranging)];
    done.tintColor = [Utils exfilFlare];
    self.navigationItem.rightBarButtonItems = @[done];
    if (_exfilArrangeDrag == nil) {
        _exfilArrangeDrag = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(exfilArrangeDragged:)];
        _exfilArrangeDrag.minimumPressDuration = 0.1;
    }
    [self.collectionView addGestureRecognizer:_exfilArrangeDrag];
    [Utils exfilImpact:UIImpactFeedbackStyleMedium];
    [self.collectionView reloadData];
}

- (void) exfilEndArranging {
    if (!_exfilArranging) return;
    _exfilArranging = NO;
    [self.collectionView removeGestureRecognizer:_exfilArrangeDrag];
    [self.collectionView endInteractiveMovement];
    self.navigationItem.rightBarButtonItems = _exfilRightItemsBeforeArranging;
    _exfilRightItemsBeforeArranging = nil;
    [self exfilSaveOrder];
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self.collectionView reloadData];
}

- (void) exfilArrangeDragged:(UILongPressGestureRecognizer*)drag {
    CGPoint p = [drag locationInView:self.collectionView];
    switch (drag.state) {
        case UIGestureRecognizerStateBegan: {
            NSIndexPath* path = [self.collectionView indexPathForItemAtPoint:p];
            if (path == nil || ![self.collectionView beginInteractiveMovementForItemAtIndexPath:path]) {
                drag.enabled = NO; drag.enabled = YES;   // nothing under the finger
                return;
            }
            [Utils exfilSelectionTick];
            break;
        }
        case UIGestureRecognizerStateChanged:
            [self.collectionView updateInteractiveMovementTargetPosition:p];
            break;
        case UIGestureRecognizerStateEnded:
            [self.collectionView endInteractiveMovement];
            break;
        default:
            [self.collectionView cancelInteractiveMovement];
            break;
    }
}

- (BOOL)collectionView:(UICollectionView *)collectionView canMoveItemAtIndexPath:(NSIndexPath *)indexPath {
    return _exfilArranging;
}

- (void)collectionView:(UICollectionView *)collectionView moveItemAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to {
    NSMutableArray* list = [_sortedAppList mutableCopy];
    id app = list[from.item];
    [list removeObjectAtIndex:from.item];
    [list insertObject:app atIndex:to.item];
    _sortedAppList = list;
    [self exfilSaveOrder];
    [Utils exfilSelectionTick];
}
#endif

#if TARGET_OS_TV
#endif

- (void)prepareForSegue:(UIStoryboardSegue *)segue sender:(id)sender {
    if ([segue.destinationViewController isKindOfClass:[StreamFrameViewController class]]) {
        StreamFrameViewController* streamFrame = segue.destinationViewController;
        streamFrame.streamConfig = _streamConfig;
#if !TARGET_OS_TV
        // The stream wears the game's look; the list keeps the usual one
        ExfilSkin gameSkin = [Utils exfilSkinForApp:_streamConfig.appName];
        if (gameSkin != [Utils exfilHomeSkin]) {
            [Utils setExfilSessionSkin:gameSkin];
            [Utils applyExfilThemeToWindow:self.view.window];
            exfilWearingGameSkin = YES;
        }
#endif
    }
}

- (void) showLoadingFrame:(void (^)(void))completion {
    [_loadingFrame showLoadingFrame:completion];
}

- (void) hideLoadingFrame:(void (^)(void))completion {
    [self enableNavigation];
    [_loadingFrame dismissLoadingFrame:completion];
}

- (void)adjustScrollViewForSafeArea:(UIScrollView*)view {
    if (@available(iOS 11.0, *)) {
        if (self.view.safeAreaInsets.left >= 20 || self.view.safeAreaInsets.right >= 20) {
            view.contentInset = UIEdgeInsetsMake(0, 20, 0, 20);
        }
    }
}

// Adjust the subviews for the safe area on the iPhone X.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    
    [self adjustScrollViewForSafeArea:self.collectionView];
    [self adjustScrollViewForSafeArea:self->hostScrollView];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
        
#if !TARGET_OS_TV
    // Set the side bar button action. When it's tapped, it'll show the sidebar.
    [_settingsButton setTarget:self.revealViewController];
    [_settingsButton setAction:@selector(revealToggle:)];

    // Exfil: the Gunsmith was removed; delete what it saved on this device
    NSFileManager* fm = NSFileManager.defaultManager;
    [fm removeItemAtURL:[[fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"exfil-builds.json"] error:nil];
    [fm removeItemAtURL:[[fm URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"exfil-gunsmith-catalog-v2.json"] error:nil];
    // Exfil: plain stencilled bar buttons, without iOS's rounded glass behind them
    if (@available(iOS 26.0, *)) {
        NSMutableArray* items = [NSMutableArray arrayWithArray:self.navigationItem.leftBarButtonItems ?: @[]];
        [items addObjectsFromArray:self.navigationItem.rightBarButtonItems ?: @[]];
        for (UIBarButtonItem* item in items) item.hidesSharedBackground = YES;
    }

    // Exfil: the Tailscale guide's "Add my PC" button opens the Add PC prompt here
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(exfilShowAddPC)
                                                 name:RemotePlayGuideLauncher.showAddPCNotificationName
                                               object:nil];

    // Exfil look (this screen is a collection view, so the background goes in its backgroundView)
    UIView* exfilBackground = [[UIView alloc] initWithFrame:self.view.bounds];
    [Utils applyExfilBackgroundToView:exfilBackground];
    self.collectionView.backgroundView = exfilBackground;

    // Set the host name button action. When it's tapped, it'll show the host selection view.
    _upButton.hidden = _upButton.title.length == 0;
    [_upButton setTarget:self];
    [_upButton setAction:@selector(showHostSelectionView)];
    [self disableUpButton];
    
    // Set the gesture
    [self.view addGestureRecognizer:self.revealViewController.panGestureRecognizer];
    
    // Get callbacks associated with the viewController
    [self.revealViewController setDelegate:self];
    
    // Disable bounce-back on reveal VC otherwise the settings will snap closed
    // if the user drags all the way off the screen opposite the settings pane.
    self.revealViewController.bounceBackOnOverdraw = NO;
#else
    // The settings button will direct the user into the Settings app on tvOS
    [_settingsButton setTarget:self];
    [_settingsButton setAction:@selector(openTvSettings:)];
    
    // Restore focus on the selected app on view controller pop navigation
    self.restoresFocusAfterTransition = NO;
    self.collectionView.remembersLastFocusedIndexPath = YES;
    
    _menuRecognizer = [[UITapGestureRecognizer alloc] init];
    [_menuRecognizer addTarget:self action: @selector(showHostSelectionView)];
    _menuRecognizer.allowedPressTypes = [[NSArray alloc] initWithObjects:[NSNumber numberWithLong:UIPressTypeMenu], nil];
    
    self.navigationController.navigationBar.titleTextAttributes = [NSDictionary dictionaryWithObject:[UIColor whiteColor] forKey:NSForegroundColorAttributeName];
#endif
    
    _loadingFrame = [self.storyboard instantiateViewControllerWithIdentifier:@"loadingFrame"];
    
    // Set the current position to the center
    currentPosition = FrontViewPositionLeft;
    
    // Set up crypto
    [CryptoManager generateKeyPairUsingSSL];
    _uniqueId = [IdManager getUniqueId];
    _clientCert = [CryptoManager readCertFromFile];

    _appManager = [[AppAssetManager alloc] initWithCallback:self];
    _opQueue = [[NSOperationQueue alloc] init];
    
    // Only initialize the host picker list once
    if (hostList == nil) {
        hostList = [[NSMutableSet alloc] init];
    }
    
    _boxArtCache = [[NSCache alloc] init];
        
    hostScrollView = [[ComputerScrollView alloc] init];
    hostScrollView.frame = CGRectMake(0, self.navigationController.navigationBar.frame.origin.y + self.navigationController.navigationBar.frame.size.height, self.view.frame.size.width, self.view.frame.size.height / 2);
    [hostScrollView setShowsHorizontalScrollIndicator:NO];
    hostScrollView.delaysContentTouches = NO;
    
    self.collectionView.delaysContentTouches = NO;
    self.collectionView.allowsMultipleSelection = NO;
#if !TARGET_OS_TV
    self.collectionView.multipleTouchEnabled = NO;
#else
    // This is the only way to get long press events on a UICollectionViewCell :(
    UILongPressGestureRecognizer* cellLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleCollectionViewLongPress:)];
    cellLongPress.delaysTouchesBegan = YES;
    [self.collectionView addGestureRecognizer:cellLongPress];
#endif
    
    [self retrieveSavedHosts];
    _discMan = [[DiscoveryManager alloc] initWithHosts:[hostList allObjects] andCallback:self];
        
    if ([hostList count] == 1) {
        [self hostClicked:[hostList anyObject] view:nil];
    }
    else {
        [self updateTitle];
        [self.view addSubview:hostScrollView];
    }
}

#if TARGET_OS_TV
-(void)handleCollectionViewLongPress:(UILongPressGestureRecognizer *)gestureRecognizer
{
    // FIXME: Something is delaying touches so we only get to the Begin state
    // before we actually want to signal the long press.
    if (gestureRecognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }
    
    CGPoint point = [gestureRecognizer locationInView:self.collectionView];
    NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:point];
    if (indexPath != nil) {
        [self appLongClicked:_sortedAppList[indexPath.row] view:nil];
    }
}

- (void)openTvSettings:(id)sender
{
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
}
#endif

-(void)beginForegroundRefresh
{
    if (!_background) {
        // This will kick off box art caching
        [self updateHosts];
        
        // Reset state first so we can rediscover hosts that were deleted before
        [_discMan resetDiscoveryState];
        [_discMan startDiscovery];
        
        // This will refresh the applist when a paired host is selected
        if (_selectedHost != nil && _selectedHost.pairState == PairStatePaired) {
            [self hostClicked:_selectedHost view:nil];
        }
    }
}

-(void)handlePendingShortcutAction
{
    // Check if we have a pending shortcut action
    AppDelegate* delegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    if (delegate.pcUuidToLoad != nil) {
        // Find the host it corresponds to
        TemporaryHost* matchingHost = nil;
        for (TemporaryHost* host in hostList) {
            if ([host.uuid isEqualToString:delegate.pcUuidToLoad]) {
                matchingHost = host;
                break;
            }
        }
        
        // Clear the pending shortcut action
        delegate.pcUuidToLoad = nil;
        
        // Complete the request
        if (delegate.shortcutCompletionHandler != nil) {
            delegate.shortcutCompletionHandler(matchingHost != nil);
            delegate.shortcutCompletionHandler = nil;
        }
        
        if (matchingHost != nil && _selectedHost != matchingHost) {
            // Navigate to the host page
            [self hostClicked:matchingHost view:nil];
        }
    }
}

#if !TARGET_OS_TV
/// Back into the held stream, once the old stream's screen has fully gone.
/// Opening the new one while the old is still leaving keeps the dead one on top.
- (void)exfilRejoin:(TemporaryApp*)app tries:(NSInteger)tries
{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!self->_exfilOnScreen || self->_background || self.presentedViewController != nil) return;
        UINavigationController* nav = self.navigationController;
        if (nav.transitionCoordinator != nil || nav.topViewController != self || self.view.window == nil) {
            if (tries > 0) [self exfilRejoin:app tries:tries - 1];
            return;
        }
        Log(LOG_I, @"Rejoining %@ after the app came back", app.name);
        [self prepareToStreamApp:app];
        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    });
}
#endif

-(void)handleReturnToForeground
{
    _background = NO;
#if !TARGET_OS_TV
    // The stream was held while away and then dropped: Apollo still has the
    // session, so go straight back into it instead of waiting for a tap
    if (_exfilRejoinUntil != nil && [_exfilRejoinUntil timeIntervalSinceNow] > 0 && _exfilLastApp != nil) {
        TemporaryApp* app = _exfilLastApp;
        _exfilRejoinUntil = nil;
        [self exfilRejoin:app tries:10];
    }
#endif
    
    [self beginForegroundRefresh];
    
    // Check for a pending shortcut action when returning to foreground
    [self handlePendingShortcutAction];
}

-(void)handleEnterBackground
{
    _background = YES;
    
    [_discMan stopDiscovery];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
#if !TARGET_OS_TV
    if (exfilWearingGameSkin) {   // back from a stream in a game's look
        exfilWearingGameSkin = NO;
        [Utils setExfilSessionSkin:-1];
        [Utils applyExfilThemeToWindow:self.view.window];
    }
#endif
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
    
    [self.navigationController setNavigationBarHidden:NO animated:YES];
    
    // Hide 1px border line
    UIImage* fakeImage = [[UIImage alloc] init];
    [self.navigationController.navigationBar setShadowImage:fakeImage];
    [self.navigationController.navigationBar setBackgroundImage:fakeImage forBarPosition:UIBarPositionAny barMetrics:UIBarMetricsDefault];
#if !TARGET_OS_TV
    [Utils styleExfilNavigationBar:self.navigationController.navigationBar];
#endif
    
    // Check for a pending shortcut action when appearing
    [self handlePendingShortcutAction];

#if !TARGET_OS_TV
    // Exfil: the terms of use first (first launch, or when they change), then
    // a first launch with no PCs saved walks through the whole setup
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self exfilFirstLaunchSteps];
    });
#endif
   // no paired PC yet (one found on the Wi-Fi still needs setting up)
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleReturnToForeground)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
#if !TARGET_OS_TV
    [[NSNotificationCenter defaultCenter] addObserverForName:ExfilStreamHoldEndedNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification* note) {
        self->_exfilRejoinUntil = [NSDate dateWithTimeIntervalSinceNow:30 * 60];
    }];
#endif
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleEnterBackground)
                                                 name: UIApplicationWillResignActiveNotification
                                               object: nil];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    _exfilOnScreen = YES;
    [self exfilSyncTitle];
    
    // We can get here on home press while streaming
    // since the stream view segues to us just before
    // entering the background. We can't check the app
    // state here (since it's in transition), so we have
    // to use this function that will use our internal
    // state here to determine whether we're foreground.
    //
    // Note that this is neccessary here as we may enter
    // this view via an error dialog from the stream
    // view, so we won't get a return to active notification
    // for that which would normally fire beginForegroundRefresh.
    [self beginForegroundRefresh];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
#if !TARGET_OS_TV
    [self exfilEndArranging];
#endif
    _exfilOnScreen = NO;
    _exfilTitleLabel.hidden = YES;   // the stream screen shares this bar
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    
    // when discovery stops, we must create a new instance because
    // you cannot restart an NSOperation when it is finished
    [_discMan stopDiscovery];
    
    // Purge the box art cache
    [_boxArtCache removeAllObjects];
    
    // Remove our lifetime observers to avoid triggering them
    // while streaming
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void) retrieveSavedHosts {
    DataManager* dataMan = [[DataManager alloc] init];
    NSArray* hosts = [dataMan getHosts];
    @synchronized(hostList) {
        [hostList addObjectsFromArray:hosts];
        
        // Initialize the non-persistent host state
        for (TemporaryHost* host in hostList) {
            if (host.activeAddress == nil) {
                host.activeAddress = host.localAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.externalAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.address;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.ipv6Address;
            }
        }
    }
}

- (void) updateAllHosts:(NSArray *)hosts {
    // We must copy the array here because it could be modified
    // before our main thread dispatch happens.
    NSArray* hostsCopy = [NSArray arrayWithArray:hosts];
    dispatch_async(dispatch_get_main_queue(), ^{
        Log(LOG_D, @"New host list:");
        for (TemporaryHost* host in hostsCopy) {
            Log(LOG_D, @"Host: \n{\n\t name:%@ \n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", host.name, host.address, host.localAddress, host.externalAddress, host.ipv6Address, host.uuid, host.mac, host.pairState, host.state, host.activeAddress);
        }
        @synchronized(hostList) {
            [hostList removeAllObjects];
            [hostList addObjectsFromArray:hostsCopy];
        }
        [self updateHosts];
    });
}

- (void)updateHostShortcuts {
#if !TARGET_OS_TV
    NSMutableArray* quickActions = [[NSMutableArray alloc] init];
    
    @synchronized (hostList) {
        for (TemporaryHost* host in hostList) {
            // Pair state may be unknown if we haven't polled it yet, but the app list
            // count will persist from paired PCs
            if ([host.appList count] > 0) {
                UIApplicationShortcutItem* shortcut = [[UIApplicationShortcutItem alloc]
                                                       initWithType:@"PC"
                                                       localizedTitle:host.name
                                                       localizedSubtitle:nil
                                                       icon:[UIApplicationShortcutIcon iconWithType:UIApplicationShortcutIconTypePlay]
                                                       userInfo:[NSDictionary dictionaryWithObject:host.uuid forKey:@"UUID"]];
                [quickActions addObject: shortcut];
            }
        }
    }
    
    [UIApplication sharedApplication].shortcutItems = quickActions;
#endif
}

- (void)updateHosts {
    Log(LOG_I, @"Updating hosts...");
    [[hostScrollView subviews] makeObjectsPerformSelector:@selector(removeFromSuperview)];
    UIComputerView* addComp = [[UIComputerView alloc] initForAddWithCallback:self];
    UIComputerView* compView;
    float prevEdge = -1;
    @synchronized (hostList) {
        // Sort the host list in alphabetical order
        NSArray* sortedHostList = [[hostList allObjects] sortedArrayUsingSelector:@selector(compareName:)];
        for (TemporaryHost* comp in sortedHostList) {
            compView = [[UIComputerView alloc] initWithComputer:comp andCallback:self];
            compView.center = CGPointMake([self getCompViewX:compView addComp:addComp prevEdge:prevEdge], hostScrollView.frame.size.height / 2);
            prevEdge = compView.frame.origin.x + compView.frame.size.width;
            [hostScrollView addSubview:compView];
            
            // Start jobs to decode the box art in advance
            for (TemporaryApp* app in comp.appList) {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                    [self updateBoxArtCacheForApp:app];
                });
            }
        }
    }
    
    // Create or delete host shortcuts as needed
    [self updateHostShortcuts];
    
    // Update the title in case we now have a PC
    [self updateTitle];
    
    prevEdge = [self getCompViewX:addComp addComp:addComp prevEdge:prevEdge];
    addComp.center = CGPointMake(prevEdge, hostScrollView.frame.size.height / 2);
    
    [hostScrollView addSubview:addComp];
    [hostScrollView setContentSize:CGSizeMake(prevEdge + addComp.frame.size.width, hostScrollView.frame.size.height)];
    [self exfilCenterHostRow];
}

// Exfil: the PCs are laid out from the left edge. When they all fit, slide the
// row so it sits in the middle of the screen; when they don't, it scrolls as before.
- (void)exfilCenterHostRow {
    CGFloat minX = CGFLOAT_MAX, maxX = 0;
    for (UIView* v in hostScrollView.subviews) {
        if (![v isKindOfClass:[UIComputerView class]]) continue;
        minX = MIN(minX, CGRectGetMinX(v.frame));
        maxX = MAX(maxX, CGRectGetMaxX(v.frame));
    }
    if (minX == CGFLOAT_MAX) return;
    CGFloat width = hostScrollView.bounds.size.width;
    CGFloat shift = (width - (maxX - minX)) / 2 - minX;
    if (maxX - minX > width) return;
    for (UIView* v in hostScrollView.subviews) {
        if (![v isKindOfClass:[UIComputerView class]]) continue;
        v.center = CGPointMake(v.center.x + shift, v.center.y);
    }
    hostScrollView.contentSize = CGSizeMake(width, hostScrollView.frame.size.height);
}

- (float) getCompViewX:(UIComputerView*)comp addComp:(UIComputerView*)addComp prevEdge:(float)prevEdge {
    float padding;
    
#if TARGET_OS_TV
    padding = 100;
#else
    padding = addComp.frame.size.width / 2;
#endif
    
    if (prevEdge == -1) {
        return hostScrollView.frame.origin.x + comp.frame.size.width / 2 + padding;
    } else {
        return prevEdge + comp.frame.size.width / 2 + padding;
    }
}

// This function forces immediate decoding of the UIImage, rather
// than the default lazy decoding that results in janky scrolling.
+ (UIImage*) loadBoxArtForCaching:(TemporaryApp*)app {
    UIImage* boxArt;
    
    NSData* imageData = [NSData dataWithContentsOfFile:[AppAssetManager boxArtPathForApp:app]];
    if (imageData == nil) {
        // No box art on disk
        return nil;
    }
    
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)imageData, NULL);
    CGImageRef cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil);
    
    size_t width = CGImageGetWidth(cgImage);
    size_t height = CGImageGetHeight(cgImage);
    
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef imageContext =  CGBitmapContextCreate(NULL, width, height, 8, width * 4, colorSpace,
                                                       kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(colorSpace);

    CGContextDrawImage(imageContext, CGRectMake(0, 0, width, height), cgImage);
    
    CGImageRef outputImage = CGBitmapContextCreateImage(imageContext);

    boxArt = [UIImage imageWithCGImage:outputImage];
    
    CGImageRelease(outputImage);
    CGContextRelease(imageContext);
    
    CGImageRelease(cgImage);
    CFRelease(source);
    
    return boxArt;
}

- (void) updateBoxArtCacheForApp:(TemporaryApp*)app {
    if ([_boxArtCache objectForKey:app] == nil) {
        UIImage* image = [MainFrameViewController loadBoxArtForCaching:app];
        if (image != nil) {
            // Add the image to our cache if it was present
            [_boxArtCache setObject:image forKey:app];
        }
    }
}

- (void) updateAppsForHost:(TemporaryHost*)host {
    if (host != _selectedHost) {
        Log(LOG_W, @"Mismatched host during app update");
        return;
    }
    
    _sortedAppList = [host.appList allObjects];
    _sortedAppList = [_sortedAppList sortedArrayUsingSelector:@selector(compareName:)];
#if !TARGET_OS_TV
    _sortedAppList = [self exfilApplySavedOrder:_sortedAppList forHost:host];
#endif
    
    if (!_showHiddenApps) {
        NSMutableArray* visibleAppList = [NSMutableArray array];
        for (TemporaryApp* app in _sortedAppList) {
            if (!app.hidden) {
                [visibleAppList addObject:app];
            }
        }
        _sortedAppList = visibleAppList;
    }
    
    [hostScrollView removeFromSuperview];
    [self.collectionView reloadData];
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    UICollectionViewCell* cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"AppCell" forIndexPath:indexPath];
    
    TemporaryApp* app = _sortedAppList[indexPath.row];
    UIAppView* appView = [[UIAppView alloc] initWithApp:app cache:_boxArtCache andCallback:self];
    
    if (appView.bounds.size.width > 10.0) {
        CGFloat scale = cell.bounds.size.width / appView.bounds.size.width;
        [appView setCenter:CGPointMake(appView.bounds.size.width / 2 * scale, appView.bounds.size.height / 2 * scale)];
        appView.transform = CGAffineTransformMakeScale(scale, scale);
    }
    
    [cell.subviews.firstObject removeFromSuperview]; // Remove a view that was previously added
    [cell addSubview:appView];
#if !TARGET_OS_TV
    // Rearranging: tiles wiggle and only move; tapping one does nothing
    appView.userInteractionEnabled = !_exfilArranging;
    [cell.layer removeAnimationForKey:@"exfilWiggle"];
    if (_exfilArranging) {
        CABasicAnimation* wiggle = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        wiggle.fromValue = @(-0.022);
        wiggle.toValue = @(0.022);
        wiggle.duration = 0.13 + 0.02 * (indexPath.item % 3);
        wiggle.autoreverses = YES;
        wiggle.repeatCount = HUGE_VALF;
        [cell.layer addAnimation:wiggle forKey:@"exfilWiggle"];
    }
#endif
    
    // Shadow opacity is controlled inside UIAppView based on whether the app
    // is hidden or not during the update cycle.
    UIBezierPath *shadowPath = [UIBezierPath bezierPathWithRect:cell.bounds];
    cell.layer.masksToBounds = NO;
    cell.layer.shadowColor = [UIColor blackColor].CGColor;
    cell.layer.shadowOffset = CGSizeMake(1.0f, 5.0f);
    cell.layer.shadowPath = shadowPath.CGPath;
    
#if !TARGET_OS_TV
    cell.layer.borderWidth = 1;
    cell.layer.borderColor = [[UIColor colorWithRed:0 green:0 blue:0 alpha:0.3f] CGColor];
    cell.exclusiveTouch = YES;
#endif

    return cell;
}

- (NSInteger)numberOfSectionsInCollectionView:(UICollectionView *)collectionView {
    return 1; // App collection only
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    if (_selectedHost != nil && _sortedAppList != nil) {
        return _sortedAppList.count;
    }
    else {
        return 0;
    }
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    
    // Purge the box art cache on low memory
    [_boxArtCache removeAllObjects];
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    [self.view endEditing:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

#if !TARGET_OS_TV
- (BOOL)shouldAutorotate {
    return YES;
}
#endif

- (void) disableNavigation {
    self.navigationController.navigationBar.topItem.rightBarButtonItem.enabled = NO;
    self.navigationController.navigationBar.topItem.leftBarButtonItem.enabled = NO;
}

- (void) enableNavigation {
    self.navigationController.navigationBar.topItem.rightBarButtonItem.enabled = YES;
    self.navigationController.navigationBar.topItem.leftBarButtonItem.enabled = YES;
}

#if TARGET_OS_TV
- (BOOL)canBecomeFocused {
    return YES;
}
#endif

- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    
#if !TARGET_OS_TV
    if (context.nextFocusedView != nil) {
        [context.nextFocusedView setAlpha:0.8];
    }
    [context.previouslyFocusedView setAlpha:1.0];
#endif
}

#if !TARGET_OS_TV
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [Utils layoutExfilBackgroundInView:self.collectionView.backgroundView];
    // Exfil: on narrow screens (the folded Duo) keep a strip of this screen
    // visible beside Settings, instead of the panel covering everything
    SWRevealViewController* reveal = self.revealViewController;
    CGFloat screenWidth = self.view.window ? self.view.window.bounds.size.width : self.view.bounds.size.width;
    if (reveal != nil && screenWidth > 0) {
        reveal.rearViewRevealWidth = MIN(510, screenWidth - 64);
    }
    // Keep the PC row as wide as the screen (folding, unfolding, rotating) and centred
    if (hostScrollView != nil && hostScrollView.frame.size.width != self.view.bounds.size.width) {
        CGRect f = hostScrollView.frame;
        f.size.width = self.view.bounds.size.width;
        hostScrollView.frame = f;
        [self exfilCenterHostRow];
    }
}
#endif

@end
