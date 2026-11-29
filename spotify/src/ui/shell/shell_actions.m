// SPShell section refresh, detail hydration, search wiring, playback actions, and library CRUD.
#import "ui/shell/shell_internal.h"
#import "audio/router.h"
#import "model/json.h"
#import "net/hashes.h"
#import "render/icons.h"
#import "render/images.h"
#import "theme/theme.h"
#import "ui/detail/detail.h"
#import "ui/home/home.h"
#import "ui/search/search.h"

@implementation SPShell (Actions)

- (SPRoute *)currentRoute { return _currentRoute; }
- (BOOL)canGoBack { return _backStack.count > 0; }
- (BOOL)canGoForward { return _forwardStack.count > 0; }
- (BOOL)queueDrawerOpen { return _inspectorOpen; }
- (BOOL)inspectorOpen { return _inspectorOpen; }

#pragma mark - Startpage Top Content (userTopContent Pathfinder Query)

- (void)requestTopContentForRange:(NSString *)rangeKey {
    if (!rangeKey.length || !_netClient) return;
    if (_topTracksCache[rangeKey] != nil && _topArtistsCache[rangeKey] != nil) {
        if ([_currentContentView isKindOfClass:SPHomeView.class]) {
            [(SPHomeView *)_currentContentView setTopTracks:_topTracksCache[rangeKey]
                                                 topArtists:_topArtistsCache[rangeKey]
                                                   forRange:rangeKey];
        }
        return;
    }

    [_topContentToken cancel];
    NSDictionary *vars = @{
        @"includeTopArtists": @YES,
        @"topArtistsInput": @{@"offset": @0, @"limit": @10, @"sortBy": @"AFFINITY", @"timeRange": rangeKey},
        @"includeTopTracks": @YES,
        @"topTracksInput": @{@"offset": @0, @"limit": @10, @"sortBy": @"AFFINITY", @"timeRange": rangeKey},
    };
    __weak typeof(self) weakSelf = self;
    _topContentToken = [_netClient queryPathfinder:SPPathfinderOpUserTopContent variables:vars completion:^(NSDictionary *json, NSError *err) {
        if (err || !json) return;
        NSDictionary *data = SPJSONDict(json[@"data"]);
        NSDictionary *me = SPJSONDict(data[@"me"]);
        NSDictionary *profile = SPJSONDict(me[@"profile"]);
        NSDictionary *topTracksDict = SPJSONDict(profile[@"topTracks"]);
        NSDictionary *topArtistsDict = SPJSONDict(profile[@"topArtists"]);

        NSMutableArray<SPTrack *> *tracks = [NSMutableArray new];
        for (id raw in SPJSONArray(topTracksDict[@"items"])) {
            NSDictionary *entry = SPJSONDict(raw);
            NSDictionary *td = SPJSONDict(entry[@"data"]) ?: entry;
            SPTrack *t = [SPTrack trackFromPathfinderDict:td];
            if (t) [tracks addObject:t];
        }
        NSMutableArray<SPArtist *> *artists = [NSMutableArray new];
        for (id raw in SPJSONArray(topArtistsDict[@"items"])) {
            NSDictionary *entry = SPJSONDict(raw);
            NSDictionary *ad = SPJSONDict(entry[@"data"]) ?: entry;
            SPArtist *a = [SPArtist artistFromPathfinderDict:ad];
            if (a) [artists addObject:a];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            SPShell *s = weakSelf;
            if (!s) return;
            if (tracks.count) [s->_store upsertTracks:tracks];
            if (artists.count) [s->_store upsertArtists:artists];
            s->_topTracksCache[rangeKey] = tracks;
            s->_topArtistsCache[rangeKey] = artists;
            if ([s->_currentContentView isKindOfClass:SPHomeView.class]) {
                [(SPHomeView *)s->_currentContentView setTopTracks:tracks topArtists:artists forRange:rangeKey];
            }
        });
    }];
}

#pragma mark - On-Demand Detail Hydration & Section Refresh

- (void)refreshCurrentSection {
    if (!_netClient) return;
    __weak typeof(self) weakSelf = self;
    switch (_currentRoute.kind) {
        case SPRouteHome: {
            [_topTracksCache removeAllObjects];
            [_topArtistsCache removeAllObjects];
            [_netClient fetchHomeWithCompletion:^(SPHomePage *home, NSError *err) {
                if (err || !home) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    SPShell *s = weakSelf;
                    if (s) [s->_store applyHomePage:home];
                });
            }];
            if ([_currentContentView isKindOfClass:SPHomeView.class]) {
                [self requestTopContentForRange:((SPHomeView *)_currentContentView).selectedRangeKey];
            }
            break;
        }
        case SPRouteFavorites: {
            [_favoritesRefreshToken cancel];
            _favoritesRefreshToken = nil;
            uint64_t gen = ++_favoritesRefreshGeneration;
            [self refreshLikedSongsPageAtOffset:0
                                 accumulatedIDs:[NSMutableArray new]
                                    addedAtByID:[NSMutableDictionary new]
                                     generation:gen];
            break;
        }
        case SPRouteAlbumDetail:
            if (_currentRoute.entityID.length) [self fetchAlbumDetailsIfNeeded:_currentRoute.entityID];
            break;
        case SPRouteArtistDetail:
            if (_currentRoute.entityID.length) [self fetchArtistDetailsIfNeeded:_currentRoute.entityID];
            break;
        case SPRoutePlaylistDetail:
            if (_currentRoute.entityID.length) {
                [self fetchPlaylistPageForID:_currentRoute.entityID offset:0 basePlaylist:nil accumTracks:[NSMutableArray new] accumItems:[NSMutableArray new]];
            }
            break;
        default:
            break;
    }
}

