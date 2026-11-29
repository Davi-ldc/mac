// Virtualized horizontal card shelf (SPCardShelfView) with gesture-locked scrolling and bounded reuse pool.
#import "ui/kit/grid.h"
#import "render/icons.h"
#import "render/images.h"
#import "theme/theme.h"

#import <math.h>

static BOOL SPEqualShelfStrings(NSString *a, NSString *b) {
    return a == b || [a isEqualToString:b];
}

@interface SPShelfScrollView : NSScrollView
@end

@implementation SPShelfScrollView {
    NSInteger _scrollAxisLock;   // 0 = undecided, 1 = vertical (outer), 2 = horizontal (self)
    NSInteger _momentumTarget;   // 0 = none, 1 = vertical (outer), 2 = horizontal (self)
    BOOL _mayBeginSentToSelf;
    BOOL _mayBeginSentToOuter;
    BOOL _beganSentToSelf;
    BOOL _beganSentToOuter;
    BOOL _sawGestureStart;
}

- (void)resetGestureStateClearingMomentum:(BOOL)clearMomentum {
    _scrollAxisLock = 0;
    if (clearMomentum) _momentumTarget = 0;
    _mayBeginSentToSelf = NO;
    _mayBeginSentToOuter = NO;
    _beganSentToSelf = NO;
    _beganSentToOuter = NO;
    _sawGestureStart = NO;
}

- (void)scrollWheel:(NSEvent *)event {
    BOOL canScrollHoriz = (self.documentView != nil &&
                           self.documentView.frame.size.width > self.contentView.bounds.size.width + 1.0);
    if (!canScrollHoriz) {
        [self resetGestureStateClearingMomentum:YES];
        [self.nextResponder scrollWheel:event];
        return;
    }

    NSEventPhase phase = event.phase;
    NSEventPhase momentum = event.momentumPhase;
    CGFloat dx = event.scrollingDeltaX;
    CGFloat dy = event.scrollingDeltaY;

    // Non-trackpad discrete scroll wheel (no gesture or momentum phases).
    if (phase == NSEventPhaseNone && momentum == NSEventPhaseNone) {
        [self resetGestureStateClearingMomentum:YES];
        if (fabs(dx) > fabs(dy)) {
            [super scrollWheel:event];
        } else {
            [self.nextResponder scrollWheel:event];
        }
        return;
    }

    // Route all momentum frames (including 0-delta end/cancel) to the gesture's owning scroll view.
    if (momentum != NSEventPhaseNone) {
        BOOL toSelf = (_momentumTarget == 2);
        if (momentum == NSEventPhaseEnded || momentum == NSEventPhaseCancelled) {
            _momentumTarget = 0;
        }
        if (toSelf) {
            [super scrollWheel:event];
        } else {
            [self.nextResponder scrollWheel:event];
        }
        return;
    }

    // Trackpad finger gesture phases: lock strictly once per gesture with paired MayBegin/Began/Ended/Cancelled.
    if (phase == NSEventPhaseMayBegin) {
        _scrollAxisLock = 0;
        _beganSentToSelf = NO;
        _beganSentToOuter = NO;
        _sawGestureStart = YES;
        _mayBeginSentToSelf = (_momentumTarget == 2);
        _mayBeginSentToOuter = !_mayBeginSentToSelf;
        if (_mayBeginSentToSelf) {
            [super scrollWheel:event];
        } else {
            [self.nextResponder scrollWheel:event];
        }
        return;
    }

    if (phase == NSEventPhaseBegan) {
        _sawGestureStart = YES;
        _beganSentToSelf = NO;
        _beganSentToOuter = NO;
        if (fabs(dx) <= 0.1 && fabs(dy) <= 0.1) {
            // Defer axis decision until first non-zero NSEventPhaseChanged so Began is never misrouted.
            _scrollAxisLock = 0;
            return;
        }
        BOOL isHoriz = (fabs(dx) > fabs(dy) * 1.15 && fabs(dx) > 0.5);
        _scrollAxisLock = isHoriz ? 2 : 1;
        if (isHoriz) {
            _beganSentToSelf = YES;
            [super scrollWheel:event];
        } else {
            _beganSentToOuter = YES;
            [self.nextResponder scrollWheel:event];
        }
        return;
    }

    if (phase == NSEventPhaseChanged) {
        if (_scrollAxisLock == 0) {
            if (!_sawGestureStart) {
                // Pointer entered the shelf mid-gesture from an outer vertical scroll: never hijack horizontally.
                _scrollAxisLock = 1;
                _beganSentToOuter = YES;
                [self.nextResponder scrollWheel:event];
                return;
            }
            if (fabs(dx) <= 0.1 && fabs(dy) <= 0.1) {
                return;
            }
            BOOL isHoriz = (fabs(dx) > fabs(dy) * 1.15 && fabs(dx) > 0.5);
            _scrollAxisLock = isHoriz ? 2 : 1;
            if (isHoriz) {
                _beganSentToSelf = YES;
            } else {
                _beganSentToOuter = YES;
            }
        }
        if (_scrollAxisLock == 2) {
            [super scrollWheel:event];
        } else {
            [self.nextResponder scrollWheel:event];
        }
        return;
    }

    if (phase == NSEventPhaseCancelled) {
        BOOL sendToSelf = _beganSentToSelf || (!_beganSentToOuter && _mayBeginSentToSelf);
        BOOL sendToOuter = _beganSentToOuter || (!_beganSentToSelf && _mayBeginSentToOuter) || !_sawGestureStart;
        [self resetGestureStateClearingMomentum:YES];
        if (sendToSelf) {
            [super scrollWheel:event];
        } else if (sendToOuter) {
            [self.nextResponder scrollWheel:event];
        }
        return;
    }

    if (phase == NSEventPhaseEnded) {
        BOOL sendToSelf = _beganSentToSelf || (!_beganSentToOuter && _mayBeginSentToSelf);
        BOOL sendToOuter = _beganSentToOuter || (!_beganSentToSelf && _mayBeginSentToOuter) || !_sawGestureStart;
        if (_beganSentToSelf || _beganSentToOuter) {
            _momentumTarget = (_scrollAxisLock == 2) ? 2 : 1;
        } else if (_mayBeginSentToSelf || _mayBeginSentToOuter) {
            _momentumTarget = 0;
        }
        [self resetGestureStateClearingMomentum:NO];
        if (sendToSelf) {
            [super scrollWheel:event];
        } else if (sendToOuter) {
            [self.nextResponder scrollWheel:event];
        }
        return;
    }

    // NSEventPhaseStationary or any other phase follows the active gesture lock.
    if (_scrollAxisLock == 2) {
        [super scrollWheel:event];
    } else if (_scrollAxisLock == 1 || !_sawGestureStart) {
        [self.nextResponder scrollWheel:event];
    }
}

