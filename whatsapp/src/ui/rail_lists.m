// Focused sidebar list and 3-column media grid for non-Chats navigation rail tabs.
#import "ui/rail_lists.h"

#import <QuartzCore/QuartzCore.h>

#import "mc_image.h"
#import "mc_list.h"
#import "mc_view.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

// Mirrors WARailTab enum values without importing rail.h.
static const NSInteger kWARailModeCalls = 1;
static const NSInteger kWARailModeUpdates = 2;
static const NSInteger kWARailModeCommunities = 3;
static const NSInteger kWARailModeMedia = 4;
static const NSInteger kWARailModeStarred = 6;

static const CGFloat kWARailHeaderHeight = 56.0;
static const CGFloat kWARailRowHeight = 64.0;
static const NSUInteger kWAMediaGridCols = 3;
static const CGFloat kWAMediaGridPad = 10.0;
static const CGFloat kWAMediaGridGap = 4.0;
static const NSUInteger kWAMediaThumbDecodePx = 240;

static void WADrawAspectFillCGImage(CGContextRef ctx, CGImageRef img, CGRect cell) {
    CGFloat iw = MAX(1.0, (CGFloat)CGImageGetWidth(img));
    CGFloat ih = MAX(1.0, (CGFloat)CGImageGetHeight(img));
    CGFloat sc = MAX(cell.size.width / iw, cell.size.height / ih);
    CGRect dr = CGRectMake(cell.origin.x + (cell.size.width - iw * sc) * 0.5,
                           cell.origin.y + (cell.size.height - ih * sc) * 0.5, iw * sc, ih * sc);
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, 0.0, CGRectGetMinY(dr) + CGRectGetMaxY(dr));
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextDrawImage(ctx, dr, img);
    CGContextRestoreGState(ctx);
}

#pragma mark - WARailListEntry, Header & Empty Views

@interface WARailListEntry : NSObject
@property (nonatomic, copy) NSString *rowKey;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy) NSString *timestamp;
@property (nonatomic, copy, nullable) NSString *avatarPath;
@property (nonatomic, copy, nullable) NSString *jid;
@property (nonatomic, copy, nullable) NSString *statusID;
@property (nonatomic, strong, nullable) WAMessage *message;
@property (nonatomic) NSInteger mode;
@property (nonatomic) NSInteger unreadCount;
@property (nonatomic) BOOL isGroup, isVideo, statusRing, statusViewed, showStar;
@end

@implementation WARailListEntry
@end

@interface WARailListHeaderView : MCDrawnView
@property (nonatomic, copy) NSString *titleText;
@property (nonatomic, copy, nullable) NSString *countText;
@end

@implementation WARailListHeaderView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    CGRect b = self.bounds;

    CGFloat rightEdge = b.size.width - 14.0, countW = 0.0;
    if (_countText.length > 0) {
        countW = ceil([eng measureSingleLineWidth:_countText style:typo->timestamp]) + 4.0;
        CGColorRef sec = WAColorCreateCG(pal->textSecondary);
        [eng drawSingleLineText:_countText inContext:ctx rect:CGRectMake(rightEdge - countW, 19.0, countW, 18.0)
                          style:typo->timestamp color:sec alignment:NSTextAlignmentRight];
        CGColorRelease(sec);
    }
    CGColorRef primary = WAColorCreateCG(pal->textPrimary);
    [eng drawSingleLineText:_titleText ?: @"" inContext:ctx
                       rect:CGRectMake(16.0, 16.0, MAX(0.0, rightEdge - countW - (countW > 0.0 ? 8.0 : 0.0) - 16.0), 24.0)
                      style:typo->title color:primary alignment:NSTextAlignmentLeft];
    CGColorRelease(primary);

    CGColorRef sep = WAColorCreateCG(pal->separator);
    CGContextSetFillColorWithColor(ctx, sep);
    CGContextFillRect(ctx, CGRectMake(0.0, b.size.height - 0.5, b.size.width, 0.5));
    CGColorRelease(sep);
}
@end

@interface WARailEmptyView : MCDrawnView
@property (nonatomic, copy) NSString *messageText;
@property (nonatomic) WAIconName icon;
@end

