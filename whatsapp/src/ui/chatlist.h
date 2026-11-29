// Solid flush chat list sidebar with instant search, FTS5 message hits, filter pills, and virtualized rows.
#import <AppKit/AppKit.h>

#import "data/model.h"
#import "data/store.h"
#import "mc_list.h"
#import "ui/controls.h"
#import "ui/navigator.h"
#import "ui/search_field.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAChatListView : NSView <WAChangeObserver>
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic, readonly) WASearchField *searchField;
@property (nonatomic, readonly) WASegmentedControl *filterControl;
@property (nonatomic, readonly) MCVirtualListView *listView;
@property (nonatomic, readonly) WAButton *composeButton;
@property (nonatomic, readonly) WAButton *archivedBackButton;
@property (nonatomic) WAChatFilter activeFilter;
@property (nonatomic) BOOL archivedMode;
@property (nonatomic, readonly) NSArray<WAChat *> *displayedChats;
@property (nonatomic, readonly) NSArray<WASearchHit *> *searchHits;
@property (nonatomic, copy, nullable) NSString *selectedChatJID;
@property (nonatomic, copy, nullable) void (^onSelectSearchHit)(WASearchHit *hit);

/// Self-registers once as an observer of `store` and unregisters in `dealloc`.
- (instancetype)initWithFrame:(NSRect)frame
                        store:(WAStore *)store
                    navigator:(nullable id<WANavigator>)navigator
                hostedInGlass:(BOOL)hostedInGlass;

- (void)focusSearch;
- (void)setFilter:(WAChatFilter)filter;
- (void)reloadChats;
- (void)releaseRowResources;
- (void)resetForLogout;
@end

NS_ASSUME_NONNULL_END
