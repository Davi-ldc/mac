// Main window shell matching Spotifly 1:1:
// Lightweight pure-NSView root + floating Liquid Glass sidebar (NSGlassEffectView) + draggable split resize handle
// + modular Liquid Glass top header bar (SPHeaderBarView) + 2/3-column content region + optional 320pt Inspector
// + floating Liquid Glass Now Playing capsule.
#import "ui/shell/shell_internal.h"
#import "mc_image.h"
#import "mc_view.h"
#import "ui/kit/grid.h"
#import "ui/kit/list.h"
#import "model/json.h"
#import "net/hashes.h"
#import "render/icons.h"
#import "render/images.h"
#import "theme/theme.h"
#import "ui/detail/detail.h"
#import "ui/home/home.h"
#import "ui/library/library.h"
#import "ui/search/search.h"

NSString *const kSPVolumeDefaultsKey = @"sp.volumePercent";
static NSString *const kSPSidebarWidthDefaultsKey = @"sp.sidebarColumnWidth";
// The system's floating sidebar: inset from the window's edges, with corners concentric to the window's.
static const CGFloat kSidebarGlassInset = 8.0, kSidebarGlassRadius = 18.0;

@interface SPShellRootView : NSView
@property (nonatomic, copy, nullable) void (^onLayout)(void);
@end

@implementation SPShellRootView
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        self.layer.backgroundColor = SPChromeBackgroundColor().CGColor;
    }];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}
- (void)layout {
    [super layout];
    if (_onLayout) _onLayout();
}
@end

@interface SPSidebarResizeHandleView : NSView
@property (nonatomic) CGFloat currentSidebarWidth;
@property (nonatomic, copy, nullable) void (^onResize)(CGFloat newWidth);
@property (nonatomic, copy, nullable) void (^onResizeEnd)(CGFloat finalWidth);
@end

@implementation SPSidebarResizeHandleView {
    BOOL _dragging;
    CGFloat _dragStartX;
    CGFloat _dragStartWidth;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:NSCursor.resizeLeftRightCursor];
}

- (void)mouseDown:(NSEvent *)event {
    if (!self.superview) return;
    _dragging = YES;
    _dragStartX = [self.superview convertPoint:event.locationInWindow fromView:nil].x;
    _dragStartWidth = _currentSidebarWidth;
}

- (void)mouseDragged:(NSEvent *)event {
    if (!_dragging || !self.superview) return;
    CGFloat curX = [self.superview convertPoint:event.locationInWindow fromView:nil].x;
    CGFloat nextW = MIN(400.0, MAX(180.0, round(_dragStartWidth + (curX - _dragStartX))));
    _currentSidebarWidth = nextW;
    if (_onResize) _onResize(nextW);
}

- (void)mouseUp:(NSEvent *)event {
    if (!_dragging) return;
    _dragging = NO;
    CGFloat finalW = _currentSidebarWidth;
    if (self.superview) {
        CGFloat curX = [self.superview convertPoint:event.locationInWindow fromView:nil].x;
        finalW = MIN(400.0, MAX(180.0, round(_dragStartWidth + (curX - _dragStartX))));
        _currentSidebarWidth = finalW;
    }
    if (_onResizeEnd) _onResizeEnd(finalW);
}

@end

@interface SPShellContentHostView : NSView
@property (nonatomic, copy, nullable) void (^onLayout)(void);
@end

@implementation SPShellContentHostView
- (BOOL)isFlipped { return YES; }
- (void)layout {
    [super layout];
    if (_onLayout) _onLayout();
}
@end

@implementation SPShellDetailAreaView
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        self.layer.backgroundColor = SPWindowBackgroundColor().CGColor;
    }];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}
- (void)layout {
    [super layout];
    if (_onLayout) _onLayout();
}
@end

@interface SPThinDividerView : NSView
@end

@implementation SPThinDividerView
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    return self;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        self.layer.backgroundColor = SPSeparatorColor().CGColor;
    }];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}
@end

@implementation SPShell

