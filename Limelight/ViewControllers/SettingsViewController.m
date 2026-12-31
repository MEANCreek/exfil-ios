//
//  SettingsViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/27/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "ExfilGamepad.h"
#import "SettingsViewController.h"
#import "TemporarySettings.h"
#import "DataManager.h"
#import "Utils.h"
#import "SWRevealViewController.h"
#import "StreamFrameViewController.h"

#import <VideoToolbox/VideoToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <PhotosUI/PhotosUI.h>

#if !TARGET_OS_TV
/// A slider with its "NAME   VALUE" label, for the Make it yours rows
@interface ExfilValueSlider : UISlider
@property (nonatomic, copy) NSString* name;
@property (nonatomic, weak) UILabel* label;
@property (nonatomic, copy) NSString* (^format)(double value);
@property (nonatomic, copy) void (^onChange)(double value);
@property (nonatomic) double step;
@end
@implementation ExfilValueSlider
@end
#endif

static const NSInteger kExfilPageTitleTag = 7700;   // "SETTINGS"
static const NSInteger kExfilSectionTag = 7701;     // a card's title

#if !TARGET_OS_TV
/// A boxy segmented toggle (iOS draws its own rounded shape inside
/// UISegmentedControl). Works like one: selectedSegmentIndex + ValueChanged.
/// With a `source`, it stands in for a storyboard UISegmentedControl and
/// keeps it in sync, so Moonlight's own settings code keeps working.
@interface ExfilToggle : UIControl
@property (nonatomic) NSInteger selectedSegmentIndex;
@property (nonatomic, weak) UISegmentedControl* source;
- (instancetype) initWithItems:(NSArray<NSString*>*)items;
- (void) syncFromSource;
@end

@implementation ExfilToggle {
    NSMutableArray<UIButton*>* _buttons;
    NSMutableArray<UIView*>* _dividers;
}

- (instancetype) initWithItems:(NSArray<NSString*>*)items {
    if ((self = [super initWithFrame:CGRectMake(0, 0, 200, 32)])) {
        _buttons = [NSMutableArray array];
        _dividers = [NSMutableArray array];
        self.layer.cornerRadius = [Utils exfilSmallCorner];
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 1;
        self.layer.borderColor = [Utils exfilLineColor].CGColor;
        self.clipsToBounds = YES;
        [self setItems:items];
    }
    return self;
}

- (void) setItems:(NSArray<NSString*>*)items {
    for (UIView* v in _buttons) [v removeFromSuperview];
    for (UIView* v in _dividers) [v removeFromSuperview];
    [_buttons removeAllObjects];
    [_dividers removeAllObjects];
    for (NSUInteger i = 0; i < items.count; i++) {
        UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.tag = i;
        [b setTitle:items[i] forState:UIControlStateNormal];
        b.titleLabel.adjustsFontSizeToFitWidth = YES;
        b.titleLabel.minimumScaleFactor = 0.6;
        [b addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:b];
        [_buttons addObject:b];
        if (i > 0) {
            UIView* d = [[UIView alloc] init];
            d.backgroundColor = [Utils exfilLineColor];
            d.userInteractionEnabled = NO;
            [self addSubview:d];
            [_dividers addObject:d];
        }
    }
    [self restyle];
    [self setNeedsLayout];
}

- (void) setSelectedSegmentIndex:(NSInteger)index {
    _selectedSegmentIndex = index;
    [self restyle];
}

- (void) setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    [self restyle];
}

- (void) restyle {
    for (UIButton* b in _buttons) {
        BOOL on = b.tag == _selectedSegmentIndex && self.enabled;
        b.backgroundColor = on ? [Utils exfilKhaki] : [UIColor colorWithWhite:1 alpha:0.045];
        UIColor* text = on ? [Utils exfilInk]
                           : [[Utils exfilBone] colorWithAlphaComponent:self.enabled ? 0.78 : 0.35];
        [b setTitleColor:text forState:UIControlStateNormal];
        b.titleLabel.font = on ? [Utils exfilFontOfSize:17] : [Utils exfilBodyFontOfSize:17];
        b.userInteractionEnabled = self.enabled;
    }
}

- (void) layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    NSUInteger n = MAX(_buttons.count, 1);
    for (NSUInteger i = 0; i < _buttons.count; i++) {
        CGFloat x0 = round(w * i / n), x1 = round(w * (i + 1) / n);
        _buttons[i].frame = CGRectMake(x0, 0, x1 - x0, h);
        if (i > 0) _dividers[i - 1].frame = CGRectMake(x0, 0, 1, h);
    }
}

- (void) tapped:(UIButton*)b {
    if (b.tag == _selectedSegmentIndex) return;
    [Utils exfilSelectionTick];
    self.selectedSegmentIndex = b.tag;
    UISegmentedControl* source = self.source;
    if (source != nil) {
        source.selectedSegmentIndex = b.tag;
        [source sendActionsForControlEvents:UIControlEventValueChanged];
    }
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

/// Copy the storyboard control's current state (it may change in code)
- (void) syncFromSource {
    UISegmentedControl* source = self.source;
    if (source == nil) return;
    NSMutableArray* titles = [NSMutableArray array];
    for (NSUInteger i = 0; i < source.numberOfSegments; i++) [titles addObject:[source titleForSegmentAtIndex:i] ?: @""];
    BOOL same = titles.count == _buttons.count;
    for (NSUInteger i = 0; same && i < titles.count; i++) same = [[_buttons[i] titleForState:UIControlStateNormal] isEqualToString:titles[i]];
    if (!same) [self setItems:titles];
    self.enabled = source.enabled;
    self.hidden = source.hidden;
    self.selectedSegmentIndex = source.selectedSegmentIndex;
}
@end
#endif


/// Four tiles, one per skin, each previewing its own colours and lettering
@interface ExfilSkinPicker : UIControl
@property (nonatomic) NSInteger skinIndex;
@end
@implementation ExfilSkinPicker {
    NSMutableArray<UIControl*>* _tiles;
}
- (instancetype) init {
    if ((self = [super initWithFrame:CGRectMake(0, 0, 300, 2 * 92 + 10)])) {
        _tiles = [NSMutableArray array];
        _skinIndex = [Utils exfilHomeSkin];
        for (NSInteger i = 0; i < [Utils exfilSkinCount]; i++) {
            ExfilSkin skin = (ExfilSkin)i;
            UIColor* accent = [Utils exfilAccentForSkin:skin];
            UIControl* tile = [[UIControl alloc] init];
            tile.tag = i;
            tile.backgroundColor = [Utils exfilSurfaceForSkin:skin];
            tile.layer.cornerRadius = 14;
            tile.layer.cornerCurve = kCACornerCurveContinuous;
            tile.clipsToBounds = YES;
            tile.accessibilityLabel = [NSString stringWithFormat:@"%@ skin: %@", [Utils exfilSkinName:skin], [Utils exfilSkinDetail:skin]];
            tile.accessibilityTraits = UIAccessibilityTraitButton;
            tile.isAccessibilityElement = YES;

            // A soft wash of the skin's accent from the corner
            CAGradientLayer* glow = [CAGradientLayer layer];
            glow.type = kCAGradientLayerRadial;
            glow.colors = @[(id)[accent colorWithAlphaComponent:0.28].CGColor, (id)[accent colorWithAlphaComponent:0].CGColor];
            glow.startPoint = CGPointMake(1, 0);
            glow.endPoint = CGPointMake(0, 1.1);
            glow.name = @"glow";
            [tile.layer addSublayer:glow];

            UIView* swatch = [[UIView alloc] init];
            swatch.backgroundColor = accent;
            swatch.layer.cornerRadius = 5;
            swatch.tag = 10;
            [tile addSubview:swatch];

            UILabel* name = [[UILabel alloc] init];
            name.attributedText = [[NSAttributedString alloc] initWithString:[Utils exfilSkinName:skin].uppercaseString attributes:@{
                NSFontAttributeName: [Utils exfilFontOfSize:19 skin:skin], NSKernAttributeName: @1.2,
                NSForegroundColorAttributeName: [Utils exfilTextForSkin:skin] }];
            name.tag = 11;
            [tile addSubview:name];

            UILabel* detail = [[UILabel alloc] init];
            detail.text = [Utils exfilSkinDetail:skin];
            detail.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
            detail.textColor = [[Utils exfilTextForSkin:skin] colorWithAlphaComponent:0.6];
            detail.numberOfLines = 2;
            detail.tag = 12;
            [tile addSubview:detail];

            UIImageView* check = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.circle.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold]]];
            check.tintColor = accent;
            check.tag = 13;
            [tile addSubview:check];

            for (UIView* v in tile.subviews) v.userInteractionEnabled = NO;
            [tile addTarget:self action:@selector(tileTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self addSubview:tile];
            [_tiles addObject:tile];
        }
        [self refresh];
    }
    return self;
}
- (void) layoutSubviews {
    [super layoutSubviews];
    CGFloat gap = 10, w = floor((self.bounds.size.width - gap) / 2), h = 92;
    for (UIControl* tile in _tiles) {
        NSInteger i = tile.tag;
        tile.frame = CGRectMake((i % 2) * (w + gap), (i / 2) * (h + gap), w, h);
        for (CALayer* l in tile.layer.sublayers) if ([l.name isEqualToString:@"glow"]) l.frame = tile.bounds;
        [tile viewWithTag:10].frame = CGRectMake(14, 16, 22, 10);
        [tile viewWithTag:13].frame = CGRectMake(w - 32, 10, 22, 22);
        [tile viewWithTag:11].frame = CGRectMake(14, 34, w - 28, 24);
        [tile viewWithTag:12].frame = CGRectMake(14, 58, w - 28, 28);
    }
}
- (void) refresh {
    for (UIControl* tile in _tiles) {
        BOOL on = tile.tag == _skinIndex;
        UIColor* accent = [Utils exfilAccentForSkin:(ExfilSkin)tile.tag];
        tile.layer.borderWidth = on ? 2 : 0.75;
        tile.layer.borderColor = (on ? accent : [Utils exfilHairline]).CGColor;
        [tile viewWithTag:13].hidden = !on;
        tile.accessibilityTraits = UIAccessibilityTraitButton | (on ? UIAccessibilityTraitSelected : 0);
    }
}
- (void) tileTapped:(UIControl*)tile {
    if (tile.tag == _skinIndex) return;
    _skinIndex = tile.tag;
    [Utils exfilSelectionTick];
    [UIView animateWithDuration:0.12 animations:^{ tile.transform = CGAffineTransformMakeScale(0.96, 0.96); }
                     completion:^(BOOL f) { [UIView animateWithDuration:0.18 animations:^{ tile.transform = CGAffineTransformIdentity; }]; }];
    [self refresh];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}
