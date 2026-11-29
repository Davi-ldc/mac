// Floating macOS Tahoe Liquid Glass navigation sidebar (8pt inset, 18pt radius, concentric with traffic lights).
#import "ui/rail.h"

#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

static const CGFloat kWARailGlassInset = 8.0;
static const CGFloat kWARailGlassRadius = 18.0;
static const CGFloat kWARailTopOffset = 46.0;
static const CGFloat kWARailRowHeight = 34.0;
static const CGFloat kWARailRowGap = 2.0;
static const CGFloat kWARailSectionHeaderGap = 16.0;
static const CGFloat kWARailSectionHeaderHeight = 18.0;
static const CGFloat kWARailFooterHeight = 46.0;
static const CGFloat kWARailCompactThreshold = 136.0;
static const NSInteger kWARailSettingsItemTag = -100;

typedef struct {
    NSInteger tag;
    WAIconName icon;
    BOOL inMoreSection;
    BOOL isFooter;
    NSInteger slotIndex;
    __unsafe_unretained NSString *title;
} WARailItemSpec;

static const WARailItemSpec kWARailItems[] = {
    { WARailTabChats,         WAIconChat,        NO,  NO,  0, @"Chats" },
    { WARailTabUpdates,       WAIconStatus,      NO,  NO,  1, @"Updates" },
    { WARailTabCommunities,   WAIconCommunities, NO,  NO,  2, @"Communities" },
    { WARailTabCalls,         WAIconPhone,       NO,  NO,  3, @"Calls" },
    { WARailTabMedia,         WAIconPhoto,       NO,  NO,  4, @"Media" },
    { WARailTabArchived,      WAIconArchive,     YES, NO,  0, @"Archived" },
    { WARailTabStarred,       WAIconStar,        YES, NO,  1, @"Starred" },
    { kWARailSettingsItemTag, WAIconGear,        NO,  YES, 0, @"Settings" },
};
static const NSUInteger kWARailItemCount = sizeof(kWARailItems) / sizeof(kWARailItems[0]);

#pragma mark - WARailContentView

@interface WARailContentView : MCDrawnView
@property (nonatomic) WARailTab selectedTab;
@property (nonatomic) NSInteger unreadChatCount;
@property (nonatomic) NSInteger archivedUnreadCount;
@property (nonatomic, copy, nullable) NSString *profileName;
@property (nonatomic, copy, nullable) NSString *profileJID;
@property (nonatomic, readonly) CGRect settingsButtonRect;
@property (nonatomic, copy, nullable) void (^onActivateTag)(NSInteger tag, NSView *anchorView);
@end

