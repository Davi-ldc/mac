// Instant global search results view: <1 ms local matches, then the 80 ms debounced searchDesktop results in the same vertical lists.
#import <AppKit/AppKit.h>

#import "model/search.h"
#import "store/store.h"
#import "ui/kit/controls.h"
#import "ui/kit/nav.h"

NS_ASSUME_NONNULL_BEGIN

@interface SPSearchView : NSView <SPChangeObserver>
@property (nonatomic, weak, nullable) id<SPNavigator> navigator;
@property (nonatomic, strong, nullable) SPSearchResults *results;
@property (nonatomic) BOOL remoteSearchPending;
@property (nonatomic, readonly) BOOL isShowingSearchingState;
@property (nonatomic, readonly) BOOL isShowingNoResultsState;
@property (nonatomic, readonly) SPTrackListView *songsList;
@property (nonatomic, readonly) SPEntityListView *artistsList;
@property (nonatomic, readonly) SPEntityListView *albumsList;
@property (nonatomic, readonly) SPEntityListView *playlistsList;

- (instancetype)initWithFrame:(NSRect)frame store:(SPStore *)store navigator:(nullable id<SPNavigator>)navigator;
- (void)applyResults:(nullable SPSearchResults *)results;
- (void)applyResults:(nullable SPSearchResults *)results remotePending:(BOOL)remotePending;
@end

NS_ASSUME_NONNULL_END
