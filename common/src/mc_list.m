// Keyed virtualized list with single prefix-sum array (zero array when fixed height) and strict recycle hygiene.
#import "mc_list.h"
#import "mc_image.h"
#import "mc_mem.h"

#include <math.h>
#include <stdlib.h>

static const CGFloat kMCDefaultOverscan = 160.0;
static const NSUInteger kMCDefaultMaxPoolSize = 8;
static const CGFloat kMCNearBottomThreshold = 80.0;
static const CGFloat kMCReachTopThreshold = 60.0;
static const CGFloat kMCReachTopRearmThreshold = 100.0;
static const CGFloat kMCFallbackRowHeight = 44.0;

#pragma mark - MCVirtualListRowView

@implementation MCVirtualListRowView

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _rowIndex = NSNotFound;
    _rowKey = @"";
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (void)setSelected:(BOOL)selected {
    if (_selected == selected) return;
    _selected = selected;
    [self setNeedsDisplay:YES];
}

- (void)setHovered:(BOOL)hovered {
    if (_hovered == hovered) return;
    _hovered = hovered;
    [self setNeedsDisplay:YES];
}

- (void)prepareForReuse {
    _selected = NO;
    _hovered = NO;
    _rowIndex = NSNotFound;
    _rowKey = @"";
}

- (void)releaseImages {
}

@end

#pragma mark - MCVirtualListDocumentView

@interface MCVirtualListView ()
- (void)_handleDocumentMouseDown:(NSEvent *)event;
- (void)_handleDocumentMouseMoved:(NSEvent *)event;
- (void)_handleDocumentMouseExited;
- (nullable NSMenu *)_contextMenuForEvent:(NSEvent *)event;
@end

@interface MCVirtualListDocumentView : NSView
@property (nonatomic, weak, nullable) MCVirtualListView *ownerListView;
@end

@implementation MCVirtualListDocumentView {
    NSTrackingArea *_trackingArea;
}

- (BOOL)isFlipped {
    return YES;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) {
        [self removeTrackingArea:_trackingArea];
        _trackingArea = nil;
    }
    NSTrackingAreaOptions opts = NSTrackingMouseEnteredAndExited |
                                 NSTrackingMouseMoved |
                                 NSTrackingActiveInKeyWindow |
                                 NSTrackingInVisibleRect;
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:opts owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)mouseDown:(NSEvent *)event {
    [_ownerListView _handleDocumentMouseDown:event];
}

- (void)mouseMoved:(NSEvent *)event {
    [_ownerListView _handleDocumentMouseMoved:event];
}

- (void)mouseExited:(NSEvent *)event {
    [_ownerListView _handleDocumentMouseExited];
}

- (nullable NSMenu *)menuForEvent:(NSEvent *)event {
    return [_ownerListView _contextMenuForEvent:event];
}

@end

#pragma mark - MCVirtualListView

@implementation MCVirtualListView {
    NSScrollView *_scrollView;
    MCVirtualListDocumentView *_documentView;

    NSUInteger _rowCount;
    NSUInteger _rowCapacity;
    CGFloat *_rowOffsets; // Single prefix-sum array (length >= _rowCount + 1); NULL when _fixedRowHeight > 0.
    CGFloat _contentOriginY;
    CGFloat _lastMeasuredWidth;

    NSMutableDictionary<NSString *, MCVirtualListRowView *> *_activeByKey;
    NSMutableArray<MCVirtualListRowView *> *_pool;

    NSInteger _hoveredIndex;
    BOOL _suppressScrollCallbacks;
    NSUInteger _programmaticScrollInFlight;
    BOOL _nearTopLatched;
    BOOL _wasNearBottom;
    BOOL _hasNotifiedScrollPos;
    BOOL _lastNotifiedNearBottom;
    BOOL _detachedFromWindow;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.clipsToBounds = YES;

    _selectedIndex = -1;
    _hoveredIndex = -1;
    _overscan = kMCDefaultOverscan;
    _maxPoolSize = kMCDefaultMaxPoolSize;
    _wasNearBottom = YES;
    _lastNotifiedNearBottom = YES;

    _activeByKey = [NSMutableDictionary dictionaryWithCapacity:24];
    _pool = [NSMutableArray arrayWithCapacity:_maxPoolSize];

    _scrollView = [[NSScrollView alloc] initWithFrame:self.bounds];
    _scrollView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _scrollView.automaticallyAdjustsContentInsets = NO;
    _scrollView.drawsBackground = NO;
    _scrollView.borderType = NSNoBorder;
    _scrollView.hasVerticalScroller = YES;
    _scrollView.hasHorizontalScroller = NO;
    _scrollView.scrollerStyle = NSScrollerStyleOverlay;

    _documentView = [[MCVirtualListDocumentView alloc] initWithFrame:self.bounds];
    _documentView.ownerListView = self;
    _scrollView.documentView = _documentView;
    [self addSubview:_scrollView];

    NSClipView *clip = _scrollView.contentView;
    clip.postsBoundsChangedNotifications = YES;
    clip.postsFrameChangedNotifications = YES;

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self
           selector:@selector(_clipViewBoundsDidChange:)
               name:NSViewBoundsDidChangeNotification
             object:clip];
    [nc addObserver:self
           selector:@selector(_clipViewFrameDidChange:)
               name:NSViewFrameDidChangeNotification
             object:clip];

    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    free(_rowOffsets);
    _rowOffsets = NULL;
}

