// Virtualized responsive borderless Spotifly card grid & horizontal card shelf with zero wantsLayer bloat.
#import "ui/kit/grid.h"
#import "render/icons.h"
#import "render/images.h"
#import "theme/theme.h"

#import <math.h>
#import <stdlib.h>

static BOOL SPEqualCardStrings(NSString *a, NSString *b) {
    return a == b || [a isEqualToString:b];
}

@implementation SPCardItem

- (instancetype)initWithKey:(NSString *)key
                      title:(NSString *)title
                   subtitle:(NSString *)subtitle
                 artworkURL:(NSString *)artworkURL
                   circular:(BOOL)circular
                 contextURI:(NSString *)contextURI
          representedObject:(id)representedObject {
    if (!(self = [super init])) return nil;
    _key = [key copy];
    _title = [title copy] ?: @"";
    _subtitle = [subtitle copy];
    _artworkURL = [artworkURL copy];
    _circular = circular;
    _contextURI = [contextURI copy];
    _representedObject = representedObject;
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:SPCardItem.class]) return NO;
    SPCardItem *o = (SPCardItem *)object;
    return _circular == o->_circular &&
           _isLikedSongsTile == o->_isLikedSongsTile &&
           SPEqualCardStrings(_key, o->_key) &&
           SPEqualCardStrings(_title, o->_title) &&
           SPEqualCardStrings(_subtitle, o->_subtitle) &&
           SPEqualCardStrings(_artworkURL, o->_artworkURL) &&
           SPEqualCardStrings(_contextURI, o->_contextURI) &&
           SPEqualCardStrings(_placeholderSymbol, o->_placeholderSymbol);
}

- (NSUInteger)hash {
    return _key.hash ^ _title.hash ^ (_circular ? 1u : 0u);
}

@end

@implementation SPCardCellView

- (BOOL)isFlipped { return YES; }

- (void)setItem:(SPCardItem *)item {
    if (_item == item || [_item isEqual:item]) return;
    if (_item && !SPEqualCardStrings(_item.artworkURL, item.artworkURL)) {
        [self.imageHolder removeAllImages];
    }
    _item = item;
    self.needsDisplay = YES;
}

- (void)setHovered:(BOOL)hovered {
    if (_hovered == hovered) return;
    _hovered = hovered;
    self.needsDisplay = YES;
}

- (void)setPlayHovered:(BOOL)playHovered {
    if (_playHovered == playHovered) return;
    _playHovered = playHovered;
    self.needsDisplay = YES;
}

- (void)prepareForReuse {
    _hovered = NO;
    _playHovered = NO;
    _item = nil;
}

- (NSRect)artworkRect {
    CGFloat art = MAX(20.0, self.bounds.size.width);
    return NSMakeRect(0.0, 0.0, art, art);
}

