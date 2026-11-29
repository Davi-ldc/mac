// 56pt pure-CoreGraphics detail header with clickable profile area, info toggle, status pill, and actions menu.
#import "ui/header.h"

#import "mc_image.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

const CGFloat kWAChatHeaderHeight = 56.0;

static const CGFloat kWAButtonSize = 32.0;
static const CGFloat kWASidebarCollapsedLeadingX = 94.0;
static const CGFloat kWAHeaderProfileLeadingX = 16.0;

@implementation WAChatHeaderView {
    WAButton *_sidebarButton;
    WAButton *_privacyButton;
    WAButton *_searchButton;
    WAButton *_moreButton;
    CGImageRef _avatarImage;
    NSString *_loadedAvatarPath;
    BOOL _avatarRequested;
    CGRect _profileHitRect;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    if (NSHeight(frameRect) <= 0.0) {
        frameRect.size.height = WAThemeMetrics()->headerHeight;
    }
    if (!(self = [super initWithFrame:frameRect])) return nil;

    __weak typeof(self) weakSelf = self;

    _sidebarButton = [[WAButton alloc] initWithFrame:NSZeroRect
                                               title:nil icon:WAIconSidebar hasIcon:YES style:WAButtonStyleIcon];
    _sidebarButton.accessibilityTitle = @"Show Sidebar";
    _sidebarButton.hidden = YES;
    _sidebarButton.onPress = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s && s.onToggleSidebar) s.onToggleSidebar();
    };
    [self addSubview:_sidebarButton];

    _privacyButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 12.0, kWAButtonSize, kWAButtonSize)
                                               title:nil icon:WAIconEye hasIcon:YES style:WAButtonStyleIcon];
    _privacyButton.accessibilityTitle = @"Toggle Privacy Blur (⇧⌘H)";
    _privacyButton.onPress = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (s.onTogglePrivacyBlur) {
            s.onTogglePrivacyBlur();
        } else if ([s.navigator respondsToSelector:@selector(togglePrivacyBlur)]) {
            [s.navigator togglePrivacyBlur];
        }
    };
    [self addSubview:_privacyButton];

    _searchButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 12.0, kWAButtonSize, kWAButtonSize)
                                              title:nil icon:WAIconSearch hasIcon:YES style:WAButtonStyleIcon];
    _searchButton.accessibilityTitle = @"Search in Chat";
    _searchButton.onPress = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s triggerSearchAction];
    };
    [self addSubview:_searchButton];

    _moreButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 12.0, kWAButtonSize, kWAButtonSize)
                                            title:nil icon:WAIconMore hasIcon:YES style:WAButtonStyleIcon];
    _moreButton.accessibilityTitle = @"Chat Actions";
    _moreButton.onPress = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s showMoreMenu];
    };
    [self addSubview:_moreButton];
    [self layoutSubcomponents];

    return self;
}

- (void)dealloc {
    [self releaseImages];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)releaseImages {
    if (_avatarImage) {
        CGImageRelease(_avatarImage);
        _avatarImage = NULL;
    }
    _loadedAvatarPath = nil;
    _avatarRequested = NO;
}

- (void)setSidebarCollapsed:(BOOL)sidebarCollapsed {
    if (_sidebarCollapsed == sidebarCollapsed) return;
    _sidebarCollapsed = sidebarCollapsed;
    [self layoutSubcomponents];
    [self setNeedsLayout:YES];
    [self setNeedsDisplay:YES];
}

- (void)setPrivacyBlurEnabled:(BOOL)privacyBlurEnabled {
    if (_privacyBlurEnabled == privacyBlurEnabled) return;
    _privacyBlurEnabled = privacyBlurEnabled;
    _privacyButton.icon = privacyBlurEnabled ? WAIconEyeSlash : WAIconEye;
    _privacyButton.selected = privacyBlurEnabled;
    [self setNeedsDisplay:YES];
}

- (void)updateWithChat:(nullable WAChat *)chat
       connectionState:(WAConnectionState)state
         statusMessage:(nullable NSString *)statusMessage
          presenceText:(nullable NSString *)presenceText {
    _chat = chat;
    _connectionState = state;
    _statusMessage = [statusMessage copy];
    _presenceText = [presenceText copy];

    [self syncAvatarForChat:chat];
    [self setNeedsDisplay:YES];
}