@implementation WARailContentView {
    NSInteger _hoveredIndex;
    NSInteger _pressedIndex;
    NSTrackingArea *_trackingArea;
    NSView *_settingsAnchorView;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _hoveredIndex = -1;
    _pressedIndex = -1;
    _settingsAnchorView = [[NSView alloc] initWithFrame:NSZeroRect];
    [self addSubview:_settingsAnchorView];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (BOOL)_isExpanded {
    return self.bounds.size.width >= kWARailCompactThreshold;
}

- (CGFloat)_moreSectionHeaderY {
    return kWARailTopOffset + 5.0 * (kWARailRowHeight + kWARailRowGap) + kWARailSectionHeaderGap;
}

- (CGRect)_rectForItemAtIndex:(NSUInteger)index {
    if (index >= kWARailItemCount) return CGRectZero;
    const WARailItemSpec *spec = &kWARailItems[index];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    BOOL expanded = [self _isExpanded];

    if (spec->isFooter) {
        if (expanded) {
            return CGRectMake(w - 38.0, floor(h - kWARailFooterHeight + (kWARailFooterHeight - 30.0) * 0.5), 30.0, 30.0);
        }
        return CGRectMake(floor((w - 40.0) * 0.5), floor(h - 46.0), 40.0, 34.0);
    }

    if (expanded) {
        CGFloat x = 10.0;
        CGFloat rw = MAX(40.0, w - 20.0);
        if (!spec->inMoreSection) {
            CGFloat y = kWARailTopOffset + (CGFloat)spec->slotIndex * (kWARailRowHeight + kWARailRowGap);
            return CGRectMake(x, y, rw, kWARailRowHeight);
        }
        CGFloat baseY = [self _moreSectionHeaderY] + kWARailSectionHeaderHeight + 4.0;
        CGFloat y = baseY + (CGFloat)spec->slotIndex * (kWARailRowHeight + kWARailRowGap);
        return CGRectMake(x, y, rw, kWARailRowHeight);
    }

    // Compact icon rail fallback for narrow windows
    CGFloat iw = 40.0, ih = 34.0;
    CGFloat x = floor((w - iw) * 0.5);
    if (!spec->inMoreSection) {
        return CGRectMake(x, kWARailTopOffset + (CGFloat)spec->slotIndex * (ih + 4.0), iw, ih);
    }
    CGFloat footerTop = h - 54.0;
    CGFloat y = footerTop - (CGFloat)(2 - spec->slotIndex) * (ih + 4.0);
    return CGRectMake(x, floor(y), iw, ih);
}

- (CGRect)settingsButtonRect {
    return [self _rectForItemAtIndex:kWARailItemCount - 1];
}

- (void)_syncAnchorAndToolTips {
    _settingsAnchorView.frame = self.settingsButtonRect;
    [self removeAllToolTips];
    for (NSUInteger i = 0; i < kWARailItemCount; i++) {
        CGRect r = [self _rectForItemAtIndex:i];
        if (!CGRectIsEmpty(r)) [self addToolTipRect:r owner:self userData:(void *)(uintptr_t)i];
    }
}

- (NSString *)view:(NSView *)view stringForToolTip:(NSToolTipTag)tag point:(NSPoint)point userData:(nullable void *)data {
    NSUInteger idx = (NSUInteger)(uintptr_t)data;
    return (idx < kWARailItemCount) ? kWARailItems[idx].title : @"";
}

- (void)layout { [super layout]; [self _syncAnchorAndToolTips]; }
- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; [self _syncAnchorAndToolTips]; [self setNeedsDisplay:YES]; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                 options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                                   owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (NSInteger)_itemIndexAtPoint:(NSPoint)pt {
    for (NSUInteger i = 0; i < kWARailItemCount; i++) {
        if (CGRectContainsPoint([self _rectForItemAtIndex:i], pt)) return (NSInteger)i;
    }
    return -1;
}

- (void)mouseMoved:(NSEvent *)event {
    NSInteger idx = [self _itemIndexAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (idx != _hoveredIndex) {
        _hoveredIndex = idx;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent *)event {
    if (_hoveredIndex != -1) {
        _hoveredIndex = -1;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self _itemIndexAtPoint:pt];
    if (idx < 0) {
        if (pt.y < kWARailTopOffset && self.window) {
            if (event.clickCount == 2) {
                NSString *action = [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
                if ([action isEqualToString:@"Minimize"]) [self.window performMiniaturize:self];
                else if (![action isEqualToString:@"None"]) [self.window performZoom:self];
                return;
            }
            [self.window performWindowDragWithEvent:event];
        }
        return;
    }
    _pressedIndex = idx;
    [self setNeedsDisplay:YES];

    BOOL inside = YES;
    if (self.window) {
        while (YES) {
            NSEvent *ev = [self.window nextEventMatchingMask:(NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp)
                                                   untilDate:[NSDate distantFuture]
                                                      inMode:NSEventTrackingRunLoopMode
                                                     dequeue:YES];
            if (!ev) break;
            inside = ([self _itemIndexAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]] == idx);
            if (ev.type == NSEventTypeLeftMouseUp) break;
            NSInteger nextPressed = inside ? idx : -1;
            if (_pressedIndex != nextPressed) { _pressedIndex = nextPressed; [self setNeedsDisplay:YES]; }
        }
    }
    _pressedIndex = -1;
    [self setNeedsDisplay:YES];
    if (!inside || (NSUInteger)idx >= kWARailItemCount) return;

    NSInteger tag = kWARailItems[(NSUInteger)idx].tag;
    if (_onActivateTag) _onActivateTag(tag, _settingsAnchorView);
}

- (void)_drawBadge:(NSInteger)count inRect:(CGRect)itemRect expanded:(BOOL)expanded muted:(BOOL)muted
               pal:(const WAColorPalette *)pal ctx:(CGContextRef)ctx {
    if (count <= 0) return;
    NSString *label = (count > 99) ? @"99+" : [NSString stringWithFormat:@"%ld", (long)count];
    WATextStyle st = WAThemeTypography()->pill;
    st.size = expanded ? 10.5 : 9.5;
    st.weight = 0.40;
    CGFloat bw = MAX(expanded ? 20.0 : 16.0, ceil([[WATextMeasureEngine sharedEngine] measureSingleLineWidth:label style:st]) + 10.0);
    CGFloat bh = expanded ? 18.0 : 15.0;
    CGRect br = expanded
        ? CGRectMake(CGRectGetMaxX(itemRect) - bw - 8.0, itemRect.origin.y + floor((itemRect.size.height - bh) * 0.5), bw, bh)
        : CGRectMake(MIN(self.bounds.size.width - bw - 3.0, CGRectGetMaxX(itemRect) - bw + 4.0), itemRect.origin.y + 1.0, bw, bh);

    CGColorRef bg = WAColorCreateCG(muted ? pal->unreadBadgeMuted : pal->unreadBadge);
    MCFillRoundedRect(ctx, br, bh * 0.5, bg);
    CGColorRelease(bg);
    CGColorRef fg = WAColorCreateCG(pal->textOnAccent);
    [[WATextMeasureEngine sharedEngine] drawSingleLineText:label inContext:ctx
                                                      rect:CGRectMake(br.origin.x, br.origin.y + floor((bh - 13.0) * 0.5), br.size.width, 13.0)
                                                     style:st color:fg alignment:NSTextAlignmentCenter];
    CGColorRelease(fg);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    CGRect b = self.bounds;
    BOOL expanded = [self _isExpanded];

    // Subtle glass tint so rows remain legible even over bright wallpaper behind the Tahoe sidebar.
    CGColorRef activeBg = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.14 : 0.09));
    CGColorRef hoverBg = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.08 : 0.05));
    CGColorRef primaryCG = WAColorCreateCG(pal->textPrimary);
    CGColorRef secCG = WAColorCreateCG(pal->textSecondary);
    CGColorRef mutedCG = WAColorCreateCG(pal->textMuted);
    CGColorRef accentCG = WAColorCreateCG(pal->accent);
    CGColorRef sepCG = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.09 : 0.08));

    if (expanded) {
        CGFloat moreY = [self _moreSectionHeaderY];
        WATextStyle secSt = typo->sectionHeader;
        secSt.size = 11.5;
        secSt.weight = 0.35;
        [eng drawSingleLineText:@"More" inContext:ctx
                           rect:CGRectMake(18.0, moreY, MAX(20.0, b.size.width - 36.0), kWARailSectionHeaderHeight)
                          style:secSt color:mutedCG alignment:NSTextAlignmentLeft];
    }

    WATextStyle rowStyle = typo->chatName;
    rowStyle.size = 13.5;
    rowStyle.weight = 0.18;

    for (NSUInteger i = 0; i < kWARailItemCount; i++) {
        const WARailItemSpec *spec = &kWARailItems[i];
        CGRect r = [self _rectForItemAtIndex:i];
        BOOL sel = (!spec->isFooter && spec->tag == (NSInteger)_selectedTab);
        BOOL hov = ((NSInteger)i == _hoveredIndex || (NSInteger)i == _pressedIndex);
        if (sel) {
            MCFillRoundedRect(ctx, r, expanded ? 10.0 : 10.0, activeBg);
        } else if (hov) {
            MCFillRoundedRect(ctx, r, spec->isFooter && expanded ? 15.0 : 10.0, hoverBg);
        }

        WAIconName icon = (spec->tag == WARailTabStarred && sel) ? WAIconStarFilled : spec->icon;
        CGColorRef iconCol = sel ? (isDark ? accentCG : accentCG) : (hov ? primaryCG : secCG);
        if (spec->isFooter) iconCol = hov ? primaryCG : secCG;

        if (expanded && !spec->isFooter) {
            CGRect ir = CGRectMake(r.origin.x + 10.0, r.origin.y + floor((r.size.height - 18.0) * 0.5), 18.0, 18.0);
            WADrawIcon(ctx, icon, ir, iconCol);
            CGFloat textX = CGRectGetMaxX(ir) + 10.0;
            CGFloat badgeReserve = 0.0;
            if ((spec->tag == WARailTabChats && _unreadChatCount > 0) ||
                (spec->tag == WARailTabArchived && _archivedUnreadCount > 0)) {
                badgeReserve = 34.0;
            }
            CGFloat textW = MAX(10.0, CGRectGetMaxX(r) - textX - 8.0 - badgeReserve);
            WATextStyle labelSt = rowStyle;
            labelSt.weight = sel ? 0.35 : 0.12;
            [eng drawSingleLineText:spec->title inContext:ctx
                               rect:CGRectMake(textX, r.origin.y + floor((r.size.height - 18.0) * 0.5), textW, 18.0)
                              style:labelSt color:(sel || hov ? primaryCG : secCG) alignment:NSTextAlignmentLeft];
        } else {
            CGFloat side = spec->isFooter && expanded ? 17.0 : 19.0;
            CGRect ir = CGRectMake(r.origin.x + floor((r.size.width - side) * 0.5),
                                   r.origin.y + floor((r.size.height - side) * 0.5), side, side);
            WADrawIcon(ctx, icon, ir, iconCol);
        }

        if (spec->tag == WARailTabChats && _unreadChatCount > 0) {
            [self _drawBadge:_unreadChatCount inRect:r expanded:expanded muted:NO pal:pal ctx:ctx];
        } else if (spec->tag == WARailTabArchived && _archivedUnreadCount > 0) {
            [self _drawBadge:_archivedUnreadCount inRect:r expanded:expanded muted:YES pal:pal ctx:ctx];
        }
    }

    // Bottom profile footer ("You" avatar + name + Settings gear), matching macOS Tahoe WhatsApp 1:1
    if (expanded) {
        CGFloat footerY = b.size.height - kWARailFooterHeight;
        CGContextSetFillColorWithColor(ctx, sepCG);
        CGContextFillRect(ctx, CGRectMake(12.0, footerY, MAX(0.0, b.size.width - 24.0), 0.5));

        NSString *profTitle = _profileName.length ? _profileName : @"You";
        CGRect avR = CGRectMake(14.0, floor(footerY + (kWARailFooterHeight - 26.0) * 0.5), 26.0, 26.0);
        WADrawAvatar(ctx, NULL, profTitle, _profileJID ?: @"self", NO, avR);
        CGFloat nameX = CGRectGetMaxX(avR) + 10.0;
        CGFloat nameW = MAX(10.0, self.settingsButtonRect.origin.x - nameX - 6.0);
        [eng drawSingleLineText:profTitle inContext:ctx
                           rect:CGRectMake(nameX, floor(footerY + (kWARailFooterHeight - 18.0) * 0.5), nameW, 18.0)
                          style:rowStyle color:primaryCG alignment:NSTextAlignmentLeft];
    } else {
        CGContextSetFillColorWithColor(ctx, sepCG);
        CGContextFillRect(ctx, CGRectMake(floor((b.size.width - 24.0) * 0.5), self.settingsButtonRect.origin.y - 7.0, 24.0, 0.5));
    }

    CGColorRelease(activeBg); CGColorRelease(hoverBg);
    CGColorRelease(primaryCG); CGColorRelease(secCG);
    CGColorRelease(mutedCG); CGColorRelease(accentCG);
    CGColorRelease(sepCG);
}