@implementation WARailEmptyView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    CGRect b = self.bounds;
    CGFloat midY = floor(b.size.height * 0.42);

    CGColorRef muted = WAColorCreateCG(pal->textMuted);
    WADrawIcon(ctx, _icon, CGRectMake(floor((b.size.width - 32.0) * 0.5), midY - 36.0, 32.0, 32.0), muted);
    [[WATextMeasureEngine sharedEngine] drawSingleLineText:_messageText ?: @"" inContext:ctx
                                                      rect:CGRectMake(18.0, midY + 4.0, MAX(0.0, b.size.width - 36.0), typo->preview.lineHeight)
                                                     style:typo->preview color:muted alignment:NSTextAlignmentCenter];
    CGColorRelease(muted);
}
@end

#pragma mark - WARailListRowView

@interface WARailListRowView : MCVirtualListRowView
- (void)configureWithEntry:(WARailListEntry *)entry;
@end

@implementation WARailListRowView {
    WARailListEntry *_entry;
    NSString *_avatarPath;
    CGImageRef _avatarImage;
    BOOL _avatarRequested;
}

- (BOOL)isOpaque { return NO; }
- (void)dealloc { if (_avatarImage) { CGImageRelease(_avatarImage); _avatarImage = NULL; } }

- (void)releaseImages {
    [super releaseImages];
    if (_avatarImage) { CGImageRelease(_avatarImage); _avatarImage = NULL; }
    _avatarRequested = NO;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    _entry = nil; _avatarPath = nil; _avatarRequested = NO;
    if (_avatarImage) { CGImageRelease(_avatarImage); _avatarImage = NULL; }
}

- (void)_loadAvatarAtPath:(nullable NSString *)path {
    BOOL same = ((!_avatarPath.length && !path.length) || (_avatarPath && path && [_avatarPath isEqualToString:path]));
    if (same && (_avatarImage != NULL || !path.length)) return;
    if (_avatarImage) { CGImageRelease(_avatarImage); _avatarImage = NULL; }
    _avatarPath = [path copy];
    _avatarRequested = NO;
    if (!path.length) return;

    NSUInteger decodePx = WAThemeMetrics()->avatarDecodePx;
    MCImageCache *cache = [MCImageCache sharedCache];
    CGImageRef cached = [cache cachedImageForPath:path maxPixelSize:decodePx];
    if (cached) { _avatarImage = CGImageRetain(cached); _avatarRequested = YES; return; }

    _avatarRequested = YES;
    NSString *expected = [path copy];
    __weak typeof(self) weakSelf = self;
    [cache loadImageAtPath:expected maxPixelSize:decodePx completion:^(CGImageRef _Nullable image) {
        WARailListRowView *s = weakSelf;
        if (!s || !image || ![s->_avatarPath isEqualToString:expected]) return;
        if (s->_avatarImage) CGImageRelease(s->_avatarImage);
        s->_avatarImage = CGImageRetain(image);
        [s setNeedsDisplay:YES];
    }];
}

