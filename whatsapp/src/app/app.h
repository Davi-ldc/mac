// Application delegate, pre-AppKit SQLite preload, native menu bar, Dock badge, and local notifications.
#import <AppKit/AppKit.h>

#import "data/store.h"
#import "data/sync.h"
#import "ui/shell.h"

NS_ASSUME_NONNULL_BEGIN

/// Stage T0 pre-AppKit loader: opens SQLite WAL + top 50 chats + allKV + active chat 40 messages while AppKit starts.
@interface WABootPreload : NSObject
+ (instancetype)startAsyncPreloadWithDatabaseURL:(NSURL *)url;
- (WAStore *)waitForStore;
@end

@interface WAAppDelegate : NSObject <NSApplicationDelegate, WAChangeObserver>
@property (nonatomic, readonly, nullable) WAStore *store;
@property (nonatomic, readonly, nullable) id<WAProtocolClient> protocolClient;
@property (nonatomic, readonly, nullable) WAShell *shell;

- (instancetype)initWithBootPreload:(WABootPreload *)preload NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