- (NSRect)playButtonRect {
    NSRect art = [self artworkRect];
    CGFloat btn = 34.0;
    if (_item.circular) {
        return NSMakeRect(floor(CGRectGetMidX(art) - btn * 0.5), NSMaxY(art) - btn - 8.0, btn, btn);
    }
    return NSMakeRect(NSMaxX(art) - btn - 8.0, NSMaxY(art) - btn - 8.0, btn, btn);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!_item) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    const SPLayoutMetrics *m = SPThemeMetrics();

    // Spotifly AlbumCard / ArtistCard / PlaylistCard: borderless artwork directly on window background
    // with soft 2pt drop shadow, rounded 8pt (or circle for Artist).
    NSRect artRect = [self artworkRect];
    if (_item.isLikedSongsTile) {
        SPDrawLikedSongsTile(ctx, artRect, m->radiusLG, YES);
    } else {
        CGFloat scale = self.window.backingScaleFactor ?: 2.0;
        CGImageRef artImg = NULL;
        if (_item.artworkURL.length) {
            NSURL *url = [NSURL URLWithString:_item.artworkURL];
            if (url) {
                artImg = [self.imageHolder imageWithURL:url pixels:ceil(artRect.size.width * scale)];
            }
        }
        NSString *sym = _item.placeholderSymbol.length
            ? _item.placeholderSymbol
            : (_item.circular ? @"person.circle.fill" : @"music.note");
        CGFloat symSz = _item.circular ? 52.0 : 38.0;
        SPDrawArtworkSemantic(ctx, artImg, artRect, m->radiusLG, _item.circular, sym, symSz, 2.0);
    }

    // Subtle hover sheen + Spotify green play circle overlay
    if (_hovered) {
        CGContextSaveGState(ctx);
        CGPathRef clip = _item.circular
            ? CGPathCreateWithEllipseInRect(artRect, NULL)
            : CGPathCreateWithRoundedRect(artRect, m->radiusLG, m->radiusLG, NULL);
        CGContextAddPath(ctx, clip);
        CGContextClip(ctx);
        CGContextSetFillColorWithColor(ctx, [NSColor colorWithWhite:1.0 alpha:0.06].CGColor);
        CGContextFillRect(ctx, artRect);
        CGContextRestoreGState(ctx);
        CGPathRelease(clip);

        if (_item.contextURI.length) {
            NSRect pRect = [self playButtonRect];
            NSColor *playBg = _playHovered ? SPAccentHoverColor() : SPAccentColor();
            CGContextSetFillColorWithColor(ctx, playBg.CGColor);
            CGContextFillEllipseInRect(ctx, pRect);

            NSRect iconRect = NSInsetRect(pRect, 8.0, 8.0);
            iconRect.origin.x += 1.0;
            SPDrawIconSemantic(SPIconPlay, iconRect, 13.0, NSFontWeightSemibold, SPOnAccentColor());
        }
    }

    // Title + Subtitle matching Spotifly AlbumCard / PlaylistCard / ArtistCard
    CGFloat textY = NSMaxY(artRect) + 8.0;
    CGFloat textW = self.bounds.size.width;
    NSTextAlignment align = _item.circular ? NSTextAlignmentCenter : NSTextAlignmentLeft;
    NSDictionary *titleAttrs = SPSemanticTextAttributes(typo->headline, SPLabelColor(), NSLineBreakByTruncatingTail, align);
    [_item.title drawInRect:NSMakeRect(0.0, textY, textW, 18.0) withAttributes:titleAttrs];

    if (!_item.circular && _item.subtitle.length) {
        NSDictionary *subAttrs = SPSemanticTextAttributes(typo->callout, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft);
        [_item.subtitle drawInRect:NSMakeRect(0.0, textY + 19.0, textW, 16.0) withAttributes:subAttrs];
    }
}

@end

#pragma mark - SPCardGridView

@interface SPCardGridView (ContextMenuInternal)
- (nullable NSMenu *)contextMenuAtDocumentPoint:(NSPoint)docPt;
@end

@interface SPCardGridDocumentView : NSView
@property (nonatomic, weak) SPCardGridView *owner;
@end

@implementation SPCardGridDocumentView
- (BOOL)isFlipped { return YES; }
- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (!_owner) return nil;
    NSPoint docPt = [self convertPoint:event.locationInWindow fromView:nil];
    return [_owner contextMenuAtDocumentPoint:docPt];
}
@end

@interface SPGridScrollView : NSScrollView
@property (nonatomic, weak) SPCardGridView *gridOwner;
@end

@implementation SPGridScrollView
- (void)scrollWheel:(NSEvent *)event {
    if (_gridOwner && !_gridOwner.scrollingEnabled) {
        [self.nextResponder scrollWheel:event];
        return;
    }
    [super scrollWheel:event];
}
@end

@implementation SPCardGridView {
    SPGridScrollView *_scroll;
    SPCardGridDocumentView *_document;
    NSArray<SPCardItem *> *_items;
    NSUInteger _columns;
    NSMutableDictionary<NSNumber *, SPCardCellView *> *_visible;
    NSMutableArray<SPCardCellView *> *_pool;
    NSUInteger _hoveredIndex;
    BOOL _playHovered;
    NSTrackingArea *_tracking;
    BOOL _pointerInside;
    CGFloat _lastWidth;
    BOOL _placing;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    const SPLayoutMetrics *m = SPThemeMetrics();
    _items = @[];
    _cardWidth = m->cardWidth;
    _cardHeight = m->cardWidth + 46.0;
    _cardGap = m->cardGap;
    _horizontalPadding = m->pageInset;
    _topPadding = 8.0;
    _bottomPadding = m->nowPlayingContentClearance;
    _scrollingEnabled = YES;
    _overscan = 240.0;
    _maxPoolSize = 16;
    _columns = 1;
    _hoveredIndex = NSNotFound;
    _visible = [NSMutableDictionary new];
    _pool = [NSMutableArray new];

    _scroll = [[SPGridScrollView alloc] initWithFrame:self.bounds];
    _scroll.gridOwner = self;
    _scroll.drawsBackground = NO;
    _scroll.hasVerticalScroller = YES;
    _scroll.scrollerStyle = NSScrollerStyleOverlay;
    _scroll.autohidesScrollers = YES;
    _scroll.automaticallyAdjustsContentInsets = NO;
    _scroll.contentView.postsBoundsChangedNotifications = YES;

    _document = [[SPCardGridDocumentView alloc] initWithFrame:self.bounds];
    _document.owner = self;
    _scroll.documentView = _document;
    [self addSubview:_scroll];

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(scrolled:)
                                               name:NSViewBoundsDidChangeNotification
                                             object:_scroll.contentView];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (BOOL)isFlipped { return YES; }
