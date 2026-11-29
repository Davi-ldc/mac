// Native macOS tabbed Settings window matching Spotifly PreferencesView.swift (General, Playback, Shortcuts)
// built with pure-CG controls.
#import "ui/prefs/prefs.h"
#import "render/icons.h"
#import "theme/theme.h"
#import "ui/kit/controls.h"

NSString *const kSPAppearanceModeDefaultsKey = @"sp.appearanceMode";

static const CGFloat kSPPrefsTabHeaderHeight = 48.0;

void SPApplySavedAppearancePreference(void) {
    SPAppearanceMode mode = (SPAppearanceMode)[NSUserDefaults.standardUserDefaults integerForKey:kSPAppearanceModeDefaultsKey];
    if (mode == SPAppearanceLight) {
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    } else if (mode == SPAppearanceDark) {
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    } else {
        NSApp.appearance = nil; // Follow macOS System Appearance automatically
    }
}

static void SPDrawPrefsCard(CGContextRef ctx, CGRect rect) {
    CGPathRef p = CGPathCreateWithRoundedRect(rect, 10.0, 10.0, NULL);
    CGContextSetFillColorWithColor(ctx, SPCardSurfaceColor().CGColor);
    CGContextAddPath(ctx, p);
    CGContextFillPath(ctx);
    CGContextSetStrokeColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextSetLineWidth(ctx, 1.0);
    CGContextAddPath(ctx, p);
    CGContextStrokePath(ctx);
    CGPathRelease(p);
}

static void SPDrawVersionFooter(CGRect bounds) {
    NSString *ver = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0.1";
    NSString *bld = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"1";
    NSString *text = [NSString stringWithFormat:@"Spotify Native %@ (%@)", ver, bld];
    [text drawInRect:NSMakeRect(16.0, bounds.size.height - 26.0, bounds.size.width - 32.0, 16.0)
      withAttributes:SPSemanticTextAttributes(SPThemeTypography()->caption, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentCenter)];
}

#pragma mark - Lightweight Pure-CG Checkbox

@interface SPPrefsCheckboxView : NSView
@property (nonatomic, copy) NSString *title;
@property (nonatomic, getter=isChecked) BOOL checked;
@property (nonatomic, copy, nullable) void (^onToggle)(BOOL checked);
@end

@implementation SPPrefsCheckboxView {
    NSTrackingArea *_tracking;
    BOOL _hovered;
    BOOL _pressed;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)setChecked:(BOOL)checked {
    if (_checked == checked) return;
    _checked = checked;
    self.needsDisplay = YES;
}