- (BOOL)isFlipped {
    return YES;
}

- (NSScrollView *)scrollView {
    return _scrollView;
}

- (NSView *)documentView {
    return _documentView;
}

- (NSInteger)hoveredIndex {
    return _hoveredIndex;
}

- (NSUInteger)visibleRowCount {
    return _activeByKey.count;
}

- (NSUInteger)pooledRowCount {
    return _pool.count;
}

- (BOOL)isNearBottom {
    CGFloat docH = _documentView.frame.size.height;
    CGRect vis = _scrollView.contentView.bounds;
    if (docH <= vis.size.height + 1.0) {
        return YES;
    }
    CGFloat distFromBottom = docH - CGRectGetMaxY(vis);
    return distFromBottom <= kMCNearBottomThreshold;
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) {
        _detachedFromWindow = YES;
        [self _setHoveredIndex:-1];
        [self releaseRowResources];
    } else if (_detachedFromWindow) {
        _detachedFromWindow = NO;
        if (_rowCount > 0) {
            [self _layoutVisibleRowsRebindingExisting:YES];
            for (MCVirtualListRowView *row in _activeByKey.allValues) {
                MCMarkNeedsDisplayRecursively(row);
            }
        }
    }
}

#pragma mark - Property Setters

- (void)setFixedRowHeight:(CGFloat)fixedRowHeight {
    CGFloat clamped = fixedRowHeight > 0.0 ? fixedRowHeight : 0.0;
    if (fabs(_fixedRowHeight - clamped) < 0.001) return;
    _fixedRowHeight = clamped;
    if (_fixedRowHeight > 0.0 && _rowOffsets) {
        free(_rowOffsets);
        _rowOffsets = NULL;
        _rowCapacity = 0;
    }
    if (_rowCount > 0) {
        [self reloadData];
    }
}

- (void)setMaxPoolSize:(NSUInteger)maxPoolSize {
    _maxPoolSize = maxPoolSize;
    while (_pool.count > _maxPoolSize) {
        MCVirtualListRowView *evicted = _pool.lastObject;
        [_pool removeLastObject];
        MCReleaseViewImages(evicted);
        [evicted removeFromSuperview];
    }
}

- (void)setBottomPinned:(BOOL)bottomPinned {
    if (_bottomPinned == bottomPinned) return;
    _bottomPinned = bottomPinned;
    [self _updateDocumentFrameAndOrigin];
    [self _layoutVisibleRowsRebindingExisting:NO];
}

- (void)setTopInset:(CGFloat)topInset {
    if (fabs(_topInset - topInset) < 0.01) return;
    _topInset = topInset;
    [self _updateDocumentFrameAndOrigin];
    [self _layoutVisibleRowsRebindingExisting:NO];
}

- (void)setBottomInset:(CGFloat)bottomInset {
    if (fabs(_bottomInset - bottomInset) < 0.01) return;
    _bottomInset = bottomInset;
    [self _updateDocumentFrameAndOrigin];
    [self _layoutVisibleRowsRebindingExisting:NO];
}

- (void)setHoldsHover:(BOOL)holdsHover {
    if (_holdsHover == holdsHover) return;
    _holdsHover = holdsHover;
    if (!_holdsHover) {
        [self _refreshHoverFromPointer];
    }
}

- (void)setSelectedIndex:(NSInteger)selectedIndex {
    [self syncSelectedIndexWithoutCallback:selectedIndex];
}

- (void)syncSelectedIndexWithoutCallback:(NSInteger)index {
    if (_selectedIndex == index) return;
    NSInteger oldIdx = _selectedIndex;
    _selectedIndex = index;

    if (oldIdx >= 0) {
        MCVirtualListRowView *oldRow = [self visibleRowAtIndex:(NSUInteger)oldIdx];
        if (oldRow) oldRow.selected = NO;
    }
    if (index >= 0) {
        MCVirtualListRowView *newRow = [self visibleRowAtIndex:(NSUInteger)index];
        if (newRow) newRow.selected = YES;
    }
}

#pragma mark - Geometry (Fixed O(1) or Single Prefix-Sum O(log N))

- (BOOL)_ensureCapacity:(NSUInteger)count {
    if (count <= _rowCapacity && _rowOffsets != NULL) {
        return YES;
    }
    NSUInteger nextCap = _rowCapacity ? _rowCapacity : 64;
    while (nextCap < count) {
        nextCap *= 2;
    }
    CGFloat *newOffsets = (CGFloat *)realloc(_rowOffsets, (nextCap + 1) * sizeof(CGFloat));
    if (!newOffsets) return NO;
    _rowOffsets = newOffsets;
    _rowCapacity = nextCap;
    return YES;
}

- (CGFloat)_viewportWidth {
    CGFloat w = _scrollView.contentView.bounds.size.width;
    if (w <= 0.0) w = self.bounds.size.width;
    return MAX(1.0, w);
}