- (void)syncAvatarForChat:(nullable WAChat *)chat {
    NSString *path = chat.avatarPath;
    if (!path.length) {
        [self releaseImages];
        return;
    }
    if (_loadedAvatarPath && [_loadedAvatarPath isEqualToString:path] && _avatarImage) {
        return;
    }

    NSUInteger decodePx = WAThemeMetrics()->avatarDecodePx;
    MCImageCache *cache = [MCImageCache sharedCache];
    CGImageRef cached = [cache cachedImageForPath:path maxPixelSize:decodePx];
    if (cached) {
        [self releaseImages];
        _avatarImage = CGImageRetain(cached);
        _loadedAvatarPath = [path copy];
        _avatarRequested = YES;
        return;
    }

    [self releaseImages];
    _loadedAvatarPath = [path copy];
    _avatarRequested = YES;
    NSString *targetJID = [chat.jid copy];
    NSString *targetPath = [path copy];
    __weak typeof(self) weakSelf = self;
    [cache loadImageAtPath:targetPath maxPixelSize:decodePx completion:^(CGImageRef _Nullable image) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !image) return;
        if (![s.chat.jid isEqualToString:targetJID] || ![s.chat.avatarPath isEqualToString:targetPath]) return;
        if (s->_avatarImage) CGImageRelease(s->_avatarImage);
        s->_avatarImage = CGImageRetain(image);
        s->_loadedAvatarPath = targetPath;
        s->_avatarRequested = YES;
        [s setNeedsDisplay:YES];
    }];
}

- (CGFloat)profileLeadingX {
    if (_sidebarCollapsed) {
        return kWASidebarCollapsedLeadingX + kWAButtonSize + 10.0;
    }
    return kWAHeaderProfileLeadingX;
}

- (void)layoutSubcomponents {
    CGFloat w = NSWidth(self.bounds);
    CGFloat h = NSHeight(self.bounds);
    CGFloat btnY = floor((h - kWAButtonSize) * 0.5);

    _sidebarButton.hidden = !_sidebarCollapsed;
    _sidebarButton.frame = _sidebarCollapsed
        ? NSMakeRect(kWASidebarCollapsedLeadingX, btnY, kWAButtonSize, kWAButtonSize)
        : NSZeroRect;

    CGFloat minBtnX = _sidebarCollapsed
        ? (kWASidebarCollapsedLeadingX + kWAButtonSize + 6.0)
        : kWAHeaderProfileLeadingX;
    CGFloat moreX = MAX(minBtnX, w - 16.0 - kWAButtonSize);
    CGFloat searchX = MAX(minBtnX, moreX - 2.0 - kWAButtonSize);
    CGFloat privacyX = MAX(minBtnX, searchX - 2.0 - kWAButtonSize);
    _moreButton.frame = NSMakeRect(moreX, btnY, kWAButtonSize, kWAButtonSize);
    _searchButton.frame = NSMakeRect(searchX, btnY, kWAButtonSize, kWAButtonSize);
    _privacyButton.frame = NSMakeRect(privacyX, btnY, kWAButtonSize, kWAButtonSize);
}

- (void)layout {
    [super layout];
    [self layoutSubcomponents];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self layoutSubcomponents];
    [self setNeedsDisplay:YES];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
    [_sidebarButton setNeedsDisplay:YES];
    [_privacyButton setNeedsDisplay:YES];
    [_searchButton setNeedsDisplay:YES];
    [_moreButton setNeedsDisplay:YES];
}

#pragma mark - Window Drag, Titlebar Double-Click & Profile Click

- (void)triggerToggleInspector {
    id<WANavigator> nav = self.navigator;
    if ([nav respondsToSelector:@selector(toggleInspector)]) {
        [nav toggleInspector];
    }
}