- (NSScrollView *)scrollView { return _scroll; }
- (NSArray<SPCardItem *> *)items { return _items; }
- (NSUInteger)columnCount { return _columns; }
- (NSUInteger)visibleCellCount { return _visible.count; }
- (NSUInteger)pooledCellCount { return _pool.count; }

- (void)setMaxPoolSize:(NSUInteger)maxPoolSize {
    _maxPoolSize = maxPoolSize;
    while (_pool.count > _maxPoolSize) {
        SPCardCellView *cell = _pool.lastObject;
        SPReleaseViewImages(cell);
        [cell removeFromSuperview];
        [_pool removeLastObject];
    }
}

- (void)drainReusePool {
    for (SPCardCellView *cell in _pool) {
        SPReleaseViewImages(cell);
        [cell removeFromSuperview];
    }
    [_pool removeAllObjects];
}

- (void)setItems:(NSArray<SPCardItem *> *)items {
    NSArray<SPCardItem *> *next = [items copy] ?: @[];
    if ([next isEqualToArray:_items]) {
        _items = next;
        return;
    }
    _items = next;
    _hoveredIndex = NSNotFound;
    _playHovered = NO;
    for (NSNumber *k in _visible.allKeys) [self recycleIndex:k];
    [self relayoutGrid];
}

- (void)setScrollingEnabled:(BOOL)scrollingEnabled {
    _scrollingEnabled = scrollingEnabled;
    _scroll.hasVerticalScroller = scrollingEnabled;
    _scroll.verticalScrollElasticity = scrollingEnabled ? NSScrollElasticityAutomatic : NSScrollElasticityNone;
}

- (CGFloat)contentHeightForWidth:(CGFloat)width {
    CGFloat avail = MAX(0, width - _horizontalPadding * 2.0);
    NSUInteger cols = (NSUInteger)MAX(1.0, floor((avail + _cardGap) / (_cardWidth + _cardGap)));
    CGFloat cellW = _cardWidth;
    if (cols > 0 && avail > 0) {
        CGFloat w = floor((avail - _cardGap * (CGFloat)(cols - 1)) / (CGFloat)cols);
        cellW = MIN(_cardWidth + 32.0, MAX(120.0, w));
    }
    CGFloat cellH = cellW + 46.0;
    NSUInteger rows = (_items.count + cols - 1) / cols;
    CGFloat totalH = _topPadding + _bottomPadding;
    if (rows > 0) {
        totalH += (CGFloat)rows * cellH + (CGFloat)(rows - 1) * 18.0;
    }
    return totalH;
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) {
        for (NSNumber *k in _visible.allKeys) [self recycleIndex:k];
        [self drainReusePool];
    } else {
        [self relayoutGrid];
    }
}

- (void)layout {
    [super layout];
    if (!NSEqualRects(_scroll.frame, self.bounds)) {
        _scroll.frame = self.bounds;
    }
    if (fabs(self.bounds.size.width - _lastWidth) > 0.5 || _visible.count == 0) {
        _lastWidth = self.bounds.size.width;
        [self relayoutGrid];
    } else {
        [self placeVisibleCells];
    }
}

- (void)scrolled:(NSNotification *)note {
    (void)note;
    [self placeVisibleCells];
}

- (void)scrollToY:(CGFloat)y {
    CGFloat maxY = MAX(0.0, _document.frame.size.height - _scroll.contentView.bounds.size.height);
    [_scroll.contentView scrollToPoint:NSMakePoint(0.0, MIN(MAX(0.0, y), maxY))];
    [_scroll reflectScrolledClipView:_scroll.contentView];
    [self placeVisibleCells];
}

- (void)computeGridMetricsForWidth:(CGFloat)width colsOut:(NSUInteger *)colsOut cellWOut:(CGFloat *)cellWOut cellHOut:(CGFloat *)cellHOut {
    CGFloat avail = MAX(0, width - _horizontalPadding * 2.0);
    NSUInteger cols = (NSUInteger)MAX(1.0, floor((avail + _cardGap) / (_cardWidth + _cardGap)));
    CGFloat cellW = _cardWidth;
    if (cols > 0 && avail > 0) {
        CGFloat w = floor((avail - _cardGap * (CGFloat)(cols - 1)) / (CGFloat)cols);
        cellW = MIN(_cardWidth + 32.0, MAX(120.0, w));
    }
    *colsOut = cols;
    *cellWOut = cellW;
    *cellHOut = cellW + 46.0;
}