- (CGFloat)_viewportHeight {
    CGFloat h = _scrollView.contentView.bounds.size.height;
    if (h <= 0.0) h = self.bounds.size.height;
    return MAX(0.0, h);
}

- (CGFloat)_totalRowsHeight {
    if (_rowCount == 0) return 0.0;
    if (_fixedRowHeight > 0.0) {
        return (CGFloat)_rowCount * _fixedRowHeight;
    }
    return _rowOffsets ? _rowOffsets[_rowCount] : 0.0;
}

- (CGFloat)_offsetForRowAtIndex:(NSUInteger)index {
    if (index == 0) return 0.0;
    if (_fixedRowHeight > 0.0) {
        return (CGFloat)index * _fixedRowHeight;
    }
    return (_rowOffsets && index <= _rowCount) ? _rowOffsets[index] : 0.0;
}

- (CGFloat)_heightForRowAtIndex:(NSUInteger)index {
    if (index >= _rowCount) return 0.0;
    if (_fixedRowHeight > 0.0) {
        return _fixedRowHeight;
    }
    return _rowOffsets ? (_rowOffsets[index + 1] - _rowOffsets[index]) : 0.0;
}

- (void)_remeasureAllRows {
    id<MCVirtualListDataSource> ds = _dataSource;
    NSUInteger count = ds ? [ds numberOfRowsInListView:self] : 0;
    CGFloat width = [self _viewportWidth];
    _lastMeasuredWidth = width;

    if (count == 0) {
        _rowCount = 0;
        if (_rowOffsets) _rowOffsets[0] = 0.0;
        [self _updateDocumentFrameAndOrigin];
        return;
    }

    if (_fixedRowHeight > 0.0) {
        if (_rowOffsets) {
            free(_rowOffsets);
            _rowOffsets = NULL;
            _rowCapacity = 0;
        }
        _rowCount = count;
        [self _updateDocumentFrameAndOrigin];
        return;
    }

    if (![self _ensureCapacity:count]) {
        _rowCount = 0;
        [self _updateDocumentFrameAndOrigin];
        return;
    }

    BOOL hasHeightMethod = [ds respondsToSelector:@selector(listView:heightForRowAtIndex:width:)];
    _rowCount = count;
    CGFloat accum = 0.0;
    _rowOffsets[0] = 0.0;
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat h = hasHeightMethod
            ? MAX(1.0, [ds listView:self heightForRowAtIndex:i width:width])
            : kMCFallbackRowHeight;
        accum += h;
        _rowOffsets[i + 1] = accum;
    }

    [self _updateDocumentFrameAndOrigin];
}

- (void)_updateDocumentFrameAndOrigin {
    CGFloat width = [self _viewportWidth];
    CGFloat viewH = [self _viewportHeight];
    CGFloat rowsTotalH = [self _totalRowsHeight];
    CGFloat contentTotalH = _topInset + rowsTotalH + _bottomInset;
    CGFloat docH = MAX(viewH, contentTotalH);

    if (_bottomPinned && contentTotalH < viewH) {
        _contentOriginY = MAX(_topInset, viewH - _bottomInset - rowsTotalH);
    } else {
        _contentOriginY = _topInset;
    }

    CGRect nextFrame = CGRectMake(0.0, 0.0, width, docH);
    if (!CGRectEqualToRect(_documentView.frame, nextFrame)) {
        _documentView.frame = nextFrame;
    }
}

- (CGRect)rectForRowAtIndex:(NSUInteger)index {
    if (index >= _rowCount) return CGRectZero;
    CGFloat width = [self _viewportWidth];
    return CGRectMake(0.0,
                      _contentOriginY + [self _offsetForRowAtIndex:index],
                      width,
                      [self _heightForRowAtIndex:index]);
}

