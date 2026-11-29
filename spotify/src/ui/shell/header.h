// Modular Liquid Glass top header bar for the detail column:
// Leading sidebar toggle + contextual Refresh/Locate + bold page title,
// centered Liquid Glass search capsule, and trailing contextual actions (+ / Sort) + <|> Back/Forward glass capsule.
#import <AppKit/AppKit.h>

#import "ui/kit/controls.h"
#import "ui/library/library.h"

NS_ASSUME_NONNULL_BEGIN

@interface SPHeaderBarView : NSView
@property (nonatomic, readonly) SPSearchField *searchField;
@property (nonatomic, copy) NSString *pageTitle;
@property (nonatomic) BOOL sidebarCollapsed;
@property (nonatomic) BOOL showLeadingAction;
@property (nonatomic) BOOL leadingIsScrollToCurrent;
@property (nonatomic) BOOL showNewPlaylist;
@property (nonatomic) BOOL showAlbumSort;
/// Share and More for the album, artist or playlist that is open.
@property (nonatomic) BOOL showEntityActions;
@property (nonatomic) SPAlbumSortOrder albumSortOrder;

@property (nonatomic, copy, nullable) void (^onToggleSidebar)(void);
@property (nonatomic, copy, nullable) void (^onLeadingAction)(void);
@property (nonatomic, copy, nullable) void (^onNewPlaylist)(void);
@property (nonatomic, copy, nullable) void (^onAlbumSortChanged)(SPAlbumSortOrder order);
@property (nonatomic, copy, nullable) void (^onShare)(NSView *anchor);
@property (nonatomic, copy, nullable) void (^onMore)(NSView *anchor);
@property (nonatomic, copy, nullable) void (^onGoBack)(void);
@property (nonatomic, copy, nullable) void (^onGoForward)(void);

- (void)setCanGoBack:(BOOL)canGoBack canGoForward:(BOOL)canGoForward;
@end

NS_ASSUME_NONNULL_END