- (void)refreshLikedSongsPageAtOffset:(NSInteger)offset
                       accumulatedIDs:(NSMutableArray<NSString *> *)accumulatedIDs
                          addedAtByID:(NSMutableDictionary<NSString *, NSNumber *> *)addedAtByID
                           generation:(uint64_t)gen {
    if (!_netClient || _favoritesRefreshGeneration != gen) return;
    static const NSInteger kLikedPageSize = 50;
    static const NSInteger kLikedMaxItems = 50000;
    __weak typeof(self) weakSelf = self;
    _favoritesRefreshToken = [_netClient fetchLikedSongsOffset:offset limit:kLikedPageSize completion:^(NSArray<SPTrack *> *tracks, NSArray<SPPlaylistItem *> *items, NSInteger total, NSInteger rawCount, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SPShell *s = weakSelf;
            if (!s || s->_favoritesRefreshGeneration != gen) return;
            s->_favoritesRefreshToken = nil;
            if (err) return;
            if (tracks.count) {
                [s->_store upsertTracks:tracks];
            }
            for (SPTrack *t in tracks) {
                if (t.trackID.length) [accumulatedIDs addObject:t.trackID];
            }
            for (SPPlaylistItem *it in items) {
                if (it.trackID.length) addedAtByID[it.trackID] = @(it.addedAt);
            }
            NSInteger nextOffset = offset + rawCount;
            BOOL hasMore = (rawCount > 0) && (nextOffset < kLikedMaxItems) &&
                           (total > 0 ? (nextOffset < total) : (rawCount >= kLikedPageSize));
            if (hasMore) {
                [s refreshLikedSongsPageAtOffset:nextOffset
                                  accumulatedIDs:accumulatedIDs
                                     addedAtByID:addedAtByID
                                      generation:gen];
            } else {
                [s->_store setLibraryTrackIDs:accumulatedIDs addedAtByID:addedAtByID];
            }
        });
    }];
}

- (void)fetchAlbumDetailsIfNeeded:(NSString *)albumID {
    if (!albumID.length || !_netClient) return;
    SPAlbum *existing = [_store albumWithID:albumID];
    if (existing.detailsLoaded && existing.trackIDs.count > 0) return;
    __weak typeof(self) weakSelf = self;
    [_netClient fetchAlbumWithID:albumID completion:^(SPAlbum *album, NSArray<SPTrack *> *tracks, NSError *err) {
        if (err || !album) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPShell *s = weakSelf;
            if (!s) return;
            if (tracks.count) [s->_store upsertTracks:tracks];
            [s->_store upsertAlbums:@[ album ]];
            if (s->_currentRoute.kind == SPRouteAlbumDetail && [s->_currentRoute.entityID isEqualToString:albumID]) {
                [s syncToolbarForRoute:s->_currentRoute];
            }
        });
    }];
}

- (void)fetchArtistDetailsIfNeeded:(NSString *)artistID {
    if (!artistID.length || !_netClient) return;
    SPArtist *existing = [_store artistWithID:artistID];
    if (existing.detailsLoaded && (existing.albumIDs.count > 0 || existing.topTrackIDs.count > 0)) return;
    __weak typeof(self) weakSelf = self;
    [_netClient fetchArtistOverviewWithID:artistID fullCompletion:^(SPArtist *artist, NSArray<SPAlbum *> *albums, NSArray<SPTrack *> *topTracks, NSError *err) {
        if (err || !artist) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPShell *s = weakSelf;
            if (!s) return;
            if (topTracks.count) [s->_store upsertTracks:topTracks];
            if (albums.count) [s->_store upsertAlbums:albums];
            [s->_store upsertArtists:@[ artist ]];
            if (s->_currentRoute.kind == SPRouteArtistDetail && [s->_currentRoute.entityID isEqualToString:artistID]) {
                [s syncToolbarForRoute:s->_currentRoute];
            }
        });
    }];
}

- (void)fetchPlaylistPageForID:(NSString *)playlistID
                        offset:(NSInteger)offset
                  basePlaylist:(nullable SPPlaylist *)basePlaylist
                   accumTracks:(NSMutableArray<SPTrack *> *)accumTracks
                    accumItems:(NSMutableArray<SPPlaylistItem *> *)accumItems {
    static const NSInteger kPageSize = 100;
    static const NSInteger kMaxItems = 10000;
    __weak typeof(self) weakSelf = self;
    [_netClient fetchPlaylistWithID:playlistID offset:offset limit:kPageSize completion:^(SPPlaylist *pl, NSArray<SPTrack *> *tracks, NSError *err) {
        if (err || !pl) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPShell *s = weakSelf;
            if (!s) return;
            SPPlaylist *meta = basePlaylist ?: pl;
            if (tracks.count) {
                [s->_store upsertTracks:tracks];
                [accumTracks addObjectsFromArray:tracks];
            }
            if (pl.items.count) [accumItems addObjectsFromArray:pl.items];

            NSInteger rawCount = (NSInteger)pl.items.count;
            NSInteger total = MAX(meta.totalTrackCount, pl.totalTrackCount);
            NSInteger nextOffset = offset + rawCount;
            BOOL hasMore = (rawCount > 0) && (nextOffset < kMaxItems) &&
                           (total > 0 ? (nextOffset < total) : (rawCount >= kPageSize));
            SPPlaylist *snapshot = [[SPPlaylist alloc] initWithPlaylistID:meta.playlistID
                                                                      uri:meta.uri
                                                                     name:meta.name
                                                      playlistDescription:meta.playlistDescription
                                                                  ownerID:meta.ownerID
                                                                ownerName:meta.ownerName
                                                               artworkURL:meta.artworkURL
                                                          artworkSmallURL:meta.artworkSmallURL
                                                                 isPublic:meta.isPublic
                                                                    items:[accumItems copy]
                                                          totalTrackCount:MAX(total, (NSInteger)accumItems.count)
                                                            detailsLoaded:!hasMore];
            [s->_store upsertPlaylists:@[ snapshot ]];
            if (hasMore) {
                [s fetchPlaylistPageForID:playlistID offset:nextOffset basePlaylist:meta accumTracks:accumTracks accumItems:accumItems];
            }
        });
    }];
}