@end

#pragma mark - WARailView

@implementation WARailView {
    NSView *_glassHost;
    WARailContentView *_contentView;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (frame.size.width <= 0.0) frame.size.width = WAThemeMetrics()->railWidth;
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    self.clipsToBounds = NO;

    _contentView = [[WARailContentView alloc] initWithFrame:NSZeroRect];
    __weak typeof(self) weakSelf = self;
    _contentView.onActivateTag = ^(NSInteger tag, NSView *anchorView) {
        WARailView *s = weakSelf;
        if (!s) return;
        if (tag == kWARailSettingsItemTag) {
            if (s.onSettingsClick) s.onSettingsClick(anchorView);
            else if ([s.navigator respondsToSelector:@selector(openSettingsMenuFromView:)]) [s.navigator openSettingsMenuFromView:anchorView];
        } else {
            s.selectedTab = (WARailTab)tag;
            if (s.onSelectTab) s.onSelectTab(s.selectedTab);
        }
    };

    _glassHost = MCCreateGlassSurface([self _glassFrameForBounds:self.bounds],
                                      kWARailGlassRadius, MCGlassSurfaceSidebar, _contentView);
    [self addSubview:_glassHost];
    [self _syncBackground];
    [self _layoutGlass];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }

- (NSRect)_glassFrameForBounds:(NSRect)b {
    CGFloat inset = (b.size.width >= 90.0) ? kWARailGlassInset : 6.0;
    return NSMakeRect(inset, inset, MAX(0.0, b.size.width - inset * 2.0), MAX(0.0, b.size.height - inset * 2.0));
}