// Smallest index i where row bottom > relMinY.
- (NSUInteger)_firstRowIndexForMinY:(CGFloat)relMinY {
    if (_rowCount == 0) return 0;
    if (relMinY <= 0.0) return 0;
    if (_fixedRowHeight > 0.0) {
        NSUInteger idx = (NSUInteger)floor(relMinY / _fixedRowHeight);
        return MIN(_rowCount, idx);
    }
    if (!_rowOffsets) return 0;
    NSUInteger lo = 0;
    NSUInteger hi = _rowCount;
    while (lo < hi) {
        NSUInteger mid = lo + ((hi - lo) >> 1);
        if (_rowOffsets[mid + 1] <= relMinY) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo;
}

// Largest index i where row top < relMaxY.
- (NSUInteger)_lastRowIndexForMaxY:(CGFloat)relMaxY {
    if (_rowCount == 0 || relMaxY <= 0.0) return NSNotFound;
    if (_fixedRowHeight > 0.0) {
        double raw = ceil(relMaxY / _fixedRowHeight);
        if (raw <= 0.0) return NSNotFound;
        NSUInteger idx = (NSUInteger)raw - 1;
        return MIN(_rowCount - 1, idx);
    }
    if (!_rowOffsets) return NSNotFound;
    NSUInteger lo = 0;
    NSUInteger hi = _rowCount;
    while (lo < hi) {
        NSUInteger mid = lo + ((hi - lo) >> 1);
        if (_rowOffsets[mid] < relMaxY) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return (lo == 0) ? NSNotFound : (lo - 1);
}

- (NSUInteger)_rowIndexAtDocumentY:(CGFloat)docY {
    if (_rowCount == 0) return NSNotFound;
    CGFloat relY = docY - _contentOriginY;
    CGFloat totalH = [self _totalRowsHeight];
    if (relY < 0.0 || relY >= totalH) return NSNotFound;

    if (_fixedRowHeight > 0.0) {
        NSUInteger idx = (NSUInteger)floor(relY / _fixedRowHeight);
        return (idx < _rowCount) ? idx : NSNotFound;
    }
    if (!_rowOffsets) return NSNotFound;

    NSUInteger lo = 0;
    NSUInteger hi = _rowCount - 1;
    while (lo <= hi) {
        NSUInteger mid = lo + ((hi - lo) >> 1);
        if (relY < _rowOffsets[mid]) {
            if (mid == 0) return NSNotFound;
            hi = mid - 1;
        } else if (relY >= _rowOffsets[mid + 1]) {
            lo = mid + 1;
        } else {
            return mid;
        }
    }
    return NSNotFound;
}

#pragma mark - Pool & Keyed Diff Virtualization

- (NSString *)_keyForRowAtIndex:(NSUInteger)index dataSource:(id<MCVirtualListDataSource>)ds {
    NSString *key = [ds listView:self keyForRowAtIndex:index];
    return key.length ? key : [NSString stringWithFormat:@"#row-%lu", (unsigned long)index];
}

- (nullable __kindof MCVirtualListRowView *)visibleRowAtIndex:(NSUInteger)index {
    if (index >= _rowCount || _activeByKey.count == 0) return nil;
    id<MCVirtualListDataSource> ds = _dataSource;
    if (ds) {
        NSString *key = [self _keyForRowAtIndex:index dataSource:ds];
        MCVirtualListRowView *direct = _activeByKey[key];
        if (direct && direct.rowIndex == index) {
            return direct;
        }
    }
    for (MCVirtualListRowView *row in _activeByKey.allValues) {
        if (row.rowIndex == index) return row;
    }
    return nil;
}

- (void)_recycleRow:(MCVirtualListRowView *)row {
    if (!row) return;
    [row prepareForReuse];
    MCReleaseViewImages(row);
    if (_pool.count < _maxPoolSize) {
        row.hidden = YES;
        [_pool addObject:row];
    } else {
        [row removeFromSuperview];
    }
}

- (void)_recycleAllActiveRows {
    if (_activeByKey.count == 0) return;
    NSArray<MCVirtualListRowView *> *rows = [_activeByKey.allValues copy];
    [_activeByKey removeAllObjects];
    for (MCVirtualListRowView *row in rows) {
        [self _recycleRow:row];
    }
}

- (nullable MCVirtualListRowView *)_dequeuePooledRow {
    if (_pool.count == 0) return nil;
    MCVirtualListRowView *row = _pool.lastObject;
    [_pool removeLastObject];
    MCMarkNeedsDisplayRecursively(row);
    return row;
}

- (void)_layoutVisibleRowsRebindingExisting:(BOOL)rebindExisting {
    id<MCVirtualListDataSource> ds = _dataSource;
    if (!ds || _rowCount == 0) {
        [self _recycleAllActiveRows];
        return;
    }

    CGRect vis = _scrollView.contentView.bounds;
    CGFloat overscan = MAX(0.0, _overscan);
    CGFloat relMinY = vis.origin.y - overscan - _contentOriginY;
    CGFloat relMaxY = CGRectGetMaxY(vis) + overscan - _contentOriginY;

    NSUInteger firstIdx = [self _firstRowIndexForMinY:relMinY];
    NSUInteger lastIdx = [self _lastRowIndexForMaxY:relMaxY];
    BOOL hasRange = (firstIdx < _rowCount && lastIdx != NSNotFound && firstIdx <= lastIdx);

    if (!hasRange) {
        [self _recycleAllActiveRows];
        return;
    }

    NSUInteger span = lastIdx - firstIdx + 1;
    NSMutableArray<NSString *> *rangeKeys = [NSMutableArray arrayWithCapacity:span];
    NSMutableSet<NSString *> *wantedKeySet = [NSMutableSet setWithCapacity:span];
    for (NSUInteger idx = firstIdx; idx <= lastIdx; idx++) {
        NSString *key = [self _keyForRowAtIndex:idx dataSource:ds];
        if ([wantedKeySet containsObject:key]) {
            key = [NSString stringWithFormat:@"%@#%lu", key, (unsigned long)idx];
        }
        [wantedKeySet addObject:key];
        [rangeKeys addObject:key];
    }

    // 1. Recycle rows whose key left the visible + overscan window.
    NSMutableArray<NSString *> *toRecycle = nil;
    for (NSString *activeKey in _activeByKey) {
        if (![wantedKeySet containsObject:activeKey]) {
            if (!toRecycle) toRecycle = [NSMutableArray array];
            [toRecycle addObject:activeKey];
        }
    }
    for (NSString *staleKey in toRecycle) {
        MCVirtualListRowView *row = _activeByKey[staleKey];
        [_activeByKey removeObjectForKey:staleKey];
        [self _recycleRow:row];
    }

    // 2. Keep still-visible keys mounted (rebinding in place on reload) and mount newly visible keys.
    for (NSUInteger offset = 0; offset < span; offset++) {
        NSUInteger idx = firstIdx + offset;
        NSString *key = rangeKeys[offset];
        CGRect rowRect = [self rectForRowAtIndex:idx];
        BOOL isSel = ((NSInteger)idx == _selectedIndex);
        BOOL isHov = ((NSInteger)idx == _hoveredIndex);

        MCVirtualListRowView *existing = _activeByKey[key];
        if (existing) {
            MCVirtualListRowView *row = existing;
            if (rebindExisting) {
                MCVirtualListRowView *updated = [ds listView:self viewForRowAtIndex:idx reusedView:existing];
                if (updated && updated != existing) {
                    [self _recycleRow:existing];
                    if (updated.superview != _documentView) {
                        [_documentView addSubview:updated];
                    }
                    _activeByKey[key] = updated;
                    row = updated;
                }
            }
            row.rowIndex = idx;
            row.rowKey = key;
            row.selected = isSel;
            row.hovered = isHov;
            if (!CGRectEqualToRect(row.frame, rowRect)) {
                row.frame = rowRect;
            }
            if (row.hidden) {
                row.hidden = NO;
            }
        } else {
            MCVirtualListRowView *reused = [self _dequeuePooledRow];
            MCVirtualListRowView *row = [ds listView:self viewForRowAtIndex:idx reusedView:reused];
            if (reused && row != reused) {
                MCReleaseViewImages(reused);
                [reused removeFromSuperview];
            }
            if (!row) continue;

            row.rowIndex = idx;
            row.rowKey = key;
            row.selected = isSel;
            row.hovered = isHov;
            row.frame = rowRect;
            row.hidden = NO;
            if (row.superview != _documentView) {
                [_documentView addSubview:row];
            }
            _activeByKey[key] = row;
        }
    }
}

#pragma mark - Reload & Scroll Preservation

- (void)reloadData {
    _suppressScrollCallbacks = YES;
    [self _remeasureAllRows];
    if (_hoveredIndex >= (NSInteger)_rowCount) {
        _hoveredIndex = -1;
    }

    CGFloat maxY = MAX(0.0, _documentView.frame.size.height - _scrollView.contentView.bounds.size.height);
    NSPoint origin = _scrollView.contentView.bounds.origin;
    if (origin.y > maxY) {
        [_scrollView.contentView scrollToPoint:NSMakePoint(0.0, maxY)];
        [_scrollView reflectScrolledClipView:_scrollView.contentView];
    }

    [self _layoutVisibleRowsRebindingExisting:YES];
    _nearTopLatched = (_scrollView.contentView.bounds.origin.y <= kMCReachTopThreshold);
    _wasNearBottom = self.isNearBottom;
    _suppressScrollCallbacks = NO;
    [self _notifyScrollPositionIfNeeded];
}

- (void)_reloadDataPreservingPositionPinnedToBottom:(BOOL)pinToBottom {
    CGRect oldVis = _scrollView.contentView.bounds;

    _suppressScrollCallbacks = YES;
    [self _remeasureAllRows];
    if (_hoveredIndex >= (NSInteger)_rowCount) {
        _hoveredIndex = -1;
    }

    CGFloat maxScrollY = MAX(0.0, _documentView.frame.size.height - _scrollView.contentView.bounds.size.height);
    CGFloat targetY = pinToBottom
        ? maxScrollY
        : MIN(maxScrollY, MAX(0.0, oldVis.origin.y));

    [_scrollView.contentView scrollToPoint:NSMakePoint(0.0, targetY)];
    [_scrollView reflectScrolledClipView:_scrollView.contentView];

    [self _layoutVisibleRowsRebindingExisting:YES];
    _nearTopLatched = (targetY <= kMCReachTopThreshold);
    _wasNearBottom = self.isNearBottom;
    _suppressScrollCallbacks = NO;
    [self _notifyScrollPositionIfNeeded];
}

- (void)reloadDataPreservingBottomOffset {
    BOOL wasNearBottom = self.isNearBottom;
    [self _reloadDataPreservingPositionPinnedToBottom:wasNearBottom];
}

- (void)reloadDataPreservingTopAnchorAfterPrependingCount:(NSUInteger)prependedCount {
    CGFloat oldScrollY = _scrollView.contentView.bounds.origin.y;
    CGFloat oldContentOriginY = _contentOriginY;
    CGFloat oldAnchorHeight = (_rowCount > 0) ? [self _heightForRowAtIndex:0] : 0.0;
    NSInteger oldHovered = _hoveredIndex;

    _suppressScrollCallbacks = YES;
    _hoveredIndex = (oldHovered >= 0) ? (oldHovered + (NSInteger)prependedCount) : -1;
    [self _remeasureAllRows];
    if (_hoveredIndex >= (NSInteger)_rowCount) {
        _hoveredIndex = -1;
    }

    CGFloat targetY = oldScrollY;
    if (prependedCount > 0 && _rowCount > 0) {
        NSUInteger clamped = MIN(prependedCount, _rowCount);
        CGFloat addedHeight = [self _offsetForRowAtIndex:clamped];
        CGFloat anchorHeightDelta = 0.0;
        if (oldAnchorHeight > 0.0 && clamped < _rowCount) {
            anchorHeightDelta = oldAnchorHeight - [self _heightForRowAtIndex:clamped];
        }
        CGFloat deltaY = (_contentOriginY + addedHeight - anchorHeightDelta) - oldContentOriginY;
        CGFloat maxScrollY = MAX(0.0, _documentView.frame.size.height - _scrollView.contentView.bounds.size.height);
        targetY = MIN(maxScrollY, MAX(0.0, oldScrollY + deltaY));
        [_scrollView.contentView scrollToPoint:NSMakePoint(0.0, targetY)];
        [_scrollView reflectScrolledClipView:_scrollView.contentView];
    }

    [self _layoutVisibleRowsRebindingExisting:YES];
    _nearTopLatched = (targetY <= kMCReachTopThreshold);
    _wasNearBottom = self.isNearBottom;
    _suppressScrollCallbacks = NO;
    [self _notifyScrollPositionIfNeeded];
}

- (void)reloadRowAtIndex:(NSUInteger)index {
    id<MCVirtualListDataSource> ds = _dataSource;
    if (!ds || index >= _rowCount) return;

    CGFloat delta = 0.0;
    BOOL keepBottom = (_bottomPinned && _wasNearBottom);

    if (_fixedRowHeight <= 0.0 && _rowOffsets) {
        CGFloat width = [self _viewportWidth];
        CGFloat oldH = _rowOffsets[index + 1] - _rowOffsets[index];
        CGFloat newH = [ds respondsToSelector:@selector(listView:heightForRowAtIndex:width:)]
            ? MAX(1.0, [ds listView:self heightForRowAtIndex:index width:width])
            : kMCFallbackRowHeight;
        delta = newH - oldH;

        if (fabs(delta) >= 0.01) {
            for (NSUInteger i = index + 1; i <= _rowCount; i++) {
                _rowOffsets[i] += delta;
            }
            [self _updateDocumentFrameAndOrigin];

            CGFloat maxY = MAX(0.0, _documentView.frame.size.height - _scrollView.contentView.bounds.size.height);
            CGFloat curY = _scrollView.contentView.bounds.origin.y;
            if (keepBottom) {
                _suppressScrollCallbacks = YES;
                [_scrollView.contentView scrollToPoint:NSMakePoint(0.0, maxY)];
                [_scrollView reflectScrolledClipView:_scrollView.contentView];
                _suppressScrollCallbacks = NO;
                _wasNearBottom = YES;
            } else if (curY > maxY || curY < 0.0) {
                CGFloat clampedY = MIN(maxY, MAX(0.0, curY));
                _suppressScrollCallbacks = YES;
                [_scrollView.contentView scrollToPoint:NSMakePoint(0.0, clampedY)];
                [_scrollView reflectScrolledClipView:_scrollView.contentView];
                _suppressScrollCallbacks = NO;
                _wasNearBottom = self.isNearBottom;
            }
        }
    }

    MCVirtualListRowView *existing = [self visibleRowAtIndex:index];
    if (existing) {
        NSString *oldKey = existing.rowKey;
        NSString *newKey = [self _keyForRowAtIndex:index dataSource:ds];
        MCVirtualListRowView *updated = [ds listView:self viewForRowAtIndex:index reusedView:existing];
        if (updated) {
            if (updated != existing) {
                if (oldKey.length && _activeByKey[oldKey] == existing) {
                    [_activeByKey removeObjectForKey:oldKey];
                }
                [self _recycleRow:existing];
                if (updated.superview != _documentView) {
                    [_documentView addSubview:updated];
                }
                _activeByKey[newKey] = updated;
            } else if (![oldKey isEqualToString:newKey]) {
                if (oldKey.length && _activeByKey[oldKey] == existing) {
                    [_activeByKey removeObjectForKey:oldKey];
                }
                _activeByKey[newKey] = updated;
            }
            updated.rowIndex = index;
            updated.rowKey = newKey;
            updated.selected = ((NSInteger)index == _selectedIndex);
            updated.hovered = ((NSInteger)index == _hoveredIndex);
            updated.frame = [self rectForRowAtIndex:index];
            updated.hidden = NO;
            [updated setNeedsDisplay:YES];
        }
    }

    if (fabs(delta) >= 0.01) {
        [self _layoutVisibleRowsRebindingExisting:NO];
        [self _notifyScrollPositionIfNeeded];
    }
}

- (void)refreshKeys:(NSSet<NSString *> *)keys {
    id<MCVirtualListDataSource> ds = _dataSource;
    if (!ds || !keys.count || !_activeByKey.count) return;

    for (NSString *key in keys) {
        MCVirtualListRowView *row = _activeByKey[key];
        if (!row || row.rowIndex >= _rowCount) continue;
        NSUInteger idx = row.rowIndex;
        MCVirtualListRowView *updated = [ds listView:self viewForRowAtIndex:idx reusedView:row];
        if (updated && updated != row) {
            [self _recycleRow:row];
            if (updated.superview != _documentView) {
                [_documentView addSubview:updated];
            }
            _activeByKey[key] = updated;
            row = updated;
        }
        row.rowIndex = idx;
        row.rowKey = key;
        row.selected = ((NSInteger)idx == _selectedIndex);
        row.hovered = ((NSInteger)idx == _hoveredIndex);
        row.frame = [self rectForRowAtIndex:idx];
        [row setNeedsDisplay:YES];
    }
}

#pragma mark - Programmatic Scrolling

- (void)scrollToRowAtIndex:(NSUInteger)index animated:(BOOL)animated {
    if (index >= _rowCount) return;

    CGRect rowRect = [self rectForRowAtIndex:index];
    CGRect vis = _scrollView.contentView.bounds;
    CGFloat maxY = MAX(0.0, _documentView.frame.size.height - vis.size.height);
    CGFloat targetY = vis.origin.y;

    if (CGRectGetMinY(rowRect) < CGRectGetMinY(vis) || CGRectGetMaxY(rowRect) > CGRectGetMaxY(vis)) {
        targetY = CGRectGetMidY(rowRect) - vis.size.height * 0.5;
    }
    targetY = MIN(maxY, MAX(0.0, targetY));

    [self _scrollToY:targetY animated:animated];
}

- (void)scrollToBottomAnimated:(BOOL)animated {
    CGFloat maxY = MAX(0.0, _documentView.frame.size.height - _scrollView.contentView.bounds.size.height);
    [self _scrollToY:maxY animated:animated];
}

- (void)revealIndex:(NSUInteger)index {
    if (index >= _rowCount) return;
    CGRect rowRect = [self rectForRowAtIndex:index];
    CGRect vis = _scrollView.contentView.bounds;
    if (CGRectIsEmpty(rowRect) || CGRectIsEmpty(vis)) return;

    CGFloat y = vis.origin.y;
    if (CGRectGetMinY(rowRect) < CGRectGetMinY(vis)) {
        y = CGRectGetMinY(rowRect) - _topInset;
    } else if (CGRectGetMaxY(rowRect) > CGRectGetMaxY(vis)) {
        y = CGRectGetMaxY(rowRect) - vis.size.height + _bottomInset;
    } else {
        return;
    }
    CGFloat maxY = MAX(0.0, _documentView.frame.size.height - vis.size.height);
    y = MIN(maxY, MAX(0.0, y));
    [self _scrollToY:y animated:NO];
}

- (void)_scrollToY:(CGFloat)targetY animated:(BOOL)animated {
    if (animated && self.window) {
        _programmaticScrollInFlight++;
        __weak MCVirtualListView *weakSelf = self;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.20;
            [self->_scrollView.contentView.animator setBoundsOrigin:NSMakePoint(0.0, targetY)];
        } completionHandler:^{
            MCVirtualListView *strongSelf = weakSelf;
            if (!strongSelf) return;
            if (strongSelf->_programmaticScrollInFlight > 0) {
                strongSelf->_programmaticScrollInFlight--;
            }
            [strongSelf->_scrollView reflectScrolledClipView:strongSelf->_scrollView.contentView];
            [strongSelf _layoutVisibleRowsRebindingExisting:NO];
            strongSelf->_nearTopLatched = (strongSelf->_scrollView.contentView.bounds.origin.y <= kMCReachTopThreshold);
            strongSelf->_wasNearBottom = strongSelf.isNearBottom;
            [strongSelf _notifyScrollPositionIfNeeded];
        }];
    } else {
        _suppressScrollCallbacks = YES;
        [_scrollView.contentView scrollToPoint:NSMakePoint(0.0, targetY)];
        [_scrollView reflectScrolledClipView:_scrollView.contentView];
        [self _layoutVisibleRowsRebindingExisting:NO];
        _nearTopLatched = (targetY <= kMCReachTopThreshold);
        _wasNearBottom = self.isNearBottom;
        _suppressScrollCallbacks = NO;
        [self _notifyScrollPositionIfNeeded];
    }
}