- (void)fetchPlaylistDetailsIfNeeded:(NSString *)playlistID {
    if (!playlistID.length || !_netClient) return;
    SPPlaylist *existing = [_store playlistWithID:playlistID];
    if (existing.detailsLoaded && existing.items.count > 0) return;
    [self fetchPlaylistPageForID:playlistID offset:0 basePlaylist:nil accumTracks:[NSMutableArray new] accumItems:[NSMutableArray new]];
}

#pragma mark - Global Search Wiring

- (void)handleSearchInputChanged:(NSString *)text {
    // On Favorites, toolbar search field filters Favorites live (matching Spotifly LoggedInView).
    if (_currentRoute.kind == SPRouteFavorites) {
        if ([_currentContentView isKindOfClass:SPFavoritesView.class]) {
            ((SPFavoritesView *)_currentContentView).filterText = text ?: @"";
        }
        return;
    }

    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length > 0 && _currentRoute.kind != SPRouteSearch) {
        _routeBeforeSearch = _currentRoute;
        [self navigateToRoute:[SPRoute search] pushHistory:YES];
    }
    [_searchController updateQuery:text];
}

- (void)handleSearchEscaped {
    if (_currentRoute.kind == SPRouteFavorites) {
        if ([_currentContentView isKindOfClass:SPFavoritesView.class]) {
            ((SPFavoritesView *)_currentContentView).filterText = @"";
        }
        return;
    }
    [_searchController cancel];
    [_searchController updateQuery:@""];
    if (_currentRoute.kind == SPRouteSearch) {
        SPRoute *target = _routeBeforeSearch ?: [SPRoute home];
        _routeBeforeSearch = nil;
        if (_backStack.count > 0 && [_backStack.lastObject isEqual:target]) {
            [_backStack removeLastObject];
        }
        [self navigateToRoute:target pushHistory:NO];
    }
}

- (void)searchController:(SPSearchController *)controller didUpdateResults:(SPSearchResults *)results {
    if (_currentRoute.kind == SPRouteSearch && [_currentContentView isKindOfClass:SPSearchView.class]) {
        [(SPSearchView *)_currentContentView applyResults:results remotePending:controller.isRemoteSearchPending];
    }
}

- (void)searchController:(SPSearchController *)controller didFailRemoteWithError:(NSError *)error forQuery:(NSString *)query {
    (void)error;
    (void)query;
    if (_currentRoute.kind == SPRouteSearch && [_currentContentView isKindOfClass:SPSearchView.class]) {
        ((SPSearchView *)_currentContentView).remoteSearchPending = controller.isRemoteSearchPending;
    }
}

#pragma mark - SPNavigator Routes

- (void)openHome {
    if (_miniPlayer) [self toggleMiniPlayer];
    [_speakersPopover close];
    [_searchController cancel];
    _routeBeforeSearch = nil;
    [self navigateToRoute:[SPRoute home] pushHistory:YES];
}

- (void)openSearchWithQuery:(NSString *)query focus:(BOOL)focus {
    if (_currentRoute.kind != SPRouteSearch) {
        _routeBeforeSearch = _currentRoute;
        [self navigateToRoute:[SPRoute search] pushHistory:YES];
    }
    if (query) {
        _toolbarSearchField.stringValue = query;
        [_searchController updateQuery:query];
    }
    if (focus) {
        [_toolbarSearchField focusSelectingAll:YES];
    }
}

- (void)openQueue { [self navigateToRoute:[SPRoute queue] pushHistory:YES]; }
- (void)openSpeakers { [self navigateToRoute:[SPRoute speakers] pushHistory:YES]; }
- (void)openProfile { [self navigateToRoute:[SPRoute profile] pushHistory:YES]; }
- (void)openFavorites { [self navigateToRoute:[SPRoute favorites] pushHistory:YES]; }
- (void)openAlbums { [self navigateToRoute:[SPRoute albums] pushHistory:YES]; }
- (void)openArtists { [self navigateToRoute:[SPRoute artists] pushHistory:YES]; }
- (void)openPlaylists { [self navigateToRoute:[SPRoute playlists] pushHistory:YES]; }
- (void)openAlbumWithID:(NSString *)albumID { [self navigateToRoute:[SPRoute albumWithID:albumID] pushHistory:YES]; }
- (void)openArtistWithID:(NSString *)artistID { [self navigateToRoute:[SPRoute artistWithID:artistID] pushHistory:YES]; }
- (void)openPlaylistWithID:(NSString *)playlistID { [self navigateToRoute:[SPRoute playlistWithID:playlistID] pushHistory:YES]; }

