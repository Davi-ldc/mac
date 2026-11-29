// User Profile view and empty detail placeholder.
#import "ui/detail/detail.h"
#import "render/icons.h"
#import "render/images.h"
#import "theme/theme.h"

#pragma mark - SPProfileView (1:1 Spotifly UserProfileView)

@interface SPProfileDocView : NSView
@property (nonatomic, strong, nullable) SPUserProfile *profile;
@property (nonatomic, copy, nullable) void (^onCopyID)(void);
@property (nonatomic, copy, nullable) void (^onOpenWeb)(void);
@property (nonatomic, copy, nullable) void (^onOpenSettings)(void);
@property (nonatomic, copy, nullable) void (^onLogOut)(void);
@end

@implementation SPProfileDocView {
    SPButton *_copyBtn;
    SPButton *_openWebBtn;
    SPButton *_settingsBtn;
    SPButton *_logoutBtn;
    NSString *_lastAvatarURL;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    __weak typeof(self) weakSelf = self;

    _copyBtn = [SPButton iconButton:SPIconCopy size:13.0 frame:NSZeroRect];
    _copyBtn.toolTip = @"Copy";
    _copyBtn.onClick = ^{ if (weakSelf.onCopyID) weakSelf.onCopyID(); };
    [self addSubview:_copyBtn];

    _openWebBtn = [SPButton pillButtonWithTitle:@"Open in Spotify" style:SPButtonStyleSecondary frame:NSZeroRect];
    _openWebBtn.icon = SPIconArrowUpRight;
    _openWebBtn.iconSize = 11.5;
    _openWebBtn.onClick = ^{ if (weakSelf.onOpenWeb) weakSelf.onOpenWeb(); };
    [self addSubview:_openWebBtn];

    _settingsBtn = [SPButton pillButtonWithTitle:@"Settings…" style:SPButtonStyleSecondary frame:NSZeroRect];
    _settingsBtn.onClick = ^{ if (weakSelf.onOpenSettings) weakSelf.onOpenSettings(); };
    [self addSubview:_settingsBtn];

    _logoutBtn = [SPButton pillButtonWithTitle:@"Log Out…" style:SPButtonStyleDestructive frame:NSZeroRect];
    _logoutBtn.onClick = ^{ if (weakSelf.onLogOut) weakSelf.onLogOut(); };
    [self addSubview:_logoutBtn];
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) SPReleaseViewImages(self);
}

- (void)setProfile:(SPUserProfile *)profile {
    if (![_lastAvatarURL isEqualToString:profile.avatarURL ?: @""]) {
        [self.imageHolder removeAllImages];
        _lastAvatarURL = [profile.avatarURL copy];
    }
    _profile = profile;
    _copyBtn.hidden = (profile.username.length == 0);
    self.needsLayout = YES;
    self.needsDisplay = YES;
}

- (CGFloat)cardWidth {
    return MIN(560.0, MAX(280.0, self.bounds.size.width - 56.0));
}

- (CGFloat)cardX {
    return floor((self.bounds.size.width - [self cardWidth]) * 0.5);
}

- (void)layout {
    [super layout];
    CGFloat cx = [self cardX];
    CGFloat cw = [self cardWidth];

    CGFloat y = 176.0;
    if (_profile) {
        // Account card: Display Name (y+24..y+64), User ID (y+64..y+104)
        _copyBtn.frame = NSMakeRect(cx + cw - 34.0, y + 73.0, 22.0, 22.0);
        y += 126.0;
    }
    // Second card: Manage Account (y..y+42), App Settings (y+42..y+84)
    _openWebBtn.frame = NSMakeRect(cx + cw - 146.0, y + 7.0, 132.0, 28.0);
    _settingsBtn.frame = NSMakeRect(cx + cw - 102.0, y + 49.0, 88.0, 28.0);

    CGFloat logoutY = y + 124.0;
    _logoutBtn.frame = NSMakeRect(floor((self.bounds.size.width - 120.0) * 0.5), logoutY, 120.0, 32.0);
}