- (void)configureWithEntry:(WARailListEntry *)entry {
    _entry = entry;
    [self _loadAvatarAtPath:entry.avatarPath];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    if (!_entry) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    if (_avatarPath.length && !_avatarImage && !_avatarRequested) [self _loadAvatarAtPath:_avatarPath];

    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    CGRect b = self.bounds;

    if (self.selected || self.hovered) {
        CGColorRef bg = WAColorCreateCG(self.selected ? pal->bgSidebarSelected : pal->bgHoverAction);
        MCFillRoundedRect(ctx, CGRectInset(b, 8.0, 2.0), 10.0, bg);
        CGColorRelease(bg);
    }

    CGRect avRect = CGRectMake(14.0, floor((b.size.height - 40.0) * 0.5), 40.0, 40.0);
    if (_entry.statusRing) {
        CGColorRef ring = WAColorCreateCG(_entry.statusViewed ? pal->textMuted : pal->accent);
        CGContextSetStrokeColorWithColor(ctx, ring);
        CGContextSetLineWidth(ctx, 2.0);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(avRect, -2.5, -2.5));
        CGColorRelease(ring);
        WADrawAvatar(ctx, _avatarImage, _entry.title, _entry.jid, _entry.isGroup, CGRectInset(avRect, 1.5, 1.5));
    } else {
        WADrawAvatar(ctx, _avatarImage, _entry.title, _entry.jid, _entry.isGroup, avRect);
    }

    CGFloat textX = CGRectGetMaxX(avRect) + 10.0, rightEdge = b.size.width - 14.0;
    CGColorRef primary = WAColorCreateCG(pal->textPrimary), sec = WAColorCreateCG(pal->textSecondary);

    CGFloat tsW = _entry.timestamp.length ? ceil([eng measureSingleLineWidth:_entry.timestamp style:typo->timestamp]) + 2.0 : 0.0;
    if (tsW > 0.0) {
        [eng drawSingleLineText:_entry.timestamp inContext:ctx rect:CGRectMake(rightEdge - tsW, 13.0, tsW, 16.0)
                          style:typo->timestamp color:sec alignment:NSTextAlignmentRight];
    }

    CGFloat titleRight = rightEdge - (tsW > 0.0 ? tsW + 8.0 : 0.0);
    if (_entry.showStar) {
        CGColorRef acc = WAColorCreateCG(isDark ? pal->accent : pal->textOnline);
        WADrawIcon(ctx, WAIconStarFilled, CGRectMake(titleRight - 13.0, 14.0, 13.0, 13.0), acc);
        CGColorRelease(acc);
        titleRight -= 17.0;
    }
    [eng drawSingleLineText:_entry.title inContext:ctx rect:CGRectMake(textX, 12.0, MAX(0.0, titleRight - textX), 19.0)
                      style:typo->chatName color:primary alignment:NSTextAlignmentLeft];

    CGFloat subX = textX, subRight = rightEdge;
    if (_entry.mode == kWARailModeCalls) {
        WADrawIcon(ctx, _entry.isVideo ? WAIconVideo : WAIconPhone, CGRectMake(subX, 36.0, 13.0, 13.0), sec);
        subX += 18.0;
    }
    if (_entry.unreadCount > 0) {
        NSString *badge = _entry.unreadCount > 99 ? @"99+" : [NSString stringWithFormat:@"%ld", (long)_entry.unreadCount];
        CGFloat bw = MAX(18.0, ceil([eng measureSingleLineWidth:badge style:typo->pill]) + 10.0);
        CGRect br = CGRectMake(subRight - bw, 34.0, bw, 18.0);
        CGColorRef bg = WAColorCreateCG(pal->unreadBadge), onAcc = WAColorCreateCG(pal->textOnAccent);
        MCFillRoundedRect(ctx, br, 9.0, bg);
        [eng drawSingleLineText:badge inContext:ctx rect:CGRectMake(br.origin.x, br.origin.y + 2.0, br.size.width, 14.0)
                          style:typo->pill color:onAcc alignment:NSTextAlignmentCenter];
        CGColorRelease(bg); CGColorRelease(onAcc);
        subRight -= (bw + 8.0);
    }
    if (_entry.subtitle.length > 0 && subRight > subX) {
        [eng drawSingleLineText:_entry.subtitle inContext:ctx rect:CGRectMake(subX, 34.0, subRight - subX, 17.0)
                          style:typo->preview color:sec alignment:NSTextAlignmentLeft];
    }
    CGColorRelease(primary); CGColorRelease(sec);
}

@end

#pragma mark - WAMediaThumbGridView

@interface WAMediaThumbGridView : MCDrawnView
@property (nonatomic, copy) NSArray<WAMessage *> *messages;
@property (nonatomic, copy, nullable) void (^onClickMessage)(WAMessage *message);
- (void)releaseThumbnails;
- (void)resizeToFitWidth:(CGFloat)w;
@end

@implementation WAMediaThumbGridView {
    NSMutableDictionary<NSString *, id> *_thumbImages;
    NSMutableSet<NSString *> *_requestedKeys;
    NSInteger _hoveredIndex;
    NSTrackingArea *_trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _messages = @[]; _thumbImages = [NSMutableDictionary new]; _requestedKeys = [NSMutableSet new]; _hoveredIndex = -1;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)dealloc { [self releaseThumbnails]; }
