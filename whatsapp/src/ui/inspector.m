// Collapsible right-side Contact / Group Info drawer with hero avatar, Mute/Favorite/Pin toggles, shared media strip, starred row, and participants.
#import "ui/inspector.h"

#import <QuartzCore/QuartzCore.h>

#import "mc_image.h"
#import "mc_view.h"
#import "ui/controls.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

static const CGFloat kWAInspectorHeaderHeight = 56.0;
static const CGFloat kWAInspectorPad = 16.0;
static const CGFloat kWAInspectorAvatarSize = 88.0;
static const CGFloat kWAInspectorParticipantRowH = 48.0;
static const CGFloat kWAInspectorStarredRowH = 42.0;
static const NSUInteger kWAInspectorHeroDecodePx = 176;
static const NSUInteger kWAInspectorMediaDecodePx = 160;

static NSString *WAInspectorJIDUser(NSString * _Nullable jid) {
    if (!jid.length) return @"";
    NSRange at = [jid rangeOfString:@"@"];
    NSString *user = (at.location != NSNotFound) ? [jid substringToIndex:at.location] : jid;
    NSRange colon = [user rangeOfString:@":"];
    return (colon.location != NSNotFound) ? [user substringToIndex:colon.location] : user;
}

static void WAInspectorDrawAspectFill(CGContextRef ctx, CGImageRef img, CGRect cell) {
    CGFloat iw = MAX(1.0, (CGFloat)CGImageGetWidth(img)), ih = MAX(1.0, (CGFloat)CGImageGetHeight(img));
    CGFloat sc = MAX(cell.size.width / iw, cell.size.height / ih);
    CGRect dr = CGRectMake(cell.origin.x + (cell.size.width - iw * sc) * 0.5,
                           cell.origin.y + (cell.size.height - ih * sc) * 0.5, iw * sc, ih * sc);
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, 0.0, CGRectGetMinY(dr) + CGRectGetMaxY(dr));
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextDrawImage(ctx, dr, img);
    CGContextRestoreGState(ctx);
}

#pragma mark - Participant Item & Header

@interface WAInspectorParticipantItem : NSObject
@property (nonatomic, copy) NSString *jid, *displayName;
@property (nonatomic, copy, nullable) NSString *subtitle, *avatarPath;
@property (nonatomic) BOOL isAdmin, isSelf;
@end

@implementation WAInspectorParticipantItem
@end

@interface WAInspectorHeaderView : MCDrawnView
@property (nonatomic, copy) NSString *titleText;
@property (nonatomic, copy, nullable) void (^onClose)(void);
@end

@implementation WAInspectorHeaderView {
    WAButton *_closeButton;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _titleText = @"Contact Info";
    _closeButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, 28.0, 28.0)
                                             title:nil icon:WAIconClose hasIcon:YES style:WAButtonStyleIcon];
    _closeButton.accessibilityTitle = @"Close info drawer";
    __weak typeof(self) weakSelf = self;
    _closeButton.onPress = ^{ WAInspectorHeaderView *s = weakSelf; if (s && s.onClose) s.onClose(); };
    [self addSubview:_closeButton];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)_layoutClose {
    CGRect b = self.bounds;
    _closeButton.frame = CGRectMake(MAX(8.0, b.size.width - 40.0), floor((b.size.height - 28.0) * 0.5), 28.0, 28.0);
}
- (void)layout { [super layout]; [self _layoutClose]; }
- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; [self _layoutClose]; }

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    CGRect b = self.bounds;

    CGColorRef primary = WAColorCreateCG(pal->textPrimary), sep = WAColorCreateCG(pal->separator);
    [[WATextMeasureEngine sharedEngine] drawSingleLineText:_titleText ?: @"Contact Info" inContext:ctx
                                                      rect:CGRectMake(16.0, floor((b.size.height - typo->headerTitle.lineHeight) * 0.5),
                                                                      MAX(0.0, b.size.width - 64.0), typo->headerTitle.lineHeight)
                                                     style:typo->headerTitle color:primary alignment:NSTextAlignmentLeft];
    CGContextSetFillColorWithColor(ctx, sep);
    CGContextFillRect(ctx, CGRectMake(0.0, b.size.height - 0.5, b.size.width, 0.5));
    CGColorRelease(primary); CGColorRelease(sep);
}

