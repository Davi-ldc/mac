// Search view: Recent Searches home, then one vertical page of results under the scope picker
// (All | Songs | Artists | Albums | Playlists): Songs rows, then Artists, Albums and Playlists rows.
// The instant local matches and the remote results fill the same lists, so the page keeps its
// shape when the remote ones land.
#import "ui/search/search_internal.h"
#import "render/icons.h"
#import "theme/theme.h"

typedef NS_ENUM(NSInteger, SPSearchScope) {
    SPSearchScopeAll = 0,
    SPSearchScopeTracks,
    SPSearchScopeArtists,
    SPSearchScopeAlbums,
    SPSearchScopePlaylists,
};

// How many of each kind "All" shows, as Spotifly's overview does.
static const NSUInteger kOverviewCount = 5;
// Entity artwork ends where a track row's does, so names start in one column down the page.
static const CGFloat kEntityInset = 48.0;

static SPEntityEntry *Entry(NSString *entityID, NSString *name, NSString *subtitle, NSString *artworkURL, NSString *uri,
                            NSString *placeholderSymbol, id object) {
    SPEntityEntry *e = [SPEntityEntry new];
    e.entityID = entityID;
    e.name = name;
    e.subtitle = subtitle;
    e.artworkURL = artworkURL;
    e.uri = uri;
    e.circular = [object isKindOfClass:SPArtist.class];
    e.placeholderSymbol = placeholderSymbol;
    e.representedObject = object;
    return e;
}

@implementation SPSearchView {
    SPStore *_store;
    NSScrollView *_scroll;
    SPSearchDocumentView *_doc;
    SPSegmentedControl *_scopeControl;
    SPSearchScope _scope;
    SPTrackListView *_songsList;
    SPEntityListView *_artistsList;
    SPEntityListView *_albumsList;
    SPEntityListView *_playlistsList;
    NSMutableArray<SPRecentRowView *> *_recentRows;
    SPButton *_clearRecentBtn;
}

- (instancetype)initWithFrame:(NSRect)frame store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _store = store;
    _navigator = navigator;
    _scope = SPSearchScopeAll;
    _recentRows = [NSMutableArray new];

    _scroll = [[NSScrollView alloc] initWithFrame:self.bounds];
    _scroll.drawsBackground = NO;
    _scroll.hasVerticalScroller = YES;
    _scroll.hasHorizontalScroller = NO;
    _scroll.scrollerStyle = NSScrollerStyleOverlay;
    _scroll.autohidesScrollers = YES;
    _scroll.automaticallyAdjustsContentInsets = NO;

    _doc = [[SPSearchDocumentView alloc] initWithFrame:self.bounds];
    _scroll.documentView = _doc;
    [self addSubview:_scroll];

    __weak typeof(self) weakSelf = self;

    _scopeControl = [SPSegmentedControl segmentedControlWithLabels:@[ @"All", @"Songs", @"Artists", @"Albums", @"Playlists" ]];
    _scopeControl.selectedSegment = 0;
    _scopeControl.onSelectSegment = ^(NSInteger seg) {
        [weakSelf selectScopeSegment:seg];
    };
    [_doc addSubview:_scopeControl];

    _clearRecentBtn = [SPButton pillButtonWithTitle:@"Clear History" style:SPButtonStyleSecondary frame:NSZeroRect];
    _clearRecentBtn.onClick = ^{
        SPSearchView *s = weakSelf;
        if (!s) return;
        [s->_store clearRecentSearches];
        [s rebuildUI];
    };
    [_doc addSubview:_clearRecentBtn];

    _songsList = [[SPTrackListView alloc] initWithFrame:NSZeroRect store:store navigator:navigator];
    _songsList.showArtwork = YES;
    _songsList.showAlbumColumn = NO;
    _songsList.playWithSongRadio = YES;
    _songsList.scrollingEnabled = NO;
    _songsList.bottomInset = 0.0;
    _songsList.onActivateTrack = ^(SPTrack *track, NSUInteger displayIndex) {
        (void)track;
        (void)displayIndex;
        [weakSelf recordCurrentQueryInRecents];
    };
    [_doc addSubview:_songsList];

    _artistsList = [self makeEntityList];
    _albumsList = [self makeEntityList];
    _playlistsList = [self makeEntityList];

    [_store addObserver:self];
    [self rebuildUI];
    return self;
}