- (void)viewDidHide { [super viewDidHide]; [self releaseThumbnails]; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }
- (void)releaseThumbnails { [_thumbImages removeAllObjects]; [_requestedKeys removeAllObjects]; }

- (CGFloat)_cellSideForWidth:(CGFloat)w {
    return floor(MAX(60.0, w - kWAMediaGridPad * 2.0 - kWAMediaGridGap * (CGFloat)(kWAMediaGridCols - 1)) / (CGFloat)kWAMediaGridCols);
}

- (void)resizeToFitWidth:(CGFloat)w {
    if (w <= 0.0) return;
    CGFloat side = [self _cellSideForWidth:w];
    NSUInteger rows = (_messages.count + kWAMediaGridCols - 1) / kWAMediaGridCols;
    CGFloat h = rows > 0 ? (kWAMediaGridPad * 2.0 + (CGFloat)rows * side + (CGFloat)(rows - 1) * kWAMediaGridGap) : 100.0;
    if (fabs(self.frame.size.width - w) > 0.5 || fabs(self.frame.size.height - h) > 0.5) [self setFrameSize:NSMakeSize(w, h)];
}

- (void)setMessages:(NSArray<WAMessage *> *)messages {
    _messages = [messages ?: @[] copy]; _hoveredIndex = -1;
    [self releaseThumbnails];
    [self resizeToFitWidth:self.frame.size.width];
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

- (NSInteger)_indexAtPoint:(NSPoint)pt {
    CGFloat side = [self _cellSideForWidth:self.bounds.size.width], step = side + kWAMediaGridGap;
    CGFloat x = pt.x - kWAMediaGridPad, y = pt.y - kWAMediaGridPad;
    if (x < 0.0 || y < 0.0) return -1;
    NSUInteger col = (NSUInteger)floor(x / step), row = (NSUInteger)floor(y / step);
    if (col >= kWAMediaGridCols || (x - (CGFloat)col * step) > side || (y - (CGFloat)row * step) > side) return -1;
    NSUInteger idx = row * kWAMediaGridCols + col;
    return (idx < _messages.count) ? (NSInteger)idx : -1;
}

- (void)mouseMoved:(NSEvent *)ev {
    NSInteger idx = [self _indexAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (idx != _hoveredIndex) { _hoveredIndex = idx; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)ev { if (_hoveredIndex != -1) { _hoveredIndex = -1; [self setNeedsDisplay:YES]; } }
- (void)mouseDown:(NSEvent *)ev {
    NSInteger idx = [self _indexAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (idx >= 0 && (NSUInteger)idx < _messages.count && _onClickMessage) _onClickMessage(_messages[(NSUInteger)idx]);
}

- (nullable CGImageRef)_thumbForMessage:(WAMessage *)msg CF_RETURNS_NOT_RETAINED {
    NSString *path = msg.media.localPath;
    if (!path.length || (msg.kind != WAMessageKindImage && msg.kind != WAMessageKindSticker)) return NULL;
    id stored = _thumbImages[msg.msgID];
    if (stored) return (__bridge CGImageRef)stored;

    MCImageCache *cache = [MCImageCache sharedCache];
    CGImageRef cached = [cache cachedImageForPath:path maxPixelSize:kWAMediaThumbDecodePx];
    if (cached) { _thumbImages[msg.msgID] = (__bridge id)cached; return cached; }

    if (![_requestedKeys containsObject:msg.msgID]) {
        [_requestedKeys addObject:msg.msgID];
        NSString *key = [msg.msgID copy];
        __weak typeof(self) weakSelf = self;
        [cache loadImageAtPath:path maxPixelSize:kWAMediaThumbDecodePx completion:^(CGImageRef _Nullable img) {
            WAMediaThumbGridView *s = weakSelf;
            if (s && img) { s->_thumbImages[key] = (__bridge id)img; [s setNeedsDisplay:YES]; }
        }];
    }
    return NULL;
}

- (void)drawRect:(NSRect)dirtyRect {
    if (_messages.count == 0) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    CGFloat side = [self _cellSideForWidth:self.bounds.size.width], step = side + kWAMediaGridGap;
    NSUInteger totalRows = (_messages.count + kWAMediaGridCols - 1) / kWAMediaGridCols;
    NSUInteger firstRow = (NSUInteger)floor(MAX(0.0, dirtyRect.origin.y - kWAMediaGridPad) / step);
    NSUInteger lastRow = MIN(totalRows, (NSUInteger)ceil(MAX(0.0, CGRectGetMaxY(dirtyRect) - kWAMediaGridPad) / step) + 1);

    CGColorRef tileBg = WAColorCreateCG(pal->bgReplySurface), iconCol = WAColorCreateCG(pal->textSecondary);
    CGColorRef whiteCol = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.95)), scrimCol = WAColorCreateCG(WAColorHex(0x000000, 0.45));
    CGColorRef hoverBorder = WAColorCreateCG(pal->accent);

    for (NSUInteger row = firstRow; row < lastRow; row++) {
        for (NSUInteger col = 0; col < kWAMediaGridCols; col++) {
            NSUInteger idx = row * kWAMediaGridCols + col;
            if (idx >= _messages.count) break;
            WAMessage *msg = _messages[idx];
            CGRect cell = CGRectMake(kWAMediaGridPad + (CGFloat)col * step, kWAMediaGridPad + (CGFloat)row * step, side, side);

            CGContextSaveGState(ctx);
            MCAddRoundedRectPath(ctx, cell, 8.0);
            CGContextClip(ctx);
            CGContextSetFillColorWithColor(ctx, tileBg);
            CGContextFillRect(ctx, cell);

            CGImageRef img = [self _thumbForMessage:msg];
            if (img) {
                WADrawAspectFillCGImage(ctx, img, cell);
            } else {
                WAIconName ic = (msg.kind == WAMessageKindVideo) ? WAIconVideo : ((msg.kind == WAMessageKindDocument) ? WAIconDocument : WAIconPhoto);
                WADrawIcon(ctx, ic, CGRectMake(cell.origin.x + floor((side - 24.0) * 0.5), cell.origin.y + floor((side - 24.0) * 0.5) - 4.0, 24.0, 24.0), iconCol);
                if (!msg.media.localPath.length) {
                    WADrawIcon(ctx, WAIconDownload, CGRectMake(CGRectGetMaxX(cell) - 20.0, CGRectGetMaxY(cell) - 20.0, 14.0, 14.0), iconCol);
                }
            }
            if (msg.kind == WAMessageKindVideo) {
                CGRect badge = CGRectMake(cell.origin.x + 5.0, CGRectGetMaxY(cell) - 20.0, 44.0, 16.0);
                MCFillRoundedRect(ctx, badge, 4.0, scrimCol);
                int sec = MAX(0, msg.media.durationSec);
                [[WATextMeasureEngine sharedEngine] drawSingleLineText:[NSString stringWithFormat:@"%d:%02d", sec / 60, sec % 60]
                                                             inContext:ctx rect:CGRectMake(badge.origin.x, badge.origin.y + 1.5, badge.size.width, 13.0)
                                                                 style:typo->pill color:whiteCol alignment:NSTextAlignmentCenter];
            } else if (msg.kind == WAMessageKindDocument && msg.media.fileName.length > 0) {
                [[WATextMeasureEngine sharedEngine] drawSingleLineText:msg.media.fileName inContext:ctx
                                                                  rect:CGRectMake(cell.origin.x + 4.0, CGRectGetMaxY(cell) - 18.0, cell.size.width - 8.0, 14.0)
                                                                 style:typo->pill color:iconCol alignment:NSTextAlignmentCenter];
            }
            CGContextRestoreGState(ctx);
            if ((NSInteger)idx == _hoveredIndex) MCStrokeRoundedRect(ctx, CGRectInset(cell, 0.75, 0.75), 8.0, 1.5, hoverBorder);
        }
    }
    CGColorRelease(tileBg); CGColorRelease(iconCol); CGColorRelease(whiteCol); CGColorRelease(scrimCol); CGColorRelease(hoverBorder);
}

@end

#pragma mark - WARailListView

@interface WARailListView () <MCVirtualListDataSource>
@end

@implementation WARailListView {
    WAStore *_store;
    NSInteger _activeMode;
    WARailListHeaderView *_headerView;
    WARailEmptyView *_emptyView;
    MCVirtualListView *_listView;
    NSScrollView *_mediaScrollView;
    WAMediaThumbGridView *_mediaGridView;
    NSView *_rightSeparatorView;
    NSMutableArray<WARailListEntry *> *_entries;
    NSArray<WAMessage *> *_mediaMessages;
}

@synthesize activeMode = _activeMode;

- (instancetype)initWithFrame:(NSRect)frame store:(WAStore *)store navigator:(nullable id<WANavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    self.clipsToBounds = YES;
    _store = store; _navigator = navigator; _activeMode = kWARailModeCalls;
    _entries = [NSMutableArray new]; _mediaMessages = @[];

    _headerView = [[WARailListHeaderView alloc] initWithFrame:NSZeroRect];
    [self addSubview:_headerView];

    _listView = [[MCVirtualListView alloc] initWithFrame:NSZeroRect];
    _listView.dataSource = self;
    _listView.fixedRowHeight = kWARailRowHeight;
    _listView.overscan = 140.0;
    _listView.maxPoolSize = 8;
    _listView.notifySelectionOnReclick = YES;
    _listView.topInset = 4.0;
    _listView.bottomInset = 8.0;
    [self addSubview:_listView];

    _mediaScrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _mediaScrollView.drawsBackground = NO;
    _mediaScrollView.borderType = NSNoBorder;
    _mediaScrollView.hasHorizontalScroller = NO;
    _mediaScrollView.hasVerticalScroller = YES;
    _mediaScrollView.autohidesScrollers = YES;
    _mediaScrollView.scrollerStyle = NSScrollerStyleOverlay;
    _mediaScrollView.automaticallyAdjustsContentInsets = NO;
    _mediaScrollView.hidden = YES;

    __weak typeof(self) weakSelf = self;
    _mediaGridView = [[WAMediaThumbGridView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 260.0, 200.0)];
    _mediaGridView.onClickMessage = ^(WAMessage *msg) { [weakSelf _handleMediaClick:msg]; };
    _mediaScrollView.documentView = _mediaGridView;
    [self addSubview:_mediaScrollView];

    _emptyView = [[WARailEmptyView alloc] initWithFrame:NSZeroRect];
    _emptyView.hidden = YES;
    [self addSubview:_emptyView];

    _rightSeparatorView = [[NSView alloc] initWithFrame:NSZeroRect];
    _rightSeparatorView.wantsLayer = YES;
    [self addSubview:_rightSeparatorView];

    [_store addObserver:self];
    [self _syncBackground];
    [self _layoutSubcomponents];
    return self;
}

- (void)dealloc { [_store removeObserver:self]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (NSUInteger)itemCount { return (_activeMode == kWARailModeMedia) ? _mediaMessages.count : _entries.count; }

- (void)_syncBackground {
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    if (self.layer) {
        CGColorRef bg = WAColorCreateCG(pal->bgSidebar);
        self.layer.backgroundColor = bg;
        CGColorRelease(bg);
    }
    if (_rightSeparatorView.layer) {
        CGColorRef sep = WAColorCreateCG(pal->separator);
        _rightSeparatorView.layer.backgroundColor = sep;
        CGColorRelease(sep);
    }
}

- (void)updateLayer { [self _syncBackground]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self _syncBackground]; }

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _syncBackground];
    [_headerView setNeedsDisplay:YES]; [_emptyView setNeedsDisplay:YES]; [_mediaGridView setNeedsDisplay:YES];
    [_listView reloadData];
}