@end

@interface SPCardShelfView (ContextMenuInternal)
- (nullable NSMenu *)contextMenuAtDocumentPoint:(NSPoint)docPt;
@end

@interface SPShelfDocumentView : NSView
@property (nonatomic, weak) SPCardShelfView *owner;
@end

@implementation SPShelfDocumentView
- (BOOL)isFlipped { return YES; }
- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (!_owner) return nil;
    NSPoint docPt = [self convertPoint:event.locationInWindow fromView:nil];
    return [_owner contextMenuAtDocumentPoint:docPt];
}
@end

@interface SPShelfHeaderView : NSView
@property (nonatomic, copy) NSString *sectionTitle;
@property (nonatomic, copy, nullable) NSString *trailingActionTitle;
@property (nonatomic) BOOL trailingHovered;
@property (nonatomic, readonly) NSRect trailingActionRect;
@end

@implementation SPShelfHeaderView {
    NSRect _trailingActionRect;
}

- (BOOL)isFlipped { return YES; }
- (NSRect)trailingActionRect { return _trailingActionRect; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    const SPTypographyScale *typo = SPThemeTypography();
    const SPLayoutMetrics *m = SPThemeMetrics();
    CGFloat padX = m->pageInset;
    CGFloat w = self.bounds.size.width;

    _trailingActionRect = NSZeroRect;
    CGFloat titleRight = padX;
    if (_trailingActionTitle.length) {
        NSMutableDictionary *linkAttrs = [SPSemanticTextAttributes(typo->body, NSColor.linkColor, NSLineBreakByClipping, NSTextAlignmentRight) mutableCopy];
        if (_trailingHovered) linkAttrs[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
        NSSize sz = [_trailingActionTitle sizeWithAttributes:linkAttrs];
        CGFloat lw = ceil(sz.width + 6.0);
        _trailingActionRect = NSMakeRect(w - padX - lw, 20.0, lw, 20.0);
        [_trailingActionTitle drawInRect:_trailingActionRect withAttributes:linkAttrs];
        titleRight = padX + lw + 12.0;
    }

    if (_sectionTitle.length) {
        NSDictionary *attrs = SPSemanticTextAttributes(typo->title2, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft);
        [_sectionTitle drawInRect:NSMakeRect(padX, 16.0, MAX(0, w - padX - titleRight), 24.0) withAttributes:attrs];
    }
}

@end

@implementation SPCardShelfView {
    SPShelfHeaderView *_header;
    SPShelfScrollView *_scroll;
    SPShelfDocumentView *_doc;
    NSMutableDictionary<NSNumber *, SPCardCellView *> *_visible;
    NSMutableArray<SPCardCellView *> *_pool;
    NSTrackingArea *_tracking;
    NSUInteger _hoveredIdx;
    BOOL _playHovered;
    BOOL _placing;
}

+ (CGFloat)preferredHeight {
    return [self preferredHeightForArtSize:SPThemeMetrics()->cardArtSize circular:NO];
}

+ (CGFloat)preferredHeightForArtSize:(CGFloat)artSize circular:(BOOL)circular {
    // 16pt top + 24pt title + 8pt gap = 48pt header + artSize + caption (46pt or 30pt for circular) + 6pt bottom
    CGFloat captionH = circular ? 30.0 : 46.0;
    return 48.0 + artSize + captionH + 6.0;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _sectionTitle = @"";
    _cardArtSize = SPThemeMetrics()->cardArtSize;
    _overscan = 240.0;
    _maxPoolSize = 4;
    _items = @[];
    _visible = [NSMutableDictionary new];
    _pool = [NSMutableArray new];
    _hoveredIdx = NSNotFound;

    _header = [[SPShelfHeaderView alloc] initWithFrame:NSZeroRect];
    [self addSubview:_header];

    _scroll = [[SPShelfScrollView alloc] initWithFrame:NSZeroRect];
    _scroll.drawsBackground = NO;
    _scroll.hasVerticalScroller = NO;
    _scroll.hasHorizontalScroller = NO;
    _scroll.verticalScrollElasticity = NSScrollElasticityNone;
    _scroll.horizontalScrollElasticity = NSScrollElasticityAllowed;
    _scroll.automaticallyAdjustsContentInsets = NO;
    _scroll.contentView.postsBoundsChangedNotifications = YES;

    _doc = [[SPShelfDocumentView alloc] initWithFrame:NSZeroRect];
    _doc.owner = self;
    _scroll.documentView = _doc;
    [self addSubview:_scroll];

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(shelfScrolled:)
                                               name:NSViewBoundsDidChangeNotification
                                             object:_scroll.contentView];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (BOOL)isFlipped { return YES; }
- (NSScrollView *)scrollView { return _scroll; }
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

- (void)setSectionTitle:(NSString *)sectionTitle {
    NSString *next = sectionTitle ?: @"";
    if ([_sectionTitle isEqualToString:next]) return;
    _sectionTitle = [next copy];
    _header.sectionTitle = _sectionTitle;
    _header.needsDisplay = YES;
}

- (void)setTrailingActionTitle:(NSString *)trailingActionTitle {
    if (SPEqualShelfStrings(_trailingActionTitle, trailingActionTitle)) return;
    _trailingActionTitle = [trailingActionTitle copy];
    _header.trailingActionTitle = _trailingActionTitle;
    _header.needsDisplay = YES;
}

- (void)setCardArtSize:(CGFloat)cardArtSize {
    if (fabs(_cardArtSize - cardArtSize) < 0.5) return;
    _cardArtSize = cardArtSize;
    [self layoutChromeAndDocument];
    [self placeVisibleCellsRefreshingExisting:YES];
}

- (void)setItems:(NSArray<SPCardItem *> *)items {
    NSArray<SPCardItem *> *next = [items copy] ?: @[];
    if ([next isEqualToArray:_items]) {
        _items = next;
        if (_visible.count == 0 && next.count > 0 && self.bounds.size.width > 0.0) {
            [self layoutChromeAndDocument];
            [self placeVisibleCellsRefreshingExisting:NO];
        }
        return;
    }
    BOOL sameKeys = (next.count == _items.count);
    if (sameKeys) {
        for (NSUInteger i = 0; i < next.count; i++) {
            if (![next[i].key isEqualToString:_items[i].key]) {
                sameKeys = NO;
                break;
            }
        }
    }
    _items = next;
    if (!sameKeys) {
        _hoveredIdx = NSNotFound;
        _playHovered = NO;
        for (NSNumber *k in _visible.allKeys) [self recycleIndex:k];
        [_scroll.contentView scrollToPoint:NSZeroPoint];
        [_scroll reflectScrolledClipView:_scroll.contentView];
    }
    [self layoutChromeAndDocument];
    [self placeVisibleCellsRefreshingExisting:YES];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) {
        for (NSNumber *k in _visible.allKeys) [self recycleIndex:k];
        [self drainReusePool];
    } else {
        [self layoutChromeAndDocument];
        [self placeVisibleCellsRefreshingExisting:NO];
    }
}

