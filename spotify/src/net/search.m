// Always-active global search controller: local-first + 80 ms debounced searchDesktop with cancellation,
// 16-entry / 60s in-memory LRU cache, and dedicated category fetching (`searchTracks`/`searchArtists`/`searchAlbums`/`searchPlaylists`).
#import "net/search.h"
#import "mc_mem.h"

static const NSUInteger kSPSearchCacheMaxEntries = 16;
static const NSTimeInterval kSPSearchCacheTTL = 60.0;

@interface SPSearchCacheEntry : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) SPSearchResults *results;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *fetchedCategories;
@property (nonatomic) BOOL hasDesktopResults;
@property (nonatomic) NSTimeInterval timestamp;
@end

@implementation SPSearchCacheEntry
@end

@implementation SPSearchController {
    SPStore *_store;
    SPNetClient *_client;
    MCCoalescedTimer *_debounceTimer;
    NSString *_pendingRemoteQuery;
    uint64_t _pendingRemoteGeneration;
    SPCancelToken *_desktopTask;
    SPCancelToken *_categoryTask;
    SPSearchResults *_localResults;
    SPSearchResults *_remoteResults;
    NSMutableSet<NSNumber *> *_fetchedCategories;
    BOOL _hasDesktopResults;
    BOOL _isRemoteSearchPending;
    NSMutableArray<SPSearchCacheEntry *> *_cache; // MRU at end
}

- (instancetype)initWithStore:(SPStore *)store client:(SPNetClient *)client {
    if (!(self = [super init])) return nil;
    _store = store;
    _client = client;
    _currentQuery = @"";
    _debounceInterval = 0.080;
    _remoteLimit = 10;
    _fetchedCategories = [NSMutableSet new];
    _cache = [NSMutableArray arrayWithCapacity:kSPSearchCacheMaxEntries];

    __weak typeof(self) weakSelf = self;
    _debounceTimer = [[MCCoalescedTimer alloc] initWithQueue:dispatch_get_main_queue()
                                                      leeway:0.005
                                                     handler:^{
        SPSearchController *s = weakSelf;
        if (!s) return;
        NSString *q = s->_pendingRemoteQuery;
        uint64_t gen = s->_pendingRemoteGeneration;
        s->_pendingRemoteQuery = nil;
        if (!q.length || s->_generation != gen) return;
        [s fireRemoteQuery:q generation:gen];
    }];
    return self;
}

- (void)dealloc {
    [_debounceTimer invalidate];
    _debounceTimer = nil;
    [self cancel];
}

- (NSUInteger)cacheEntryCount {
    return _cache.count;
}

- (BOOL)isRemoteSearchPending {
    return _isRemoteSearchPending;
}

- (void)cancelInFlight {
    [_debounceTimer cancel];
    _pendingRemoteQuery = nil;
    [_desktopTask cancel];
    _desktopTask = nil;
    [_categoryTask cancel];
    _categoryTask = nil;
    _isRemoteSearchPending = NO;
}

- (void)cancel {
    _generation++;
    [self cancelInFlight];
}

- (void)trimCacheToCount:(NSUInteger)maxEntries {
    while (_cache.count > maxEntries) {
        [_cache removeObjectAtIndex:0];
    }
}

- (void)clearCache {
    [_cache removeAllObjects];
}

- (NSString *)cacheKeyForQuery:(NSString *)query {
    return [NSString stringWithFormat:@"%ld:%@", (long)_remoteLimit, query.lowercaseString];
}

- (nullable SPSearchCacheEntry *)cachedEntryForQuery:(NSString *)query {
    if (!query.length) return nil;
    NSString *key = [self cacheKeyForQuery:query];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    for (NSInteger i = (NSInteger)_cache.count - 1; i >= 0; i--) {
        SPSearchCacheEntry *e = _cache[(NSUInteger)i];
        if (![e.key isEqualToString:key]) continue;
        if ((now - e.timestamp) > kSPSearchCacheTTL) {
            [_cache removeObjectAtIndex:(NSUInteger)i];
            return nil;
        }
        // Promote to MRU at end.
        if ((NSUInteger)i + 1 < _cache.count) {
            [_cache removeObjectAtIndex:(NSUInteger)i];
            [_cache addObject:e];
        }
        return e;
    }
    return nil;
}