- (instancetype)initWithStore:(SPStore *)store
                  audioEngine:(id<SPAudioEngine>)audioEngine
                    netClient:(SPNetClient *)netClient
                connectClient:(SPConnectClient *)connectClient
                     defaults:(NSUserDefaults *)defaults {
    if (!(self = [super init])) return nil;
    _store = store;
    _audioEngine = audioEngine;
    _netClient = netClient;
    _connectClient = connectClient;
    _defaults = defaults ?: NSUserDefaults.standardUserDefaults;
    _songRadioEnabled = YES;

    _currentRoute = [SPRoute home];
    _backStack = [NSMutableArray new];
    _forwardStack = [NSMutableArray new];
    _topTracksCache = [NSMutableDictionary new];
    _topArtistsCache = [NSMutableDictionary new];

    if ([_defaults objectForKey:kSPVolumeDefaultsKey] != nil) {
        _volumePercent = MIN(100, MAX(0, [_defaults integerForKey:kSPVolumeDefaultsKey]));
    } else {
        _volumePercent = 80;
    }
    _preMuteVolumePercent = (_volumePercent > 0) ? _volumePercent : 80;
    [_audioEngine setVolumePercent:_volumePercent];

    _searchController = [[SPSearchController alloc] initWithStore:_store client:(SPNetClient * _Nonnull)_netClient];
    _searchController.delegate = self;
    [_store addObserver:self];

    __weak typeof(self) weakSelf = self;
    _reclaimCoordinator = [[MCMemoryReclaimCoordinator alloc] initWithOnReclaim:^(MCReclaimLevel level) {
        [weakSelf handleMemoryReclaimLevel:level];
    }];
    _reclaimCoordinator.onRestore = ^{
        [weakSelf handleMemoryRestore];
    };
    return self;
}

- (void)dealloc {
    [_favoritesRefreshToken cancel];
    [_topContentToken cancel];
    [_volumeThrottleTimer invalidate];
    [_reclaimCoordinator invalidate];
    [_store removeObserver:self];
    if (_window) {
        SPWindow *win = _window;
        _window = nil;
        win.delegate = nil;
        [self tearDownViewsForWindow:win];
        [win orderOut:nil];
        [win close];
    }
}

#pragma mark - Public Accessors

- (SPWindow *)window { return _window; }
- (SPSearchField *)toolbarSearchField { return _toolbarSearchField; }
- (NSView *)currentContentView { return _currentContentView; }
- (SPSidebarView *)sidebarView { return _sidebar; }
- (SPPlayerBarView *)playerBarView { return _playerBar; }
- (MCMemoryReclaimCoordinator *)reclaimCoordinator { return _reclaimCoordinator; }
- (BOOL)isWindowOpen { return _window != nil; }

- (void)setNetClient:(SPNetClient *)netClient {
    _netClient = netClient;
    _searchController = [[SPSearchController alloc] initWithStore:_store client:(SPNetClient * _Nonnull)_netClient];
    _searchController.delegate = self;
}

#pragma mark - Window Lifecycle (Pure-NSView Shell + Floating Liquid Glass Sidebar & Header)