- (void)_layoutSubcomponents {
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    _headerView.frame = CGRectMake(0.0, 0.0, w, kWARailHeaderHeight);
    CGRect body = CGRectMake(0.0, kWARailHeaderHeight, w, MAX(0.0, h - kWARailHeaderHeight));
    _listView.frame = _mediaScrollView.frame = _emptyView.frame = body;
    _rightSeparatorView.frame = CGRectMake(MAX(0.0, w - 0.5), 0.0, 0.5, h);
    [_mediaGridView resizeToFitWidth:w];
}

- (void)layout { [super layout]; [self _layoutSubcomponents]; }
- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; [self _layoutSubcomponents]; }
- (void)showMode:(NSInteger)railTab { _activeMode = railTab; [self reloadData]; }

- (void)reloadData {
    [_entries removeAllObjects];
    _mediaMessages = @[];

    if (_activeMode == kWARailModeCalls) {
        _headerView.titleText = @"Calls"; _emptyView.messageText = @"No recent calls"; _emptyView.icon = WAIconPhone;
        for (WACallRecord *rec in _store.callRecords) {
            WARailListEntry *e = [WARailListEntry new];
            e.mode = kWARailModeCalls; e.rowKey = [NSString stringWithFormat:@"call:%@", rec.callID];
            e.jid = rec.callerJID; e.isGroup = rec.isGroup; e.isVideo = rec.isVideo;
            e.title = rec.callerName.length ? rec.callerName : (WAFormatPhoneFromJID(rec.callerJID) ?: rec.callerJID);
            e.subtitle = rec.isVideo ? (rec.isGroup ? @"Group video call" : @"Video call") : (rec.isGroup ? @"Group voice call" : @"Voice call");
            e.timestamp = WAFormatChatTimestampMs(rec.timestampMs);
            e.avatarPath = [_store avatarPathForJID:rec.callerJID];
            [_entries addObject:e];
        }
    } else if (_activeMode == kWARailModeUpdates) {
        _headerView.titleText = @"Updates"; _emptyView.messageText = @"No status updates"; _emptyView.icon = WAIconStatus;
        for (WAStatusUpdate *st in _store.statusUpdates) {
            WARailListEntry *e = [WARailListEntry new];
            e.mode = kWARailModeUpdates; e.rowKey = [NSString stringWithFormat:@"status:%@", st.statusID];
            e.statusID = st.statusID; e.jid = st.senderJID; e.statusRing = YES; e.statusViewed = st.viewed;
            e.title = st.senderName.length ? st.senderName : (WAFormatPhoneFromJID(st.senderJID) ?: st.senderJID);
            e.subtitle = st.text.length ? WASanitizeSingleLine(st.text) : @"Status update";
            e.timestamp = WAFormatChatTimestampMs(st.timestampMs);
            e.avatarPath = [_store avatarPathForJID:st.senderJID];
            [_entries addObject:e];
        }
    } else if (_activeMode == kWARailModeCommunities) {
        _headerView.titleText = @"Communities"; _emptyView.messageText = @"No communities yet"; _emptyView.icon = WAIconCommunities;
        for (WAChat *c in [_store loadCommunityGroups]) {
            WARailListEntry *e = [WARailListEntry new];
            e.mode = kWARailModeCommunities; e.rowKey = [NSString stringWithFormat:@"comm:%@", c.jid];
            e.jid = c.jid; e.isGroup = YES; e.unreadCount = c.unreadCount; e.avatarPath = c.avatarPath;
            e.title = WASanitizeSingleLine(c.displayTitle);
            e.subtitle = c.isCommunity ? @"Community" : (c.topic.length ? WASanitizeSingleLine(c.topic) : (c.lastMessagePreview.length ? WASanitizeSingleLine(c.lastMessagePreview) : @"Community group"));
            e.timestamp = WAFormatChatTimestampMs(c.lastMessageTimestampMs);
            [_entries addObject:e];
        }
    } else if (_activeMode == kWARailModeMedia) {
        _headerView.titleText = @"Media"; _emptyView.messageText = @"No shared media"; _emptyView.icon = WAIconPhoto;
        _mediaMessages = [_store loadMediaMessagesForChat:nil limit:120] ?: @[];
    } else if (_activeMode == kWARailModeStarred) {
        _headerView.titleText = @"Starred Messages"; _emptyView.messageText = @"No starred messages"; _emptyView.icon = WAIconStar;
        NSMutableDictionary<NSString *, WAChat *> *cache = [NSMutableDictionary dictionary];
        for (WAMessage *m in [_store loadStarredMessagesLimit:100]) {
            WAChat *chat = cache[m.chatJID] ?: (m.chatJID.length ? [_store chatWithJID:m.chatJID] : nil);
            if (chat && m.chatJID.length) cache[m.chatJID] = chat;
            WARailListEntry *e = [WARailListEntry new];
            e.mode = kWARailModeStarred; e.rowKey = [NSString stringWithFormat:@"star:%@:%@", m.chatJID, m.msgID];
            e.jid = m.chatJID; e.message = m; e.showStar = YES;
            e.title = chat ? WASanitizeSingleLine(chat.displayTitle) : (WAFormatPhoneFromJID(m.chatJID) ?: m.chatJID);
            e.subtitle = m.displayPreviewText; e.timestamp = WAFormatChatTimestampMs(m.timestampMs);
            e.avatarPath = chat.avatarPath ?: [_store avatarPathForJID:m.chatJID];
            e.isGroup = chat ? chat.isGroup : WAIsGroupJID(m.chatJID);
            [_entries addObject:e];
        }
    }

    BOOL isMedia = (_activeMode == kWARailModeMedia);
    NSUInteger count = isMedia ? _mediaMessages.count : _entries.count;
    _headerView.countText = count > 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)count] : nil;
    [_headerView setNeedsDisplay:YES];

    _listView.hidden = isMedia || (count == 0);
    _mediaScrollView.hidden = !isMedia || (count == 0);
    _emptyView.hidden = (count > 0);
    if (count == 0) [_emptyView setNeedsDisplay:YES];

    if (isMedia) { [_listView releaseRowResources]; _mediaGridView.messages = _mediaMessages; }
    else { [_mediaGridView releaseThumbnails]; [_listView reloadData]; }
}