- (void)releaseRowResources {
    for (MCVirtualListRowView *row in _activeByKey.allValues) {
        MCReleaseViewImages(row);
    }
    for (MCVirtualListRowView *row in _pool) {
        MCReleaseViewImages(row);
        [row removeFromSuperview];
    }
    [_pool removeAllObjects];
}

#pragma mark - Scroll & Resize Handling

- (void)_notifyScrollPositionIfNeeded {
    BOOL nearBottom = self.isNearBottom;
    if (!_hasNotifiedScrollPos || nearBottom != _lastNotifiedNearBottom) {
        _hasNotifiedScrollPos = YES;
        _lastNotifiedNearBottom = nearBottom;
        if (_onScrollPositionChange) {
            _onScrollPositionChange(nearBottom);
        }
    }
}

- (void)_clipViewBoundsDidChange:(NSNotification *)note {
    if (_suppressScrollCallbacks) return;
    [self _layoutVisibleRowsRebindingExisting:NO];
    if (_programmaticScrollInFlight > 0) return;

    _wasNearBottom = self.isNearBottom;
    [self _notifyScrollPositionIfNeeded];

    CGFloat scrollY = _scrollView.contentView.bounds.origin.y;
    if (scrollY <= kMCReachTopThreshold && _rowCount > 0) {
        if (!_nearTopLatched) {
            _nearTopLatched = YES;
            if (_onReachTop) {
                _onReachTop();
            }
        }
    } else if (scrollY > kMCReachTopRearmThreshold) {
        _nearTopLatched = NO;
    }
}