@end

@interface SettingsViewController () <UIColorPickerViewControllerDelegate, PHPickerViewControllerDelegate>
@end

@implementation SettingsViewController {
    NSInteger _bitrate;
    NSInteger _lastSelectedResolutionIndex;
    NSArray<UIView*>* _exfilRows; // the settings rows, top to bottom
    NSMutableArray<UIView*>* _exfilCards; // card backgrounds behind each section
    UILabel* _exfilResolutionLabel;
    UILabel* _exfilPointerLabel;
    UILabel* _exfilLookLabel;
    UILabel* _exfilMouseLabel;
    UILabel* _exfilPadLookLabel;
    UIButton* _exfilCloseButton; // pinned top-right; the only way back when the panel fills a narrow screen
}

@dynamic overrideUserInterfaceStyle;

static NSString* bitrateFormat = @"BITRATE: %.1f MBPS";
static const int bitrateTable[] = {
    500,
    1000,
    1500,
    2000,
    2500,
    3000,
    4000,
    5000,
    6000,
    7000,
    8000,
    9000,
    10000,
    12000,
    15000,
    18000,
    20000,
    30000,
    40000,
    50000,
    60000,
    70000,
    80000,
    100000,
    120000,
    150000,
};

const int RESOLUTION_TABLE_SIZE = 7;
const int RESOLUTION_TABLE_CUSTOM_INDEX = RESOLUTION_TABLE_SIZE - 1;
CGSize resolutionTable[RESOLUTION_TABLE_SIZE];

-(int)getSliderValueForBitrate:(NSInteger)bitrate {
    int i;
    
    for (i = 0; i < (sizeof(bitrateTable) / sizeof(*bitrateTable)); i++) {
        if (bitrate <= bitrateTable[i]) {
            return i;
        }
    }
    
    // Return the last entry in the table
    return i - 1;
}

// This view is rooted at a ScrollView. To make it scrollable,
// we'll update content size here.
// Exfil: lay the rows out in one column that fits the visible part of the
// panel, instead of the storyboard's fixed frames (which ran off the side
// of the iPhone Duo's screens).
- (void) layoutExfilRows {
    if (_exfilRows == nil) {
        return;
    }
    CGFloat visibleWidth = self.view.bounds.size.width;
    if (self.view.window != nil) {
        // The panel can be wider than the screen it's shown on
        visibleWidth = MIN(visibleWidth, self.view.window.bounds.size.width);
    }
#if !TARGET_OS_TV
    SWRevealViewController* reveal = self.revealViewController;
    if (reveal != nil && reveal.rearViewRevealWidth > 0) {
        visibleWidth = MIN(visibleWidth, reveal.rearViewRevealWidth);
    }
#endif
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat left = MAX(16, safe.left + 10);
    CGFloat width = MAX(120, visibleWidth - left - 16);
    __block CGFloat y = MAX(18, safe.top + 6);
    const CGFloat pad = 16;

    if (_exfilCards == nil) _exfilCards = [NSMutableArray array];
    __block NSUInteger cardIndex = 0;
    __block CGFloat cardTop = -1;
    __block CGFloat lastGap = 0;
    void (^closeCard)(void) = ^{
        if (cardTop < 0) return;
        y = y - lastGap + pad;
        UIView* card;
        if (cardIndex < self->_exfilCards.count) {
            card = self->_exfilCards[cardIndex];
        } else {
            card = [[UIView alloc] init];
            [Utils styleExfilPanel:card];
            card.backgroundColor = [UIColor colorWithWhite:0 alpha:0.42];
            card.userInteractionEnabled = NO;
            [self->_exfilCards addObject:card];
        }
        if (card.superview != self.scrollView) {
            UIView* grain = [self.scrollView viewWithTag:7799];
            if (grain.superview == self.scrollView) [self.scrollView insertSubview:card aboveSubview:grain];
            else [self.scrollView insertSubview:card atIndex:0];
        }
        card.hidden = NO;
        card.frame = CGRectMake(left, cardTop, width, y - cardTop);
        [Utils layoutExfilBrackets:card];
        cardIndex++;
        cardTop = -1;
        y += 26;
    };

    for (UIView* row in _exfilRows) {
        if (row.hidden) {
            continue;
        }
        if (row.tag == kExfilPageTitleTag) {
            row.frame = CGRectMake(left + 4, y, width - 8, 40);
            y += 40 + 18;
            continue;
        }
        if (row.tag == kExfilSectionTag) {
            closeCard();
            row.frame = CGRectMake(left + 6, y, width - 12, 18);
            y += 18 + 8;
            cardTop = y;
            y += pad;
            continue;
        }
        CGFloat height = row.frame.size.height;
        BOOL isLabel = [row isKindOfClass:[UILabel class]];
        if (isLabel) {
            height = MAX(height, 22);
        }
        CGFloat inset = cardTop >= 0 ? pad : 0;
        row.frame = CGRectMake(left + inset, y, width - inset * 2, height);
        lastGap = isLabel ? 8 : 20;
        y += height + lastGap;
    }
    closeCard();
    for (NSUInteger i = cardIndex; i < _exfilCards.count; i++) _exfilCards[i].hidden = YES;
}

-(void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
#if !TARGET_OS_TV
    [Utils layoutExfilBackgroundInView:self.view];
#endif
    for (UIView* row in _exfilRows) { // stand-ins copy their storyboard toggle (shown, value) first
        if ([row isKindOfClass:[ExfilToggle class]]) [(ExfilToggle*)row syncFromSource];
    }
    [self layoutExfilRows];
    [self layoutExfilCloseButton];
    for (UIView* row in _exfilRows) {
        if ([row isKindOfClass:[ExfilToggle class]] && ((ExfilToggle*)row).source != nil) {
            ExfilToggle* toggle = (ExfilToggle*)row;
            toggle.source.frame = toggle.frame; // so the scroll size math sees it in place
        }
    }
    if (!self.resolutionDisplayView.hidden) {
        [self updateResolutionDisplayViewText];
    }

    CGFloat highestViewY = 0;
    
    // Enumerate the scroll view's subviews looking for the
    // highest view Y value to set our scroll view's content
    // size.
    for (UIView* view in self.scrollView.subviews) {
        // UIScrollViews have 2 default child views
        // which represent the horizontal and vertical scrolling
        // indicators. Ignore any views we don't recognize.
        if (![view isKindOfClass:[UILabel class]] &&
            ![view isKindOfClass:[UIControl class]]) { // sliders, buttons, toggles
            continue;
        }
        if (view.hidden || view.alpha == 0) {
            continue; // hidden rows and the invisible storyboard toggles behind the boxy ones
        }
        
        CGFloat currentViewY = view.frame.origin.y + view.frame.size.height;
        if (currentViewY > highestViewY) {
            highestViewY = currentViewY;
        }
    }
    
    // Add a bit of padding so the view doesn't end right at the button of the display
    self.scrollView.contentSize = CGSizeMake(self.scrollView.contentSize.width,
                                             highestViewY + 20);
#if !TARGET_OS_TV
    NSNumber* restoreY = [[NSUserDefaults standardUserDefaults] objectForKey:@"ExfilSettingsRestoreY"];
    if (restoreY != nil && highestViewY > 0) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"ExfilSettingsRestoreY"];
        CGFloat maxY = MAX(0, self.scrollView.contentSize.height - self.scrollView.bounds.size.height);
        self.scrollView.contentOffset = CGPointMake(0, MIN(restoreY.doubleValue, maxY));
    }
#endif
}

// Adjust the subviews for the safe area on the iPhone X.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    
    // Exfil: the old fix here shifted every row 20 points right each time it
    // ran, which pushed Settings off the screen after a fold or rotation.
    // layoutExfilRows accounts for the safe area instead.
    [self.view setNeedsLayout];
}