- (void)drawGroupedCardInContext:(CGContextRef)ctx rect:(CGRect)rect {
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

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    CGFloat w = self.bounds.size.width;
    CGFloat cx = [self cardX];
    CGFloat cw = [self cardWidth];

    // Centered 96pt circular avatar + display name
    CGRect avatarRect = CGRectMake(floor((w - 96.0) * 0.5), 24.0, 96.0, 96.0);
    CGImageRef avatarImg = NULL;
    if (_lastAvatarURL.length) {
        NSURL *u = [NSURL URLWithString:_lastAvatarURL];
        if (u) {
            CGFloat scale = self.window.backingScaleFactor ?: 2.0;
            avatarImg = [self.imageHolder imageWithURL:u pixels:ceil(96.0 * scale)];
        }
    }
    SPDrawProfileAvatar(ctx, avatarImg, _profile.displayName, avatarRect);

    NSString *heading = _profile.displayName.length ? _profile.displayName : @"Account details unavailable";
    [heading drawInRect:NSMakeRect(28.0, 130.0, w - 56.0, 28.0)
         withAttributes:SPSemanticTextAttributes(typo->title1, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentCenter)];

    CGFloat y = 176.0;
    if (_profile) {
        SPTextStyle secStyle = {12.0, NSFontWeightSemibold, 16.0, 0.0, NO};
        [@"Account" drawInRect:NSMakeRect(cx + 12.0, y, 200.0, 16.0)
                withAttributes:SPSemanticTextAttributes(secStyle, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];
        CGRect card1 = CGRectMake(cx, y + 22.0, cw, 84.0);
        [self drawGroupedCardInContext:ctx rect:card1];

        NSDictionary *lblAttrs = SPSemanticTextAttributes(typo->body, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft);
        NSDictionary *valAttrs = SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentRight);

        [@"Display Name" drawInRect:NSMakeRect(cx + 14.0, card1.origin.y + 12.0, 160.0, 18.0) withAttributes:lblAttrs];
        [_profile.displayName drawInRect:NSMakeRect(cx + 170.0, card1.origin.y + 12.0, cw - 184.0, 18.0) withAttributes:valAttrs];

        CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
        CGContextFillRect(ctx, CGRectMake(cx + 14.0, card1.origin.y + 42.0, cw - 28.0, 1.0));

        [@"User ID" drawInRect:NSMakeRect(cx + 14.0, card1.origin.y + 54.0, 140.0, 18.0) withAttributes:lblAttrs];
        NSDictionary *monoAttrs = @{
            NSFontAttributeName: [NSFont monospacedSystemFontOfSize:12.0 weight:NSFontWeightRegular],
            NSForegroundColorAttributeName: SPSecondaryLabelColor(),
            NSParagraphStyleAttributeName: ({
                NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
                p.alignment = NSTextAlignmentRight;
                p.lineBreakMode = NSLineBreakByTruncatingMiddle;
                p;
            }),
        };
        [_profile.username drawInRect:NSMakeRect(cx + 150.0, card1.origin.y + 55.0, cw - 190.0, 18.0) withAttributes:monoAttrs];

        y += 126.0;
    }

    // Second card: Manage Account & App Settings
    CGRect card2 = CGRectMake(cx, y, cw, 84.0);
    [self drawGroupedCardInContext:ctx rect:card2];
    NSDictionary *lblAttrs = SPSemanticTextAttributes(typo->body, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft);
    [@"Manage Account" drawInRect:NSMakeRect(cx + 14.0, card2.origin.y + 12.0, 180.0, 18.0) withAttributes:lblAttrs];
    CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextFillRect(ctx, CGRectMake(cx + 14.0, card2.origin.y + 42.0, cw - 28.0, 1.0));
    [@"App Settings" drawInRect:NSMakeRect(cx + 14.0, card2.origin.y + 54.0, 180.0, 18.0) withAttributes:lblAttrs];

    [@"Manage your subscription, payment details and privacy in your Spotify account."
        drawInRect:NSMakeRect(cx + 12.0, CGRectGetMaxY(card2) + 8.0, cw - 24.0, 28.0)
    withAttributes:SPSemanticTextAttributes(typo->caption, SPSecondaryLabelColor(), NSLineBreakByWordWrapping, NSTextAlignmentLeft)];
}