- (void)_clipViewFrameDidChange:(NSNotification *)note {
    CGFloat width = [self _viewportWidth];
    BOOL pinnedToBottom = (_bottomPinned && _wasNearBottom);
    if (_fixedRowHeight <= 0.0 && fabs(width - _lastMeasuredWidth) >= 0.5 && _rowCount > 0) {
        if (_bottomPinned) {
            [self _reloadDataPreservingPositionPinnedToBottom:pinnedToBottom];
        } else {
            [self reloadData];
        }
    } else {
        [self _updateDocumentFrameAndOrigin];
        CGFloat maxY = MAX(0.0, _documentView.frame.size.height - _scrollView.contentView.bounds.size.height);
        if (pinnedToBottom) {
            _suppressScrollCallbacks = YES;
            [_scrollView.contentView scrollToPoint:NSMakePoint(0.0, maxY)];
            [_scrollView reflectScrolledClipView:_scrollView.contentView];
            _suppressScrollCallbacks = NO;
            _wasNearBottom = YES;
        } else {
            CGFloat curY = _scrollView.contentView.bounds.origin.y;
            if (curY > maxY) {
                _suppressScrollCallbacks = YES;
                [_scrollView.contentView scrollToPoint:NSMakePoint(0.0, maxY)];
                [_scrollView reflectScrolledClipView:_scrollView.contentView];
                _suppressScrollCallbacks = NO;
            }
            _wasNearBottom = self.isNearBottom;
        }
        [self _layoutVisibleRowsRebindingExisting:NO];
        [self _notifyScrollPositionIfNeeded];
    }
}