@end

#pragma mark - WAInspectorBodyView

@interface WAInspectorBodyView : MCDrawnView
@property (nonatomic, strong, nullable) WAChat *chat;
@property (nonatomic, copy) NSArray<WAMessage *> *mediaMessages;
@property (nonatomic, copy) NSArray<WAMessage *> *starredMessages;
@property (nonatomic, copy) NSArray<WAInspectorParticipantItem *> *participants;
@property (nonatomic, copy, nullable) void (^onToggleMute)(void);
@property (nonatomic, copy, nullable) void (^onToggleFavorite)(void);
@property (nonatomic, copy, nullable) void (^onTogglePin)(void);
@property (nonatomic, copy, nullable) void (^onClickMedia)(WAMessage *message);
@property (nonatomic, copy, nullable) void (^onClickStarred)(void);
@property (nonatomic, copy, nullable) void (^onClickParticipant)(NSString *jid);
- (void)reloadImages;
- (void)releaseImages;
- (void)relayoutForWidth:(CGFloat)width;
@end

@implementation WAInspectorBodyView {
    WAButton *_muteButton, *_favoriteButton, *_pinButton;
    CGImageRef _heroAvatar;
    NSMutableDictionary<NSString *, id> *_mediaThumbs, *_participantAvatars;

    CGFloat _mediaSectionY, _mediaCellSide, _participantsHeaderY, _participantsStartY;
    CGRect _mediaGridRect, _starredRowRect;
    NSInteger _hoveredMediaIdx, _hoveredParticipantIdx;
    BOOL _hoveredStarred;
    NSTrackingArea *_trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _mediaMessages = @[]; _starredMessages = @[]; _participants = @[];
    _mediaThumbs = [NSMutableDictionary new]; _participantAvatars = [NSMutableDictionary new];
    _hoveredMediaIdx = -1; _hoveredParticipantIdx = -1;

    __weak typeof(self) weakSelf = self;
    _muteButton = [[WAButton alloc] initWithFrame:NSZeroRect title:@"Mute" icon:WAIconMute hasIcon:YES style:WAButtonStyleSecondary];
    _muteButton.onPress = ^{ WAInspectorBodyView *s = weakSelf; if (s && s.onToggleMute) s.onToggleMute(); };
    _favoriteButton = [[WAButton alloc] initWithFrame:NSZeroRect title:@"Favorite" icon:WAIconStar hasIcon:YES style:WAButtonStyleSecondary];
    _favoriteButton.onPress = ^{ WAInspectorBodyView *s = weakSelf; if (s && s.onToggleFavorite) s.onToggleFavorite(); };
    _pinButton = [[WAButton alloc] initWithFrame:NSZeroRect title:@"Pin" icon:WAIconPin hasIcon:YES style:WAButtonStyleSecondary];
    _pinButton.onPress = ^{ WAInspectorBodyView *s = weakSelf; if (s && s.onTogglePin) s.onTogglePin(); };
    [self addSubview:_muteButton]; [self addSubview:_favoriteButton]; [self addSubview:_pinButton];
    return self;
}

- (void)dealloc { [self releaseImages]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)releaseImages {
    if (_heroAvatar) { CGImageRelease(_heroAvatar); _heroAvatar = NULL; }
    [_mediaThumbs removeAllObjects];
    [_participantAvatars removeAllObjects];
}