- (void)goBack {
    if (_backStack.count == 0) return;
    SPRoute *prev = _backStack.lastObject;
    [_backStack removeLastObject];
    if (_currentRoute) [_forwardStack addObject:_currentRoute];
    [self navigateToRoute:prev pushHistory:NO];
}

- (void)goForward {
    if (_forwardStack.count == 0) return;
    SPRoute *next = _forwardStack.lastObject;
    [_forwardStack removeLastObject];
    if (_currentRoute) [_backStack addObject:_currentRoute];
    [self navigateToRoute:next pushHistory:NO];
}

- (void)focusSearchFieldSelectingAll:(BOOL)selectAll {
    if (!_window) [self showWindow];
    [_toolbarSearchField focusSelectingAll:selectAll];
}

- (void)setSearchQuery:(NSString *)query {
    if (!_window) [self showWindow];
    _toolbarSearchField.stringValue = query ?: @"";
    [self handleSearchInputChanged:query ?: @""];
}

- (void)requestSearchCategory:(NSInteger)category {
    if (category < SPSearchCategoryTracks || category > SPSearchCategoryPlaylists) return;
    [_searchController fetchCategory:(SPSearchCategory)category];
}

#pragma mark - Playback & Library Actions

- (void)ensureTrackPersistedIfNeeded:(SPTrack *)track {
    if (track.trackID.length && ![_store trackWithID:track.trackID]) {
        [_store upsertTracks:@[ track ]];
    }
}

- (void)playTrack:(SPTrack *)track
     inContextURI:(NSString *)contextURI
       trackIndex:(NSInteger)trackIndex
     fallbackURIs:(NSArray<NSString *> *)fallbackURIs {
    if (!track.uri.length) return;
    [self ensureTrackPersistedIfNeeded:track];
    if (contextURI.length) {
        [_audioEngine playTrackURI:track.uri inContextURI:contextURI trackIndex:trackIndex completion:nil];
    } else if (_songRadioEnabled) {
        [_audioEngine playTrackURIWithRadio:track.uri fallbackURIs:fallbackURIs completion:nil];
    } else {
        [_audioEngine playTrackURIs:@[ track.uri ] completion:nil];
    }
}

- (void)playTrackWithRadio:(SPTrack *)track fallbackURIs:(NSArray<NSString *> *)fallbackURIs {
    if (!track.uri.length) return;
    [self ensureTrackPersistedIfNeeded:track];
    if (_songRadioEnabled) {
        [_audioEngine playTrackURIWithRadio:track.uri fallbackURIs:fallbackURIs completion:nil];
    } else {
        NSMutableArray<NSString *> *uris = [NSMutableArray arrayWithObject:track.uri];
        if (fallbackURIs.count) [uris addObjectsFromArray:fallbackURIs];
        [_audioEngine playTrackURIs:uris completion:nil];
    }
}

- (void)playTrackURIs:(NSArray<NSString *> *)trackURIs {
    if (!trackURIs.count) return;
    [_audioEngine playTrackURIs:trackURIs completion:nil];
}

- (void)playContextURI:(NSString *)contextURI {
    if (!contextURI.length) return;
    [_audioEngine playTrackURI:@"" inContextURI:contextURI trackIndex:0 completion:nil];
}

- (void)togglePlayPause { [_audioEngine togglePlayPause]; }
- (void)skipNext { [_audioEngine skipNext]; }
- (void)skipPrevious { [_audioEngine skipPrevious]; }
- (void)seekToMs:(int64_t)positionMs { [_audioEngine seekToMs:positionMs]; }

- (void)toggleShuffle {
    [_audioEngine setShuffle:!_store.playbackState.shuffling];
}

- (void)setShuffleEnabled:(BOOL)enabled {
    [_audioEngine setShuffle:enabled];
}

- (void)cycleRepeatMode {
    [_audioEngine setRepeatMode:SPRepeatModeNext(_store.playbackState.repeatMode)];
}

- (void)previewVolumePercent:(NSInteger)percent {
    NSInteger clamped = MIN(100, MAX(0, percent));
    _volumePercent = clamped;
    _muted = (clamped == 0);
    _playerBar.volumePercent = clamped;
    _playerBar.muted = _muted;
    if ([_currentContentView isKindOfClass:SPSpeakersPageView.class]) {
        ((SPSpeakersPageView *)_currentContentView).volumePercent = clamped;
    }
    // This Mac's own player follows the drag; any other device costs a request per change.
    if (_audioEngine.kind == SPAudioEngineKindFairPlay && !_audioEngine.remoteDevice) {
        [_audioEngine setVolumePercent:clamped];
        return;
    }
    _pendingVolumePercent = clamped;
    if (!_volumeThrottleTimer) {
        __weak typeof(self) weakSelf = self;
        _volumeThrottleTimer = [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:NO block:^(NSTimer *timer) {
            (void)timer;
            SPShell *s = weakSelf;
            if (!s) return;
            s->_volumeThrottleTimer = nil;
            [s->_audioEngine setVolumePercent:s->_pendingVolumePercent];
        }];
    }
}