BOOL isCustomResolution(CGSize res) {
    if (res.width == 0 && res.height == 0) {
        return NO;
    }
    
    for (int i = 0; i < RESOLUTION_TABLE_CUSTOM_INDEX; i++) {
        if (res.width == resolutionTable[i].width && res.height == resolutionTable[i].height) {
            return NO;
        }
    }
    
    return YES;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    // Always run settings in dark mode because we want the light fonts
    if (@available(iOS 13.0, tvOS 13.0, *)) {
        self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    }
#if !TARGET_OS_TV
    [Utils applyExfilBackgroundToView:self.view];
    self.scrollView.backgroundColor = UIColor.clearColor;
#endif

    // Exfil: remember the rows in their storyboard order and restyle the headings
    NSMutableArray<UIView*>* rows = [NSMutableArray array];
    for (UIView* view in self.scrollView.subviews) {
        if ([view isKindOfClass:[UILabel class]] ||
            [view isKindOfClass:[UISegmentedControl class]] ||
            [view isKindOfClass:[UISlider class]] ||
            view == self.resolutionDisplayView) {
            [rows addObject:view];
        }
    }
    [rows sortUsingComparator:^NSComparisonResult(UIView* a, UIView* b) {
        return a.frame.origin.y < b.frame.origin.y ? NSOrderedAscending :
               a.frame.origin.y > b.frame.origin.y ? NSOrderedDescending : NSOrderedSame;
    }];
    _exfilRows = rows;
#if !TARGET_OS_TV
    for (UIView* row in rows) {
        if ([row isKindOfClass:[UILabel class]]) {
            UILabel* label = (UILabel*)row;
            label.text = label.text.uppercaseString;
            label.font = [Utils exfilFontOfSize:18];
            label.textColor = [Utils exfilBone];
            label.adjustsFontSizeToFitWidth = YES;
            label.minimumScaleFactor = 0.7;
            if ([label.text isEqualToString:@"RESOLUTION"]) {
                _exfilResolutionLabel = label;
            }
            // Tarkov only takes mouse and keyboard, so Moonlight's gamepad options don't apply
            NSDictionary<NSString*, UISegmentedControl*>* gamepadRows = @{
                @"ON-SCREEN CONTROLS": self.onscreenControlSelector,
                @"MULTI-CONTROLLER MODE": self.multiControllerSelector,
                @"SWAP A/B AND X/Y BUTTONS": self.swapABXYButtonsSelector,
            };
            if (gamepadRows[label.text] != nil) {
                label.hidden = YES;
                gamepadRows[label.text].hidden = YES;
            }
            if ([label.text isEqualToString:@"STATISTICS OVERLAY"]) {
                // Replaced by Exfil's connection monitor (in the Exfil section)
                label.hidden = YES;
                self.statsOverlaySelector.hidden = YES;
                [self.statsOverlaySelector setSelectedSegmentIndex:0];
            }
            if ([label.text isEqualToString:@"CITRIX X1 MOUSE SUPPORT"]) {
                // Only for an old Citrix-branded mouse; ordinary Bluetooth mice work without it
                label.hidden = YES;
                self.btMouseSelector.hidden = YES;
                [self.btMouseSelector setSelectedSegmentIndex:0];
            }
            if ([label.text isEqualToString:@"PLAY AUDIO ON PC"]) {
                // Replaced by Exfil's "Sound plays on" (phone, PC or both)
                label.hidden = YES;
                self.audioOnPCSelector.hidden = YES;
            }
            if ([label.text isEqualToString:@"OPTIMIZE GAME SETTINGS"]) {
                // A GeForce Experience flag that Apollo decides for itself; kept as it was, just hidden
                label.hidden = YES;
                self.optimizeSettingsSelector.hidden = YES;
            }
        }
    }
    // Boxy stand-ins for Moonlight's storyboard toggles; the originals stay
    // (invisible) so the existing settings code reads and writes them as before
    NSMutableArray<UIView*>* mapped = [NSMutableArray array];
    for (UIView* row in _exfilRows) {
        if ([row isKindOfClass:[UISegmentedControl class]]) {
            UISegmentedControl* original = (UISegmentedControl*)row;
            ExfilToggle* toggle = [[ExfilToggle alloc] initWithItems:@[]];
            toggle.source = original;
            toggle.hidden = original.hidden;
            [toggle syncFromSource];
            original.alpha = 0;
            original.userInteractionEnabled = NO;
            [self.scrollView addSubview:toggle];
            [mapped addObject:toggle];
        } else {
            [mapped addObject:row];
        }
    }
    _exfilRows = mapped;
    [self updateExfilResolutionRow];
    _exfilRows = [[self exfilRows] arrayByAddingObjectsFromArray:_exfilRows];
#endif
    
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* currentSettings = [dataMan getSettings];
    
    // Ensure we pick a bitrate that falls exactly onto a slider notch
    _bitrate = bitrateTable[[self getSliderValueForBitrate:[currentSettings.bitrate intValue]]];

    // Get the size of the screen with and without safe area insets
    UIWindow *window = UIApplication.sharedApplication.windows.firstObject;
    CGFloat screenScale = window.screen.scale;
    CGFloat safeAreaWidth = (window.frame.size.width - window.safeAreaInsets.left - window.safeAreaInsets.right) * screenScale;
    CGFloat fullScreenWidth = window.frame.size.width * screenScale;
    CGFloat fullScreenHeight = window.frame.size.height * screenScale;
    
    self.resolutionDisplayView.layer.cornerRadius = [Utils exfilCorner];
    self.resolutionDisplayView.clipsToBounds = YES;
    UITapGestureRecognizer *resolutionDisplayViewTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(resolutionDisplayViewTapped:)];
    [self.resolutionDisplayView addGestureRecognizer:resolutionDisplayViewTap];
    
    resolutionTable[0] = CGSizeMake(640, 360);
    resolutionTable[1] = CGSizeMake(1280, 720);
    resolutionTable[2] = CGSizeMake(1920, 1080);
    resolutionTable[3] = CGSizeMake(3840, 2160);
    resolutionTable[4] = CGSizeMake(safeAreaWidth, fullScreenHeight);
    resolutionTable[5] = CGSizeMake(fullScreenWidth, fullScreenHeight);
    resolutionTable[6] = CGSizeMake([currentSettings.width integerValue], [currentSettings.height integerValue]); // custom initial value
    
    // Don't populate the custom entry unless we have a custom resolution
    if (!isCustomResolution(resolutionTable[6])) {
        resolutionTable[6] = CGSizeMake(0, 0);
    }
    
    NSInteger framerate;
    switch ([currentSettings.framerate integerValue]) {
        case 30:
            framerate = 0;
            break;
        default:
        case 60:
            framerate = 1;
            break;
        case 120:
            framerate = 2;
            break;
    }

    NSInteger resolution = 1;
    for (int i = 0; i < RESOLUTION_TABLE_SIZE; i++) {
        if ((int) resolutionTable[i].height == [currentSettings.height intValue]
            && (int) resolutionTable[i].width == [currentSettings.width intValue]) {
            resolution = i;
            break;
        }
    }

    // Only show the 120 FPS option if we have a > 60-ish Hz display
    bool enable120Fps = false;
    if (@available(iOS 10.3, tvOS 10.3, *)) {
        if ([UIScreen mainScreen].maximumFramesPerSecond > 62) {
            enable120Fps = true;
        }
    }
    if (!enable120Fps) {
        [self.framerateSelector removeSegmentAtIndex:2 animated:NO];
    }

    // Disable codec selector segments for unsupported codecs
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
    if (!VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1))
#endif
    {
        [self.codecSelector removeSegmentAtIndex:2 animated:NO];
    }
    if (!VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        [self.codecSelector removeSegmentAtIndex:1 animated:NO];

        // Only enable the 4K option for "recent" devices. We'll judge that by whether
        // they support HEVC decoding (A9 or later).
        [self.resolutionSelector setEnabled:NO forSegmentAtIndex:3];
    }
    switch (currentSettings.preferredCodec) {
        case CODEC_PREF_AUTO:
            [self.codecSelector setSelectedSegmentIndex:self.codecSelector.numberOfSegments - 1];
            break;
            
        case CODEC_PREF_AV1:
            [self.codecSelector setSelectedSegmentIndex:2];
            break;
            
        case CODEC_PREF_HEVC:
            [self.codecSelector setSelectedSegmentIndex:1];
            break;
            
        case CODEC_PREF_H264:
            [self.codecSelector setSelectedSegmentIndex:0];
            break;
    }
    
    if (!VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) || !(AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10)) {
        [self.hdrSelector removeAllSegments];
        [self.hdrSelector insertSegmentWithTitle:@"Unsupported on this device" atIndex:0 animated:NO];
        [self.hdrSelector setEnabled:NO];
    }
    else {
        [self.hdrSelector setSelectedSegmentIndex:currentSettings.enableHdr ? 1 : 0];
    }
    
    [self.touchModeSelector setSelectedSegmentIndex:currentSettings.absoluteTouchMode ? 1 : 0];
    [self.touchModeSelector addTarget:self action:@selector(touchModeChanged) forControlEvents:UIControlEventValueChanged];
    [self.statsOverlaySelector setSelectedSegmentIndex:currentSettings.statsOverlay ? 1 : 0];
    [self.btMouseSelector setSelectedSegmentIndex:0]; // Exfil: Citrix X1 support is hidden and always off
    [self.optimizeSettingsSelector setSelectedSegmentIndex:currentSettings.optimizeGames ? 1 : 0];
    [self.framePacingSelector setSelectedSegmentIndex:currentSettings.useFramePacing ? 1 : 0];
    [self.multiControllerSelector setSelectedSegmentIndex:currentSettings.multiController ? 1 : 0];
    [self.swapABXYButtonsSelector setSelectedSegmentIndex:currentSettings.swapABXYButtons ? 1 : 0];
    [self.audioOnPCSelector setSelectedSegmentIndex:currentSettings.playAudioOnPC ? 1 : 0];
    NSInteger onscreenControls = [currentSettings.onscreenControls integerValue];
    _lastSelectedResolutionIndex = resolution;
    [self.resolutionSelector setSelectedSegmentIndex:resolution];
    [self.resolutionSelector addTarget:self action:@selector(newResolutionChosen) forControlEvents:UIControlEventValueChanged];
    [self.framerateSelector setSelectedSegmentIndex:framerate];
    [self.framerateSelector addTarget:self action:@selector(updateBitrate) forControlEvents:UIControlEventValueChanged];
    [self.onscreenControlSelector setSelectedSegmentIndex:onscreenControls];
    [self.onscreenControlSelector setEnabled:!currentSettings.absoluteTouchMode];
    [self.bitrateSlider setMinimumValue:0];
    [self.bitrateSlider setMaximumValue:(sizeof(bitrateTable) / sizeof(*bitrateTable)) - 1];
    [self.bitrateSlider setValue:[self getSliderValueForBitrate:_bitrate] animated:YES];
    [self.bitrateSlider addTarget:self action:@selector(bitrateSliderMoved) forControlEvents:UIControlEventValueChanged];
    [self updateBitrateText];
    [self updateResolutionDisplayViewText];
}

