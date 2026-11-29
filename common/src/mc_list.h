// Keyed virtualized list view with fixed- or variable-height geometry, tight pool, and recycle hygiene.
#import <AppKit/AppKit.h>

#import "mc_view.h"

NS_ASSUME_NONNULL_BEGIN

@class MCVirtualListView;

/// Base row view inheriting MCDrawnView so offscreen/pooled rows drop backing layers automatically.
@interface MCVirtualListRowView : MCDrawnView
@property (nonatomic) NSUInteger rowIndex;
@property (nonatomic, copy) NSString *rowKey;
@property (nonatomic) BOOL selected;
@property (nonatomic) BOOL hovered;

/// Called before returning the row to the reuse pool.
- (void)prepareForReuse;
/// Subclasses override to release decoded CGImageRef handles and transient caches.
- (void)releaseImages;
@end

@protocol MCVirtualListDataSource <NSObject>
- (NSUInteger)numberOfRowsInListView:(MCVirtualListView *)listView;
- (NSString *)listView:(MCVirtualListView *)listView keyForRowAtIndex:(NSUInteger)index;
- (MCVirtualListRowView *)listView:(MCVirtualListView *)listView
                 viewForRowAtIndex:(NSUInteger)index
                        reusedView:(nullable MCVirtualListRowView *)reusedView;
@optional
/// Required when `fixedRowHeight <= 0`. Ignored when `fixedRowHeight > 0`.
- (CGFloat)listView:(MCVirtualListView *)listView heightForRowAtIndex:(NSUInteger)index width:(CGFloat)width;
- (void)listView:(MCVirtualListView *)listView didSelectIndex:(NSUInteger)index;
- (void)listView:(MCVirtualListView *)listView didActivateIndex:(NSUInteger)index;
- (nullable NSMenu *)listView:(MCVirtualListView *)listView contextMenuForIndex:(NSUInteger)index;
@end

@interface MCVirtualListView : NSView
@property (nonatomic, weak, nullable) id<MCVirtualListDataSource> dataSource;
@property (nonatomic, readonly) NSScrollView *scrollView;
@property (nonatomic, readonly) NSView *documentView;

/// When > 0, skips heap prefix-sum allocation and uses O(1) uniform row geometry.
@property (nonatomic) CGFloat fixedRowHeight;
@property (nonatomic) NSInteger selectedIndex;
@property (nonatomic, readonly) NSInteger hoveredIndex;
@property (nonatomic) BOOL notifySelectionOnReclick;
/// While YES, pointer movement does not change hover (e.g. while a context menu is open).
@property (nonatomic) BOOL holdsHover;
/// When YES, short content pins to the bottom and near-bottom reloads stay pinned.
@property (nonatomic) BOOL bottomPinned;
@property (nonatomic) CGFloat topInset;
@property (nonatomic) CGFloat bottomInset;
/// Extra vertical pixels mounted above and below the viewport (default 160 pt).
@property (nonatomic) CGFloat overscan;
/// Maximum number of hidden pooled rows kept for reuse (default 8).
@property (nonatomic) NSUInteger maxPoolSize;

@property (nonatomic, readonly) BOOL isNearBottom;
@property (nonatomic, readonly) NSUInteger visibleRowCount;
@property (nonatomic, readonly) NSUInteger pooledRowCount;

/// Fires when scrollY <= 60 pt (re-arms once scrollY > 100 pt).
@property (nonatomic, copy, nullable) void (^onReachTop)(void);
/// Fires whenever `isNearBottom` transitions.
@property (nonatomic, copy, nullable) void (^onScrollPositionChange)(BOOL isNearBottom);

- (void)reloadData;
- (void)reloadDataPreservingBottomOffset;
- (void)reloadDataPreservingTopAnchorAfterPrependingCount:(NSUInteger)prependedCount;
- (void)reloadRowAtIndex:(NSUInteger)index;
/// Rebinds mounted rows matching `keys` in place without remeasuring.
- (void)refreshKeys:(NSSet<NSString *> *)keys;
- (void)syncSelectedIndexWithoutCallback:(NSInteger)index;
- (void)scrollToRowAtIndex:(NSUInteger)index animated:(BOOL)animated;
- (void)scrollToBottomAnimated:(BOOL)animated;
/// Scrolls the minimal distance required to bring `index` fully inside the viewport.
- (void)revealIndex:(NSUInteger)index;
- (nullable __kindof MCVirtualListRowView *)visibleRowAtIndex:(NSUInteger)index;
- (CGRect)rectForRowAtIndex:(NSUInteger)index;
/// Releases decoded images/layer contents on mounted rows and drains the hidden reuse pool.
- (void)releaseRowResources;
@end

NS_ASSUME_NONNULL_END