- (void)setTitle:(NSString *)title {
    _title = [title copy] ?: @"";
    self.needsDisplay = YES;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                             options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseEntered:(NSEvent *)event { (void)event; _hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { (void)event; _hovered = NO; _pressed = NO; self.needsDisplay = YES; }

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    if ([self.window.firstResponder isKindOfClass:NSText.class]) {
        [self.window makeFirstResponder:nil];
    }
    _pressed = YES;
    self.needsDisplay = YES;
}

- (void)mouseUp:(NSEvent *)event {
    BOOL fire = _pressed && NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds);
    _pressed = NO;
    if (fire) {
        _checked = !_checked;
        self.needsDisplay = YES;
        if (_onToggle) _onToggle(_checked);
    } else {
        self.needsDisplay = YES;
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    NSRect b = self.bounds;
    CGFloat boxSize = 15.0;
    CGRect boxRect = CGRectMake(0.0, floor((b.size.height - boxSize) * 0.5), boxSize, boxSize);
    CGPathRef boxPath = CGPathCreateWithRoundedRect(boxRect, 4.0, 4.0, NULL);

    if (_checked) {
        NSColor *fill = _pressed ? SPAccentPressedColor() : (_hovered ? SPAccentHoverColor() : SPAccentColor());
        CGContextSetFillColorWithColor(ctx, fill.CGColor);
        CGContextAddPath(ctx, boxPath);
        CGContextFillPath(ctx);
        SPDrawIconSemantic(SPIconCheck, CGRectInset(boxRect, 1.5, 1.5), 10.5, NSFontWeightBold, SPOnAccentColor());
    } else {
        NSColor *fill = _pressed
            ? [SPLabelColor() colorWithAlphaComponent:0.14]
            : (_hovered ? [SPLabelColor() colorWithAlphaComponent:0.08] : SPQuaternaryFillColor());
        CGContextSetFillColorWithColor(ctx, fill.CGColor);
        CGContextAddPath(ctx, boxPath);
        CGContextFillPath(ctx);

        CGPathRef borderPath = CGPathCreateWithRoundedRect(CGRectInset(boxRect, 0.5, 0.5), 3.5, 3.5, NULL);
        CGContextSetStrokeColorWithColor(ctx, [SPLabelColor() colorWithAlphaComponent:0.28].CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextAddPath(ctx, borderPath);
        CGContextStrokePath(ctx);
        CGPathRelease(borderPath);
    }
    CGPathRelease(boxPath);

    if (_title.length) {
        NSDictionary *attrs = SPSemanticTextAttributes(SPThemeTypography()->body, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft);
        NSSize tsz = [_title sizeWithAttributes:attrs];
        CGFloat tx = boxSize + 8.0;
        [_title drawInRect:NSMakeRect(tx, floor((b.size.height - tsz.height) * 0.5), MAX(20.0, b.size.width - tx), ceil(tsz.height))
            withAttributes:attrs];
    }
}

@end

#pragma mark - Tab Header Container

@interface SPPrefsRootView : NSView
@property (nonatomic, strong) SPSegmentedControl *tabControl;
@property (nonatomic, strong, nullable) NSView *contentPane;
@end

@implementation SPPrefsRootView

- (BOOL)isFlipped { return YES; }

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    [_tabControl sizeToFit];
    CGFloat tw = _tabControl.frame.size.width;
    CGFloat th = _tabControl.frame.size.height;
    _tabControl.frame = NSMakeRect(floor((w - tw) * 0.5), floor((kSPPrefsTabHeaderHeight - th) * 0.5), tw, th);
    _contentPane.frame = NSMakeRect(0.0, kSPPrefsTabHeaderHeight, w, MAX(0.0, h - kSPPrefsTabHeaderHeight));
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    CGContextSetFillColorWithColor(ctx, SPWindowBackgroundColor().CGColor);
    CGContextFillRect(ctx, self.bounds);

    CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextFillRect(ctx, CGRectMake(0.0, kSPPrefsTabHeaderHeight - 1.0, self.bounds.size.width, 1.0));
}

@end

#pragma mark - Tab Views

@interface SPPrefsGeneralView : NSView
@property (nonatomic, readonly) SPSegmentedControl *appearanceControl;
@end

@implementation SPPrefsGeneralView

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _appearanceControl = [SPSegmentedControl segmentedControlWithLabels:@[ @"System", @"Light", @"Dark" ]];
    SPAppearanceMode mode = (SPAppearanceMode)[NSUserDefaults.standardUserDefaults integerForKey:kSPAppearanceModeDefaultsKey];
    _appearanceControl.selectedSegment = MIN(2, MAX(0, (NSInteger)mode));
    _appearanceControl.onSelectSegment = ^(NSInteger seg) {
        [NSUserDefaults.standardUserDefaults setInteger:seg forKey:kSPAppearanceModeDefaultsKey];
        SPApplySavedAppearancePreference();
    };
    [self addSubview:_appearanceControl];
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)layout {
    [super layout];
    [_appearanceControl sizeToFit];
    CGFloat sw = _appearanceControl.frame.size.width;
    CGFloat sh = _appearanceControl.frame.size.height;
    _appearanceControl.frame = NSMakeRect(self.bounds.size.width - 36.0 - sw, 26.0 + floor((44.0 - sh) * 0.5), sw, sh);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    CGContextSetFillColorWithColor(ctx, SPWindowBackgroundColor().CGColor);
    CGContextFillRect(ctx, self.bounds);

    SPDrawPrefsCard(ctx, CGRectMake(20.0, 26.0, self.bounds.size.width - 40.0, 44.0));
    [@"Appearance" drawInRect:NSMakeRect(34.0, 39.0, 160.0, 18.0)
               withAttributes:SPSemanticTextAttributes(SPThemeTypography()->body, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];
    SPDrawVersionFooter(self.bounds);
}

@end

@interface SPPrefsPlaybackView : NSView
@property (nonatomic, copy) NSString *accountSummary;
@property (nonatomic) BOOL showSoloistCard;
@property (nonatomic) BOOL showSoloistKeyLabel;
@end

@implementation SPPrefsPlaybackView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const SPTypographyScale *typo = SPThemeTypography();
    CGFloat w = self.bounds.size.width;
    SPTextStyle secStyle = {12.0, NSFontWeightSemibold, 16.0, 0.0, NO};

    CGContextSetFillColorWithColor(ctx, SPWindowBackgroundColor().CGColor);
    CGContextFillRect(ctx, self.bounds);

    // Card 1: Playback & Account
    [@"Playback & Account" drawInRect:NSMakeRect(32.0, 16.0, 200.0, 16.0)
                       withAttributes:SPSemanticTextAttributes(secStyle, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];
    SPDrawPrefsCard(ctx, CGRectMake(20.0, 36.0, w - 40.0, 90.0));

    CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextFillRect(ctx, CGRectMake(34.0, 80.0, w - 68.0, 1.0));

    [_accountSummary drawInRect:NSMakeRect(34.0, 94.0, w - 160.0, 18.0)
                 withAttributes:SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];

    // Card 2 (conditional): Soloist Fallback key management, shown only if Soloist is active.
    if (_showSoloistCard) {
        CGFloat card2Y = 164.0;
        [@"Soloist Fallback" drawInRect:NSMakeRect(32.0, card2Y - 20.0, 200.0, 16.0)
                         withAttributes:SPSemanticTextAttributes(secStyle, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];
        CGFloat card2H = _showSoloistKeyLabel ? 104.0 : 50.0;
        SPDrawPrefsCard(ctx, CGRectMake(20.0, card2Y, w - 40.0, card2H));

        [@"Active fallback: Soloist" drawInRect:NSMakeRect(34.0, card2Y + 17.0, w - 180.0, 16.0)
                                 withAttributes:SPSemanticTextAttributes(typo->caption, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];

        if (_showSoloistKeyLabel) {
            CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
            CGContextFillRect(ctx, CGRectMake(34.0, card2Y + 44.0, w - 68.0, 1.0));
            [@"Soloist Key (required for Soloist fallback)"
                drawInRect:NSMakeRect(34.0, card2Y + 50.0, w - 68.0, 16.0)
            withAttributes:SPSemanticTextAttributes(typo->caption, NSColor.systemOrangeColor, NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
        }
    }

    SPDrawVersionFooter(self.bounds);
}

@end

@interface SPPrefsShortcutsView : NSView
@end

@implementation SPPrefsShortcutsView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    CGContextSetFillColorWithColor(ctx, SPWindowBackgroundColor().CGColor);
    CGContextFillRect(ctx, self.bounds);

    NSArray<NSArray<NSString *> *> *rows = @[
        @[ @"Play / Pause", @"Space" ],
        @[ @"Next Track", @"⌘→" ],
        @[ @"Previous Track", @"⌘←" ],
        @[ @"Volume Up", @"⌘↑" ],
        @[ @"Volume Down", @"⌘↓" ],
        @[ @"Home", @"⌘H / ⌘1" ],
        @[ @"Connect to a device", @"⌘3" ],
        @[ @"Liked Songs", @"⌘4" ],
        @[ @"Search", @"⌘K / ⌘L" ],
        @[ @"Back / Forward", @"⌘[ / ⌘]" ],
        @[ @"Settings", @"⌘," ],
    ];
    CGFloat w = self.bounds.size.width;
    CGFloat rowH = 34.0;
    CGRect card = CGRectMake(20.0, 20.0, w - 40.0, (CGFloat)rows.count * rowH);
    SPDrawPrefsCard(ctx, card);

    const SPTypographyScale *typo = SPThemeTypography();
    NSDictionary *leftAttrs = SPSemanticTextAttributes(typo->body, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft);
    NSDictionary *rightAttrs = SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentRight);

    for (NSUInteger i = 0; i < rows.count; i++) {
        CGFloat y = card.origin.y + (CGFloat)i * rowH;
        [rows[i][0] drawInRect:NSMakeRect(card.origin.x + 14.0, y + 8.0, 220.0, 18.0) withAttributes:leftAttrs];
        [rows[i][1] drawInRect:NSMakeRect(NSMaxX(card) - 134.0, y + 8.0, 120.0, 18.0) withAttributes:rightAttrs];
        if (i + 1 < rows.count) {
            CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
            CGContextFillRect(ctx, CGRectMake(card.origin.x + 14.0, y + rowH - 1.0, card.size.width - 28.0, 1.0));
        }
    }
    SPDrawVersionFooter(self.bounds);
}

@end

#pragma mark - SPPreferencesWindowController

@implementation SPPreferencesWindowController {
    SPStore *_store;
    SPPrefsRootView *_rootView;
    SPSegmentedControl *_tabControl;
    SPPrefsGeneralView *_generalView;
    SPPrefsPlaybackView *_playbackView;
    SPPrefsShortcutsView *_shortcutsView;

    SPButton *_changeKeyBtn;
    NSSecureTextField *_soloistKeyField;
    SPButton *_saveKeyBtn;
    SPPrefsCheckboxView *_songRadioCheck;
    SPButton *_signOutBtn;
    BOOL _editingSoloistKey;
    BOOL _isClosing;
    NSInteger _selectedTabIndex;
}

- (instancetype)initWithStore:(SPStore *)store {
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 560.0, 214.0)
                                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                  backing:NSBackingStoreBuffered
                                                    defer:YES];
    win.title = @"Settings";
    win.releasedWhenClosed = NO;

    if (!(self = [super initWithWindow:win])) return nil;
    _store = store;
    _songRadioEnabled = YES;
    _selectedTabIndex = 1; // Playback

    _rootView = [[SPPrefsRootView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 560.0, 214.0)];
    _tabControl = [SPSegmentedControl segmentedControlWithLabels:@[ @"General", @"Playback", @"Shortcuts" ]];
    _tabControl.selectedSegment = _selectedTabIndex;
    __weak typeof(self) weakSelf = self;
    _tabControl.onSelectSegment = ^(NSInteger seg) {
        [weakSelf selectTabIndex:seg animate:YES];
    };
    _rootView.tabControl = _tabControl;
    [_rootView addSubview:_tabControl];
    win.contentView = _rootView;

    _generalView = [[SPPrefsGeneralView alloc] initWithFrame:NSMakeRect(0, 0, 560.0, 126.0)];
    _playbackView = [[SPPrefsPlaybackView alloc] initWithFrame:NSMakeRect(0, 0, 560.0, 166.0)];
    _shortcutsView = [[SPPrefsShortcutsView alloc] initWithFrame:NSMakeRect(0, 0, 560.0, 436.0)];

    _changeKeyBtn = [SPButton pillButtonWithTitle:@"Change Key..." style:SPButtonStyleSecondary frame:NSMakeRect(416.0, 176.0, 110.0, 26.0)];
    _changeKeyBtn.onClick = ^{ [weakSelf beginEditingSoloistKey]; };
    [_playbackView addSubview:_changeKeyBtn];

    _soloistKeyField = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(34.0, 234.0, 400.0, 24.0)];
    _soloistKeyField.placeholderString = @"Enter Soloist key";
    _soloistKeyField.target = self;
    _soloistKeyField.action = @selector(saveSoloistKeyAction:);
    [_playbackView addSubview:_soloistKeyField];

    _saveKeyBtn = [SPButton pillButtonWithTitle:@"Save Key" style:SPButtonStylePrimary frame:NSMakeRect(442.0, 232.0, 84.0, 28.0)];
    _saveKeyBtn.onClick = ^{
        [weakSelf saveSoloistKeyAction:nil];
    };
    [_playbackView addSubview:_saveKeyBtn];

    _songRadioCheck = [[SPPrefsCheckboxView alloc] initWithFrame:NSMakeRect(34.0, 47.0, 492.0, 22.0)];
    _songRadioCheck.title = @"Continue playback with Song Radio after standalone tracks";
    _songRadioCheck.checked = YES;
    _songRadioCheck.onToggle = ^(BOOL checked) {
        SPPreferencesWindowController *s = weakSelf;
        if (!s) return;
        s->_songRadioEnabled = checked;
        if (s.onSongRadioToggle) s.onSongRadioToggle(checked);
    };
    [_playbackView addSubview:_songRadioCheck];

    _signOutBtn = [SPButton pillButtonWithTitle:@"Log Out" style:SPButtonStyleDestructive frame:NSMakeRect(436.0, 89.0, 90.0, 28.0)];
    _signOutBtn.onClick = ^{
        if (weakSelf.onSignOut) weakSelf.onSignOut();
    };
    [_playbackView addSubview:_signOutBtn];

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(prefsWindowWillClose:)
                                               name:NSWindowWillCloseNotification
                                             object:win];
    [_store addObserver:self];
    [self selectTabIndex:_selectedTabIndex animate:NO];
    [self refreshState];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_store removeObserver:self];
}