- (void)storeCacheForQuery:(NSString *)query
                   results:(SPSearchResults *)results
         fetchedCategories:(nullable NSSet<NSNumber *> *)fetchedCategories
         hasDesktopResults:(BOOL)hasDesktopResults {
    if (!query.length || !results) return;
    NSString *key = [self cacheKeyForQuery:query];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    SPSearchCacheEntry *existing = nil;
    for (NSInteger i = (NSInteger)_cache.count - 1; i >= 0; i--) {
        if ([_cache[(NSUInteger)i].key isEqualToString:key]) {
            existing = _cache[(NSUInteger)i];
            [_cache removeObjectAtIndex:(NSUInteger)i];
            break;
        }
    }
    SPSearchCacheEntry *entry = existing ?: [SPSearchCacheEntry new];
    entry.key = key;
    entry.results = results;
    entry.fetchedCategories = fetchedCategories ? [fetchedCategories mutableCopy] : (entry.fetchedCategories ?: [NSMutableSet new]);
    entry.hasDesktopResults = hasDesktopResults;
    entry.timestamp = now;
    [_cache addObject:entry];
    [self trimCacheToCount:kSPSearchCacheMaxEntries];
}

- (void)publishMerged {
    if (!_localResults && !_remoteResults) return;
    NSString *activeQuery = _currentQuery ?: @"";
    SPSearchResults *baseLocal = _localResults ?: [[SPSearchResults alloc] initWithQuery:activeQuery
                                                                                 topHits:@[] tracks:@[] albums:@[] artists:@[] playlists:@[]
                                                                             tracksTotal:0 albumsTotal:0 artistsTotal:0 playlistsTotal:0
                                                                             suggestions:@[] isLocalOnly:YES];
    SPSearchResults *merged = [SPSearchResults mergedLocalResults:baseLocal
                                                    remoteResults:_remoteResults
                                                      suggestions:nil];
    if (![merged.query isEqualToString:activeQuery]) {
        merged = [[SPSearchResults alloc] initWithQuery:activeQuery
                                                topHits:merged.topHits
                                                 tracks:merged.tracks
                                                 albums:merged.albums
                                                artists:merged.artists
                                              playlists:merged.playlists
                                            tracksTotal:merged.tracksTotal
                                            albumsTotal:merged.albumsTotal
                                           artistsTotal:merged.artistsTotal
                                         playlistsTotal:merged.playlistsTotal
                                            suggestions:merged.suggestions
                                            isLocalOnly:merged.isLocalOnly];
    }
    _currentResults = merged;
    [_store.changes note:SPChangeSearch value:nil];
    [self.delegate searchController:self didUpdateResults:merged];
}