- (void) touchModeChanged {
    // Disable on-screen controls in absolute touch mode
    [self.onscreenControlSelector setEnabled:[self.touchModeSelector selectedSegmentIndex] == 0];
}

- (void) updateBitrate {
    NSInteger fps = [self getChosenFrameRate];
    NSInteger width = [self getChosenStreamWidth];
    NSInteger height = [self getChosenStreamHeight];
    NSInteger defaultBitrate;
    
    // This logic is shamelessly stolen from Moonlight Qt:
    // https://github.com/moonlight-stream/moonlight-qt/blob/master/app/settings/streamingpreferences.cpp
    
    // Don't scale bitrate linearly beyond 60 FPS. It's definitely not a linear
    // bitrate increase for frame rate once we get to values that high.
    float frameRateFactor = (fps <= 60 ? fps : (sqrtf(fps / 60.f) * 60.f)) / 30.f;

    // TODO: Collect some empirical data to see if these defaults make sense.
    // We're just using the values that the Shield used, as we have for years.
    struct {
        NSInteger pixels;
        int factor;
    } resTable[] = {
        { 640 * 360, 1 },
        { 854 * 480, 2 },
        { 1280 * 720, 5 },
        { 1920 * 1080, 10 },
        { 2560 * 1440, 20 },
        { 3840 * 2160, 40 },
        { -1, -1 }
    };

    // Calculate the resolution factor by linear interpolation of the resolution table
    float resolutionFactor;
    NSInteger pixels = width * height;
    for (int i = 0;; i++) {
        if (pixels == resTable[i].pixels) {
            // We can bail immediately for exact matches
            resolutionFactor = resTable[i].factor;
            break;
        }
        else if (pixels < resTable[i].pixels) {
            if (i == 0) {
                // Never go below the lowest resolution entry
                resolutionFactor = resTable[i].factor;
            }
            else {
                // Interpolate between the entry greater than the chosen resolution (i) and the entry less than the chosen resolution (i-1)
                resolutionFactor = ((float)(pixels - resTable[i-1].pixels) / (resTable[i].pixels - resTable[i-1].pixels)) * (resTable[i].factor - resTable[i-1].factor) + resTable[i-1].factor;
            }
            break;
        }
        else if (resTable[i].pixels == -1) {
            // Never go above the highest resolution entry
            resolutionFactor = resTable[i-1].factor;
            break;
        }
    }

    defaultBitrate = round(resolutionFactor * frameRateFactor) * 1000;
    _bitrate = MIN(defaultBitrate, 100000);
    [self.bitrateSlider setValue:[self getSliderValueForBitrate:_bitrate] animated:YES];
    
    [self updateBitrateText];
}

- (void) newResolutionChosen {
    BOOL lastSegmentSelected = [self.resolutionSelector selectedSegmentIndex] + 1 == [self.resolutionSelector numberOfSegments];
    if (lastSegmentSelected) {
        [self promptCustomResolutionDialog];
    }
    else {
        [self updateBitrate];
        [self updateResolutionDisplayViewText];
        _lastSelectedResolutionIndex = [self.resolutionSelector selectedSegmentIndex];
    }
}

- (void) promptCustomResolutionDialog {
    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"Enter Custom Resolution" message:nil preferredStyle:UIAlertControllerStyleAlert];

    [alertController addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"Video Width";
        textField.clearButtonMode = UITextFieldViewModeAlways;
        textField.borderStyle = UITextBorderStyleRoundedRect;
        textField.keyboardType = UIKeyboardTypeNumberPad;
        
        if (resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].width == 0) {
            textField.text = @"";
        }
        else {
            textField.text = [NSString stringWithFormat:@"%d", (int) resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].width];
        }
    }];

    [alertController addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"Video Height";
        textField.clearButtonMode = UITextFieldViewModeAlways;
        textField.borderStyle = UITextBorderStyleRoundedRect;
        textField.keyboardType = UIKeyboardTypeNumberPad;
        
        if (resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].height == 0) {
            textField.text = @"";
        }
        else {
            textField.text = [NSString stringWithFormat:@"%d", (int) resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].height];
        }
    }];

    [alertController addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSArray * textfields = alertController.textFields;
        UITextField *widthField = textfields[0];
        UITextField *heightField = textfields[1];
        
        long width = [widthField.text integerValue];
        long height = [heightField.text integerValue];
        if (width <= 0 || height <= 0) {
            // Restore the previous selection
            [self.resolutionSelector setSelectedSegmentIndex:self->_lastSelectedResolutionIndex];
            return;
        }
        
        // H.264 maximum
        int maxResolutionDimension = 4096;
        if (@available(iOS 11.0, tvOS 11.0, *)) {
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                // HEVC maximum
                maxResolutionDimension = 8192;
            }
        }
        
        // Cap to maximum valid dimensions
        width = MIN(width, maxResolutionDimension);
        height = MIN(height, maxResolutionDimension);
        
        // Cap to minimum valid dimensions
        width = MAX(width, 256);
        height = MAX(height, 256);

        resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX] = CGSizeMake(width, height);
        [self updateBitrate];
        [self updateResolutionDisplayViewText];
        self->_lastSelectedResolutionIndex = [self.resolutionSelector selectedSegmentIndex];
        
        UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"Custom Resolution Selected" message: @"Custom resolutions are not officially supported by GeForce Experience, so it will not set your host display resolution. You will need to set it manually while in game.\n\nResolutions that are not supported by your client or host PC may cause streaming errors." preferredStyle:UIAlertControllerStyleAlert];
        [alertController addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alertController animated:YES completion:nil];
    }]];

    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        // Restore the previous selection
        [self.resolutionSelector setSelectedSegmentIndex:self->_lastSelectedResolutionIndex];
    }]];

    [self presentViewController:alertController animated:YES completion:nil];
}

- (void)resolutionDisplayViewTapped:(UITapGestureRecognizer *)sender {
    NSURL *url = [NSURL URLWithString:@"https://moonlight-stream.org/custom-resolution"];
    if ([[UIApplication sharedApplication] canOpenURL:url]) {
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    }
}

- (void) updateResolutionDisplayViewText {
    NSInteger width = [self getChosenStreamWidth];
    NSInteger height = [self getChosenStreamHeight];
    CGFloat viewFrameWidth = self.resolutionDisplayView.frame.size.width;
    CGFloat viewFrameHeight = self.resolutionDisplayView.frame.size.height;
    CGFloat padding = 10;
    CGFloat fontSize = [UIFont smallSystemFontSize];
    
    for (UIView *subview in self.resolutionDisplayView.subviews) {
        [subview removeFromSuperview];
    }
    UILabel *label1 = [[UILabel alloc] init];
    label1.text = @"Set PC/Game resolution: ";
    label1.font = [UIFont systemFontOfSize:fontSize];
    [label1 sizeToFit];
    label1.frame = CGRectMake(padding, (viewFrameHeight - label1.frame.size.height) / 2, label1.frame.size.width, label1.frame.size.height);

    UILabel *label2 = [[UILabel alloc] init];
    label2.text = [NSString stringWithFormat:@"%ld x %ld", (long)width, (long)height];
    [label2 sizeToFit];
    label2.frame = CGRectMake(viewFrameWidth - label2.frame.size.width - padding, (viewFrameHeight - label2.frame.size.height) / 2, label2.frame.size.width, label2.frame.size.height);

    [self.resolutionDisplayView addSubview:label1];
    [self.resolutionDisplayView addSubview:label2];
}

- (void) bitrateSliderMoved {
    assert(self.bitrateSlider.value < (sizeof(bitrateTable) / sizeof(*bitrateTable)));
    _bitrate = bitrateTable[(int)self.bitrateSlider.value];
    [self updateBitrateText];
}

- (void) updateBitrateText {
    // Display bitrate in Mbps
    [self.bitrateLabel setText:[NSString stringWithFormat:bitrateFormat, _bitrate / 1000.]];
}

- (NSInteger) getChosenFrameRate {
    switch ([self.framerateSelector selectedSegmentIndex]) {
        case 0:
            return 30;
        case 1:
            return 60;
        case 2:
            return 120;
        default:
            abort();
    }
}

- (uint32_t) getChosenCodecPreference {
    // Auto is always the last segment
    if (self.codecSelector.selectedSegmentIndex == self.codecSelector.numberOfSegments - 1) {
        return CODEC_PREF_AUTO;
    }
    else {
        switch (self.codecSelector.selectedSegmentIndex) {
            case 0:
                return CODEC_PREF_H264;
                
            case 1:
                return CODEC_PREF_HEVC;
                
            case 2:
                return CODEC_PREF_AV1;
                
            default:
                abort();
        }
    }
}

- (NSInteger) getChosenStreamHeight {
#if !TARGET_OS_TV
    if ([Utils matchScreenEnabled]) {
        return (NSInteger)[self exfilScreenStreamSize].height;
    }
#endif
    // because the 4k resolution can be removed
    BOOL lastSegmentSelected = [self.resolutionSelector selectedSegmentIndex] + 1 == [self.resolutionSelector numberOfSegments];
    if (lastSegmentSelected) {
        return resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].height;
    }

    return resolutionTable[[self.resolutionSelector selectedSegmentIndex]].height;
}