- (SPWindow *)ensureWindow {
    if (_window) return _window;

    CGFloat savedSidebarW = [_defaults doubleForKey:kSPSidebarWidthDefaultsKey];
    if (savedSidebarW < 180.0 || savedSidebarW > 400.0) {
        savedSidebarW = SPThemeMetrics()->sidebarWidth;
    }
    _sidebarWidth = savedSidebarW;

    NSRect initialRect = _hasLastWindowFrame ? _lastWindowFrame : NSMakeRect(0.0, 0.0, 1260.0, 780.0);
    _window = [[SPWindow alloc] initWithContentRect:initialRect];
    _window.title = @"Home";
    _window.delegate = self;
    [_reclaimCoordinator attachWindow:_window];

    __weak typeof(self) weakSelf = self;
    _window.onSpaceTogglePlayPause = ^{ [weakSelf togglePlayPause]; };
    _window.onFocusSearch = ^{ [weakSelf focusSearchFieldSelectingAll:YES]; };
    _window.onNavigateHome = ^{ [weakSelf openHome]; };
    _window.onNavigateBack = ^{ [weakSelf goBack]; };
    _window.onNavigateForward = ^{ [weakSelf goForward]; };

    NSRect rootBounds = NSMakeRect(0.0, 0.0, initialRect.size.width, initialRect.size.height);
    _rootView = [[SPShellRootView alloc] initWithFrame:rootBounds];
    _rootView.onLayout = ^{ [weakSelf layoutRoot]; };

    // 1. Detail area: top header bar + content region + optional 320pt Inspector
    _detailAreaView = [[SPShellDetailAreaView alloc] initWithFrame:rootBounds];
    _detailAreaView.onLayout = ^{ [weakSelf layoutDetailArea]; };
    [_rootView addSubview:_detailAreaView];

    _contentRegion = [[SPShellContentHostView alloc] initWithFrame:NSZeroRect];
    _contentRegion.onLayout = ^{ [weakSelf layoutContentRegion]; };
    [_detailAreaView addSubview:_contentRegion];

    if (_inspectorOpen) {
        _inspectorView = [[SPNowPlayingInspectorView alloc] initWithFrame:NSZeroRect store:_store navigator:self];
        [_detailAreaView addSubview:_inspectorView];
    }

    _headerBar = [[SPHeaderBarView alloc] initWithFrame:NSMakeRect(0.0, 0.0, rootBounds.size.width, SPThemeMetrics()->toolbarHeight)];
    _headerBar.onToggleSidebar = ^{ [weakSelf toggleSidebar]; };
    _headerBar.onLeadingAction = ^{ [weakSelf leadingHeaderAction]; };
    _headerBar.onNewPlaylist = ^{ [weakSelf promptCreatePlaylist]; };
    _headerBar.onAlbumSortChanged = ^(SPAlbumSortOrder order) {
        SPShell *s = weakSelf;
        if (!s) return;
        s->_albumSortOrder = order;
        if (s->_libraryListView.kind == SPLibraryListAlbums) {
            s->_libraryListView.albumSortOrder = order;
        }
    };
    _headerBar.onShare = ^(NSView *anchor) { [weakSelf shareOpenEntityFromView:anchor]; };
    _headerBar.onMore = ^(NSView *anchor) { [weakSelf showOpenEntityMenuFromView:anchor]; };
    _headerBar.onGoBack = ^{ [weakSelf goBack]; };
    _headerBar.onGoForward = ^{ [weakSelf goForward]; };
    [_detailAreaView addSubview:_headerBar];

    _toolbarSearchField = _headerBar.searchField;
    _toolbarSearchField.onTextChange = ^(NSString *text) {
        [weakSelf handleSearchInputChanged:text];
    };
    _toolbarSearchField.onSubmit = ^(NSString *text) {
        SPShell *s = weakSelf;
        if (!s) return;
        if (s->_currentRoute.kind == SPRouteFavorites) return;
        NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (trimmed.length) {
            [s->_store recordRecentSearch:trimmed];
            if (s->_currentRoute.kind != SPRouteSearch) {
                s->_routeBeforeSearch = s->_currentRoute;
                [s navigateToRoute:[SPRoute search] pushHistory:YES];
            }
            [s->_searchController submitQuery:trimmed];
        }
    };
    _toolbarSearchField.onEscape = ^{
        [weakSelf handleSearchEscaped];
    };

    NSRect sidebarRect = NSMakeRect(0.0, 0.0, _sidebarWidth, rootBounds.size.height);
    _sidebar = [[SPSidebarView alloc] initWithFrame:sidebarRect
                                              store:_store
                                          navigator:self
                                      hostedInGlass:YES];
    _sidebarGlass = SPCreateGlassSurfaceView(sidebarRect, kSidebarGlassRadius, SPGlassSurfaceSidebar, _sidebar);
    [_rootView addSubview:_sidebarGlass];

    // 3. Lightweight invisible resize handle along trailing edge of flush sidebar
    _resizeHandle = [[SPSidebarResizeHandleView alloc] initWithFrame:NSZeroRect];
    _resizeHandle.currentSidebarWidth = _sidebarWidth;
    _resizeHandle.onResize = ^(CGFloat newWidth) {
        SPShell *s = weakSelf;
        if (!s) return;
        s->_sidebarWidth = newWidth;
        [s layoutRoot];
    };
    _resizeHandle.onResizeEnd = ^(CGFloat finalWidth) {
        SPShell *s = weakSelf;
        if (!s) return;
        s->_sidebarWidth = finalWidth;
        [s->_defaults setDouble:finalWidth forKey:kSPSidebarWidthDefaultsKey];
        [s layoutRoot];
    };
    [_rootView addSubview:_resizeHandle];

    // 4. Floating Liquid Glass Now Playing capsule, above every column so the page scrolls under it
    _playerBar = [[SPPlayerBarView alloc] initWithFrame:NSZeroRect store:_store navigator:self];
    _playerBar.volumePercent = _volumePercent;
    _playerBar.muted = _muted;
    _playerBar.inspectorOpen = _inspectorOpen;
    [_rootView addSubview:_playerBar];

    _window.contentView = _rootView;

    if (_hasLastWindowFrame) {
        [_window setFrame:_lastWindowFrame display:NO];
    }
    if (_currentRoute.kind == SPRouteSearch && _searchController.currentQuery.length > 0) {
        _toolbarSearchField.stringValue = _searchController.currentQuery;
    }
    [self mountRoute:_currentRoute];
    [self syncToolbarForRoute:_currentRoute];
    [self syncNavigationButtons];
    [self layoutRoot];
    [_window layoutIfNeeded];
    return _window;
}

- (void)showWindow {
    BOOL shouldCenter = (!_window && !_hasLastWindowFrame);
    SPWindow *win = [self ensureWindow];
    if (shouldCenter) [win center];
    [win makeKeyAndOrderFront:nil];
}

- (void)toggleSidebar {
    _sidebarCollapsed = !_sidebarCollapsed;
    if (_window) {
        [self layoutRoot];
        [_rootView layoutSubtreeIfNeeded];
    }
}