- (void)relayoutGrid {
    CGFloat width = MAX(100.0, _scroll.contentView.bounds.size.width ?: self.bounds.size.width);
    NSUInteger cols = 1;
    CGFloat cellW = _cardWidth;
    CGFloat cellH = _cardHeight;
    [self computeGridMetricsForWidth:width colsOut:&cols cellWOut:&cellW cellHOut:&cellH];
    _columns = cols;

    CGFloat rowGap = 18.0;
    NSUInteger rows = (_items.count + cols - 1) / cols;
    CGFloat totalH = _topPadding + _bottomPadding;
    if (rows > 0) {
        totalH += (CGFloat)rows * cellH + (CGFloat)(rows - 1) * rowGap;
    }
    CGFloat minH = MAX(_scroll.contentView.bounds.size.height, self.bounds.size.height);
    NSSize docSize = NSMakeSize(width, MAX(totalH, minH));
    if (!NSEqualSizes(_document.frame.size, docSize)) {
        [_document setFrameSize:docSize];
    }

    for (NSNumber *key in _visible) {
        NSUInteger idx = key.unsignedIntegerValue;
        NSUInteger r = idx / cols;
        NSUInteger c = idx % cols;
        CGFloat x = _horizontalPadding + (CGFloat)c * (cellW + _cardGap);
        CGFloat y = _topPadding + (CGFloat)r * (cellH + rowGap);
        NSRect cellFrame = NSMakeRect(x, y, cellW, cellH);
        SPCardCellView *cell = _visible[key];
        if (!NSEqualRects(cell.frame, cellFrame)) {
            cell.frame = cellFrame;
        }
    }
    [self placeVisibleCells];
}

- (void)recycleIndex:(NSNumber *)key {
    SPCardCellView *cell = _visible[key];
    if (!cell) return;
    [_visible removeObjectForKey:key];
    SPReleaseViewImages(cell);
    [cell prepareForReuse];
    cell.hidden = YES;
    if (_pool.count < _maxPoolSize) {
        [_pool addObject:cell];
    } else {
        [cell removeFromSuperview];
    }
}

- (SPCardCellView *)dequeueCell {
    SPCardCellView *cell = _pool.lastObject;
    if (cell) {
        [_pool removeLastObject];
        if (cell.superview != _document) {
            [_document addSubview:cell];
        }
        cell.hidden = NO;
        return cell;
    }
    cell = [[SPCardCellView alloc] initWithFrame:NSZeroRect];
    [_document addSubview:cell];
    return cell;
}

- (void)placeVisibleCells {
    if (_placing) return;
    _placing = YES;
    if (_items.count == 0) {
        for (NSNumber *k in _visible.allKeys) [self recycleIndex:k];
        _placing = NO;
        return;
    }
    CGFloat width = MAX(100.0, _scroll.contentView.bounds.size.width ?: self.bounds.size.width);
    NSUInteger cols = 1;
    CGFloat cellW = _cardWidth;
    CGFloat cellH = _cardHeight;
    [self computeGridMetricsForWidth:width colsOut:&cols cellWOut:&cellW cellHOut:&cellH];
    _columns = cols;

    CGFloat rowGap = 18.0;
    NSRect vis = _scroll.contentView.documentVisibleRect;
    if (vis.size.height <= 0.0) vis = NSMakeRect(0, 0, width, MAX(400.0, self.bounds.size.height));
    CGFloat overscan = _overscan;
    CGFloat minY = MAX(0.0, vis.origin.y - overscan);
    CGFloat maxY = vis.origin.y + vis.size.height + overscan;

    CGFloat stepY = cellH + rowGap;
    NSUInteger firstRow = (minY > _topPadding) ? (NSUInteger)floor((minY - _topPadding) / stepY) : 0;
    NSUInteger lastRow = (maxY > _topPadding) ? (NSUInteger)floor((maxY - _topPadding) / stepY) : 0;
    NSUInteger firstIdx = MIN(_items.count, firstRow * cols);
    NSUInteger lastIdx = MIN(_items.count, (lastRow + 1) * cols);

    for (NSNumber *k in _visible.allKeys) {
        NSUInteger idx = k.unsignedIntegerValue;
        if (idx < firstIdx || idx >= lastIdx) {
            [self recycleIndex:k];
        }
    }

    for (NSUInteger idx = firstIdx; idx < lastIdx; idx++) {
        NSNumber *k = @(idx);
        SPCardCellView *cell = _visible[k];
        if (!cell) {
            cell = [self dequeueCell];
            _visible[k] = cell;
        }
        NSUInteger r = idx / cols;
        NSUInteger c = idx % cols;
        CGFloat x = _horizontalPadding + (CGFloat)c * (cellW + _cardGap);
        CGFloat y = _topPadding + (CGFloat)r * stepY;
        NSRect cellFrame = NSMakeRect(x, y, cellW, cellH);
        if (!NSEqualRects(cell.frame, cellFrame)) {
            cell.frame = cellFrame;
        }
        cell.item = _items[idx];
        cell.hovered = (idx == _hoveredIndex);
        cell.playHovered = (idx == _hoveredIndex && _playHovered);
    }
    _placing = NO;
}