- (NSInteger) getChosenStreamWidth {
#if !TARGET_OS_TV
    if ([Utils matchScreenEnabled]) {
        return (NSInteger)[self exfilScreenStreamSize].width;
    }
#endif
    // because the 4k resolution can be removed
    BOOL lastSegmentSelected = [self.resolutionSelector selectedSegmentIndex] + 1 == [self.resolutionSelector numberOfSegments];
    if (lastSegmentSelected) {
        return resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].width;
    }

    return resolutionTable[[self.resolutionSelector selectedSegmentIndex]].width;
}

- (void) saveSettings {
    DataManager* dataMan = [[DataManager alloc] init];
    NSInteger framerate = [self getChosenFrameRate];
    NSInteger height = [self getChosenStreamHeight];
    NSInteger width = [self getChosenStreamWidth];
#if TARGET_OS_TV
    NSInteger onscreenControls = [self.onscreenControlSelector selectedSegmentIndex];
#else
    NSInteger onscreenControls = 0; // Exfil: no on-screen gamepad
#endif
    BOOL optimizeGames = [self.optimizeSettingsSelector selectedSegmentIndex] == 1;
    BOOL multiController = [self.multiControllerSelector selectedSegmentIndex] == 1;
    BOOL swapABXYButtons = [self.swapABXYButtonsSelector selectedSegmentIndex] == 1;
    BOOL audioOnPC = [self.audioOnPCSelector selectedSegmentIndex] == 1;
    uint32_t preferredCodec = [self getChosenCodecPreference];
    BOOL btMouseSupport = [self.btMouseSelector selectedSegmentIndex] == 1;
    BOOL useFramePacing = [self.framePacingSelector selectedSegmentIndex] == 1;
    BOOL absoluteTouchMode = [self.touchModeSelector selectedSegmentIndex] == 1;
    BOOL statsOverlay = [self.statsOverlaySelector selectedSegmentIndex] == 1;
    BOOL enableHdr = [self.hdrSelector selectedSegmentIndex] == 1;
    [dataMan saveSettingsWithBitrate:_bitrate
                           framerate:framerate
                              height:height
                               width:width
                         audioConfig:2 // Stereo
                    onscreenControls:onscreenControls
                       optimizeGames:optimizeGames
                     multiController:multiController
                     swapABXYButtons:swapABXYButtons
                           audioOnPC:audioOnPC
                      preferredCodec:preferredCodec
                      useFramePacing:useFramePacing
                           enableHdr:enableHdr
                      btMouseSupport:btMouseSupport
                   absoluteTouchMode:absoluteTouchMode
                        statsOverlay:statsOverlay];
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}


#if !TARGET_OS_TV
- (CGSize) exfilScreenStreamSize {
    UIWindow* window = self.view.window ?: UIApplication.sharedApplication.windows.firstObject;
    return [Utils streamSizeForBounds:[Utils exfilStreamAreaForWindowSize:window.bounds.size safeBottom:window.safeAreaInsets.bottom] scale:window.screen.scale portrait:window.bounds.size.height > window.bounds.size.width];
}
#endif

#if !TARGET_OS_TV
#pragma mark - Exfil settings

/// A card's title, small and tracked out, above the card
- (UILabel*) exfilSection:(NSString*)text {
    UILabel* label = [self exfilHeading:@""];
    NSMutableAttributedString* title = [[NSMutableAttributedString alloc] initWithString:@"■  " attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:9 weight:UIFontWeightBlack],
        NSForegroundColorAttributeName: [Utils exfilKhaki],
        NSBaselineOffsetAttributeName: @2.5 }];
    [title appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:15],
        NSForegroundColorAttributeName: [Utils exfilKhaki],
        NSKernAttributeName: @2.4 }]];
    label.attributedText = title;
    label.tag = kExfilSectionTag;
    return label;
}

/// "NAME   VALUE" for the slider rows
- (NSAttributedString*) exfilName:(NSString*)name value:(NSString*)value {
    NSMutableAttributedString* text = [[NSMutableAttributedString alloc] initWithString:name attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:18], NSForegroundColorAttributeName: [Utils exfilBone] }];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@"   " stringByAppendingString:value] attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:18], NSForegroundColorAttributeName: [Utils exfilKhaki] }]];
    return text;
}

- (UILabel*) exfilHeading:(NSString*)text {
    UILabel* label = [[UILabel alloc] init];
    label.text = text;
    label.font = [Utils exfilFontOfSize:18];
    label.textColor = [Utils exfilBone];
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.7;
    label.frame = CGRectMake(0, 0, 200, 24);
    [self.scrollView addSubview:label];
    return label;
}

- (UIControl*) exfilSegments:(NSArray<NSString*>*)titles selected:(NSInteger)index action:(SEL)action {
    ExfilToggle* control = [[ExfilToggle alloc] initWithItems:titles];
    control.selectedSegmentIndex = index;
    [control addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:control];
    return control;
}

// A round close button in the top-right corner of the visible panel, matching
// the stream dock's glass buttons. It stays put while the settings scroll.
- (void) layoutExfilCloseButton {
#if !TARGET_OS_TV
    SWRevealViewController* reveal = self.revealViewController;
    if (reveal == nil) return;
    if (_exfilCloseButton == nil) {
        UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
        UIImageSymbolConfiguration* config = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
        [button setImage:[[UIImage systemImageNamed:@"xmark" withConfiguration:config] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
        button.tintColor = [Utils exfilBone];
        button.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
        button.layer.cornerRadius = [Utils exfilCorner];
        button.layer.borderWidth = 0.75;
        button.layer.borderColor = [Utils exfilHairline].CGColor;
        button.accessibilityLabel = @"Close settings";
        [button addTarget:self action:@selector(exfilCloseTapped) forControlEvents:UIControlEventTouchUpInside];
        _exfilCloseButton = button;
        [self.view addSubview:button];
    }
    CGFloat visibleWidth = self.view.bounds.size.width;
    if (self.view.window != nil) visibleWidth = MIN(visibleWidth, self.view.window.bounds.size.width);
    if (reveal.rearViewRevealWidth > 0) visibleWidth = MIN(visibleWidth, reveal.rearViewRevealWidth);
    UIEdgeInsets safe = self.view.safeAreaInsets;
    _exfilCloseButton.frame = CGRectMake(visibleWidth - 16 - 40, MAX(18, safe.top + 6), 40, 40);
    [self.view bringSubviewToFront:_exfilCloseButton];
#endif
}

- (void) exfilCloseTapped {
#if !TARGET_OS_TV
    // Closing the panel saves the settings (MainFrameViewController's reveal delegate)
    [self.revealViewController revealToggleAnimated:YES];
#endif
}

- (void) exfilMatchGamesChanged:(UISegmentedControl*)control {
    [Utils setExfilSkinMatchGames:control.selectedSegmentIndex == 1];
    [Utils exfilSelectionTick];
}

- (void) exfilSkinChanged:(ExfilSkinPicker*)picker {
    // Let the tile animate, then rebuild the app in the new skin
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self saveSettings];
        [Utils setExfilSkin:(ExfilSkin)picker.skinIndex];
    });
}