- (void)tearDownViewsForWindow:(SPWindow *)win {
    [_reclaimCoordinator detachWindow];
    [_favoritesRefreshToken cancel];
    _favoritesRefreshToken = nil;
    _favoritesRefreshGeneration++;
    if (win) {
        // A window closed as the mini player comes back as the full one.
        _lastWindowFrame = _miniPlayer ? _frameBeforeMini : win.frame;
        _miniPlayer = NO;
        _hasLastWindowFrame = YES;
        if (_sidebarWidth >= 180.0 && _sidebarWidth <= 400.0) {
            [_defaults setDouble:_sidebarWidth forKey:kSPSidebarWidthDefaultsKey];
        }
        win.onSpaceTogglePlayPause = nil;
        win.onFocusSearch = nil;
        win.onNavigateHome = nil;
        win.onNavigateBack = nil;
        win.onNavigateForward = nil;
    }
    [_topContentToken cancel];
    _topContentToken = nil;
    [_volumeThrottleTimer invalidate];
    _volumeThrottleTimer = nil;
    [_speakersPopover close];
    _speakersPopover = nil;
    [_playerBar stopProgressTimer];
    [_searchController cancel];

    if (_rootView) {
        SPReleaseViewImages(_rootView);
        _rootView.onLayout = nil;
    }
    if (_detailAreaView) {
        SPReleaseViewImages(_detailAreaView);
        _detailAreaView.onLayout = nil;
    }
    if (_contentRegion) {
        SPReleaseViewImages(_contentRegion);
        _contentRegion.onLayout = nil;
    }
    if (_resizeHandle) {
        _resizeHandle.onResize = nil;
        _resizeHandle.onResizeEnd = nil;
        [_resizeHandle removeFromSuperview];
    }
    if (_headerBar) {
        _headerBar.onToggleSidebar = nil;
        _headerBar.onLeadingAction = nil;
        _headerBar.onNewPlaylist = nil;
        _headerBar.onAlbumSortChanged = nil;
        _headerBar.onGoBack = nil;
        _headerBar.onGoForward = nil;
        [_headerBar removeFromSuperview];
    }
    if (_toolbarSearchField) {
        _toolbarSearchField.onTextChange = nil;
        _toolbarSearchField.onSubmit = nil;
        _toolbarSearchField.onEscape = nil;
        _toolbarSearchField.onFocus = nil;
    }
    if (_currentContentView) {
        SPReleaseViewImages(_currentContentView);
        [_currentContentView removeFromSuperview];
    }
    if (_libraryListView) {
        SPReleaseViewImages(_libraryListView);
        [_libraryListView removeFromSuperview];
    }
    if (_inspectorView) {
        SPReleaseViewImages(_inspectorView);
        [_inspectorView removeFromSuperview];
    }
    if (_playerBar) {
        SPReleaseViewImages(_playerBar);
        [_playerBar removeFromSuperview];
    }
    if (_sidebar) {
        SPReleaseViewImages(_sidebar);
        [_sidebarGlass removeFromSuperview];
    }

    win.contentView = nil;

    _rootView = nil;
    _resizeHandle = nil;
    _headerBar = nil;
    _currentContentView = nil;
    _libraryListView = nil;
    _threeColDivider = nil;
    _inspectorView = nil;
    _playerBar = nil;
    _contentRegion = nil;
    _detailAreaView = nil;
    _sidebar = nil;
    _sidebarGlass = nil;
    _toolbarSearchField = nil;

    [_store.database releaseMemory];
}

- (void)closeWindowReleasingViews {
    if (!_window) return;
    SPWindow *win = _window;
    _window = nil;
    win.delegate = nil;

    [self tearDownViewsForWindow:win];
    [win orderOut:nil];
    [win close];

    if (_onWindowClosed) _onWindowClosed();
}

- (void)windowWillClose:(NSNotification *)notification {
    if (notification.object == _window) {
        SPWindow *win = _window;
        _window = nil;
        win.delegate = nil;
        [self tearDownViewsForWindow:win];
        if (_onWindowClosed) _onWindowClosed();
    }
}

#pragma mark - Header Controls & Route Synchronization

- (void)leadingHeaderAction {
    if (_currentRoute.kind == SPRouteQueue) {
        if ([_currentContentView isKindOfClass:SPQueuePageView.class]) {
            [(SPQueuePageView *)_currentContentView scrollToCurrentTrack];
        }
    } else {
        [self refreshCurrentSection];
    }
}

