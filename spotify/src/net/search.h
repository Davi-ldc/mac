// Always-active global search controller: <1 ms local library results + 80 ms debounced searchDesktop
// with generation counter, 16-entry in-memory LRU cache, and immediate cancellation of stale requests.
#import <Foundation/Foundation.h>

#import "model/search.h"
#import "net/client.h"
#import "store/store.h"

NS_ASSUME_NONNULL_BEGIN

@class SPSearchController;

@protocol SPSearchControllerDelegate <NSObject>
- (void)searchController:(SPSearchController *)controller didUpdateResults:(SPSearchResults *)results;
@optional
- (void)searchController:(SPSearchController *)controller didFailRemoteWithError:(NSError *)error forQuery:(NSString *)query;
@end

@interface SPSearchController : NSObject
@property (nonatomic, weak, nullable) id<SPSearchControllerDelegate> delegate;
@property (nonatomic, readonly, copy) NSString *currentQuery;
@property (nonatomic, readonly, nullable) SPSearchResults *currentResults;
@property (nonatomic, readonly) uint64_t generation;
@property (nonatomic, readonly) NSUInteger cacheEntryCount;
/// YES while a debounce timer or remote searchDesktop request is in flight for the current query.
@property (nonatomic, readonly) BOOL isRemoteSearchPending;
/// Default 0.080 (80 ms).
@property (nonatomic) NSTimeInterval debounceInterval;
@property (nonatomic) NSInteger remoteLimit;

- (instancetype)initWithStore:(SPStore *)store client:(SPNetClient *)client NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Called on every keystroke. Publishes local results immediately (<1 ms), cancels stale in-flight tasks,
/// and schedules debounced `searchDesktop` without persisting ephemeral hits to SQLite.
- (void)updateQuery:(NSString *)query;

/// Called on Enter/Submit. Never cancels an in-flight request or restarts debounce for the same query;
/// flushes a pending debounce immediately if one is armed.
- (void)submitQuery:(NSString *)query;

/// Fetches the dedicated server-ranked category list (`searchTracks`/`searchAlbums`/`searchArtists`/`searchPlaylists`)
/// for the current query, merging the 30-item slice into `currentResults` and notifying the delegate.
- (void)fetchCategory:(SPSearchCategory)category;

/// Trims the in-memory LRU search cache to at most `maxEntries` most-recent queries.
- (void)trimCacheToCount:(NSUInteger)maxEntries;

/// Clears all entries from the in-memory LRU search cache.
- (void)clearCache;

/// Cancels any pending debounce timer and in-flight network requests.
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