- (NSArray<UIView*>*) exfilRows {
    UILabel* section = [self exfilHeading:@""];
    section.attributedText = [[NSAttributedString alloc] initWithString:@"SETTINGS" attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:34],
        NSForegroundColorAttributeName: [Utils exfilBone],
        NSKernAttributeName: @3 }];
    section.tag = kExfilPageTitleTag;

    _exfilPointerLabel = [self exfilHeading:@""];
    [self updateExfilPointerLabel];
    UISlider* pointer = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 200, 34)];
    pointer.minimumValue = 0.5;
    pointer.maximumValue = 2.0;
    pointer.value = [Utils exfilPointerSpeed];
    [pointer addTarget:self action:@selector(exfilPointerSpeedChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:pointer];

    _exfilMouseLabel = [self exfilHeading:@""];
    [self updateExfilMouseLabel];
    UISlider* mouse = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 200, 34)];
    mouse.minimumValue = 0.2;
    mouse.maximumValue = 4.0;
    mouse.value = [Utils exfilMouseSensitivity];
    [mouse addTarget:self action:@selector(exfilMouseChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:mouse];

    _exfilLookLabel = [self exfilHeading:@""];
    [self updateExfilLookLabel];
    UISlider* look = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 200, 34)];
    look.minimumValue = 0.3;
    look.maximumValue = 3.0;
    look.value = [Utils exfilLookSensitivity];
    [look addTarget:self action:@selector(exfilLookChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:look];

    _exfilPadLookLabel = [self exfilHeading:@""];
    [self updateExfilPadLookLabel];
    UISlider* padLook = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 200, 34)];
    padLook.minimumValue = 0.3;
    padLook.maximumValue = 3.0;
    padLook.value = [ExfilGamepad lookSensitivity];
    [padLook addTarget:self action:@selector(exfilPadLookChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:padLook];

    ExfilSkinPicker* skins = [[ExfilSkinPicker alloc] init];
    [skins addTarget:self action:@selector(exfilSkinChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:skins];

    NSArray* rows = @[
        section,
        [self exfilSection:@"SKIN"],
        skins,
        [self exfilHeading:@"MATCH THE GAME YOU OPEN"],
        [self exfilSegments:@[@"Off", @"On"] selected:[Utils exfilSkinMatchGames] ? 1 : 0 action:@selector(exfilMatchGamesChanged:)],
        [self exfilSection:@"MAKE IT YOURS"],
        [self exfilHeading:@"ACCENT COLOUR"],
        [self exfilCardButton:@"PICK A COLOUR" symbol:@"paintpalette" action:@selector(exfilPickAccentTapped)],
        [Utils exfilCustomAccent] != nil ? [self exfilCardButton:@"BACK TO THE SKIN'S COLOUR" symbol:@"arrow.uturn.backward" action:@selector(exfilClearAccentTapped)] : (id)[NSNull null],
        [self exfilCardButton:@"RESET THE LOOK" symbol:@"arrow.counterclockwise" action:@selector(exfilResetLookTapped)],
        [self exfilSection:@"ON-SCREEN CONTROLLER"],
        [self exfilHeading:@"BUTTON STYLE"],
        [self exfilSegments:@[@"Glass", @"Solid", @"Outline"] selected:[Utils exfilPadStyle] action:@selector(exfilPadStyleChanged:)],
        [self exfilValueSliderNamed:@"SIZE" min:0.7 max:1.4 value:[Utils exfilPadScale] step:0.05
                             format:^NSString*(double v) { return [NSString stringWithFormat:@"%d%%", (int)round(v * 100)]; }
                           onChange:^(double v) { [Utils setExfilPadScale:v]; }],
        [self exfilValueSliderNamed:@"OPACITY" min:0.25 max:1.0 value:[Utils exfilPadOpacity] step:0.05
                             format:^NSString*(double v) { return [NSString stringWithFormat:@"%d%%", (int)round(v * 100)]; }
                           onChange:^(double v) { [Utils setExfilPadOpacity:v]; }],
        [self exfilSection:@"CONTROL BAR"],
        [self exfilHeading:@"SIZE"],
        [self exfilSegments:@[@"Compact", @"Regular", @"Large"] selected:[Utils exfilDockSize] action:@selector(exfilDockSizeChanged:)],
        [self exfilValueSliderNamed:@"OPACITY" min:0.35 max:1.0 value:[Utils exfilDockOpacity] step:0.05
                             format:^NSString*(double v) { return [NSString stringWithFormat:@"%d%%", (int)round(v * 100)]; }
                           onChange:^(double v) { [Utils setExfilDockOpacity:v]; }],
        [self exfilSection:@"STATUS BAR"],
        [self exfilHeading:@"STARTS AT"],
        [self exfilSegments:@[@"Top left", @"Top middle", @"Top right"] selected:[Utils exfilHudCorner] action:@selector(exfilHudCornerChanged:)],
        [self exfilHeading:@"TEXT SIZE"],
        [self exfilSegments:@[@"Small", @"Regular", @"Large"] selected:[Utils exfilHudTextSize] action:@selector(exfilHudTextChanged:)],
        [self exfilValueSliderNamed:@"OPACITY" min:0.35 max:1.0 value:[Utils exfilHudOpacity] step:0.05
                             format:^NSString*(double v) { return [NSString stringWithFormat:@"%d%%", (int)round(v * 100)]; }
                           onChange:^(double v) { [Utils setExfilHudOpacity:v]; }],
        [self exfilSection:@"TRACKPAD"],
        _exfilPointerLabel, pointer,
        [self exfilHeading:@"POINTER ACCELERATION"],
        [self exfilSegments:@[@"Off", @"On"] selected:[Utils exfilPointerAcceleration] ? 1 : 0 action:@selector(exfilAccelerationChanged:)],
        [self exfilHeading:@"TRACKPAD PICTURE"],
        [self exfilCardButton:[Utils exfilTrackpadImage] != nil ? @"CHANGE PICTURE" : @"CHOOSE A PICTURE" symbol:@"photo" action:@selector(exfilPickTrackpadImageTapped)],
        [Utils exfilTrackpadImage] != nil ? [self exfilCardButton:@"REMOVE PICTURE" symbol:@"xmark.circle" action:@selector(exfilRemoveTrackpadImageTapped)] : (id)[NSNull null],
        [self exfilValueSliderNamed:@"PICTURE DIMMING" min:0 max:0.85 value:[Utils exfilTrackpadDim] step:0.05
                             format:^NSString*(double v) { return [NSString stringWithFormat:@"%d%%", (int)round(v * 100)]; }
                           onChange:^(double v) { [Utils setExfilTrackpadDim:v]; }],
        [self exfilHeading:@"WORDS ON THE TRACKPAD"],
        [self exfilSegments:@[@"Off", @"On"] selected:[Utils exfilTrackpadLabels] ? 1 : 0 action:@selector(exfilTrackpadLabelsChanged:)],
        [self exfilHeading:@"SCROLL STRIP SIDE (SIDEWAYS)"],
        [self exfilSegments:@[@"Right", @"Left"] selected:[Utils exfilStripSide] action:@selector(exfilStripSideChanged:)],
        [self exfilHeading:@"SCROLL STRIP LENGTH (SIDEWAYS)"],
        [self exfilSegments:@[@"Short", @"Regular", @"Tall"] selected:[Utils exfilStripLength] action:@selector(exfilStripLengthChanged:)],
        [self exfilValueSliderNamed:@"SCROLL STRIP OPACITY" min:0.15 max:1.0 value:[Utils exfilStripOpacity] step:0.05
                             format:^NSString*(double v) { return [NSString stringWithFormat:@"%d%%", (int)round(v * 100)]; }
                           onChange:^(double v) { [Utils setExfilStripOpacity:v]; }],
        [self exfilValueSliderNamed:@"STASH BUTTONS OPACITY" min:0.15 max:1.0 value:[Utils exfilStashOpacity] step:0.05
                             format:^NSString*(double v) { return [NSString stringWithFormat:@"%d%%", (int)round(v * 100)]; }
                           onChange:^(double v) { [Utils setExfilStashOpacity:v]; }],
        [self exfilHeading:@"SCROLL STRIP SPEED"],
        [self exfilSegments:@[@"½×", @"1×", @"2×", @"3×"] selected:[Utils exfilScrollSpeedIndex] action:@selector(exfilScrollSpeedChanged:)],
        [self exfilSection:@"MOUSE & KEYBOARD"],
        _exfilMouseLabel, mouse,
        [self exfilCardButton:@"USING A MOUSE & KEYBOARD" symbol:@"computermouse" action:@selector(exfilMouseKeyboardTapped)],
        [self exfilSection:@"COMBAT CONTROLS"],
        _exfilLookLabel, look,
        [self exfilEditCombatButton],
        [self exfilSection:@"PORTRAIT BUTTONS"],
        [self exfilHeading:@"BUTTONS UNDER THE STREAM IN PORTRAIT"],
        [self exfilSegments:@[@"Off", @"On"] selected:[Utils exfilPortraitTrayEnabled] ? 1 : 0 action:@selector(exfilPortraitTrayChanged:)],
        [self exfilHeading:@"TRACKPAD UNDER THE BUTTONS"],
        [self exfilSegments:@[@"Off", @"On"] selected:[Utils exfilPortraitTrackpadEnabled] ? 1 : 0 action:@selector(exfilPortraitTrackpadChanged:)],
        [self exfilHeading:@"KEYBIND BUTTONS"],
        [self exfilSegments:@[@"Fit in rows", @"One row, swipe sideways"] selected:[Utils exfilPortraitButtonsScroll] ? 1 : 0 action:@selector(exfilPortraitScrollChanged:)],
        [self exfilHeading:@"PINCH TO ZOOM THE PICTURE (TRACKPAD)"],
        [self exfilSegments:@[@"Off", @"On"] selected:[Utils exfilPortraitZoom] ? 1 : 0 action:@selector(exfilPortraitZoomChanged:)],
        [self exfilHeading:@"KEYBIND BUTTON STYLE"],
        [self exfilSegments:@[@"Subtle", @"Filled", @"Outline"] selected:[Utils exfilMacroStyle] action:@selector(exfilMacroStyleChanged:)],
        [self exfilHeading:@"KEYBIND TEXT SIZE"],
        [self exfilSegments:@[@"Small", @"Regular", @"Large"] selected:[Utils exfilMacroTextSize] action:@selector(exfilMacroTextChanged:)],
        [self exfilCardButton:@"RESET PORTRAIT BUTTONS" symbol:@"arrow.counterclockwise" action:@selector(exfilResetPortraitTapped)],
        [self exfilSection:@"BLUETOOTH CONTROLLER"],
        [self exfilHeading:@"CONTROLLER PLAYS AS"],
        [self exfilSegments:@[@"Mouse & keyboard", @"Gamepad"] selected:[ExfilGamepad enabled] ? 0 : 1 action:@selector(exfilPadModeChanged:)],
        _exfilPadLookLabel, padLook,
        [self exfilHeading:@"AIM (LT)"],
        [self exfilSegments:@[@"Hold", @"Toggle"] selected:[ExfilGamepad adsToggle] ? 1 : 0 action:@selector(exfilPadAdsChanged:)],
        [self exfilHeading:@"LOOK"],
        [self exfilSegments:@[@"Normal", @"Inverted"] selected:[ExfilGamepad invertLook] ? 1 : 0 action:@selector(exfilPadInvertChanged:)],
        [self exfilHeading:@"STICK DEADZONE"],
        [self exfilSegments:@[@"Small", @"Medium", @"Large"] selected:[ExfilGamepad deadzoneIndex] action:@selector(exfilPadDeadzoneChanged:)],
        [self exfilCardButton:@"SEE THE CONTROLLER MAP" symbol:@"gamecontroller.fill" action:@selector(exfilPadMapTapped)],
        [self exfilRemapPadButton],
        [self exfilSection:@"CONNECTION"],
        [self exfilRemotePlayButton],
        [self exfilHeading:@"CONNECTION MONITOR"],
        [self exfilSegments:@[@"Off", @"Compact", @"Detailed"] selected:[Utils exfilConnectionMonitor] action:@selector(exfilMonitorChanged:)],
        [self exfilHeading:@"KEEP PLAYING IN A SMALL WINDOW WHEN YOU LEAVE THE APP"],
        [self exfilSegments:@[@"Off", @"On"] selected:[Utils exfilPictureInPicture] ? 1 : 0 action:@selector(exfilPictureInPictureChanged:)],
        [self exfilHeading:@"SOUND PLAYS ON"],
        [self exfilSegments:@[@"Phone", @"PC", @"Phone + PC"] selected:[Utils exfilAudioOutput] action:@selector(exfilAudioOutputChanged:)],
        [self exfilHeading:@"SCREEN"],
        [self exfilSegments:@[@"Phone-shaped", @"Mirror my PC"] selected:[Utils exfilMirrorPCScreen] ? 1 : 0 action:@selector(exfilMirrorChanged:)],
        [self exfilHeading:@"MATCH SCREEN RESOLUTION"],
        [self exfilSegments:@[@"Off", @"On"] selected:[Utils matchScreenEnabled] ? 1 : 0 action:@selector(exfilMatchScreenChanged:)],
        [self exfilHeading:@"SHARPNESS"],
        [self exfilSegments:@[@"720p", @"1080p", @"Native"] selected:[Utils exfilResolutionChoice] action:@selector(exfilResolutionChoiceChanged:)],
        [self exfilHeading:@"LOWER QUALITY WHEN THE CONNECTION FALLS BEHIND"],
        [self exfilSegments:@[@"Ask me", @"Automatic"] selected:[Utils exfilAutoQuality] ? 1 : 0 action:@selector(exfilAutoQualityChanged:)],
        [self exfilHeading:@"ON CELLULAR"],
        [self exfilSegments:@[@"Full", @"Balanced", @"Light"] selected:[Utils exfilCellularMode] action:@selector(exfilCellularChanged:)],
        [self exfilHeading:@"AWAY FROM HOME (OTHER WI-FI)"],
        [self exfilSegments:@[@"Full", @"Balanced", @"Light"] selected:[Utils exfilAwayMode] action:@selector(exfilAwayChanged:)],
        [self exfilHeading:@"PICTURE SHAPE"],
        [self exfilSegments:@[@"16:9 (games)", @"Match screen"] selected:[Utils exfilLandscape169] ? 0 : 1 action:@selector(exfilShapeChanged:)],
        [self exfilSection:@"FEEL"],
        [self exfilHeading:@"HAPTICS"],
        [self exfilSegments:@[@"Off", @"On"] selected:[Utils exfilHapticsEnabled] ? 1 : 0 action:@selector(exfilHapticsChanged:)],
        [self exfilHeading:@"FADE CONTROLS WHEN IDLE"],
        [self exfilSegments:@[@"Off", @"On"] selected:[Utils exfilAutoFadeControls] ? 1 : 0 action:@selector(exfilAutoFadeChanged:)],
        [self exfilSection:@"ABOUT"],
        [self exfilCardButton:@"TERMS OF USE" symbol:@"doc.text" action:@selector(exfilTermsTapped)],
        [self exfilSection:@"STREAM"],
    ];
    // Rows that only make sense in some states are NSNull placeholders
    return [rows filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id r, NSDictionary* b) { return r != [NSNull null]; }]];
}