#pragma mark - Interaction (Click, Double-Click, Hover, Context Menu)

- (void)_setHoveredIndex:(NSInteger)nextIdx {
    if (_hoveredIndex == nextIdx) return;
    NSInteger oldIdx = _hoveredIndex;
    _hoveredIndex = nextIdx;
    if (oldIdx >= 0) {
        MCVirtualListRowView *oldRow = [self visibleRowAtIndex:(NSUInteger)oldIdx];
        if (oldRow) oldRow.hovered = NO;
    }
    if (nextIdx >= 0) {
        MCVirtualListRowView *newRow = [self visibleRowAtIndex:(NSUInteger)nextIdx];
        if (newRow) newRow.hovered = YES;
    }
}

- (void)_refreshHoverFromPointer {
    if (_holdsHover || !self.window) return;
    NSPoint winPt = self.window.mouseLocationOutsideOfEventStream;
    NSPoint clipPt = [_scrollView.contentView convertPoint:winPt fromView:nil];
    if (!NSPointInRect(clipPt, _scrollView.contentView.bounds)) {
        [self _setHoveredIndex:-1];
        return;
    }
    NSPoint docPt = [_documentView convertPoint:winPt fromView:nil];
    NSUInteger idx = [self _rowIndexAtDocumentY:docPt.y];
    [self _setHoveredIndex:(idx == NSNotFound) ? -1 : (NSInteger)idx];
}