- (void)syncToolbarForRoute:(SPRoute *)route {
    if (!_window) return;

    NSString *title = @"Home";
    switch (route.kind) {
        case SPRouteHome: title = @"Home"; break;
        case SPRouteSearch: title = @"Search"; break;
        case SPRouteQueue: title = @"Queue"; break;
        case SPRouteSpeakers: title = @"Connect to a device"; break;
        case SPRouteFavorites: title = @"Liked Songs"; break;
        case SPRoutePlaylists: title = @"Playlists"; break;
        case SPRouteAlbums: title = @"Albums"; break;
        case SPRouteArtists: title = @"Artists"; break;
        case SPRouteProfile: title = @"Profile"; break;
        case SPRoutePlaylistDetail: {
            SPPlaylist *pl = route.entityID.length ? [_store playlistWithID:route.entityID] : nil;
            title = pl.name.length ? pl.name : @"Playlists";
            break;
        }
        case SPRouteAlbumDetail: {
            SPAlbum *al = route.entityID.length ? [_store albumWithID:route.entityID] : nil;
            title = al.name.length ? al.name : @"Albums";
            break;
        }
        case SPRouteArtistDetail: {
            SPArtist *ar = route.entityID.length ? [_store artistWithID:route.entityID] : nil;
            title = ar.name.length ? ar.name : @"Artists";
            break;
        }
    }
    _window.title = title;
    _headerBar.pageTitle = title;

    // Spotifly's toolbar: refresh where the section has something to fetch again, the locate
    // button on the queue, Share and More for the open album, artist or playlist.
    BOOL showScrollCurrent = (route.kind == SPRouteQueue);
    BOOL refreshes = route.kind == SPRouteHome || route.kind == SPRouteFavorites || [self isThreeColumnRoute:route];
    _headerBar.showLeadingAction = showScrollCurrent || refreshes;
    _headerBar.leadingIsScrollToCurrent = showScrollCurrent;
    _headerBar.showEntityActions = route.entityID.length > 0 &&
        (route.kind == SPRoutePlaylistDetail || route.kind == SPRouteAlbumDetail || route.kind == SPRouteArtistDetail);

    _headerBar.showNewPlaylist = (route.kind == SPRoutePlaylists || route.kind == SPRoutePlaylistDetail);
    _headerBar.showAlbumSort = (route.kind == SPRouteAlbums || route.kind == SPRouteAlbumDetail);
    _headerBar.albumSortOrder = _albumSortOrder;

    _toolbarSearchField.placeholderString = (route.kind == SPRouteFavorites)
        ? @"Search in Liked Songs"
        : @"Songs, Artists, Albums, Playlists";
}

- (nullable id)openEntity {
    NSString *entityID = _currentRoute.entityID;
    if (!entityID.length) return nil;
    if (_currentRoute.kind == SPRoutePlaylistDetail) return [_store playlistWithID:entityID];
    if (_currentRoute.kind == SPRouteAlbumDetail) return [_store albumWithID:entityID];
    if (_currentRoute.kind == SPRouteArtistDetail) return [_store artistWithID:entityID];
    return nil;
}

- (void)shareOpenEntityFromView:(NSView *)anchor {
    // spotify:album:<id> is open.spotify.com/album/<id>.
    NSArray<NSString *> *parts = [[[self openEntity] valueForKey:@"uri"] componentsSeparatedByString:@":"];
    if (parts.count != 3) return;
    NSURL *link = [NSURL URLWithString:[NSString stringWithFormat:@"https://open.spotify.com/%@/%@", parts[1], parts[2]]];
    if (link) [[[NSSharingServicePicker alloc] initWithItems:@[ link ]] showRelativeToRect:anchor.bounds ofView:anchor preferredEdge:NSRectEdgeMinY];
}

- (void)showOpenEntityMenuFromView:(NSView *)anchor {
    // A playlist's own page knows its owner's items (edit, delete).
    if ([_currentContentView isKindOfClass:SPPlaylistDetailView.class]) {
        return [(SPPlaylistDetailView *)_currentContentView showPlaylistMenuFromView:anchor];
    }
    id entity = [self openEntity];
    NSMenu *menu = entity ? SPBuildEntityContextMenu(entity, NO, [entity valueForKey:@"uri"], _store, self) : nil;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0.0, anchor.bounds.size.height + 4.0) inView:anchor];
}

#pragma mark - Layout (Flush Dark Sidebar + 2/3-Column Content + Inspector + Floating Now Playing Capsule)

- (void)layoutRoot {
    if (!_rootView) return;
    CGFloat w = _rootView.bounds.size.width;
    CGFloat availH = _rootView.bounds.size.height;
    CGFloat clampedSbW = MIN(400.0, MAX(180.0, _sidebarWidth));
    CGFloat barH = SPThemeMetrics()->nowPlayingBarHeight;

    _detailAreaView.hidden = _miniPlayer;
    if (_miniPlayer) {
        _sidebarGlass.hidden = _resizeHandle.hidden = YES;
        // Under the traffic lights, which keep the strip above the bar.
        _playerBar.frame = NSMakeRect(10.0, availH - barH - 8.0, MAX(0.0, w - 20.0), barH);
        return;
    }
    _sidebarGlass.hidden = _sidebarCollapsed;
    if (_sidebarCollapsed) {
        _resizeHandle.hidden = YES;
        _detailAreaView.frame = NSMakeRect(0.0, 0.0, w, availH);
    } else {
        _resizeHandle.hidden = NO;
        CGFloat sbW = MIN(clampedSbW, MAX(180.0, w - 460.0));
        _sidebarGlass.frame = NSMakeRect(kSidebarGlassInset, kSidebarGlassInset, sbW - kSidebarGlassInset,
                                         availH - 2.0 * kSidebarGlassInset);
        _resizeHandle.currentSidebarWidth = _sidebarWidth;
        _resizeHandle.frame = NSMakeRect(sbW - 3.0, 0.0, 6.0, availH);
        _detailAreaView.frame = NSMakeRect(sbW, 0.0, MAX(0.0, w - sbW), availH);
    }
    _headerBar.sidebarCollapsed = _sidebarCollapsed;
    [self layoutDetailArea];
}