- (void)_syncBackground {
    if (!self.layer) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    CGColorRef bg = WAColorCreateCG(pal->bgSidebar);
    self.layer.backgroundColor = bg;
    CGColorRelease(bg);
}

- (void)_layoutGlass {
    NSRect gf = [self _glassFrameForBounds:self.bounds];
    _glassHost.frame = gf;
    if (!CGRectEqualToRect(_contentView.frame, _glassHost.bounds)) {
        _contentView.frame = _glassHost.bounds;
    }
}

- (void)updateLayer { [self _syncBackground]; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self _syncBackground]; [_contentView setNeedsDisplay:YES]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self _syncBackground]; }
- (void)layout { [super layout]; [self _layoutGlass]; }
- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; [self _layoutGlass]; }

- (void)setSelectedTab:(WARailTab)t {
    if (_selectedTab == t) return;
    _selectedTab = t;
    _contentView.selectedTab = t;
    [_contentView setNeedsDisplay:YES];
}

- (void)setUnreadChatCount:(NSInteger)c {
    if (_unreadChatCount == c) return;
    _unreadChatCount = c;
    _contentView.unreadChatCount = c;
    [_contentView setNeedsDisplay:YES];
}

- (void)setArchivedUnreadCount:(NSInteger)c {
    if (_archivedUnreadCount == c) return;
    _archivedUnreadCount = c;
    _contentView.archivedUnreadCount = c;
    [_contentView setNeedsDisplay:YES];
}

- (void)setProfileName:(NSString *)profileName {
    _profileName = [profileName copy];
    _contentView.profileName = _profileName;
    [_contentView setNeedsDisplay:YES];
}

- (void)setProfileJID:(NSString *)profileJID {
    _profileJID = [profileJID copy];
    _contentView.profileJID = _profileJID;
    [_contentView setNeedsDisplay:YES];
}

- (CGRect)settingsButtonRect {
    CGRect inner = _contentView.settingsButtonRect;
    return CGRectOffset(inner, _glassHost.frame.origin.x, _glassHost.frame.origin.y);
}

@end