- (void)reloadImages {
    [self releaseImages];
    MCImageCache *cache = [MCImageCache sharedCache];
    __weak typeof(self) weakSelf = self;

    if (_chat.avatarPath.length) {
        CGImageRef c = [cache cachedImageForPath:_chat.avatarPath maxPixelSize:kWAInspectorHeroDecodePx];
        if (c) { _heroAvatar = CGImageRetain(c); }
        else {
            NSString *jid = [_chat.jid copy];
            [cache loadImageAtPath:_chat.avatarPath maxPixelSize:kWAInspectorHeroDecodePx completion:^(CGImageRef _Nullable img) {
                WAInspectorBodyView *s = weakSelf;
                if (!s || !img || ![s->_chat.jid isEqualToString:jid]) return;
                if (s->_heroAvatar) CGImageRelease(s->_heroAvatar);
                s->_heroAvatar = CGImageRetain(img);
                [s setNeedsDisplay:YES];
            }];
        }
    }

    for (WAMessage *m in _mediaMessages) {
        NSString *p = m.media.localPath;
        if (!p.length || (m.kind != WAMessageKindImage && m.kind != WAMessageKindSticker)) continue;
        CGImageRef c = [cache cachedImageForPath:p maxPixelSize:kWAInspectorMediaDecodePx];
        if (c) { _mediaThumbs[m.msgID] = (__bridge id)c; }
        else {
            NSString *mid = [m.msgID copy];
            [cache loadImageAtPath:p maxPixelSize:kWAInspectorMediaDecodePx completion:^(CGImageRef _Nullable img) {
                WAInspectorBodyView *s = weakSelf;
                if (s && img) { s->_mediaThumbs[mid] = (__bridge id)img; [s setNeedsDisplay:YES]; }
            }];
        }
    }

    NSUInteger avPx = WAThemeMetrics()->avatarDecodePx;
    for (WAInspectorParticipantItem *it in _participants) {
        if (!it.avatarPath.length) continue;
        CGImageRef c = [cache cachedImageForPath:it.avatarPath maxPixelSize:avPx];
        if (c) { _participantAvatars[it.jid] = (__bridge id)c; }
        else {
            NSString *pjid = [it.jid copy];
            [cache loadImageAtPath:it.avatarPath maxPixelSize:avPx completion:^(CGImageRef _Nullable img) {
                WAInspectorBodyView *s = weakSelf;
                if (s && img) { s->_participantAvatars[pjid] = (__bridge id)img; [s setNeedsDisplay:YES]; }
            }];
        }
    }
}