- (void)updateQuery:(NSString *)query {
    NSString *trimmed = [query ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _generation++;
    uint64_t gen = _generation;
    [self cancelInFlight];
    _currentQuery = [trimmed copy];
    _remoteResults = nil;
    _hasDesktopResults = NO;
    [_fetchedCategories removeAllObjects];

    if (!trimmed.length) {
        _localResults = [[SPSearchResults alloc] initWithQuery:@"" topHits:@[] tracks:@[] albums:@[] artists:@[] playlists:@[]
                                                   tracksTotal:0 albumsTotal:0 artistsTotal:0 playlistsTotal:0
                                                   suggestions:@[] isLocalOnly:YES];
        [self publishMerged];
        return;
    }

    // 0 ms cache hit for recently executed queries (only when full searchDesktop results were cached).
    SPSearchCacheEntry *cached = [self cachedEntryForQuery:trimmed];
    if (cached && cached.hasDesktopResults) {
        _localResults = nil;
        _remoteResults = cached.results;
        _hasDesktopResults = YES;
        [_fetchedCategories unionSet:cached.fetchedCategories];
        [self publishMerged];
        return;
    }

    // Immediate <1 ms local library preview before the remote request returns.
    _isRemoteSearchPending = (_client != nil);
    _localResults = [_store searchLocal:trimmed];
    [self publishMerged];

    if (!_client) return;

    if (_debounceInterval <= 0) {
        [self fireRemoteQuery:trimmed generation:gen];
        return;
    }
    _pendingRemoteQuery = [trimmed copy];
    _pendingRemoteGeneration = gen;
    [_debounceTimer scheduleAfter:_debounceInterval];
}

- (void)submitQuery:(NSString *)query {
    NSString *trimmed = [query ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) {
        [self updateQuery:@""];
        return;
    }

    if ([trimmed caseInsensitiveCompare:_currentQuery ?: @""] == NSOrderedSame) {
        if (_hasDesktopResults) {
            return;
        }
        if (_desktopTask != nil) {
            // Identical request already in-flight; keep it running without bumping generation.
            return;
        }
        if (_debounceTimer.isScheduled) {
            [_debounceTimer cancel];
            _pendingRemoteQuery = nil;
            if (_client) {
                _isRemoteSearchPending = YES;
                [self fireRemoteQuery:_currentQuery generation:_generation];
            } else {
                _isRemoteSearchPending = NO;
            }
            return;
        }
        if (_client) {
            _isRemoteSearchPending = YES;
            [self fireRemoteQuery:_currentQuery generation:_generation];
        }
        return;
    }

    _generation++;
    uint64_t gen = _generation;
    [self cancelInFlight];
    _currentQuery = [trimmed copy];
    _remoteResults = nil;
    _hasDesktopResults = NO;
    [_fetchedCategories removeAllObjects];

    SPSearchCacheEntry *cached = [self cachedEntryForQuery:trimmed];
    if (cached && cached.hasDesktopResults) {
        _localResults = nil;
        _remoteResults = cached.results;
        _hasDesktopResults = YES;
        _isRemoteSearchPending = NO;
        [_fetchedCategories unionSet:cached.fetchedCategories];
        [self publishMerged];
        return;
    }

    _isRemoteSearchPending = (_client != nil);
    _localResults = [_store searchLocal:trimmed];
    [self publishMerged];
    if (_client) {
        [self fireRemoteQuery:trimmed generation:gen];
    }
}

- (void)fireRemoteQuery:(NSString *)query generation:(uint64_t)gen {
    _isRemoteSearchPending = YES;
    __weak typeof(self) weakSelf = self;
    _desktopTask = [_client searchDesktop:query offset:0 limit:_remoteLimit completion:^(SPSearchResults *remote, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SPSearchController *strong = weakSelf;
            if (!strong || strong->_generation != gen) return;
            strong->_desktopTask = nil;
            strong->_isRemoteSearchPending = NO;
            if (err) {
                if ([strong.delegate respondsToSelector:@selector(searchController:didFailRemoteWithError:forQuery:)]) {
                    [strong.delegate searchController:strong didFailRemoteWithError:err forQuery:query];
                }
                return;
            }
            if (remote) {
                // Keep search hits in memory only (never bloat SQLite with ephemeral search responses).
                SPSearchResults *finalRemote = remote;
                if (strong->_fetchedCategories.count > 0 && strong->_remoteResults) {
                    SPSearchResults *prev = strong->_remoteResults;
                    BOOL keepT = [strong->_fetchedCategories containsObject:@(SPSearchCategoryTracks)];
                    BOOL keepA = [strong->_fetchedCategories containsObject:@(SPSearchCategoryAlbums)];
                    BOOL keepAr = [strong->_fetchedCategories containsObject:@(SPSearchCategoryArtists)];
                    BOOL keepPl = [strong->_fetchedCategories containsObject:@(SPSearchCategoryPlaylists)];
                    finalRemote = [[SPSearchResults alloc] initWithQuery:remote.query
                                                                 topHits:remote.topHits
                                                                  tracks:(keepT ? prev.tracks : remote.tracks)
                                                                  albums:(keepA ? prev.albums : remote.albums)
                                                                 artists:(keepAr ? prev.artists : remote.artists)
                                                               playlists:(keepPl ? prev.playlists : remote.playlists)
                                                             tracksTotal:(keepT ? prev.tracksTotal : remote.tracksTotal)
                                                             albumsTotal:(keepA ? prev.albumsTotal : remote.albumsTotal)
                                                            artistsTotal:(keepAr ? prev.artistsTotal : remote.artistsTotal)
                                                          playlistsTotal:(keepPl ? prev.playlistsTotal : remote.playlistsTotal)
                                                             suggestions:remote.suggestions
                                                             isLocalOnly:NO];
                }

                strong->_remoteResults = finalRemote;
                strong->_hasDesktopResults = YES;
                [strong storeCacheForQuery:query
                                   results:finalRemote
                         fetchedCategories:strong->_fetchedCategories
                         hasDesktopResults:YES];
                [strong publishMerged];
            } else {
                [strong publishMerged];
            }
        });
    }];
}