- (void)shelfScrolled:(NSNotification *)note {
    (void)note;
    [self placeVisibleCellsRefreshingExisting:NO];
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
        if (cell.superview != _doc) {
            [_doc addSubview:cell];
        }
        cell.hidden = NO;
        return cell;
    }
    cell = [[SPCardCellView alloc] initWithFrame:NSZeroRect];
    [_doc addSubview:cell];
    return cell;
}

- (void)layoutChromeAndDocument {
    const SPLayoutMetrics *m = SPThemeMetrics();
    CGFloat padX = m->pageInset;
    CGFloat gap = m->cardGap;
    CGFloat cardW = _cardArtSize > 20.0 ? _cardArtSize : m->cardArtSize;
    BOOL allCircular = (_items.count > 0 && _items.firstObject.circular);
    CGFloat cardH = cardW + (allCircular ? 30.0 : 46.0);
    CGFloat y = 48.0;
    NSUInteger count = _items.count;

    NSRect headerFrame = NSMakeRect(0.0, 0.0, self.bounds.size.width, 46.0);
    if (!NSEqualRects(_header.frame, headerFrame)) _header.frame = headerFrame;
    NSRect scrollFrame = NSMakeRect(0.0, y, self.bounds.size.width, MAX(0.0, self.bounds.size.height - y));
    if (!NSEqualRects(_scroll.frame, scrollFrame)) _scroll.frame = scrollFrame;

    CGFloat docW = count > 0 ? (padX * 2.0 + (CGFloat)count * cardW + (CGFloat)(count - 1) * gap) : self.bounds.size.width;
    NSSize docSize = NSMakeSize(MAX(docW, self.bounds.size.width), cardH);
    if (!NSEqualSizes(_doc.frame.size, docSize)) {
        [_doc setFrameSize:docSize];
    }
}