#pragma mark - Hover & Click

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                             options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                                     NSTrackingActiveAlways | NSTrackingInVisibleRect
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (NSUInteger)indexAtDocumentPoint:(NSPoint)pt cellOut:(SPCardCellView **)cellOut {
    for (NSNumber *k in _visible) {
        SPCardCellView *c = _visible[k];
        if (NSPointInRect(pt, c.frame)) {
            if (cellOut) *cellOut = c;
            return k.unsignedIntegerValue;
        }
    }
    return NSNotFound;
}

- (void)updateHoverForWindowPoint:(NSPoint)winPt {
    NSPoint docPt = [_document convertPoint:winPt fromView:nil];
    SPCardCellView *hitCell = nil;
    NSUInteger idx = [self indexAtDocumentPoint:docPt cellOut:&hitCell];
    BOOL overPlay = NO;
    if (hitCell) {
        NSPoint cellPt = NSMakePoint(docPt.x - hitCell.frame.origin.x, docPt.y - hitCell.frame.origin.y);
        overPlay = NSPointInRect(cellPt, hitCell.playButtonRect);
    }
    if (idx == _hoveredIndex && overPlay == _playHovered) return;
    if (_hoveredIndex != NSNotFound) {
        SPCardCellView *prev = _visible[@(_hoveredIndex)];
        prev.hovered = NO;
        prev.playHovered = NO;
    }
    _hoveredIndex = idx;
    _playHovered = overPlay;
    if (hitCell) {
        hitCell.hovered = YES;
        hitCell.playHovered = overPlay;
    }
}

- (void)mouseEntered:(NSEvent *)event { _pointerInside = YES; [self updateHoverForWindowPoint:event.locationInWindow]; }
- (void)mouseMoved:(NSEvent *)event { [self updateHoverForWindowPoint:event.locationInWindow]; }
- (void)mouseExited:(NSEvent *)event {
    (void)event;
    _pointerInside = NO;
    if (_hoveredIndex != NSNotFound) {
        SPCardCellView *prev = _visible[@(_hoveredIndex)];
        prev.hovered = NO;
        prev.playHovered = NO;
    }
    _hoveredIndex = NSNotFound;
    _playHovered = NO;
}

- (void)mouseDown:(NSEvent *)event {
    if ([self.window.firstResponder isKindOfClass:NSText.class]) {
        [self.window makeFirstResponder:nil];
    }
    NSPoint docPt = [_document convertPoint:event.locationInWindow fromView:nil];
    SPCardCellView *hitCell = nil;
    NSUInteger idx = [self indexAtDocumentPoint:docPt cellOut:&hitCell];
    if (idx == NSNotFound || idx >= _items.count || !hitCell) return;

    SPCardItem *item = _items[idx];
    NSPoint cellPt = NSMakePoint(docPt.x - hitCell.frame.origin.x, docPt.y - hitCell.frame.origin.y);
    BOOL hitPlay = NSPointInRect(cellPt, hitCell.playButtonRect);
    if ((hitPlay || event.clickCount >= 2) && item.contextURI.length && _onPlayItem) {
        _onPlayItem(item);
    } else if (_onSelectItem) {
        _onSelectItem(item);
    }
}

- (NSMenu *)contextMenuAtDocumentPoint:(NSPoint)docPt {
    if (!_contextMenuProvider) return nil;
    SPCardCellView *hitCell = nil;
    NSUInteger idx = [self indexAtDocumentPoint:docPt cellOut:&hitCell];
    if (idx == NSNotFound || idx >= _items.count) return nil;
    return _contextMenuProvider(_items[idx]);
}

@end