- (void)_handleDocumentMouseDown:(NSEvent *)event {
    NSPoint p = [_documentView convertPoint:event.locationInWindow fromView:nil];
    NSUInteger idx = [self _rowIndexAtDocumentY:p.y];
    if (idx == NSNotFound) return;

    BOOL changed = ((NSInteger)idx != _selectedIndex);
    [self syncSelectedIndexWithoutCallback:(NSInteger)idx];

    id<MCVirtualListDataSource> ds = _dataSource;
    if ((changed || _notifySelectionOnReclick) && [ds respondsToSelector:@selector(listView:didSelectIndex:)]) {
        [ds listView:self didSelectIndex:idx];
    }
    if (event.clickCount >= 2 && [ds respondsToSelector:@selector(listView:didActivateIndex:)]) {
        [ds listView:self didActivateIndex:idx];
    }
}

- (void)_handleDocumentMouseMoved:(NSEvent *)event {
    if (_holdsHover) return;
    NSPoint p = [_documentView convertPoint:event.locationInWindow fromView:nil];
    NSUInteger idx = [self _rowIndexAtDocumentY:p.y];
    [self _setHoveredIndex:(idx == NSNotFound) ? -1 : (NSInteger)idx];
}

- (void)_handleDocumentMouseExited {
    if (_holdsHover) return;
    [self _setHoveredIndex:-1];
}

- (nullable NSMenu *)_contextMenuForEvent:(NSEvent *)event {
    id<MCVirtualListDataSource> ds = _dataSource;
    if (![ds respondsToSelector:@selector(listView:contextMenuForIndex:)]) {
        return nil;
    }
    NSPoint p = [_documentView convertPoint:event.locationInWindow fromView:nil];
    NSUInteger idx = [self _rowIndexAtDocumentY:p.y];
    if (idx == NSNotFound) return nil;
    return [ds listView:self contextMenuForIndex:idx];
}

@end