- (void)placeVisibleCellsRefreshingExisting:(BOOL)refresh {
    if (_placing) return;
    _placing = YES;
    NSUInteger count = _items.count;
    CGFloat viewW = self.bounds.size.width;
    if (count == 0 || viewW <= 0.0) {
        for (NSNumber *k in _visible.allKeys) [self recycleIndex:k];
        _placing = NO;
        return;
    }

    const SPLayoutMetrics *m = SPThemeMetrics();
    CGFloat padX = m->pageInset;
    CGFloat gap = m->cardGap;
    CGFloat cardW = _cardArtSize > 20.0 ? _cardArtSize : m->cardArtSize;
    BOOL allCircular = (_items.firstObject.circular);
    CGFloat cardH = cardW + (allCircular ? 30.0 : 46.0);
    CGFloat stride = cardW + gap;

    NSRect vis = _scroll.contentView.documentVisibleRect;
    if (vis.size.width <= 0.0) {
        vis = NSMakeRect(0.0, 0.0, viewW, cardH);
    }
    CGFloat minX = MAX(0.0, vis.origin.x - _overscan);
    CGFloat maxX = vis.origin.x + vis.size.width + _overscan;

    NSUInteger firstIdx = (minX > padX) ? (NSUInteger)floor((minX - padX) / stride) : 0;
    NSUInteger lastIdx = (maxX > padX) ? (NSUInteger)floor((maxX - padX) / stride) + 1 : 0;
    firstIdx = MIN(count, firstIdx);
    lastIdx = MIN(count, lastIdx);

    for (NSNumber *k in _visible.allKeys) {
        NSUInteger idx = k.unsignedIntegerValue;
        if (idx < firstIdx || idx >= lastIdx) {
            [self recycleIndex:k];
        }
    }

    for (NSUInteger i = firstIdx; i < lastIdx; i++) {
        NSNumber *k = @(i);
        SPCardCellView *cell = _visible[k];
        BOOL newlyMounted = (cell == nil);
        if (!cell) {
            cell = [self dequeueCell];
            _visible[k] = cell;
        }
        NSRect cellFrame = NSMakeRect(padX + (CGFloat)i * stride, 0.0, cardW, cardH);
        if (!NSEqualRects(cell.frame, cellFrame)) {
            cell.frame = cellFrame;
        }
        if (newlyMounted || refresh) {
            cell.item = _items[i];
            cell.hovered = (i == _hoveredIdx);
            cell.playHovered = (i == _hoveredIdx && _playHovered);
        }
    }
    _placing = NO;
}

- (void)layout {
    [super layout];
    [self layoutChromeAndDocument];
    [self placeVisibleCellsRefreshingExisting:NO];
}