- (void)setVolumePercent:(NSInteger)percent {
    [_volumeThrottleTimer invalidate];
    _volumeThrottleTimer = nil;
    NSInteger clamped = MIN(100, MAX(0, percent));
    _volumePercent = clamped;
    if (clamped > 0) _preMuteVolumePercent = clamped;
    _muted = (clamped == 0);
    // The saved volume is this Mac's: a phone's or a speaker's is its own to keep.
    if (!_audioEngine.remoteDevice) [_defaults setInteger:clamped forKey:kSPVolumeDefaultsKey];
    [_audioEngine setVolumePercent:clamped];
    _playerBar.muted = _muted;
    _playerBar.volumePercent = clamped;
    if ([_currentContentView isKindOfClass:SPSpeakersPageView.class]) {
        ((SPSpeakersPageView *)_currentContentView).volumePercent = clamped;
    }
}

- (void)adjustVolumeBy:(NSInteger)delta {
    [self setVolumePercent:_volumePercent + delta];
}

- (void)toggleMute {
    if (!_muted) {
        if (_volumePercent > 0) _preMuteVolumePercent = _volumePercent;
        _muted = YES;
        [_audioEngine setVolumePercent:0];
        _playerBar.muted = YES;
        if ([_currentContentView isKindOfClass:SPSpeakersPageView.class]) {
            ((SPSpeakersPageView *)_currentContentView).volumePercent = 0;
        }
    } else {
        _muted = NO;
        NSInteger restored = (_volumePercent > 0) ? _volumePercent : (_preMuteVolumePercent > 0 ? _preMuteVolumePercent : 50);
        _volumePercent = restored;
        if (!_audioEngine.remoteDevice) [_defaults setInteger:restored forKey:kSPVolumeDefaultsKey];
        [_audioEngine setVolumePercent:restored];
        _playerBar.muted = NO;
        _playerBar.volumePercent = restored;
        if ([_currentContentView isKindOfClass:SPSpeakersPageView.class]) {
            ((SPSpeakersPageView *)_currentContentView).volumePercent = restored;
        }
    }
}

- (void)toggleFavoriteTrackID:(NSString *)trackID {
    if (!trackID.length) return;
    BOOL nowFavorited = [_store toggleFavoriteTrackID:trackID];
    NSString *uri = [NSString stringWithFormat:@"spotify:track:%@", trackID];
    if (_netClient) {
        __weak typeof(self) weakSelf = self;
        void (^onResult)(NSError *) = ^(NSError *err) {
            if (!err || ([err.domain isEqualToString:SPNetErrorDomain] && err.code == SPNetErrorCancelled)) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SPShell *s = weakSelf;
                if (s) [s->_store setFavorite:!nowFavorited forTrackID:trackID];
            });
        };
        if (nowFavorited) [_netClient addToLibraryURIs:@[ uri ] completion:onResult];
        else [_netClient removeFromLibraryURIs:@[ uri ] completion:onResult];
    }
}

- (void)addTrackToQueue:(SPTrack *)track {
    if (!track.uri.length) return;
    [self ensureTrackPersistedIfNeeded:track];
    [_audioEngine enqueueTrackURI:track.uri];
}

- (void)skipToQueueIndex:(NSInteger)queueIndex {
    [_audioEngine skipToQueueIndex:queueIndex];
}

#pragma mark - Library Save/Follow & Playlist CRUD

- (void)toggleSaveAlbumID:(NSString *)albumID {
    if (!albumID.length) return;
    NSMutableArray<NSString *> *ids = [NSMutableArray new];
    BOOL exists = NO;
    for (SPAlbum *a in _store.libraryAlbums) {
        if ([a.albumID isEqualToString:albumID]) { exists = YES; continue; }
        [ids addObject:a.albumID];
    }
    if (!exists) [ids insertObject:albumID atIndex:0];
    [_store setLibraryAlbumIDs:ids addedAtByID:nil];

    NSString *uri = [NSString stringWithFormat:@"spotify:album:%@", albumID];
    if (_netClient) {
        void (^noop)(NSError *) = ^(NSError *e) { (void)e; };
        if (exists) [_netClient removeFromLibraryURIs:@[ uri ] completion:noop];
        else [_netClient addToLibraryURIs:@[ uri ] completion:noop];
    }
}

- (void)toggleFollowArtistID:(NSString *)artistID {
    if (!artistID.length) return;
    NSMutableArray<NSString *> *ids = [NSMutableArray new];
    BOOL exists = NO;
    for (SPArtist *a in _store.libraryArtists) {
        if ([a.artistID isEqualToString:artistID]) { exists = YES; continue; }
        [ids addObject:a.artistID];
    }
    if (!exists) [ids insertObject:artistID atIndex:0];
    [_store setLibraryArtistIDs:ids];

    NSString *uri = [NSString stringWithFormat:@"spotify:artist:%@", artistID];
    if (_netClient) {
        void (^noop)(NSError *) = ^(NSError *e) { (void)e; };
        if (exists) [_netClient removeFromLibraryURIs:@[ uri ] completion:noop];
        else [_netClient addToLibraryURIs:@[ uri ] completion:noop];
    }
}