- (void)releaseResources {
    [_listView releaseRowResources]; [_mediaGridView releaseThumbnails];
    [_headerView mcClearBackingStore]; [_emptyView mcClearBackingStore]; [_mediaGridView mcClearBackingStore];
}

- (void)_handleMediaClick:(WAMessage *)msg {
    if (!msg) return;
    if (msg.media.localPath.length > 0) {
        if ([self.navigator respondsToSelector:@selector(openMediaLightboxForMessage:)]) [self.navigator openMediaLightboxForMessage:msg];
    } else {
        [self.navigator requestDownloadMediaForMessage:msg];
    }
}

- (void)storeChanged:(WAChange *)change {
    if (!self.hidden && change && !change.isEmpty && (change.extrasChanged || change.messagesChanged || change.chatsChanged)) {
        [self reloadData];
    }
}

- (NSUInteger)numberOfRowsInListView:(MCVirtualListView *)listView { return _entries.count; }
- (NSString *)listView:(MCVirtualListView *)listView keyForRowAtIndex:(NSUInteger)index { return (index < _entries.count) ? _entries[index].rowKey : @""; }
- (MCVirtualListRowView *)listView:(MCVirtualListView *)listView viewForRowAtIndex:(NSUInteger)index reusedView:(nullable MCVirtualListRowView *)reusedView {
    WARailListRowView *row = [reusedView isKindOfClass:[WARailListRowView class]] ? (WARailListRowView *)reusedView : [[WARailListRowView alloc] initWithFrame:NSZeroRect];
    if (index < _entries.count) [row configureWithEntry:_entries[index]];
    return row;
}

- (void)listView:(MCVirtualListView *)listView didSelectIndex:(NSUInteger)index {
    if (index >= _entries.count) return;
    WARailListEntry *e = _entries[index];
    if (e.mode == kWARailModeUpdates && e.statusID.length) {
        [_store markStatusViewed:e.statusID];
        [self reloadData];
        if (e.jid.length) [self.navigator selectChatWithJID:e.jid];
        return;
    }
    if (e.mode == kWARailModeStarred && e.message) {
        if ([self.navigator respondsToSelector:@selector(selectChatWithJID:jumpToMessageID:)]) [self.navigator selectChatWithJID:e.message.chatJID jumpToMessageID:e.message.msgID];
        else [self.navigator selectChatWithJID:e.message.chatJID];
        return;
    }
    if (e.jid.length) [self.navigator selectChatWithJID:e.jid];
}

@end