- (UIButton*) exfilCardButton:(NSString*)title symbol:(NSString*)symbol action:(SEL)action {
    UIButtonConfiguration* config = [UIButtonConfiguration filledButtonConfiguration];
    config.baseBackgroundColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.14];
    config.baseForegroundColor = [Utils exfilKhaki];
    config.background.cornerRadius = [Utils exfilCorner];
    config.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    config.image = [UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]];
    config.imagePadding = 10;
    config.background.strokeColor = [[Utils exfilKhaki] colorWithAlphaComponent:0.35];
    config.background.strokeWidth = 0.75;
    config.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: [Utils exfilFontOfSize:18], NSKernAttributeName: @1.2 }];
    UIButton* button = [UIButton buttonWithConfiguration:config primaryAction:nil];
    button.frame = CGRectMake(0, 0, 200, 44);
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:button];
    return button;
}

- (UIButton*) exfilEditCombatButton {
    return [self exfilCardButton:@"EDIT BUTTONS, KEYS & LAYOUT" symbol:@"slider.horizontal.3" action:@selector(exfilEditCombatTapped)];
}

- (void) exfilPortraitTrayChanged:(UISegmentedControl*)control {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [Utils setExfilPortraitTrayEnabled:control.selectedSegmentIndex == 1];
    [self updateExfilResolutionRow];
}

- (void) exfilPortraitTrackpadChanged:(UIControl*)control {
    [Utils setExfilPortraitTrackpadEnabled:[(id)control selectedSegmentIndex] == 1];
    [self updateExfilResolutionRow];
}

- (void) exfilPictureInPictureChanged:(UISegmentedControl*)control {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [Utils setExfilPictureInPicture:control.selectedSegmentIndex == 1];
}

- (void) exfilPortraitZoomChanged:(UISegmentedControl*)control {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [Utils setExfilPortraitZoom:control.selectedSegmentIndex == 1];
}

- (void) exfilPortraitScrollChanged:(UISegmentedControl*)control {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [Utils setExfilPortraitButtonsScroll:control.selectedSegmentIndex == 1];
}

- (void) exfilResetPortraitTapped {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Reset portrait buttons?"
                                                                   message:@"Back to TAB, ESC, CTRL, SHIFT and F, sized to fit the picture."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Reset" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* a) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"ExfilPortraitButtons"];
        [Utils clearExfilPortraitTrayHeight];
        [self updateExfilResolutionRow];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void) exfilMouseKeyboardTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self presentViewController:[MouseKeyboardGuideLauncher makeViewController] animated:YES completion:nil];
}

- (void) exfilTermsTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self presentViewController:[ExfilTermsLauncher makeReadingViewController] animated:YES completion:nil];
}

- (UIButton*) exfilRemotePlayButton {
    return [self exfilCardButton:@"SET UP PLAY AWAY FROM HOME" symbol:@"globe" action:@selector(exfilRemotePlayTapped)];
}

- (void) exfilRemotePlayTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self presentViewController:[RemotePlayGuideLauncher makeViewController] animated:YES completion:nil];
}

- (UIButton*) exfilRemapPadButton {
    return [self exfilCardButton:@"REMAP CONTROLLER BUTTONS" symbol:@"gamecontroller" action:@selector(exfilRemapPadTapped)];
}

- (void) exfilPadMapTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self presentViewController:[ControllerMapLauncher makeViewController] animated:YES completion:nil];
}

- (void) exfilRemapPadTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:[[ExfilGamepadMapViewController alloc] init]];
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void) updateExfilPadLookLabel {
    _exfilPadLookLabel.attributedText = [self exfilName:@"LOOK SENSITIVITY" value:[NSString stringWithFormat:@"%.1f×", [ExfilGamepad lookSensitivity]]];
}

- (void) exfilPadLookChanged:(UISlider*)slider {
    double snapped = round(slider.value * 10) / 10.0;
    if (snapped != [ExfilGamepad lookSensitivity]) {
        [Utils exfilSelectionTick];
    }
    [ExfilGamepad setLookSensitivity:snapped];
    [self updateExfilPadLookLabel];
}

- (void) exfilPadModeChanged:(UISegmentedControl*)c { [ExfilGamepad setEnabled:c.selectedSegmentIndex == 0]; }
- (void) exfilPadAdsChanged:(UISegmentedControl*)c { [ExfilGamepad setAdsToggle:c.selectedSegmentIndex == 1]; }
- (void) exfilPadInvertChanged:(UISegmentedControl*)c { [ExfilGamepad setInvertLook:c.selectedSegmentIndex == 1]; }
- (void) exfilPadDeadzoneChanged:(UISegmentedControl*)c { [ExfilGamepad setDeadzoneIndex:c.selectedSegmentIndex]; }

- (void) exfilEditCombatTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    ExfilCombatEditorViewController* editor = [[ExfilCombatEditorViewController alloc] init];
    editor.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:editor animated:YES completion:nil];
}

#pragma mark Make it yours

/// "NAME   VALUE" label and its slider, added together; returns the label (the
/// slider is the row after it, so callers list the return value and the slider)
- (UIView*) exfilValueSliderNamed:(NSString*)name min:(double)min max:(double)max value:(double)value step:(double)step
                           format:(NSString* (^)(double))format onChange:(void (^)(double))onChange {
    UILabel* label = [self exfilHeading:@""];
    ExfilValueSlider* slider = [[ExfilValueSlider alloc] initWithFrame:CGRectMake(0, 0, 200, 34)];
    slider.minimumValue = min;
    slider.maximumValue = max;
    slider.value = value;
    slider.name = name;
    slider.label = label;
    slider.format = format;
    slider.onChange = onChange;
    slider.step = step;
    [slider addTarget:self action:@selector(exfilValueSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:slider];
    label.attributedText = [self exfilName:name value:format(value)];
    // A label and slider in one row view, so they lay out as one item
    UIView* row = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 200, 64)];
    [self.scrollView addSubview:row];
    [label removeFromSuperview];
    [slider removeFromSuperview];
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    slider.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    label.frame = CGRectMake(0, 0, 200, 26);
    slider.frame = CGRectMake(0, 28, 200, 34);
    [row addSubview:label];
    [row addSubview:slider];
    return row;
}

- (void) exfilValueSliderChanged:(ExfilValueSlider*)slider {
    double v = slider.step > 0 ? round(slider.value / slider.step) * slider.step : slider.value;
    NSString* text = slider.format(v);
    if (![slider.label.attributedText.string hasSuffix:text]) [Utils exfilSelectionTick];
    slider.label.attributedText = [self exfilName:slider.name value:text];
    slider.onChange(v);
}