- (void)layoutDetailArea {
    if (!_detailAreaView) return;
    CGFloat w = _detailAreaView.bounds.size.width;
    CGFloat h = _detailAreaView.bounds.size.height;
    CGFloat topY = SPThemeMetrics()->toolbarHeight;
    _headerBar.frame = NSMakeRect(0.0, 0.0, w, topY);

    CGFloat availH = MAX(0.0, h - topY);
    CGFloat inspW = (_inspectorOpen && _inspectorView) ? MIN(SPThemeMetrics()->inspectorWidth, MAX(240.0, floor(w * 0.34))) : 0.0;

    _contentRegion.frame = NSMakeRect(0.0, topY, MAX(0.0, w - inspW), availH);
    if (_inspectorView) {
        _inspectorView.frame = NSMakeRect(w - inspW, topY, inspW, availH);
    }
    [self layoutPlayerBar];
    [self layoutContentRegion];
}

/// Centres the capsule over the content region (the page, or the library column and its page),
/// never over the sidebar or the inspector, as Spotifly overlays it on its content region.
- (void)layoutPlayerBar {
    if (!_playerBar || !_contentRegion || _miniPlayer) return;
    const SPLayoutMetrics *m = SPThemeMetrics();
    NSRect region = [_rootView convertRect:_contentRegion.frame fromView:_detailAreaView];
    CGFloat barW = MAX(0.0, MIN(m->nowPlayingBarMaxWidth, region.size.width - 40.0));
    _playerBar.frame = NSMakeRect(floor(NSMidX(region) - barW * 0.5),
                                  NSMaxY(region) - m->nowPlayingBarBottomPadding - m->nowPlayingBarHeight,
                                  barW, m->nowPlayingBarHeight);
}

- (BOOL)isThreeColumnRoute:(SPRoute *)route {
    return route.kind == SPRoutePlaylists || route.kind == SPRoutePlaylistDetail ||
           route.kind == SPRouteAlbums || route.kind == SPRouteAlbumDetail ||
           route.kind == SPRouteArtists || route.kind == SPRouteArtistDetail;
}

- (void)layoutContentRegion {
    if (!_contentRegion) return;
    CGFloat w = _contentRegion.bounds.size.width;
    CGFloat h = _contentRegion.bounds.size.height;

    if (_libraryListView && [self isThreeColumnRoute:_currentRoute]) {
        // Spotifly 3-column split: list column clamp(190, 28%, 260) on left + 1pt divider + detail on right.
        CGFloat listW = MIN(260.0, MAX(185.0, floor(w * 0.28)));
        if (w < 440.0) listW = floor(w * 0.38);
        _libraryListView.frame = NSMakeRect(0.0, 0.0, listW, h);
        if (!_threeColDivider) {
            _threeColDivider = [[SPThinDividerView alloc] initWithFrame:NSZeroRect];
            [_contentRegion addSubview:_threeColDivider];
        }
        _threeColDivider.hidden = NO;
        _threeColDivider.frame = NSMakeRect(listW, 0.0, 1.0, h);
        _currentContentView.frame = NSMakeRect(listW + 1.0, 0.0, MAX(0.0, w - listW - 1.0), h);
    } else {
        _threeColDivider.hidden = YES;
        _currentContentView.frame = _contentRegion.bounds;
    }
}

#pragma mark - Navigation & Route Mounting