- (void)showWindow:(id)sender {
    [super showWindow:sender];
    [self refreshState];
}

- (void)prefsWindowWillClose:(NSNotification *)note {
    (void)note;
    _isClosing = YES;
    _editingSoloistKey = NO;
    _soloistKeyField.stringValue = _soloistKeyValue ?: @"";
    [self refreshState];
    _isClosing = NO;
}

- (void)saveSoloistKeyAction:(id)sender {
    (void)sender;
    NSString *val = [_soloistKeyField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (val.length) {
        _soloistKeyValue = val;
        _soloistKeyMissingOrFailed = NO;
        _editingSoloistKey = NO;
        if (self.onSaveSoloistKey) self.onSaveSoloistKey(val);
        [self refreshState];
    }
}

- (CGFloat)playbackContentHeight {
    if (![self isSoloistRelevant]) return 166.0;
    return self.soloistKeySectionVisible ? 308.0 : 254.0;
}

- (void)selectTabIndex:(NSInteger)tabIndex animate:(BOOL)animate {
    _selectedTabIndex = MIN(2, MAX(0, tabIndex));
    _tabControl.selectedSegment = _selectedTabIndex;

    NSView *target = _playbackView;
    CGFloat contentH = [self playbackContentHeight];
    NSString *title = @"Playback";
    if (_selectedTabIndex == 0) {
        target = _generalView;
        contentH = 126.0;
        title = @"General";
    } else if (_selectedTabIndex == 2) {
        target = _shortcutsView;
        contentH = 436.0;
        title = @"Shortcuts";
    }

    self.window.title = title;
    CGFloat totalH = kSPPrefsTabHeaderHeight + contentH;
    target.frame = NSMakeRect(0.0, kSPPrefsTabHeaderHeight, 560.0, contentH);
    if (_rootView.contentPane != target) {
        [_rootView.contentPane removeFromSuperview];
        _rootView.contentPane = target;
        [_rootView addSubview:target positioned:NSWindowBelow relativeTo:_tabControl];
    }

    NSRect cur = self.window.frame;
    NSRect newFrame = [self.window frameRectForContentRect:NSMakeRect(0.0, 0.0, 560.0, totalH)];
    newFrame.origin.x = cur.origin.x;
    newFrame.origin.y = NSMaxY(cur) - newFrame.size.height;
    [self.window setFrame:newFrame display:YES animate:animate];
    _rootView.frame = NSMakeRect(0.0, 0.0, 560.0, totalH);
    [_rootView layout];
}

#pragma mark - State & Actions

- (BOOL)isSoloistRelevant {
    return (_activeEngineKind == SPAudioEngineKindSoloist);
}

- (BOOL)soloistKeySectionVisible {
    return [self isSoloistRelevant] && (_soloistKeyMissingOrFailed || _editingSoloistKey);
}

- (BOOL)soloistChangeKeyButtonVisible {
    return [self isSoloistRelevant] && !self.soloistKeySectionVisible;
}

- (void)beginEditingSoloistKey {
    _editingSoloistKey = YES;
    [self selectTabIndex:1 animate:NO];
    [self refreshState];
    if (_soloistKeyField && !_soloistKeyField.hidden) {
        [self.window makeFirstResponder:_soloistKeyField];
    }
}

- (void)storeChanged:(SPChange *)change {
    if (change.profile || change.connection || change.devices) {
        [self refreshState];
    }
}

- (void)refreshState {
    SPUserProfile *prof = _store.userProfile;
    _playbackView.accountSummary = prof.displayName.length
        ? [NSString stringWithFormat:@"Signed in as %@ (%@)", prof.displayName, prof.username]
        : @"Signed in";
    _songRadioCheck.checked = _songRadioEnabled;

    BOOL showSoloist = [self isSoloistRelevant];
    BOOL showKey = self.soloistKeySectionVisible;
    _playbackView.showSoloistCard = showSoloist;
    _playbackView.showSoloistKeyLabel = showKey;
    _changeKeyBtn.hidden = !self.soloistChangeKeyButtonVisible;
    _soloistKeyField.hidden = !showKey;
    _saveKeyBtn.hidden = !showKey;
    if (_soloistKeyValue.length && _soloistKeyField.stringValue.length == 0) {
        _soloistKeyField.stringValue = _soloistKeyValue;
    }

    if (_selectedTabIndex == 1 && !_isClosing && self.window.isVisible) {
        CGFloat desiredTotalH = kSPPrefsTabHeaderHeight + [self playbackContentHeight];
        if (fabs(self.window.contentView.frame.size.height - desiredTotalH) > 0.5) {
            [self selectTabIndex:1 animate:NO];
        }
    }
    _playbackView.needsDisplay = YES;
}

@end