- (void)relayoutForWidth:(CGFloat)width {
    if (width <= 0.0) return;
    BOOL hasChat = (_chat != nil);
    _muteButton.hidden = _favoriteButton.hidden = _pinButton.hidden = !hasChat;
    if (!hasChat) { [self setFrameSize:NSMakeSize(width, 200.0)]; [self setNeedsDisplay:YES]; return; }

    _muteButton.selected = _chat.muted; _muteButton.title = _chat.muted ? @"Muted" : @"Mute";
    _favoriteButton.selected = _chat.favorite; _favoriteButton.icon = _chat.favorite ? WAIconStarFilled : WAIconStar;
    _pinButton.selected = _chat.pinned; _pinButton.title = _chat.pinned ? @"Pinned" : @"Pin";

    CGFloat innerW = MAX(80.0, width - kWAInspectorPad * 2.0);
    CGFloat y = 20.0 + kWAInspectorAvatarSize + 12.0 + 40.0 + ((_chat.isGroup && _chat.topic.length) ? 38.0 : 0.0) + 14.0;

    CGFloat btnW = floor((innerW - 12.0) / 3.0);
    _muteButton.frame = CGRectMake(kWAInspectorPad, y, btnW, 32.0);
    _favoriteButton.frame = CGRectMake(kWAInspectorPad + btnW + 6.0, y, btnW, 32.0);
    _pinButton.frame = CGRectMake(kWAInspectorPad + (btnW + 6.0) * 2.0, y, MAX(0.0, innerW - (btnW + 6.0) * 2.0), 32.0);
    y += 50.0;

    _mediaSectionY = y;
    y += 22.0;
    if (_mediaMessages.count > 0) {
        _mediaCellSide = floor((innerW - 8.0) / 3.0);
        NSUInteger rows = (_mediaMessages.count + 2) / 3;
        CGFloat gridH = (CGFloat)rows * _mediaCellSide + (CGFloat)(rows - 1) * 4.0;
        _mediaGridRect = CGRectMake(kWAInspectorPad, y, innerW, gridH);
        y += gridH + 16.0;
    } else {
        _mediaCellSide = 0.0; _mediaGridRect = CGRectZero; y += 28.0;
    }

    _starredRowRect = CGRectMake(kWAInspectorPad, y, innerW, kWAInspectorStarredRowH);
    y += kWAInspectorStarredRowH + 16.0;

    _participantsHeaderY = y;
    if (_chat.isGroup && _participants.count > 0) {
        y += 24.0;
        _participantsStartY = y;
        y += (CGFloat)_participants.count * kWAInspectorParticipantRowH + 16.0;
    } else {
        _participantsStartY = y;
    }

    CGFloat totalH = MAX(y + 12.0, 260.0);
    if (fabs(self.frame.size.width - width) > 0.5 || fabs(self.frame.size.height - totalH) > 0.5) [self setFrameSize:NSMakeSize(width, totalH)];
    [self setNeedsDisplay:YES];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                 options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                                   owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (NSInteger)_mediaIndexAtPoint:(NSPoint)pt {
    if (_mediaMessages.count == 0 || !CGRectContainsPoint(_mediaGridRect, pt) || _mediaCellSide <= 0.0) return -1;
    CGFloat step = _mediaCellSide + 4.0, dx = pt.x - _mediaGridRect.origin.x, dy = pt.y - _mediaGridRect.origin.y;
    NSUInteger col = (NSUInteger)floor(dx / step), row = (NSUInteger)floor(dy / step);
    if (col >= 3 || (dx - (CGFloat)col * step) > _mediaCellSide || (dy - (CGFloat)row * step) > _mediaCellSide) return -1;
    NSUInteger idx = row * 3 + col;
    return (idx < _mediaMessages.count) ? (NSInteger)idx : -1;
}

- (NSInteger)_participantIndexAtPoint:(NSPoint)pt {
    if (!_chat.isGroup || _participants.count == 0 || pt.y < _participantsStartY || pt.x < 8.0 || pt.x > self.bounds.size.width - 8.0) return -1;
    NSUInteger idx = (NSUInteger)floor((pt.y - _participantsStartY) / kWAInspectorParticipantRowH);
    return (idx < _participants.count && !_participants[idx].isSelf) ? (NSInteger)idx : -1;
}

- (void)mouseMoved:(NSEvent *)ev {
    NSPoint pt = [self convertPoint:ev.locationInWindow fromView:nil];
    NSInteger mIdx = [self _mediaIndexAtPoint:pt], pIdx = [self _participantIndexAtPoint:pt];
    BOOL star = (_starredMessages.count > 0 && CGRectContainsPoint(_starredRowRect, pt));
    if (mIdx != _hoveredMediaIdx || star != _hoveredStarred || pIdx != _hoveredParticipantIdx) {
        _hoveredMediaIdx = mIdx; _hoveredStarred = star; _hoveredParticipantIdx = pIdx; [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent *)ev {
    if (_hoveredMediaIdx != -1 || _hoveredStarred || _hoveredParticipantIdx != -1) {
        _hoveredMediaIdx = -1; _hoveredStarred = NO; _hoveredParticipantIdx = -1; [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)ev {
    NSPoint pt = [self convertPoint:ev.locationInWindow fromView:nil];
    NSInteger mIdx = [self _mediaIndexAtPoint:pt];
    if (mIdx >= 0 && (NSUInteger)mIdx < _mediaMessages.count) { if (self.onClickMedia) self.onClickMedia(_mediaMessages[(NSUInteger)mIdx]); return; }
    if (_starredMessages.count > 0 && CGRectContainsPoint(_starredRowRect, pt)) { if (self.onClickStarred) self.onClickStarred(); return; }
    NSInteger pIdx = [self _participantIndexAtPoint:pt];
    if (pIdx >= 0 && (NSUInteger)pIdx < _participants.count && self.onClickParticipant) {
        self.onClickParticipant(_participants[(NSUInteger)pIdx].jid);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    CGFloat w = self.bounds.size.width, innerW = MAX(0.0, w - kWAInspectorPad * 2.0);

    if (!_chat) {
        CGColorRef muted = WAColorCreateCG(pal->textMuted);
        [eng drawSingleLineText:@"Select a conversation" inContext:ctx rect:CGRectMake(kWAInspectorPad, 80.0, innerW, typo->preview.lineHeight)
                          style:typo->preview color:muted alignment:NSTextAlignmentCenter];
        CGColorRelease(muted);
        return;
    }

    CGColorRef primary = WAColorCreateCG(pal->textPrimary), sec = WAColorCreateCG(pal->textSecondary);
    CGColorRef muted = WAColorCreateCG(pal->textMuted), accent = WAColorCreateCG(isDark ? pal->accent : pal->textOnline);
    CGColorRef sep = WAColorCreateCG(pal->separator);

    CGRect avRect = CGRectMake(floor((w - kWAInspectorAvatarSize) * 0.5), 20.0, kWAInspectorAvatarSize, kWAInspectorAvatarSize);
    WADrawAvatar(ctx, _heroAvatar, _chat.displayTitle, _chat.jid, _chat.isGroup, avRect);

    CGFloat y = CGRectGetMaxY(avRect) + 12.0;
    [eng drawSingleLineText:WASanitizeSingleLine(_chat.displayTitle) inContext:ctx rect:CGRectMake(kWAInspectorPad, y, innerW, 22.0)
                      style:typo->headerTitle color:primary alignment:NSTextAlignmentCenter];
    y += 22.0;

    NSString *sub = _chat.isGroup
        ? [NSString stringWithFormat:@"Group · %lu participants", (unsigned long)_participants.count]
        : (_chat.phoneNumber.length ? _chat.phoneNumber : (WAFormatPhoneFromJID(_chat.jid) ?: _chat.jid));
    [eng drawSingleLineText:sub inContext:ctx rect:CGRectMake(kWAInspectorPad, y, innerW, 18.0)
                      style:typo->preview color:sec alignment:NSTextAlignmentCenter];
    if (_chat.isGroup && _chat.topic.length > 0) {
        [eng drawWrappedText:_chat.topic inContext:ctx rect:CGRectMake(kWAInspectorPad, y + 22.0, innerW, 32.0)
                       style:typo->preview italic:NO alignment:NSTextAlignmentCenter color:sec];
    }

    CGContextSetFillColorWithColor(ctx, sep);
    CGContextFillRect(ctx, CGRectMake(kWAInspectorPad, _mediaSectionY - 9.0, innerW, 0.5));

    [eng drawSingleLineText:@"Shared Media" inContext:ctx rect:CGRectMake(kWAInspectorPad, _mediaSectionY, innerW - 36.0, 16.0)
                      style:typo->sectionHeader color:sec alignment:NSTextAlignmentLeft];
    [eng drawSingleLineText:[NSString stringWithFormat:@"%lu", (unsigned long)_mediaMessages.count] inContext:ctx
                       rect:CGRectMake(kWAInspectorPad, _mediaSectionY, innerW, 16.0) style:typo->timestamp color:muted alignment:NSTextAlignmentRight];

    if (_mediaMessages.count > 0 && _mediaCellSide > 0.0) {
        CGColorRef tileBg = WAColorCreateCG(pal->bgReplySurface);
        CGFloat step = _mediaCellSide + 4.0;
        for (NSUInteger i = 0; i < _mediaMessages.count; i++) {
            WAMessage *m = _mediaMessages[i];
            CGRect cell = CGRectMake(_mediaGridRect.origin.x + (CGFloat)(i % 3) * step,
                                     _mediaGridRect.origin.y + (CGFloat)(i / 3) * step, _mediaCellSide, _mediaCellSide);
            CGContextSaveGState(ctx);
            MCAddRoundedRectPath(ctx, cell, 7.0);
            CGContextClip(ctx);
            CGContextSetFillColorWithColor(ctx, tileBg);
            CGContextFillRect(ctx, cell);
            id stored = _mediaThumbs[m.msgID];
            if (stored) {
                WAInspectorDrawAspectFill(ctx, (__bridge CGImageRef)stored, cell);
            } else if (m.kind == WAMessageKindVideo) {
                CGColorRef vidBg = WAColorCreateCG(WAColorHex(0x161717, 0.90));
                CGContextSetFillColorWithColor(ctx, vidBg);
                CGContextFillRect(ctx, cell);
                CGColorRelease(vidBg);
                CGFloat badgeSide = MIN(30.0, floor(_mediaCellSide * 0.44));
                CGRect playCircle = CGRectMake(cell.origin.x + floor((_mediaCellSide - badgeSide) * 0.5),
                                               cell.origin.y + floor((_mediaCellSide - badgeSide) * 0.5),
                                               badgeSide, badgeSide);
                CGColorRef circleBg = WAColorCreateCG(WAColorHex(0x000000, 0.55));
                CGColorRef whiteCG = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.95));
                MCFillRoundedRect(ctx, playCircle, badgeSide * 0.5, circleBg);
                WADrawIcon(ctx, WAIconPlay, CGRectInset(playCircle, 7.0, 7.0), whiteCG);
                CGColorRelease(circleBg);
                CGColorRelease(whiteCG);
            } else {
                WAIconName ic = (m.kind == WAMessageKindDocument) ? WAIconDocument : WAIconPhoto;
                WADrawIcon(ctx, ic, CGRectMake(cell.origin.x + floor((_mediaCellSide - 20.0) * 0.5), cell.origin.y + floor((_mediaCellSide - 20.0) * 0.5), 20.0, 20.0), sec);
            }
            CGContextRestoreGState(ctx);
            if ((NSInteger)i == _hoveredMediaIdx) MCStrokeRoundedRect(ctx, CGRectInset(cell, 0.75, 0.75), 7.0, 1.5, accent);
        }
        CGColorRelease(tileBg);
    } else {
        [eng drawSingleLineText:@"No shared media" inContext:ctx rect:CGRectMake(kWAInspectorPad, _mediaSectionY + 22.0, innerW, 18.0)
                          style:typo->preview color:muted alignment:NSTextAlignmentLeft];
    }

    CGColorRef rowBg = WAColorCreateCG(_hoveredStarred ? pal->bgHoverAction : pal->bgReplySurface);
    MCFillRoundedRect(ctx, _starredRowRect, 10.0, rowBg);
    CGColorRelease(rowBg);
    WADrawIcon(ctx, WAIconStarFilled, CGRectMake(_starredRowRect.origin.x + 12.0, _starredRowRect.origin.y + 13.5, 15.0, 15.0), accent);
    [eng drawSingleLineText:@"Starred Messages" inContext:ctx
                       rect:CGRectMake(_starredRowRect.origin.x + 34.0, _starredRowRect.origin.y + 12.0, MAX(0.0, _starredRowRect.size.width - 78.0), 18.0)
                      style:typo->chatName color:primary alignment:NSTextAlignmentLeft];
    [eng drawSingleLineText:[NSString stringWithFormat:@"%lu", (unsigned long)_starredMessages.count] inContext:ctx
                       rect:CGRectMake(_starredRowRect.origin.x, _starredRowRect.origin.y + 13.0, _starredRowRect.size.width - 14.0, 16.0)
                      style:typo->timestamp color:sec alignment:NSTextAlignmentRight];

    if (_chat.isGroup && _participants.count > 0) {
        [eng drawSingleLineText:[NSString stringWithFormat:@"Participants (%lu)", (unsigned long)_participants.count] inContext:ctx
                           rect:CGRectMake(kWAInspectorPad, _participantsHeaderY, innerW, 18.0) style:typo->sectionHeader color:sec alignment:NSTextAlignmentLeft];

        CGColorRef hoverBg = WAColorCreateCG(pal->bgHoverAction), adminBg = WAColorCreateCG(pal->accentSubtle);
        for (NSUInteger i = 0; i < _participants.count; i++) {
            WAInspectorParticipantItem *it = _participants[i];
            CGRect rr = CGRectMake(8.0, _participantsStartY + (CGFloat)i * kWAInspectorParticipantRowH, MAX(0.0, w - 16.0), kWAInspectorParticipantRowH);
            if (!CGRectIntersectsRect(rr, dirtyRect)) continue;
            if ((NSInteger)i == _hoveredParticipantIdx) MCFillRoundedRect(ctx, CGRectInset(rr, 2.0, 2.0), 9.0, hoverBg);

            CGRect pAv = CGRectMake(rr.origin.x + 8.0, rr.origin.y + 8.0, 32.0, 32.0);
            WADrawAvatar(ctx, _participantAvatars[it.jid] ? (__bridge CGImageRef)_participantAvatars[it.jid] : NULL, it.displayName, it.jid, NO, pAv);

            CGFloat tx = CGRectGetMaxX(pAv) + 10.0, rx = CGRectGetMaxX(rr) - 10.0;
            if (it.isAdmin) {
                CGFloat tw = ceil([eng measureSingleLineWidth:@"Admin" style:typo->pill]) + 12.0;
                CGRect tr = CGRectMake(rx - tw, rr.origin.y + 15.0, tw, 18.0);
                MCFillRoundedRect(ctx, tr, 9.0, adminBg);
                [eng drawSingleLineText:@"Admin" inContext:ctx rect:CGRectMake(tr.origin.x, tr.origin.y + 2.0, tr.size.width, 14.0)
                                  style:typo->pill color:accent alignment:NSTextAlignmentCenter];
                rx -= (tw + 8.0);
            }
            [eng drawSingleLineText:it.displayName inContext:ctx
                               rect:CGRectMake(tx, it.subtitle.length ? rr.origin.y + 7.0 : rr.origin.y + 15.0, MAX(0.0, rx - tx), 18.0)
                              style:typo->chatName color:primary alignment:NSTextAlignmentLeft];
            if (it.subtitle.length > 0) {
                [eng drawSingleLineText:it.subtitle inContext:ctx rect:CGRectMake(tx, rr.origin.y + 25.0, MAX(0.0, rx - tx), 15.0)
                                  style:typo->timestamp color:sec alignment:NSTextAlignmentLeft];
            }
        }
        CGColorRelease(hoverBg); CGColorRelease(adminBg);
    }

    CGColorRelease(primary); CGColorRelease(sec); CGColorRelease(muted); CGColorRelease(accent); CGColorRelease(sep);
}

@end

#pragma mark - WAInspectorView

@implementation WAInspectorView {
    WAStore *_store;
    WAChat *_chat;
    NSView *_leftDivider;
    WAInspectorHeaderView *_headerView;
    NSScrollView *_scrollView;
    WAInspectorBodyView *_bodyView;
}

@synthesize chat = _chat;

- (instancetype)initWithFrame:(NSRect)frame store:(WAStore *)store navigator:(nullable id<WANavigator>)navigator {
    if (frame.size.width <= 0.0) frame.size.width = WAThemeMetrics()->inspectorWidth;
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES; self.clipsToBounds = YES;
    _store = store; _navigator = navigator;

    _leftDivider = [[NSView alloc] initWithFrame:NSZeroRect];
    _leftDivider.wantsLayer = YES;
    [self addSubview:_leftDivider];

    __weak typeof(self) weakSelf = self;
    _headerView = [[WAInspectorHeaderView alloc] initWithFrame:NSZeroRect];
    _headerView.onClose = ^{
        WAInspectorView *s = weakSelf;
        if (!s) return;
        if (s.onClose) s.onClose();
        else if ([s.navigator respondsToSelector:@selector(toggleInspector)]) [s.navigator toggleInspector];
    };
    [self addSubview:_headerView];

    _scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _scrollView.drawsBackground = NO; _scrollView.borderType = NSNoBorder;
    _scrollView.hasHorizontalScroller = NO; _scrollView.hasVerticalScroller = YES;
    _scrollView.autohidesScrollers = YES; _scrollView.scrollerStyle = NSScrollerStyleOverlay;
    _scrollView.automaticallyAdjustsContentInsets = NO;

    _bodyView = [[WAInspectorBodyView alloc] initWithFrame:NSMakeRect(0.0, 0.0, frame.size.width, 300.0)];
    _bodyView.onToggleMute = ^{ WAInspectorView *s = weakSelf; if (s && s->_chat.jid.length) [s.navigator toggleMuteChat:s->_chat.jid]; };
    _bodyView.onToggleFavorite = ^{
        WAInspectorView *s = weakSelf;
        if (s && s->_chat.jid.length && [s.navigator respondsToSelector:@selector(toggleFavoriteChat:)]) [s.navigator toggleFavoriteChat:s->_chat.jid];
    };
    _bodyView.onTogglePin = ^{ WAInspectorView *s = weakSelf; if (s && s->_chat.jid.length) [s.navigator togglePinChat:s->_chat.jid]; };
    _bodyView.onClickMedia = ^(WAMessage *msg) {
        WAInspectorView *s = weakSelf;
        if (!s || !msg) return;
        if (msg.media.localPath.length > 0) {
            if ([s.navigator respondsToSelector:@selector(openMediaLightboxForMessage:)]) [s.navigator openMediaLightboxForMessage:msg];
        } else {
            [s.navigator requestDownloadMediaForMessage:msg];
        }
    };
    _bodyView.onClickStarred = ^{
        WAInspectorView *s = weakSelf;
        WAMessage *first = s->_bodyView.starredMessages.firstObject;
        if (!s || !first) return;
        if ([s.navigator respondsToSelector:@selector(selectChatWithJID:jumpToMessageID:)]) [s.navigator selectChatWithJID:first.chatJID jumpToMessageID:first.msgID];
        else [s.navigator selectChatWithJID:first.chatJID];
    };
    _bodyView.onClickParticipant = ^(NSString *jid) { WAInspectorView *s = weakSelf; if (s && jid.length) [s.navigator selectChatWithJID:jid]; };
    _scrollView.documentView = _bodyView;
    [self addSubview:_scrollView];

    [self _syncColors];
    [self _layoutSubcomponents];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }

- (void)_syncColors {
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    if (self.layer) { CGColorRef bg = WAColorCreateCG(pal->bgSidebar); self.layer.backgroundColor = bg; CGColorRelease(bg); }
    if (_leftDivider.layer) { CGColorRef sep = WAColorCreateCG(pal->separator); _leftDivider.layer.backgroundColor = sep; CGColorRelease(sep); }
}

- (void)updateLayer { [self _syncColors]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self _syncColors]; }

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _syncColors];
    [_headerView setNeedsDisplay:YES]; [_bodyView setNeedsDisplay:YES];
}

- (void)_layoutSubcomponents {
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    _leftDivider.frame = CGRectMake(0.0, 0.0, 0.5, h);
    _headerView.frame = CGRectMake(0.5, 0.0, MAX(0.0, w - 0.5), kWAInspectorHeaderHeight);
    _scrollView.frame = CGRectMake(0.5, kWAInspectorHeaderHeight, MAX(0.0, w - 0.5), MAX(0.0, h - kWAInspectorHeaderHeight));
    [_bodyView relayoutForWidth:MAX(0.0, w - 0.5)];
}

- (void)layout { [super layout]; [self _layoutSubcomponents]; }
- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; [self _layoutSubcomponents]; }