- (void)toggleFollowPlaylistID:(NSString *)playlistID {
    if (!playlistID.length) return;
    NSMutableArray<NSString *> *ids = [NSMutableArray new];
    BOOL exists = NO;
    for (SPPlaylist *p in _store.libraryPlaylists) {
        if ([p.playlistID isEqualToString:playlistID]) { exists = YES; continue; }
        [ids addObject:p.playlistID];
    }
    if (!exists) [ids insertObject:playlistID atIndex:0];
    [_store setLibraryPlaylistIDs:ids];

    NSString *uri = [NSString stringWithFormat:@"spotify:playlist:%@", playlistID];
    if (_netClient) {
        void (^noop)(NSError *) = ^(NSError *e) { (void)e; };
        if (exists) [_netClient removeFromLibraryURIs:@[ uri ] completion:noop];
        else [_netClient addToLibraryURIs:@[ uri ] completion:noop];
    }
}

- (void)promptCreatePlaylist {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"New Playlist";
    alert.informativeText = @"Enter a name for the new playlist";
    [alert addButtonWithTitle:@"Create"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
    field.placeholderString = @"Playlist name";
    alert.accessoryView = field;
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        NSString *name = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (name.length) [self createPlaylistWithName:name description:nil];
    }
}

- (void)createPlaylistWithName:(NSString *)name description:(NSString *)description ownerID:(NSString *)ownerID ownerName:(NSString *)ownerName {
    __weak typeof(self) weakSelf = self;
    [_netClient createPlaylistWithName:name description:description completion:^(NSString *playlistID, NSError *err) {
        if (err || !playlistID.length) return;
        [weakSelf.netClient addPlaylistID:playlistID toRootlistForUsername:ownerID completion:^(NSError *addErr) {
            if (addErr) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SPShell *s = weakSelf;
                if (!s) return;
                SPPlaylist *pl = [[SPPlaylist alloc] initWithPlaylistID:playlistID
                                                                    uri:[NSString stringWithFormat:@"spotify:playlist:%@", playlistID]
                                                                   name:name
                                                    playlistDescription:description
                                                                ownerID:ownerID
                                                              ownerName:ownerName
                                                             artworkURL:nil
                                                        artworkSmallURL:nil
                                                               isPublic:NO
                                                                  items:@[]
                                                        totalTrackCount:0
                                                          detailsLoaded:YES];
                [s->_store upsertPlaylists:@[ pl ]];
                NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithObject:playlistID];
                for (SPPlaylist *ex in s->_store.libraryPlaylists) {
                    if (![ex.playlistID isEqualToString:playlistID]) [ids addObject:ex.playlistID];
                }
                [s->_store setLibraryPlaylistIDs:ids];
                [s openPlaylistWithID:playlistID];
            });
        }];
    }];
}

- (void)createPlaylistWithName:(NSString *)name description:(NSString *)description {
    if (!name.length) return;
    if (!_netClient) {
        NSString *pid = [NSString stringWithFormat:@"local-%u", arc4random()];
        SPPlaylist *pl = [[SPPlaylist alloc] initWithPlaylistID:pid
                                                            uri:[NSString stringWithFormat:@"spotify:playlist:%@", pid]
                                                           name:name
                                            playlistDescription:description
                                                        ownerID:_store.userProfile.username ?: @"me"
                                                      ownerName:_store.userProfile.displayName ?: @"You"
                                                     artworkURL:nil
                                                artworkSmallURL:nil
                                                       isPublic:NO
                                                          items:@[]
                                                totalTrackCount:0
                                                  detailsLoaded:YES];
        [_store upsertPlaylists:@[ pl ]];
        NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithObject:pid];
        for (SPPlaylist *ex in _store.libraryPlaylists) [ids addObject:ex.playlistID];
        [_store setLibraryPlaylistIDs:ids];
        [self openPlaylistWithID:pid];
        return;
    }

    NSString *username = _store.userProfile.username;
    if (username.length > 0) {
        [self createPlaylistWithName:name description:description ownerID:username ownerName:_store.userProfile.displayName ?: username];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_netClient fetchProfileWithCompletion:^(SPUserProfile *profile, NSError *err) {
        if (err || !profile.username.length) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPShell *s = weakSelf;
            if (!s) return;
            [s->_store setUserProfile:profile];
            [s createPlaylistWithName:name description:description ownerID:profile.username ownerName:profile.displayName ?: profile.username];
        });
    }];
}

- (void)renamePlaylistID:(NSString *)playlistID toName:(NSString *)newName {
    if (!playlistID.length || !newName.length) return;
    SPPlaylist *old = [_store playlistWithID:playlistID];
    if (old) {
        SPPlaylist *updated = [[SPPlaylist alloc] initWithPlaylistID:old.playlistID
                                                                 uri:old.uri
                                                                name:newName
                                                 playlistDescription:old.playlistDescription
                                                             ownerID:old.ownerID
                                                           ownerName:old.ownerName
                                                          artworkURL:old.artworkURL
                                                     artworkSmallURL:old.artworkSmallURL
                                                            isPublic:old.isPublic
                                                               items:old.items
                                                     totalTrackCount:old.totalTrackCount
                                                       detailsLoaded:old.detailsLoaded];
        [_store upsertPlaylists:@[ updated ]];
    }
    if (_netClient) {
        __weak typeof(self) weakSelf = self;
        [_netClient updatePlaylistID:playlistID name:newName description:nil completion:^(NSError *err) {
            if (!err || !old) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SPShell *s = weakSelf;
                if (s) [s->_store upsertPlaylists:@[ old ]];
            });
        }];
    }
}