- (NSUInteger)itemIndexAtDocPoint:(NSPoint)docPt playHitOut:(BOOL *)playHitOut {
    const SPLayoutMetrics *m = SPThemeMetrics();
    CGFloat padX = m->pageInset;
    CGFloat gap = m->cardGap;
    CGFloat cardW = _cardArtSize > 20.0 ? _cardArtSize : m->cardArtSize;
    CGFloat stride = cardW + gap;
    if (docPt.x < padX || _items.count == 0) return NSNotFound;
    NSInteger idx = (NSInteger)floor((docPt.x - padX) / stride);
    if (idx < 0 || idx >= (NSInteger)_items.count) return NSNotFound;
    SPCardCellView *cell = _visible[@((NSUInteger)idx)];
    if (!cell || !NSPointInRect(docPt, cell.frame)) return NSNotFound;
    if (playHitOut) {
        NSPoint localCell = NSMakePoint(docPt.x - cell.frame.origin.x, docPt.y - cell.frame.origin.y);
        *playHitOut = NSPointInRect(localCell, [cell playButtonRect]);
    }
    return (NSUInteger)idx;
}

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

- (void)setHoveredIndex:(NSUInteger)idx playHovered:(BOOL)playHovered {
    if (idx == _hoveredIdx && playHovered == _playHovered) return;
    NSUInteger oldIdx = _hoveredIdx;
    _hoveredIdx = idx;
    _playHovered = playHovered;
    if (oldIdx != NSNotFound) {
        SPCardCellView *prev = _visible[@(oldIdx)];
        prev.hovered = NO;
        prev.playHovered = NO;
    }
    if (idx != NSNotFound) {
        SPCardCellView *curr = _visible[@(idx)];
        curr.hovered = YES;
        curr.playHovered = playHovered;
    }
}

- (void)updateHoverAtWindowPoint:(NSPoint)winPt {
    NSPoint localSelf = [self convertPoint:winPt fromView:nil];
    BOOL overTrailing = !NSIsEmptyRect(_header.trailingActionRect) && NSPointInRect(localSelf, _header.trailingActionRect);
    if (overTrailing != _header.trailingHovered) {
        _header.trailingHovered = overTrailing;
        _header.needsDisplay = YES;
    }

    if (!NSPointInRect(localSelf, _scroll.frame)) {
        [self setHoveredIndex:NSNotFound playHovered:NO];
        return;
    }
    NSPoint docPt = [_doc convertPoint:winPt fromView:nil];
    BOOL overPlay = NO;
    NSUInteger found = [self itemIndexAtDocPoint:docPt playHitOut:&overPlay];
    [self setHoveredIndex:found playHovered:overPlay];
}

- (void)mouseEntered:(NSEvent *)event { [self updateHoverAtWindowPoint:event.locationInWindow]; }
- (void)mouseMoved:(NSEvent *)event { [self updateHoverAtWindowPoint:event.locationInWindow]; }
- (void)mouseExited:(NSEvent *)event {
    (void)event;
    if (_header.trailingHovered) { _header.trailingHovered = NO; _header.needsDisplay = YES; }
    [self setHoveredIndex:NSNotFound playHovered:NO];
}

- (void)mouseDown:(NSEvent *)event {
    if ([self.window.firstResponder isKindOfClass:NSText.class]) {
        [self.window makeFirstResponder:nil];
    }
    NSPoint localSelf = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSIsEmptyRect(_header.trailingActionRect) && NSPointInRect(localSelf, _header.trailingActionRect) && _onTrailingAction) {
        _onTrailingAction();
        return;
    }
    if (!NSPointInRect(localSelf, _scroll.frame)) return;
    NSPoint docPt = [_doc convertPoint:event.locationInWindow fromView:nil];
    BOOL hitPlay = NO;
    NSUInteger idx = [self itemIndexAtDocPoint:docPt playHitOut:&hitPlay];
    if (idx == NSNotFound || idx >= _items.count) return;
    SPCardItem *item = _items[idx];
    if ((hitPlay || event.clickCount >= 2) && item.contextURI.length && _onPlayItem) {
        _onPlayItem(item);
    } else if (_onSelectItem) {
        _onSelectItem(item);
    }
}

- (NSMenu *)contextMenuAtDocumentPoint:(NSPoint)docPt {
    if (!_contextMenuProvider) return nil;
    NSUInteger idx = [self itemIndexAtDocPoint:docPt playHitOut:NULL];
    if (idx == NSNotFound || idx >= _items.count) return nil;
    return _contextMenuProvider(_items[idx]);
}

@end