- (void)navigateToRoute:(SPRoute *)route pushHistory:(BOOL)push {
    if (!route) return;
    SPRouteKind prevKind = _currentRoute.kind;

    // Auto-select first entity when entering a 3-column library section with no selection (matching Spotifly selectFirstIfNeeded).
    if (route.kind == SPRoutePlaylists) {
        NSString *pick = _lastSelectedPlaylistID.length ? _lastSelectedPlaylistID : _store.libraryPlaylists.firstObject.playlistID;
        if (pick.length) route = [SPRoute playlistWithID:pick];
    } else if (route.kind == SPRouteAlbums) {
        NSString *pick = _lastSelectedAlbumID.length ? _lastSelectedAlbumID : _store.libraryAlbums.firstObject.albumID;
        if (pick.length) route = [SPRoute albumWithID:pick];
    } else if (route.kind == SPRouteArtists) {
        NSString *pick = _lastSelectedArtistID.length ? _lastSelectedArtistID : _store.libraryArtists.firstObject.artistID;
        if (pick.length) route = [SPRoute artistWithID:pick];
    }

    if (route.kind == SPRoutePlaylistDetail && route.entityID.length) _lastSelectedPlaylistID = route.entityID;
    else if (route.kind == SPRouteAlbumDetail && route.entityID.length) _lastSelectedAlbumID = route.entityID;
    else if (route.kind == SPRouteArtistDetail && route.entityID.length) _lastSelectedArtistID = route.entityID;

    if (push && _currentRoute && ![_currentRoute isEqual:route]) {
        [_backStack addObject:_currentRoute];
        if (_backStack.count > 40) [_backStack removeObjectAtIndex:0];
        [_forwardStack removeAllObjects];
    }
    _currentRoute = route;

    if (_window) {
        if (prevKind == SPRouteSearch && route.kind != SPRouteSearch) {
            [_searchController cancel];
        }
        if (route.kind != SPRouteSearch && route.kind != SPRouteFavorites && [_window isEditingText]) {
            [_window makeFirstResponder:nil];
        }
        // Clear stale search text whenever navigating to a non-search route (without re-triggering search);
        // keep in-progress typed text intact when entering Search, and restore prior query when returning via Back.
        if (route.kind == SPRouteSearch) {
            if (prevKind == SPRouteFavorites) {
                _toolbarSearchField.stringValue = _searchController.currentQuery ?: @"";
            } else if (prevKind != SPRouteSearch && _toolbarSearchField.stringValue.length == 0 && _searchController.currentQuery.length > 0) {
                _toolbarSearchField.stringValue = _searchController.currentQuery;
            }
        } else if (route.kind == SPRouteFavorites) {
            if (prevKind != SPRouteFavorites) {
                _toolbarSearchField.stringValue = @"";
            }
        } else {
            _toolbarSearchField.stringValue = @"";
        }

        [self mountRoute:route];
        [self syncToolbarForRoute:route];
        [self syncNavigationButtons];
    }
}

- (void)ensureLibraryColumnForKind:(SPLibraryListKind)kind selectedID:(nullable NSString *)selectedID {
    if (!_libraryListView || _libraryListView.kind != kind) {
        if (_libraryListView) {
            SPReleaseViewImages(_libraryListView);
            [_libraryListView removeFromSuperview];
            _libraryListView = nil;
        }
        _libraryListView = [[SPLibraryListView alloc] initWithFrame:NSZeroRect kind:kind store:_store navigator:self];
        if (kind == SPLibraryListAlbums) _libraryListView.albumSortOrder = _albumSortOrder;
        [_contentRegion addSubview:_libraryListView];
    }
    _libraryListView.selectedEntityID = selectedID;
}

- (void)removeLibraryColumnIfPresent {
    if (_libraryListView) {
        SPReleaseViewImages(_libraryListView);
        [_libraryListView removeFromSuperview];
        _libraryListView = nil;
    }
}