- (void)deletePlaylistID:(NSString *)playlistID {
    if (!playlistID.length) return;
    NSMutableArray<NSString *> *previousIDs = [NSMutableArray new];
    NSMutableArray<NSString *> *kept = [NSMutableArray new];
    for (SPPlaylist *pl in _store.libraryPlaylists) {
        [previousIDs addObject:pl.playlistID];
        if (![pl.playlistID isEqualToString:playlistID]) [kept addObject:pl.playlistID];
    }
    [_store setLibraryPlaylistIDs:kept];
    if (_netClient && _store.userProfile.username.length) {
        __weak typeof(self) weakSelf = self;
        [_netClient removePlaylistID:playlistID fromRootlistForUsername:_store.userProfile.username completion:^(NSError *err) {
            if (!err) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SPShell *s = weakSelf;
                if (s) [s->_store setLibraryPlaylistIDs:previousIDs];
            });
        }];
    }
    if ([_lastSelectedPlaylistID isEqualToString:playlistID]) _lastSelectedPlaylistID = nil;
    if (_currentRoute.kind == SPRoutePlaylistDetail && [_currentRoute.entityID isEqualToString:playlistID]) {
        [self openPlaylists];
    }
}

- (void)addTrack:(SPTrack *)track toPlaylistID:(NSString *)playlistID {
    if (!track || !track.trackID.length || !playlistID.length) return;
    [self ensureTrackPersistedIfNeeded:track];
    SPPlaylist *old = [_store playlistWithID:playlistID];
    if (old) {
        NSString *tempUID = [NSString stringWithFormat:@"local-%u", arc4random()];
        SPPlaylistItem *newItem = [[SPPlaylistItem alloc] initWithTrackID:track.trackID
                                                                      uid:tempUID
                                                                  addedAt:NSDate.date.timeIntervalSince1970];
        NSMutableArray<SPPlaylistItem *> *nextItems = [old.items mutableCopy];
        [nextItems addObject:newItem];
        SPPlaylist *updated = [[SPPlaylist alloc] initWithPlaylistID:old.playlistID
                                                                 uri:old.uri
                                                                name:old.name
                                                 playlistDescription:old.playlistDescription
                                                             ownerID:old.ownerID
                                                           ownerName:old.ownerName
                                                          artworkURL:old.artworkURL
                                                     artworkSmallURL:old.artworkSmallURL
                                                            isPublic:old.isPublic
                                                               items:nextItems
                                                     totalTrackCount:MAX(old.totalTrackCount + 1, (NSInteger)nextItems.count)
                                                       detailsLoaded:old.detailsLoaded];
        [_store upsertPlaylists:@[ updated ]];
    }
    if (_netClient && track.uri.length) {
        __weak typeof(self) weakSelf = self;
        [_netClient addTrackURIs:@[ track.uri ] toPlaylistID:playlistID completion:^(NSError *err) {
            if (!err || !old) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SPShell *s = weakSelf;
                if (s) [s->_store upsertPlaylists:@[ old ]];
            });
        }];
    }
}

- (void)removeTrackID:(NSString *)trackID fromPlaylistID:(NSString *)playlistID {
    [self removeTrackID:trackID uid:nil atIndex:-1 fromPlaylistID:playlistID];
}

- (void)removeTrackID:(NSString *)trackID uid:(NSString *)uid fromPlaylistID:(NSString *)playlistID {
    [self removeTrackID:trackID uid:uid atIndex:-1 fromPlaylistID:playlistID];
}

- (void)removeTrackID:(NSString *)trackID uid:(NSString *)uid atIndex:(NSInteger)itemIndex fromPlaylistID:(NSString *)playlistID {
    SPPlaylist *old = [_store playlistWithID:playlistID];
    if (!old || !trackID.length) return;
    NSInteger removedIndex = -1;
    SPPlaylistItem *removedItem = nil;
    if (itemIndex >= 0 && (NSUInteger)itemIndex < old.items.count) {
        SPPlaylistItem *cand = old.items[(NSUInteger)itemIndex];
        if ([cand.trackID isEqualToString:trackID] && (!uid.length || [cand.uid isEqualToString:uid])) {
            removedIndex = itemIndex;
            removedItem = cand;
        }
    }
    if (!removedItem && uid.length) {
        for (NSUInteger i = 0; i < old.items.count; i++) {
            SPPlaylistItem *it = old.items[i];
            if ([it.uid isEqualToString:uid] && [it.trackID isEqualToString:trackID]) {
                removedIndex = (NSInteger)i;
                removedItem = it;
                break;
            }
        }
    }
    if (!removedItem) {
        for (NSUInteger i = 0; i < old.items.count; i++) {
            SPPlaylistItem *it = old.items[i];
            if ([it.trackID isEqualToString:trackID]) {
                removedIndex = (NSInteger)i;
                removedItem = it;
                break;
            }
        }
    }
    if (!removedItem || removedIndex < 0) return;

    NSMutableArray<SPPlaylistItem *> *kept = [old.items mutableCopy];
    [kept removeObjectAtIndex:(NSUInteger)removedIndex];
    SPPlaylist *updated = [[SPPlaylist alloc] initWithPlaylistID:old.playlistID
                                                             uri:old.uri
                                                            name:old.name
                                             playlistDescription:old.playlistDescription
                                                         ownerID:old.ownerID
                                                       ownerName:old.ownerName
                                                      artworkURL:old.artworkURL
                                                 artworkSmallURL:old.artworkSmallURL
                                                        isPublic:old.isPublic
                                                           items:kept
                                                 totalTrackCount:(NSInteger)kept.count
                                                   detailsLoaded:old.detailsLoaded];
    [_store upsertPlaylists:@[ updated ]];

    if (_netClient) {
        NSString *trackURI = [NSString stringWithFormat:@"spotify:track:%@", removedItem.trackID];
        __weak typeof(self) weakSelf = self;
        [_netClient removeTrackURI:trackURI atIndex:removedIndex uid:removedItem.uid fromPlaylistID:playlistID completion:^(NSError *err) {
            if (!err) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SPShell *s = weakSelf;
                if (s) [s->_store upsertPlaylists:@[ old ]];
            });
        }];
    }
}