- (void)triggerSearchAction {
    if (self.onOpenSearch) {
        self.onOpenSearch();
    } else if ([self.navigator respondsToSelector:@selector(toggleInChatSearch)]) {
        [self.navigator toggleInChatSearch];
    } else {
        [self.navigator openQuickSwitcher];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSWindow *win = self.window;
    if (!win) {
        [super mouseDown:event];
        return;
    }

    if (event.clickCount == 2) {
        NSString *action = [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
        if ([action isEqualToString:@"Minimize"]) {
            [win performMiniaturize:self];
        } else if (![action isEqualToString:@"None"]) {
            [win performZoom:self];
        }
        return;
    }

    NSPoint startPt = [self convertPoint:event.locationInWindow fromView:nil];
    if (_chat && !CGRectIsEmpty(_profileHitRect) && CGRectContainsPoint(_profileHitRect, startPt)) {
        NSEventMask mask = NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp;
        while (YES) {
            NSEvent *ev = [win nextEventMatchingMask:mask
                                           untilDate:[NSDate distantFuture]
                                              inMode:NSEventTrackingRunLoopMode
                                             dequeue:YES];
            if (!ev) break;
            NSPoint curPt = [self convertPoint:ev.locationInWindow fromView:nil];
            if (ev.type == NSEventTypeLeftMouseDragged) {
                if (hypot(curPt.x - startPt.x, curPt.y - startPt.y) > 4.0) {
                    [win performWindowDragWithEvent:event];
                    return;
                }
            } else if (ev.type == NSEventTypeLeftMouseUp) {
                if (CGRectContainsPoint(_profileHitRect, curPt)) {
                    [self triggerToggleInspector];
                }
                return;
            }
        }
        return;
    }

    [win performWindowDragWithEvent:event];
}

#pragma mark - Actions Menu

- (NSMenuItem *)_menuItemTitle:(NSString *)title action:(SEL)action enabled:(BOOL)enabled {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    item.enabled = enabled;
    return item;
}

- (NSMenu *)buildMoreMenu {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Chat Actions"];
    menu.autoenablesItems = NO;

    WAChat *chat = _chat;
    BOOL hasChat = (chat != nil);

    [menu addItem:[self _menuItemTitle:(chat.isGroup ? @"Group Info" : @"Contact Info")
                                action:@selector(menuToggleInspector:) enabled:hasChat]];
    [menu addItem:[self _menuItemTitle:@"Search in Chat" action:@selector(menuSearchInChat:) enabled:hasChat]];
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItem:[self _menuItemTitle:(chat.pinned ? @"Unpin Chat" : @"Pin Chat")
                                action:@selector(menuTogglePin:) enabled:hasChat]];
    [menu addItem:[self _menuItemTitle:(chat.muted ? @"Unmute Notifications" : @"Mute Notifications")
                                action:@selector(menuToggleMute:) enabled:hasChat]];
    [menu addItem:[self _menuItemTitle:(chat.favorite ? @"Remove from Favorites" : @"Add to Favorites")
                                action:@selector(menuToggleFavorite:) enabled:hasChat]];
    [menu addItem:[self _menuItemTitle:@"Mark as Read" action:@selector(menuMarkRead:)
                               enabled:(hasChat && chat.unreadCount > 0)]];
    [menu addItem:[self _menuItemTitle:(chat.archived ? @"Unarchive Chat" : @"Archive Chat")
                                action:@selector(menuToggleArchive:) enabled:hasChat]];

    return menu;
}

- (void)showMoreMenu {
    NSMenu *menu = [self buildMoreMenu];
    NSPoint origin = NSMakePoint(NSMinX(_moreButton.frame), NSMaxY(_moreButton.frame) + 4.0);
    [menu popUpMenuPositioningItem:nil atLocation:origin inView:self];
}

- (void)menuToggleInspector:(id)sender { [self triggerToggleInspector]; }
- (void)menuSearchInChat:(id)sender { [self triggerSearchAction]; }

- (void)menuTogglePin:(id)sender {
    if (_chat.jid.length) [self.navigator togglePinChat:_chat.jid];
}

- (void)menuToggleMute:(id)sender {
    if (_chat.jid.length) [self.navigator toggleMuteChat:_chat.jid];
}

- (void)menuToggleFavorite:(id)sender {
    id<WANavigator> nav = self.navigator;
    if (_chat.jid.length && [nav respondsToSelector:@selector(toggleFavoriteChat:)]) {
        [nav toggleFavoriteChat:_chat.jid];
    }
}

- (void)menuMarkRead:(id)sender {
    if (_chat.jid.length) [self.navigator markActiveChatRead];
}

- (void)menuToggleArchive:(id)sender {
    if (_chat.jid.length) [self.navigator toggleArchiveChat:_chat.jid];
}

#pragma mark - Drawing

- (NSString * _Nullable)connectionPillLabel {
    switch (_connectionState) {
        case WAConnectionConnected: return nil;
        case WAConnectionConnecting: return @"Connecting...";
        case WAConnectionQR: return @"Link Device";
        case WAConnectionLoggedOut: return @"Logged Out";
        case WAConnectionStreamReplaced: return @"Session Replaced";
        case WAConnectionDisconnected: return @"Offline";
    }
    return nil;
}

- (NSString *)resolvedSubtitleIsOnline:(BOOL * _Nullable)outIsOnline {
    if (outIsOnline) *outIsOnline = NO;
    NSString *presence = _presenceText.length ? _presenceText : _chat.presenceText;
    if (presence.length) {
        if (outIsOnline) *outIsOnline = YES;
        return presence;
    }
    if (_chat) {
        if (_chat.isGroup) {
            NSString *summary = [_chat participantSummaryText];
            return summary.length ? summary : @"Group";
        }
        return @"";
    }
    if (_connectionState != WAConnectionConnected && _statusMessage.length) {
        return _statusMessage;
    }
    return @"";
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    if (_chat.avatarPath.length && !_avatarImage && !_avatarRequested) {
        [self syncAvatarForChat:_chat];
    }

    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *palette = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    const WALayoutMetrics *metrics = WAThemeMetrics();
    WATextMeasureEngine *textEngine = [WATextMeasureEngine sharedEngine];

    CGRect bounds = self.bounds;
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);

    CGColorRef bgColor = WAColorCreateCG(palette->bgHeader);
    CGContextSetFillColorWithColor(ctx, bgColor);
    CGContextFillRect(ctx, bounds);
    CGColorRelease(bgColor);

    CGColorRef sepColor = WAColorCreateCG(palette->separator);
    CGContextSetFillColorWithColor(ctx, sepColor);
    CGContextFillRect(ctx, CGRectMake(0.0, h - 0.5, w, 0.5));
    CGColorRelease(sepColor);

    CGFloat profileStartX = self.profileLeadingX;

    // Right-side translucent glass action pill wrapping [Privacy | Search | More] (matches macOS Tahoe WhatsApp 1:1)
    CGRect actionPillRect = CGRectMake(NSMinX(_privacyButton.frame) - 4.0,
                                       floor((h - 36.0) * 0.5),
                                       CGRectGetMaxX(_moreButton.frame) - NSMinX(_privacyButton.frame) + 8.0,
                                       36.0);
    if (actionPillRect.size.width > 36.0) {
        CGColorRef pillFill = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.08 : 0.05));
        CGColorRef pillBorder = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.12 : 0.08));
        MCFillRoundedRect(ctx, actionPillRect, 18.0, pillFill);
        MCStrokeRoundedRect(ctx, CGRectInset(actionPillRect, 0.25, 0.25), 17.75, 0.5, pillBorder);
        CGColorRelease(pillFill);
        CGColorRelease(pillBorder);
    }

    // Optional trailing connection status pill (only when not connected)
    CGFloat trailingLimitX = CGRectGetMinX(actionPillRect) - 10.0;
    NSString *pillLabel = [self connectionPillLabel];
    if (pillLabel.length && trailingLimitX > 220.0) {
        CGFloat textW = [textEngine measureSingleLineWidth:pillLabel style:typo->pill];
        CGFloat pillW = ceil(textW) + 26.0;
        CGFloat pillH = 22.0;
        CGFloat pillX = trailingLimitX - pillW;
        CGFloat pillY = floor((h - pillH) * 0.5);

        if (pillX > profileStartX + 110.0) {
            CGRect pillRect = CGRectMake(pillX, pillY, pillW, pillH);
            BOOL isWarning = (_connectionState == WAConnectionConnecting);
            WAColorToken pillBgToken = isWarning ? palette->statusPillWarningBg : palette->statusPillErrorBg;
            WAColorToken dotToken = isWarning ? palette->statusWarning : palette->textError;

            CGColorRef pillBg = WAColorCreateCG(pillBgToken);
            MCFillRoundedRect(ctx, pillRect, pillH * 0.5, pillBg);
            CGColorRelease(pillBg);

            CGColorRef dotColor = WAColorCreateCG(dotToken);
            CGContextSetFillColorWithColor(ctx, dotColor);
            CGContextFillEllipseInRect(ctx, CGRectMake(pillX + 8.0, pillY + floor((pillH - 6.0) * 0.5), 6.0, 6.0));

            CGRect labelRect = CGRectMake(pillX + 18.0, pillY + floor((pillH - typo->pill.lineHeight) * 0.5),
                                          pillW - 24.0, typo->pill.lineHeight);
            [textEngine drawSingleLineText:pillLabel inContext:ctx rect:labelRect
                                     style:typo->pill color:dotColor alignment:NSTextAlignmentLeft];
            CGColorRelease(dotColor);

            trailingLimitX = pillX - 10.0;
        }
    }

    // Active chat avatar + title + subtitle (masked when Privacy Blur is active)
    CGFloat contentX = profileStartX;
    if (_privacyBlurEnabled && _chat) {
        CGFloat avatarSize = metrics->headerAvatarSize;
        CGFloat avatarY = floor((h - avatarSize) * 0.5);
        CGRect avatarRect = CGRectMake(contentX, avatarY, avatarSize, avatarSize);
        CGColorRef maskBg = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.12 : 0.10));
        CGColorRef maskFg = WAColorCreateCG(palette->textMuted);
        MCFillRoundedRect(ctx, avatarRect, avatarSize * 0.5, maskBg);
        WADrawIcon(ctx, WAIconLock, CGRectInset(avatarRect, 10.0, 10.0), maskFg);
        CGFloat barX = CGRectGetMaxX(avatarRect) + 10.0;
        CGFloat maxBarW = MAX(0.0, trailingLimitX - barX);
        if (maxBarW > 60.0) {
            MCFillRoundedRect(ctx, CGRectMake(barX, floor(h * 0.5 - 11.0), MIN(124.0, maxBarW), 10.0), 5.0, maskBg);
            MCFillRoundedRect(ctx, CGRectMake(barX, floor(h * 0.5 + 4.0), MIN(78.0, maxBarW), 8.0), 4.0, maskBg);
        }
        CGColorRelease(maskBg);
        CGColorRelease(maskFg);
        _profileHitRect = CGRectZero;
        return;
    }
    if (_chat) {
        CGFloat avatarSize = metrics->headerAvatarSize;
        CGFloat avatarY = floor((h - avatarSize) * 0.5);
        CGRect avatarRect = CGRectMake(contentX, avatarY, avatarSize, avatarSize);
        WADrawAvatar(ctx, _avatarImage, _chat.displayTitle, _chat.jid, _chat.isGroup, avatarRect);
        contentX = CGRectGetMaxX(avatarRect) + 10.0;
    }

    CGFloat textMaxW = MAX(0.0, trailingLimitX - contentX);
    CGFloat renderedTextW = 0.0;
    if (textMaxW > 20.0) {
        NSString *title = _chat ? WASanitizeSingleLine(_chat.displayTitle) : @"WhatsApp";
        BOOL isOnline = NO;
        NSString *subtitle = WASanitizeSingleLine([self resolvedSubtitleIsOnline:&isOnline]);

        WATextStyle titleStyle = typo->headerTitle;
        WATextStyle subStyle = typo->headerSubtitle;
        CGFloat titleMeasureW = ceil([textEngine measureSingleLineWidth:title style:titleStyle]);
        CGFloat subMeasureW = subtitle.length ? ceil([textEngine measureSingleLineWidth:subtitle style:subStyle]) : 0.0;
        renderedTextW = MIN(textMaxW, MAX(titleMeasureW, subMeasureW));

        CGColorRef titleColor = WAColorCreateCG(palette->textPrimary);
        if (subtitle.length) {
            CGFloat blockH = titleStyle.lineHeight + 1.0 + subStyle.lineHeight;
            CGFloat topY = floor((h - blockH) * 0.5);
            [textEngine drawSingleLineText:title inContext:ctx
                                      rect:CGRectMake(contentX, topY, textMaxW, titleStyle.lineHeight)
                                     style:titleStyle color:titleColor alignment:NSTextAlignmentLeft];

            CGColorRef subColor = WAColorCreateCG(isOnline ? palette->textOnline : palette->textSecondary);
            [textEngine drawSingleLineText:subtitle inContext:ctx
                                      rect:CGRectMake(contentX, topY + titleStyle.lineHeight + 1.0, textMaxW, subStyle.lineHeight)
                                     style:subStyle color:subColor alignment:NSTextAlignmentLeft];
            CGColorRelease(subColor);
        } else {
            CGFloat titleY = floor((h - titleStyle.lineHeight) * 0.5);
            [textEngine drawSingleLineText:title inContext:ctx
                                      rect:CGRectMake(contentX, titleY, textMaxW, titleStyle.lineHeight)
                                     style:titleStyle color:titleColor alignment:NSTextAlignmentLeft];
        }
        CGColorRelease(titleColor);
    }

    if (_chat) {
        CGFloat hitW = (contentX - profileStartX) + renderedTextW + 8.0;
        _profileHitRect = CGRectMake(profileStartX - 4.0, 4.0, MIN(hitW, MAX(0.0, trailingLimitX - profileStartX)), h - 8.0);
    } else {
        _profileHitRect = CGRectZero;
    }
}

@end