- (void) exfilPickAccentTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    UIColorPickerViewController* picker = [[UIColorPickerViewController alloc] init];
    picker.selectedColor = [Utils exfilKhaki];
    picker.supportsAlpha = NO;
    picker.title = @"Accent colour";
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void) colorPickerViewControllerDidFinish:(UIColorPickerViewController*)picker {
    UIColor* color = picker.selectedColor;
    [self exfilRebuildForLook:^{ [Utils setExfilCustomAccent:color]; }];
}

- (void) exfilClearAccentTapped {
    if ([Utils exfilCustomAccent] == nil) return;
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self exfilRebuildForLook:^{ [Utils setExfilCustomAccent:nil]; }];
}

- (void) exfilResetLookTapped {
    UIAlertController* ask = [UIAlertController alertControllerWithTitle:@"Reset the look?"
                                                                 message:@"Colour, controller, control bar, status bar, scroll strip, keybind buttons and trackpad picture go back to how Exfil came."
                                                          preferredStyle:UIAlertControllerStyleAlert];
    [ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [ask addAction:[UIAlertAction actionWithTitle:@"Reset" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* a) {
        [self exfilRebuildForLook:^{ [Utils resetExfilLook]; }];
    }]];
    [self presentViewController:ask animated:YES completion:nil];
}

/// The accent colours everything, so like a skin change the screens are rebuilt
- (void) exfilRebuildForLook:(void (^)(void))change {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self saveSettings];
        // Come back to the same spot in the rebuilt Settings
        [[NSUserDefaults standardUserDefaults] setDouble:self.scrollView.contentOffset.y forKey:@"ExfilSettingsRestoreY"];
        change();
        [[NSNotificationCenter defaultCenter] postNotificationName:ExfilSkinChangedNotification object:nil];
    });
}

- (void) exfilPadStyleChanged:(UIControl*)c { [Utils exfilSelectionTick]; [Utils setExfilPadStyle:[(id)c selectedSegmentIndex]]; }
- (void) exfilDockSizeChanged:(UIControl*)c { [Utils exfilSelectionTick]; [Utils setExfilDockSize:[(id)c selectedSegmentIndex]]; }
- (void) exfilHudCornerChanged:(UIControl*)c { [Utils exfilSelectionTick]; [Utils setExfilHudCorner:[(id)c selectedSegmentIndex]]; }
- (void) exfilHudTextChanged:(UIControl*)c { [Utils exfilSelectionTick]; [Utils setExfilHudTextSize:[(id)c selectedSegmentIndex]]; }
- (void) exfilStripSideChanged:(UIControl*)c { [Utils exfilSelectionTick]; [Utils setExfilStripSide:[(id)c selectedSegmentIndex]]; }
- (void) exfilStripLengthChanged:(UIControl*)c { [Utils exfilSelectionTick]; [Utils setExfilStripLength:[(id)c selectedSegmentIndex]]; }
- (void) exfilMacroStyleChanged:(UIControl*)c { [Utils exfilSelectionTick]; [Utils setExfilMacroStyle:[(id)c selectedSegmentIndex]]; }
- (void) exfilMacroTextChanged:(UIControl*)c { [Utils exfilSelectionTick]; [Utils setExfilMacroTextSize:[(id)c selectedSegmentIndex]]; }
- (void) exfilTrackpadLabelsChanged:(UIControl*)c { [Utils exfilSelectionTick]; [Utils setExfilTrackpadLabels:[(id)c selectedSegmentIndex] == 1]; }

- (void) exfilPickTrackpadImageTapped {
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    PHPickerConfiguration* config = [[PHPickerConfiguration alloc] init];
    config.filter = [PHPickerFilter imagesFilter];
    config.selectionLimit = 1;
    PHPickerViewController* picker = [[PHPickerViewController alloc] initWithConfiguration:config];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void) picker:(PHPickerViewController*)picker didFinishPicking:(NSArray<PHPickerResult*>*)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    NSItemProvider* item = results.firstObject.itemProvider;
    if (item == nil || ![item canLoadObjectOfClass:[UIImage class]]) return;
    [item loadObjectOfClass:[UIImage class] completionHandler:^(id<NSItemProviderReading> object, NSError* error) {
        if (![(NSObject*)object isKindOfClass:[UIImage class]]) return;
        UIImage* image = (UIImage*)object;
        dispatch_async(dispatch_get_main_queue(), ^{
            [Utils setExfilTrackpadImage:image];
            [self exfilRebuildForLook:^{}];   // the buttons' titles change
        });
    }];
}

- (void) exfilRemoveTrackpadImageTapped {
    if ([Utils exfilTrackpadImage] == nil) return;
    [Utils exfilImpact:UIImpactFeedbackStyleLight];
    [self exfilRebuildForLook:^{ [Utils setExfilTrackpadImage:nil]; }];
}

- (void) updateExfilPointerLabel {
    _exfilPointerLabel.attributedText = [self exfilName:@"POINTER SPEED" value:[NSString stringWithFormat:@"%.1f×", [Utils exfilPointerSpeed]]];
}

- (void) exfilPointerSpeedChanged:(UISlider*)slider {
    double snapped = round(slider.value * 10) / 10.0;
    if (snapped != [Utils exfilPointerSpeed]) {
        [Utils exfilSelectionTick];
    }
    [Utils setExfilPointerSpeed:snapped];
    [self updateExfilPointerLabel];
}

// A hardware mouse's speed in the game, on top of the game's own sensitivity
- (void) updateExfilMouseLabel {
    _exfilMouseLabel.attributedText = [self exfilName:@"MOUSE SENSITIVITY" value:[NSString stringWithFormat:@"%.1f×", [Utils exfilMouseSensitivity]]];
}

- (void) exfilMouseChanged:(UISlider*)slider {
    double snapped = round(slider.value * 10) / 10.0;
    if (snapped != [Utils exfilMouseSensitivity]) {
        [Utils exfilSelectionTick];
    }
    [Utils setExfilMouseSensitivity:snapped];
    [self updateExfilMouseLabel];
}

- (void) updateExfilLookLabel {
    _exfilLookLabel.attributedText = [self exfilName:@"LOOK SENSITIVITY" value:[NSString stringWithFormat:@"%.1f×", [Utils exfilLookSensitivity]]];
}

- (void) exfilLookChanged:(UISlider*)slider {
    double snapped = round(slider.value * 10) / 10.0;
    if (snapped != [Utils exfilLookSensitivity]) {
        [Utils exfilSelectionTick];
    }
    [Utils setExfilLookSensitivity:snapped];
    [self updateExfilLookLabel];
}

- (void) exfilAccelerationChanged:(UISegmentedControl*)c { [Utils setExfilPointerAcceleration:c.selectedSegmentIndex == 1]; }
- (void) exfilScrollSpeedChanged:(UISegmentedControl*)c { [Utils setExfilScrollSpeedIndex:c.selectedSegmentIndex]; }
- (void) exfilMonitorChanged:(UISegmentedControl*)c { [Utils setExfilConnectionMonitor:c.selectedSegmentIndex]; }
- (void) exfilAutoQualityChanged:(UISegmentedControl*)c { [Utils setExfilAutoQuality:c.selectedSegmentIndex == 1]; }
- (void) exfilCellularChanged:(UISegmentedControl*)c { [Utils setExfilCellularMode:c.selectedSegmentIndex]; }
- (void) exfilAwayChanged:(UISegmentedControl*)c { [Utils setExfilAwayMode:c.selectedSegmentIndex]; }
- (void) exfilShapeChanged:(UISegmentedControl*)c {
    [Utils setExfilLandscape169:c.selectedSegmentIndex == 0];
    [self updateExfilResolutionRow];
    [self updateBitrate];
}
- (void) exfilHapticsChanged:(UISegmentedControl*)c { [Utils setExfilHapticsEnabled:c.selectedSegmentIndex == 1]; }
- (void) exfilAutoFadeChanged:(UISegmentedControl*)c { [Utils setExfilAutoFadeControls:c.selectedSegmentIndex == 1]; }

- (void) exfilAudioOutputChanged:(UIControl*)c {
    [Utils setExfilAudioOutput:[(id)c selectedSegmentIndex]];
}

- (void) exfilMirrorChanged:(UIControl*)c {
    // Mirror leaves the PC's screen alone, so a game being played there doesn't hitch
    [Utils setExfilMirrorPCScreen:[(id)c selectedSegmentIndex] == 1];
    [self updateExfilResolutionRow];
}

- (void) exfilResolutionChoiceChanged:(UISegmentedControl*)c {
    // With Match Screen on, the most the picture may be; Native = every pixel of the screen
    [Utils setExfilResolutionChoice:c.selectedSegmentIndex];
    [self updateExfilResolutionRow];
    [self updateBitrate];
}

- (void) exfilMatchScreenChanged:(UISegmentedControl*)c {
    [Utils setMatchScreenEnabled:c.selectedSegmentIndex == 1];
    [self updateExfilResolutionRow];
    [self updateBitrate];
    [self.view setNeedsLayout];
}

- (void) updateExfilResolutionRow {
    BOOL match = [Utils matchScreenEnabled];
    if (match) {
        // The stream follows the screen (and the fold), so there's nothing to pick
        CGSize size = [self exfilScreenStreamSize];
        _exfilResolutionLabel.text = [NSString stringWithFormat:@"RESOLUTION: AUTO (%d×%d NOW)", (int)size.width, (int)size.height];
    } else {
        _exfilResolutionLabel.text = @"RESOLUTION";
    }
    self.resolutionSelector.hidden = match;
    self.resolutionDisplayView.hidden = match;
}
#endif

#pragma mark - Navigation

- (void)prepareForSegue:(UIStoryboardSegue *)segue sender:(id)sender {
}


@end