#pragma mark - Inspector, Connect, Preferences

// Spotifly's mini player: 780 x 96, the bar alone, from the window's top left corner.
static const NSSize kMiniPlayerSize = {780.0, 96.0};

- (void)toggleMiniPlayer {
    if (!_window) return;
    _miniPlayer = !_miniPlayer;
    _playerBar.miniPlayer = _miniPlayer;
    NSRect frame = _window.frame;
    if (_miniPlayer) {
        _frameBeforeMini = frame;
        // Release the 19pt inset so traffic lights sit cleanly in the 24pt strip above the 64pt mini bar.
        _window.trafficLightsInset = 0.0;
        _window.minSize = _window.maxSize = kMiniPlayerSize;
        frame = NSMakeRect(NSMinX(frame), NSMaxY(frame) - kMiniPlayerSize.height, kMiniPlayerSize.width, kMiniPlayerSize.height);
    } else {
        _window.trafficLightsInset = kSPTrafficLightsInset;
        _window.minSize = NSMakeSize(760.0, 520.0);
        _window.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
        frame = NSMakeRect(NSMinX(frame), NSMaxY(frame) - _frameBeforeMini.size.height, _frameBeforeMini.size.width, _frameBeforeMini.size.height);
    }
    [_window setFrame:frame display:YES animate:NO];
    [self layoutRoot];
}

- (void)toggleInspector {
    _inspectorOpen = !_inspectorOpen;
    if (_window) {
        if (_inspectorOpen && !_inspectorView) {
            _inspectorView = [[SPNowPlayingInspectorView alloc] initWithFrame:NSZeroRect store:_store navigator:self];
            [_detailAreaView addSubview:_inspectorView];
        } else if (!_inspectorOpen && _inspectorView) {
            SPReleaseViewImages(_inspectorView);
            [_inspectorView removeFromSuperview];
            _inspectorView = nil;
        }
        [self syncNavigationButtons];
        [self layoutDetailArea];
    }
}

- (void)toggleQueueDrawer {
    [self toggleInspector];
}

- (void)toggleSpeakersPopoverFromView:(NSView *)anchorView {
    (void)anchorView;
    [self openSpeakers];
}

- (void)transferPlaybackToDeviceID:(NSString *)deviceID {
    if (!deviceID.length) return;
    if ([deviceID isEqualToString:_store.activeDeviceID]) return;
    __weak typeof(self) weakSelf = self;
    [_connectClient transferPlaybackToDeviceID:deviceID completion:^(NSError *err) {
        if (!err) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPShell *s = weakSelf;
            if (!s) return;
            if ([deviceID isEqualToString:s->_connectClient.deviceID] &&
                [s->_audioEngine isKindOfClass:SPPlaybackRouter.class]) {
                [(SPPlaybackRouter *)s->_audioEngine takeOverLocalPlaybackFromState:s->_store.playbackState];
            }
        });
    }];
}

- (void)reconnectSpotify {
    [_connectClient disconnect];
    [_connectClient connect];
}

- (void)openPreferences {
    if (_onOpenPreferences) _onOpenPreferences();
}

- (void)signOut {
    if (_onSignOut) _onSignOut();
}

/// The slider shows the volume of the device it commands: a remote one's as Connect reports it,
/// this Mac's engine's once playback is back here.
- (void)showCommandedVolume {
    // While a drag's requests are on their way, their echoes would pull the slider back. Muted
    // here, the engine sits at 0 while the slider keeps the volume to come back to.
    if (_volumeThrottleTimer || (_muted && !_audioEngine.remoteDevice)) return;
    NSInteger volume = _audioEngine.volumePercent;
    if (volume == _volumePercent) return;
    _volumePercent = volume;
    _muted = (volume == 0);
    _playerBar.muted = _muted;
    _playerBar.volumePercent = volume;
    if ([_currentContentView isKindOfClass:SPSpeakersPageView.class]) {
        ((SPSpeakersPageView *)_currentContentView).volumePercent = volume;
    }
}

- (void)storeChanged:(SPChange *)change {
    if (change.devices) [self showCommandedVolume];
    if (change.libraryLists && _window) {
        // If we opened a 3-column section while empty and data just arrived, auto-select first item.
        if (_currentRoute.kind == SPRoutePlaylists && _store.libraryPlaylists.count > 0) {
            [self navigateToRoute:[SPRoute playlistWithID:_store.libraryPlaylists.firstObject.playlistID] pushHistory:NO];
        } else if (_currentRoute.kind == SPRouteAlbums && _store.libraryAlbums.count > 0) {
            [self navigateToRoute:[SPRoute albumWithID:_store.libraryAlbums.firstObject.albumID] pushHistory:NO];
        } else if (_currentRoute.kind == SPRouteArtists && _store.libraryArtists.count > 0) {
            [self navigateToRoute:[SPRoute artistWithID:_store.libraryArtists.firstObject.artistID] pushHistory:NO];
        }
    }
}

@end