- (void)fetchCategory:(SPSearchCategory)category {
    NSString *query = _currentQuery;
    if (!query.length || !_client) return;
    if ([_fetchedCategories containsObject:@(category)]) return;

    [_categoryTask cancel];
    _categoryTask = nil;

    uint64_t gen = _generation;
    __weak typeof(self) weakSelf = self;
    _categoryTask = [_client searchCategory:category query:query offset:0 limit:30 completion:^(NSDictionary *json, NSError *err) {
        if (err || !json) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPSearchController *strong = weakSelf;
            if (!strong || strong->_generation != gen) return;
            strong->_categoryTask = nil;

            SPSearchResults *base = strong->_remoteResults;
            NSArray<SPTrack *> *tracks = base.tracks ?: @[];
            NSArray<SPAlbum *> *albums = base.albums ?: @[];
            NSArray<SPArtist *> *artists = base.artists ?: @[];
            NSArray<SPPlaylist *> *playlists = base.playlists ?: @[];
            NSInteger tTotal = base.tracksTotal;
            NSInteger aTotal = base.albumsTotal;
            NSInteger arTotal = base.artistsTotal;
            NSInteger plTotal = base.playlistsTotal;

            NSInteger pageTotal = 0;
            switch (category) {
                case SPSearchCategoryTracks: {
                    NSArray<SPTrack *> *page = [SPSearchResults tracksPageFromSearchJSON:json totalOut:&pageTotal sentOut:NULL];
                    tracks = page;
                    tTotal = MAX(pageTotal, (NSInteger)page.count);
                    break;
                }
                case SPSearchCategoryAlbums: {
                    NSArray<SPAlbum *> *page = [SPSearchResults albumsPageFromSearchJSON:json totalOut:&pageTotal sentOut:NULL];
                    albums = page;
                    aTotal = MAX(pageTotal, (NSInteger)page.count);
                    break;
                }
                case SPSearchCategoryArtists: {
                    NSArray<SPArtist *> *page = [SPSearchResults artistsPageFromSearchJSON:json totalOut:&pageTotal sentOut:NULL];
                    artists = page;
                    arTotal = MAX(pageTotal, (NSInteger)page.count);
                    break;
                }
                case SPSearchCategoryPlaylists: {
                    NSArray<SPPlaylist *> *page = [SPSearchResults playlistsPageFromSearchJSON:json totalOut:&pageTotal sentOut:NULL];
                    playlists = page;
                    plTotal = MAX(pageTotal, (NSInteger)page.count);
                    break;
                }
            }

            SPSearchResults *updated = [[SPSearchResults alloc] initWithQuery:query
                                                                      topHits:base.topHits ?: @[]
                                                                       tracks:tracks
                                                                       albums:albums
                                                                      artists:artists
                                                                    playlists:playlists
                                                                  tracksTotal:tTotal
                                                                  albumsTotal:aTotal
                                                                 artistsTotal:arTotal
                                                               playlistsTotal:plTotal
                                                                  suggestions:base.suggestions ?: @[]
                                                                  isLocalOnly:NO];
            [strong->_fetchedCategories addObject:@(category)];
            strong->_remoteResults = updated;
            [strong storeCacheForQuery:query
                               results:updated
                     fetchedCategories:strong->_fetchedCategories
                     hasDesktopResults:strong->_hasDesktopResults];
            [strong publishMerged];
        });
    }];
}

@end
