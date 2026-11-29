// Internal shared declarations for SPShell translation units.
#import "ui/shell/shell.h"
#import "ui/shell/header.h"
#import "ui/library/library.h"

NS_ASSUME_NONNULL_BEGIN

extern NSString *const kSPVolumeDefaultsKey;

@class SPShellRootView;
@class SPSidebarResizeHandleView;
@class SPShellContentHostView;
@class SPThinDividerView;

@interface SPShellDetailAreaView : NSView
@property (nonatomic, copy, nullable) void (^onLayout)(void);
@end

@interface SPShell () {
  @package
    SPStore *_store;
    NSUserDefaults *_defaults;
    SPWindow *_window;
    MCMemoryReclaimCoordinator *_reclaimCoordinator;
    id<SPAudioEngine> _audioEngine;
    SPConnectClient *_connectClient;
    SPNetClient *_netClient;
    SPSearchController *_searchController;
    BOOL _songRadioEnabled;
    void (^_onOpenPreferences)(void);
    void (^_onSignOut)(void);
    void (^_onWindowClosed)(void);

    // Flush pure-NSView root + flush dark sidebar + floating Now Playing capsule
    SPShellRootView *_rootView;
    SPSidebarResizeHandleView *_resizeHandle;
    SPSidebarView *_sidebar;
    /// The floating Liquid Glass panel the sidebar sits in, as a system split view's does.
    NSView *_sidebarGlass;
    /// Mini player: the window holds the bar alone; the full window's frame waits here.
    BOOL _miniPlayer;
    NSRect _frameBeforeMini;
    CGFloat _sidebarWidth;
    BOOL _sidebarCollapsed;

    SPShellDetailAreaView *_detailAreaView;
    SPHeaderBarView *_headerBar;
    SPShellContentHostView *_contentRegion;
    SPThinDividerView *_threeColDivider;
    SPLibraryListView *_libraryListView;
    NSView *_currentContentView;
    SPNowPlayingInspectorView *_inspectorView;
    SPPlayerBarView *_playerBar;
    SPSpeakersPopover *_speakersPopover;

    // Header search field reference & album sort state
    SPSearchField *_toolbarSearchField;
    SPAlbumSortOrder _albumSortOrder;

    // Navigation & state
    SPRoute *_currentRoute;
    NSMutableArray<SPRoute *> *_backStack;
    NSMutableArray<SPRoute *> *_forwardStack;
    SPRoute *_routeBeforeSearch;
    NSString *_lastSelectedPlaylistID;
    NSString *_lastSelectedAlbumID;
    NSString *_lastSelectedArtistID;
    BOOL _inspectorOpen;
    NSInteger _volumePercent;
    NSInteger _preMuteVolumePercent;
    BOOL _muted;
    NSRect _lastWindowFrame;
    BOOL _hasLastWindowFrame;
    NSTimer *_volumeThrottleTimer;
    NSInteger _pendingVolumePercent;

    // Startpage userTopContent cache per range ("SHORT_TERM", "MID_TERM", "LONG_TERM")
    NSMutableDictionary<NSString *, NSArray<SPTrack *> *> *_topTracksCache;
    NSMutableDictionary<NSString *, NSArray<SPArtist *> *> *_topArtistsCache;
    SPCancelToken *_topContentToken;

    // Paginated Favorites refresh state
    SPCancelToken *_favoritesRefreshToken;
    uint64_t _favoritesRefreshGeneration;
}

- (void)layoutRoot;
- (void)layoutDetailArea;
- (void)layoutContentRegion;
- (void)navigateToRoute:(SPRoute *)route pushHistory:(BOOL)pushHistory;
- (void)mountRoute:(SPRoute *)route;
- (void)syncToolbarForRoute:(SPRoute *)route;
- (void)syncNavigationButtons;
- (void)leadingHeaderAction;
- (void)handleMemoryReclaimLevel:(MCReclaimLevel)level;
- (void)handleMemoryRestore;
@end

@interface SPShell (ActionsInternal)
- (void)handleSearchInputChanged:(NSString *)text;
- (void)handleSearchEscaped;
- (void)fetchAlbumDetailsIfNeeded:(NSString *)albumID;
- (void)fetchArtistDetailsIfNeeded:(NSString *)artistID;
- (void)fetchPlaylistDetailsIfNeeded:(NSString *)playlistID;
@end

NS_ASSUME_NONNULL_END