- (SPEntityListView *)makeEntityList {
    SPEntityListView *list = [[SPEntityListView alloc] initWithFrame:NSZeroRect];
    list.scrollingEnabled = NO;
    list.contentInset = kEntityInset;
    // Coming back to the results, the row opened before opens again.
    list.notifySelectionOnReclick = YES;
    __weak typeof(self) weakSelf = self;
    list.onSelectEntry = ^(SPEntityEntry *entry) { [weakSelf openEntry:entry playing:NO]; };
    list.onPlayEntry = ^(SPEntityEntry *entry) { [weakSelf openEntry:entry playing:YES]; };
    list.contextMenuProvider = ^NSMenu *(SPEntityEntry *entry) {
        SPSearchView *s = weakSelf;
        return s ? SPBuildEntityContextMenu(entry.representedObject, NO, entry.uri, s->_store, s.navigator) : nil;
    };
    [_doc addSubview:list];
    return list;
}

- (void)dealloc { [_store removeObserver:self]; }
- (BOOL)isFlipped { return YES; }
- (SPTrackListView *)songsList { return _songsList; }
- (SPEntityListView *)artistsList { return _artistsList; }
- (SPEntityListView *)albumsList { return _albumsList; }
- (SPEntityListView *)playlistsList { return _playlistsList; }
- (BOOL)isShowingSearchingState { return _doc.showSearching; }
- (BOOL)isShowingNoResultsState { return _doc.showNoResults; }

- (void)setRemoteSearchPending:(BOOL)remoteSearchPending {
    if (_remoteSearchPending == remoteSearchPending) return;
    _remoteSearchPending = remoteSearchPending;
    [self rebuildUI];
}

- (void)applyResults:(SPSearchResults *)results {
    [self applyResults:results remotePending:NO];
}

- (void)applyResults:(SPSearchResults *)results remotePending:(BOOL)remotePending {
    NSString *oldQ = _results.query ?: @"";
    NSString *newQ = results.query ?: @"";
    BOOL newQuery = ([oldQ caseInsensitiveCompare:newQ] != NSOrderedSame);
    _results = results;
    _remoteSearchPending = remotePending;
    if (newQuery) {
        _scope = SPSearchScopeAll;
        _scopeControl.selectedSegment = 0;
    }
    [self rebuildUI];
}

- (void)recordCurrentQueryInRecents {
    NSString *q = [_results.query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (q.length > 0) {
        [_store recordRecentSearch:q];
    }
}

/// Opens the entry's page, or plays it. A result the store has not met is kept first, since the
/// page and the player look it up there.
- (void)openEntry:(SPEntityEntry *)entry playing:(BOOL)playing {
    if (!entry.entityID.length) return;
    [self recordCurrentQueryInRecents];
    id object = entry.representedObject;
    if ([object isKindOfClass:SPArtist.class]) {
        if (![_store artistWithID:entry.entityID]) [_store upsertArtists:@[ object ]];
        if (!playing) [_navigator openArtistWithID:entry.entityID];
    } else if ([object isKindOfClass:SPAlbum.class]) {
        if (![_store albumWithID:entry.entityID]) [_store upsertAlbums:@[ object ]];
        if (!playing) [_navigator openAlbumWithID:entry.entityID];
    } else if ([object isKindOfClass:SPPlaylist.class]) {
        if (![_store playlistWithID:entry.entityID]) [_store upsertPlaylists:@[ object ]];
        if (!playing) [_navigator openPlaylistWithID:entry.entityID];
    }
    if (playing && entry.uri.length) [_navigator playContextURI:entry.uri];
}

/// The entries of `kind` the page shows: none outside the scope, a few under "All", all of them
/// under the kind's own scope.
- (NSArray<SPEntityEntry *> *)entriesForScope:(SPSearchScope)kind {
    if (_scope != SPSearchScopeAll && _scope != kind) return @[];
    NSArray *found = _results.playlists;
    if (kind == SPSearchScopeArtists) found = _results.artists;
    else if (kind == SPSearchScopeAlbums) found = _results.albums;
    NSUInteger count = _scope == SPSearchScopeAll ? MIN(kOverviewCount, found.count) : found.count;
    NSMutableArray<SPEntityEntry *> *entries = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        if (kind == SPSearchScopeArtists) {
            SPArtist *ar = found[i];
            [entries addObject:Entry(ar.artistID, ar.name, @"Artist", ar.artworkSmallURL ?: ar.artworkURL, ar.uri, @"person.circle.fill", ar)];
        } else if (kind == SPSearchScopeAlbums) {
            SPAlbum *al = found[i];
            [entries addObject:Entry(al.albumID, al.name, al.artistName, al.artworkSmallURL ?: al.artworkURL, al.uri, @"opticaldisc", al)];
        } else {
            SPPlaylist *pl = found[i];
            NSString *owner = pl.ownerName.length ? [NSString stringWithFormat:@"By %@", pl.ownerName] : @"Playlist";
            [entries addObject:Entry(pl.playlistID, pl.name, owner, pl.artworkSmallURL ?: pl.artworkURL, pl.uri, @"music.note.list", pl)];
        }
    }
    return entries;
}