- (void)updateWithChat:(nullable WAChat *)chat {
    _chat = chat;
    _headerView.titleText = chat.isGroup ? @"Group Info" : @"Contact Info";
    [_headerView setNeedsDisplay:YES];
    _bodyView.chat = chat;

    if (chat && _store) {
        _bodyView.mediaMessages = [_store loadMediaMessagesForChat:chat.jid limit:9] ?: @[];
        _bodyView.starredMessages = [_store loadStarredMessagesForChat:chat.jid limit:50] ?: @[];

        NSString *selfUser = WAInspectorJIDUser(_store.selfJID);
        NSMutableArray<WAInspectorParticipantItem *> *items = [NSMutableArray arrayWithCapacity:chat.participants.count];
        for (WAGroupParticipant *p in chat.participants) {
            WAInspectorParticipantItem *it = [WAInspectorParticipantItem new];
            it.jid = p.jid; it.isAdmin = p.isAdmin;
            BOOL isSelf = [p.jid isEqualToString:kWASelfPlaceholderJID] || (selfUser.length > 0 && [WAInspectorJIDUser(p.jid) isEqualToString:selfUser]);
            it.isSelf = isSelf;
            NSString *phone = p.phone.length ? p.phone : WAFormatPhoneFromJID(p.jid);
            if (isSelf) { it.displayName = @"You"; it.subtitle = phone; }
            else if (p.name.length) { it.displayName = p.name; it.subtitle = (phone.length && ![phone isEqualToString:p.name]) ? phone : nil; }
            else { it.displayName = phone.length ? phone : p.jid; }
            it.avatarPath = [_store avatarPathForJID:p.jid];
            [items addObject:it];
        }
        _bodyView.participants = items;
    } else {
        _bodyView.mediaMessages = @[]; _bodyView.starredMessages = @[]; _bodyView.participants = @[];
    }

    [_bodyView reloadImages];
    [_bodyView relayoutForWidth:MAX(0.0, self.bounds.size.width - 0.5)];
    [_scrollView.contentView scrollToPoint:NSZeroPoint];
    [_scrollView reflectScrolledClipView:_scrollView.contentView];
}

- (void)releaseResources {
    [_bodyView releaseImages];
    [_bodyView mcClearBackingStore]; [_headerView mcClearBackingStore];
}

@end