@end

@implementation SPProfileView {
    SPStore *_store;
    NSScrollView *_scroll;
    SPProfileDocView *_doc;
}

- (instancetype)initWithFrame:(NSRect)frame store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _store = store;
    _navigator = navigator;

    _scroll = [[NSScrollView alloc] initWithFrame:self.bounds];
    _scroll.drawsBackground = NO;
    _scroll.hasVerticalScroller = YES;
    _scroll.scrollerStyle = NSScrollerStyleOverlay;
    _scroll.autohidesScrollers = YES;
    _scroll.automaticallyAdjustsContentInsets = NO;

    _doc = [[SPProfileDocView alloc] initWithFrame:self.bounds];
    _doc.profile = _store.userProfile;
    __weak typeof(self) weakSelf = self;
    _doc.onCopyID = ^{
        SPProfileView *s = weakSelf;
        if (!s || !s->_store.userProfile.username.length) return;
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:s->_store.userProfile.username forType:NSPasteboardTypeString];
    };
    _doc.onOpenWeb = ^{
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://www.spotify.com/account/overview/"]];
    };
    _doc.onOpenSettings = ^{
        [weakSelf.navigator openPreferences];
    };
    _doc.onLogOut = ^{
        NSAlert *alert = [NSAlert new];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"Log out of Spotify?";
        alert.informativeText = @"You can log in again at any time.";
        [alert addButtonWithTitle:@"Log Out"];
        [alert addButtonWithTitle:@"Cancel"];
        if ([alert runModal] == NSAlertFirstButtonReturn) {
            [weakSelf.navigator signOut];
        }
    };
    _scroll.documentView = _doc;
    [self addSubview:_scroll];

    [_store addObserver:self];
    return self;
}

- (void)dealloc { [_store removeObserver:self]; }
- (BOOL)isFlipped { return YES; }

- (void)layout {
    [super layout];
    if (!NSEqualRects(_scroll.frame, self.bounds)) {
        _scroll.frame = self.bounds;
    }
    CGFloat w = MAX(320.0, self.bounds.size.width);
    CGFloat minH = MAX(self.bounds.size.height, _scroll.contentView.bounds.size.height);
    CGFloat h = MAX(minH, 480.0 + SPThemeMetrics()->nowPlayingContentClearance);
    NSSize docSize = NSMakeSize(w, h);
    if (!NSEqualSizes(_doc.frame.size, docSize)) {
        [_doc setFrameSize:docSize];
    }
}

- (void)storeChanged:(SPChange *)change {
    if (change.profile) {
        _doc.profile = _store.userProfile;
    }
}

@end

#pragma mark - SPEmptyDetailView

@implementation SPEmptyDetailView

- (instancetype)initWithFrame:(NSRect)frame message:(NSString *)message symbolName:(NSString *)symbolName {
    if (!(self = [super initWithFrame:frame])) return nil;
    _message = [message copy] ?: @"Select an item";
    _symbolName = [symbolName copy];
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    const SPTypographyScale *typo = SPThemeTypography();
    CGFloat cx = floor(self.bounds.size.width * 0.5);
    CGFloat cy = floor(self.bounds.size.height * 0.5) - 24.0;
    if (_symbolName.length) {
        SPDrawSFSymbol(_symbolName, CGRectMake(cx - 24.0, cy - 36.0, 48.0, 48.0), 34.0, NSFontWeightRegular, SPTertiaryLabelColor());
        cy += 22.0;
    }
    [_message drawInRect:NSMakeRect(20.0, cy, MAX(40.0, self.bounds.size.width - 40.0), 22.0)
          withAttributes:SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentCenter)];
}

@end