- (void)selectScopeSegment:(NSInteger)seg {
    if (seg < 0 || seg > SPSearchScopePlaylists) return;
    _scope = (SPSearchScope)seg;
    [self rebuildUI];
    // Map UI tab order (All=0, Songs=1, Artists=2, Albums=3, Playlists=4) to SPSearchCategory (0=Tracks, 1=Albums, 2=Artists, 3=Playlists).
    if (_scope == SPSearchScopeTracks) {
        [_navigator requestSearchCategory:0];
    } else if (_scope == SPSearchScopeAlbums) {
        [_navigator requestSearchCategory:1];
    } else if (_scope == SPSearchScopeArtists) {
        [_navigator requestSearchCategory:2];
    } else if (_scope == SPSearchScopePlaylists) {
        [_navigator requestSearchCategory:3];
    }
}

- (void)rebuildUI {
    for (SPRecentRowView *r in _recentRows) [r removeFromSuperview];
    [_recentRows removeAllObjects];

    NSString *q = [_results.query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL emptyHome = (!_results || q.length == 0);
    _doc.showEmptyHome = emptyHome;
    _doc.queryTitle = q;
    _doc.showSearching = NO;
    _doc.showNoResults = NO;

    if (emptyHome) {
        _scopeControl.hidden = YES;
        _songsList.hidden = _artistsList.hidden = _albumsList.hidden = _playlistsList.hidden = YES;

        NSArray<NSString *> *recents = _store.recentSearches;
        _doc.hasRecentSearches = (recents.count > 0);
        _clearRecentBtn.hidden = (recents.count == 0);

        __weak typeof(self) weakSelf = self;
        for (NSUInteger i = 0; i < recents.count; i++) {
            SPRecentRowView *row = [[SPRecentRowView alloc] initWithFrame:NSZeroRect];
            row.queryText = recents[i];
            row.showBottomDivider = (i + 1 < recents.count);
            row.onSelect = ^(NSString *rq) {
                [weakSelf.navigator setSearchQuery:rq];
            };
            row.onRemove = ^(NSString *rq) {
                SPSearchView *s = weakSelf;
                if (!s) return;
                [s->_store removeRecentSearch:rq];
                [s rebuildUI];
            };
            [_doc addSubview:row];
            [_recentRows addObject:row];
        }
        [self layoutDocument];
        _doc.needsDisplay = YES;
        return;
    }

    _clearRecentBtn.hidden = YES;
    _scopeControl.hidden = NO;

    NSArray<SPTrack *> *tracks = @[];
    if (_scope == SPSearchScopeTracks) {
        tracks = _results.tracks ?: @[];
    } else if (_scope == SPSearchScopeAll) {
        tracks = [_results.tracks subarrayWithRange:NSMakeRange(0, MIN(kOverviewCount, _results.tracks.count))] ?: @[];
    }
    _songsList.tracks = tracks;
    _artistsList.entries = [self entriesForScope:SPSearchScopeArtists];
    _albumsList.entries = [self entriesForScope:SPSearchScopeAlbums];
    _playlistsList.entries = [self entriesForScope:SPSearchScopePlaylists];
    _songsList.hidden = (tracks.count == 0);
    for (SPEntityListView *list in @[ _artistsList, _albumsList, _playlistsList ]) list.hidden = (list.entries.count == 0);

    if (_songsList.hidden && _artistsList.hidden && _albumsList.hidden && _playlistsList.hidden) {
        _doc.showSearching = _remoteSearchPending;
        _doc.showNoResults = !_remoteSearchPending;
    }

    [self layoutDocument];
    _doc.needsDisplay = YES;
}

- (void)layoutDocument {
    CGFloat w = MAX(320.0, self.bounds.size.width);
    CGFloat padX = SPThemeMetrics()->pageInset;
    CGFloat clearance = SPThemeMetrics()->nowPlayingContentClearance;
    _doc.sectionHeaders = @{};

    if (_doc.showEmptyHome) {
        if (_recentRows.count > 0) {
            CGFloat cw = MIN(560.0, MAX(260.0, w - padX * 2.0));
            CGFloat cx = floor((w - cw) * 0.5);
            CGFloat cardY = 44.0;
            CGFloat rowH = 38.0;
            CGFloat cardH = (CGFloat)_recentRows.count * rowH;
            _doc.recentCardRect = NSMakeRect(cx, cardY, cw, cardH);
            for (NSUInteger i = 0; i < _recentRows.count; i++) {
                _recentRows[i].frame = NSMakeRect(cx, cardY + (CGFloat)i * rowH, cw, rowH);
            }
            _clearRecentBtn.frame = NSMakeRect(cx + cw - 104.0, cardY + cardH + 6.0, 104.0, 26.0);
            _doc.frame = NSMakeRect(0.0, 0.0, w, MAX(self.bounds.size.height, cardY + cardH + 56.0 + clearance));
        } else {
            _doc.frame = NSMakeRect(0.0, 0.0, w, self.bounds.size.height);
        }
        return;
    }

    CGFloat y = 10.0;
    [_scopeControl sizeToFit];
    _scopeControl.frame = NSMakeRect(padX, y, _scopeControl.frame.size.width, _scopeControl.frame.size.height);
    y += _scopeControl.frame.size.height + 8.0;

    if (_doc.showSearching || _doc.showNoResults) {
        _doc.frame = NSMakeRect(0.0, 0.0, w, self.bounds.size.height);
        return;
    }

    // One column: each kind's heading, then its rows at their full height (the page scrolls, not the lists).
    NSMutableDictionary<NSString *, NSNumber *> *headers = [NSMutableDictionary new];
    CGFloat trackRow = SPThemeMetrics()->trackRowHeight, entityRow = [SPEntityListView rowHeight];
    NSArray<NSArray *> *sections = @[
        @[ @"Songs", _songsList, @((CGFloat)_songsList.tracks.count * trackRow) ],
        @[ @"Artists", _artistsList, @((CGFloat)_artistsList.entries.count * entityRow) ],
        @[ @"Albums", _albumsList, @((CGFloat)_albumsList.entries.count * entityRow) ],
        @[ @"Playlists", _playlistsList, @((CGFloat)_playlistsList.entries.count * entityRow) ],
    ];
    for (NSArray *section in sections) {
        NSView *list = section[1];
        if (list.hidden) continue;
        headers[section[0]] = @(y + 10.0);
        y += 38.0;
        CGFloat height = [section[2] doubleValue];
        list.frame = NSMakeRect(0.0, y, w, height);
        y += height + 14.0;
    }
    _doc.sectionHeaders = headers;
    _doc.frame = NSMakeRect(0.0, 0.0, w, MAX(self.bounds.size.height, y + clearance));
}

- (void)layout {
    [super layout];
    _scroll.frame = self.bounds;
    [self layoutDocument];
}

- (void)storeChanged:(SPChange *)change {
    if (change.recentSearches && _doc.showEmptyHome) {
        [self rebuildUI];
        return;
    }
    [_songsList applyStoreChange:change];
}

@end