- (void)mountRoute:(SPRoute *)route {
    if (!_contentRegion) return;
    if (_currentContentView) {
        SPReleaseViewImages(_currentContentView);
        [_currentContentView removeFromSuperview];
        _currentContentView = nil;
    }

    NSRect bounds = _contentRegion.bounds;
    NSView *view = nil;

    if ([self isThreeColumnRoute:route]) {
        if (route.kind == SPRoutePlaylists || route.kind == SPRoutePlaylistDetail) {
            [self ensureLibraryColumnForKind:SPLibraryListPlaylists selectedID:route.entityID];
        } else if (route.kind == SPRouteAlbums || route.kind == SPRouteAlbumDetail) {
            [self ensureLibraryColumnForKind:SPLibraryListAlbums selectedID:route.entityID];
        } else {
            [self ensureLibraryColumnForKind:SPLibraryListArtists selectedID:route.entityID];
        }
    } else {
        [self removeLibraryColumnIfPresent];
    }

    switch (route.kind) {
        case SPRouteHome: {
            SPHomeView *hv = [[SPHomeView alloc] initWithFrame:bounds store:_store navigator:self];
            NSString *rk = hv.selectedRangeKey;
            if (_topTracksCache[rk] || _topArtistsCache[rk]) {
                [hv setTopTracks:_topTracksCache[rk] ?: @[] topArtists:_topArtistsCache[rk] ?: @[] forRange:rk];
            } else {
                [self requestTopContentForRange:rk];
            }
            view = hv;
            break;
        }
        case SPRouteSearch: {
            SPSearchView *sv = [[SPSearchView alloc] initWithFrame:bounds store:_store navigator:self];
            if (_searchController.currentResults) {
                [sv applyResults:_searchController.currentResults remotePending:_searchController.isRemoteSearchPending];
            }
            view = sv;
            break;
        }
        case SPRouteQueue:
            view = [[SPQueuePageView alloc] initWithFrame:bounds store:_store navigator:self];
            break;
        case SPRouteSpeakers: {
            SPSpeakersPageView *spv = [[SPSpeakersPageView alloc] initWithFrame:bounds store:_store navigator:self];
            spv.volumePercent = _volumePercent;
            view = spv;
            break;
        }
        case SPRouteProfile:
            view = [[SPProfileView alloc] initWithFrame:bounds store:_store navigator:self];
            break;
        case SPRouteFavorites:
            view = [[SPFavoritesView alloc] initWithFrame:bounds store:_store navigator:self];
            break;
        case SPRoutePlaylists:
            view = [[SPEmptyDetailView alloc] initWithFrame:bounds message:@"Select a playlist" symbolName:@"music.note.list"];
            break;
        case SPRouteAlbums:
            view = [[SPEmptyDetailView alloc] initWithFrame:bounds message:@"Select an album" symbolName:@"opticaldisc"];
            break;
        case SPRouteArtists:
            view = [[SPEmptyDetailView alloc] initWithFrame:bounds message:@"Select an artist" symbolName:@"mic.fill"];
            break;
        case SPRouteAlbumDetail:
            view = [[SPAlbumDetailView alloc] initWithFrame:bounds albumID:route.entityID ?: @"" store:_store navigator:self];
            [self fetchAlbumDetailsIfNeeded:route.entityID];
            break;
        case SPRouteArtistDetail:
            view = [[SPArtistDetailView alloc] initWithFrame:bounds artistID:route.entityID ?: @"" store:_store navigator:self];
            [self fetchArtistDetailsIfNeeded:route.entityID];
            break;
        case SPRoutePlaylistDetail:
            view = [[SPPlaylistDetailView alloc] initWithFrame:bounds playlistID:route.entityID ?: @"" store:_store navigator:self];
            [self fetchPlaylistDetailsIfNeeded:route.entityID];
            break;
    }

    _currentContentView = view;
    if (view) {
        [_contentRegion addSubview:view];
    }
    _sidebar.activeRoute = route;
    [self layoutContentRegion];
}

- (void)syncNavigationButtons {
    [_headerBar setCanGoBack:self.canGoBack canGoForward:self.canGoForward];
    _playerBar.inspectorOpen = _inspectorOpen;
}

#pragma mark - Memory Reclaim & Restore

static void SPDrainReusePoolsRecursively(NSView *view) {
    if (!view) return;
    if ([view isKindOfClass:SPListView.class]) {
        [(SPListView *)view drainReusePool];
    } else if ([view isKindOfClass:SPCardGridView.class]) {
        [(SPCardGridView *)view drainReusePool];
    } else if ([view isKindOfClass:SPCardShelfView.class]) {
        [(SPCardShelfView *)view drainReusePool];
    }
    NSView *glassContent = MCGlassContentView(view);
    if (glassContent && glassContent != view && glassContent.superview != view) {
        SPDrainReusePoolsRecursively(glassContent);
    }
    for (NSView *sub in view.subviews) {
        SPDrainReusePoolsRecursively(sub);
    }
}

- (void)handleMemoryReclaimLevel:(MCReclaimLevel)level {
    BOOL actuallyHidden = (_window != nil) &&
                          (!_window.visible || _window.miniaturized || (NSApp && NSApp.hidden));

    if (level == MCReclaimLevelSoft) {
        SPEvictImagesLargerThanPixels(128.0);
        [[MCImageCache sharedCache] evictMatching:^BOOL(NSString *path, NSUInteger pixels) {
            (void)path;
            return pixels > 128;
        }];
        if (_window.contentView) {
            SPDrainReusePoolsRecursively(_window.contentView);
            if (actuallyHidden) {
                MCClearLayerContentsRecursively(_window.contentView);
            }
        }
        [_searchController trimCacheToCount:4];
        [_store.database releaseMemory];
        return;
    }

    SPEvictAllImages();
    [[MCImageCache sharedCache] evictAll];
    if (_window.contentView) {
        SPReleaseViewImages(_window.contentView);
        SPDrainReusePoolsRecursively(_window.contentView);
        if (actuallyHidden) {
            MCClearLayerContentsRecursively(_window.contentView);
        }
    }
    [_searchController clearCache];
    [_topTracksCache removeAllObjects];
    [_topArtistsCache removeAllObjects];
    [_store.database releaseMemory];
}

- (void)handleMemoryRestore {
    if (_window.contentView) {
        MCMarkNeedsDisplayRecursively(_window.contentView);
    }
    [_playerBar syncFromStore];
}

@end
