// Application lifecycle: overlapped Keychain+SQLite preload, first frame before network, menus, and window-close playback retention.
#import "app/app_internal.h"
#import "mc_mem.h"
#import "app/trace.h"
#import "model/json.h"
#import "render/images.h"
#import "theme/theme.h"


NSString *const kSPSongRadioKey = @"sp.songRadioEnabled";

#pragma mark - SPAppPreload

@interface SPAppPreload ()
@property (nonatomic, strong, readwrite) dispatch_group_t group;
@property (nonatomic, strong, readwrite) id<SPSecretStore> secretStore;
@property (nonatomic, strong, readwrite, nullable) SPSessionBlob *session;
@property (nonatomic, strong, readwrite, nullable) SPStore *store;
@end

@implementation SPAppPreload

+ (instancetype)startAsync {
    SPAppPreload *p = [SPAppPreload new];
    p.group = dispatch_group_create();
    p.secretStore = [SPKeychain sessionKeychain];

    dispatch_group_enter(p.group);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Prime theme tokens in parallel with AppKit startup.
        (void)SPThemeDarkPalette();
        (void)SPThemeTypography();
        (void)SPThemeMetrics();

        // Single Keychain read off the main thread.
        SPSessionBlob *blob = SPLoadSessionBlob(p.secretStore);
        p.session = blob;
        SPTraceLaunch("launch:keychain");

        if (blob) {
            NSURL *dbURL = [SPDatabase URLForAccount:blob.accountKey];
            SPDatabase *db = [SPDatabase databaseAtURL:dbURL];
            p.store = [[SPStore alloc] initWithDatabase:db];
            SPTraceLaunch("launch:database");
        }
        dispatch_group_leave(p.group);
    });
    return p;
}

@end

#pragma mark - SPAppController

@implementation SPAppController

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _localTakeoverGraceWindow = 3.5;
    return self;
}

- (void)dealloc {
    [self removeGlobalShortcutMonitor];
}

- (SPShell *)shell { return _shell; }
- (SPStore *)store { return _store; }
- (id<SPAudioEngine>)audioEngine { return _audioEngine; }
- (SPPreferencesWindowController *)prefsController { return _prefsController; }

- (void)attachShell:(SPShell *)shell {
    _shell = shell;
}

- (void)attachAudioEngine:(id<SPAudioEngine>)engine
                    store:(SPStore *)store
                netClient:(SPNetClient *)netClient
            connectClient:(SPConnectClient *)connectClient
                mediaKeys:(SPMediaKeysBridge *)mediaKeys {
    _audioEngine = engine;
    _store = store;
    _netClient = netClient;
    _connectClient = connectClient;
    _mediaKeys = mediaKeys;
    if (!_hydratingTrackIDs) _hydratingTrackIDs = [NSMutableSet new];
    if (!_bootTokens) _bootTokens = [NSMutableArray new];
}

- (void)trackBootToken:(SPCancelToken *)token {
    if (!token) return;
    if (!_bootTokens) _bootTokens = [NSMutableArray new];
    [_bootTokens addObject:token];
}

- (void)cancelBootTokens {
    for (SPCancelToken *t in _bootTokens) [t cancel];
    [_bootTokens removeAllObjects];
}

#pragma mark - NSApplicationDelegate

- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    (void)notification;
    SPApplySavedAppearancePreference();
    // Install the menu bar synchronously before finishLaunching completes; macOS ignores a
    // mainMenu assigned only in a post-frame run loop observer, leaving Cmd+Q/V/C broken.
    NSApp.mainMenu = [self buildMainMenu];
    [self installGlobalShortcutMonitor];
    signal(SIGTERM, SIG_IGN);
    _termSignal = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_termSignal, ^{ [NSApp terminate:nil]; });
    dispatch_resume(_termSignal);

    // Pause Connect across system sleep so a heartbeat during sleep/DarkWake cannot send a
    // rotating refresh token whose response is lost before the Mac sleeps again.
    __weak typeof(self) weakApp = self;
    NSNotificationCenter *wsCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    _sleepObserver = [wsCenter addObserverForName:NSWorkspaceWillSleepNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        (void)note;
        SPAppController *s = weakApp;
        if (!s) return;
        s->_wakeGeneration++;
        if (s->_connectClient) {
            s->_reconnectAfterWake = YES;
            [s->_connectClient disconnect];
        }
    }];
    _wakeObserver = [wsCenter addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        (void)note;
        SPAppController *s = weakApp;
        if (!s || !s->_reconnectAfterWake || !s->_connectClient) return;
        s->_reconnectAfterWake = NO;
        uint64_t wakeGen = ++s->_wakeGeneration;
        uint64_t sessGen = s->_sessionGeneration;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            SPAppController *inner = weakApp;
            if (!inner || inner->_wakeGeneration != wakeGen || inner->_sessionGeneration != sessGen) return;
            [inner->_connectClient connect];
        });
    }];

    SPAppPreload *preload = _preload;
    if (!preload) {
        [self showSignInWindow];
        return;
    }

    // Usually preload already finished while AppKit initialized; bounded wait avoids blocking if Keychain prompts.
    if (dispatch_group_wait(preload.group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC))) == 0) {
        [self finishPreload:preload];
    } else {
        __weak typeof(self) weakSelf = self;
        dispatch_group_notify(preload.group, dispatch_get_main_queue(), ^{
            [weakSelf finishPreload:preload];
        });
    }
}

- (void)finishPreload:(SPAppPreload *)preload {
    if (_preload != preload) return;
    _secretStore = preload.secretStore;
    SPSessionBlob *session = preload.session;
    SPStore *store = preload.store;
    _preload = nil;

    if (!session) {
        NSApp.mainMenu = [self buildMainMenu];
        [self showSignInWindow];
        return;
    }

    [self openSignedInSession:session preloadedStore:store];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    // Closing window with Cmd+W keeps playback alive while releasing UI views/surfaces.
    return NO;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    if (!flag) {
        if (_shell) {
            [_shell showWindow];
        } else if (_signInWindow) {
            [_signInWindow makeKeyAndOrderFront:nil];
        }
    }
    return YES;
}

- (void)reclaimMemory {
    [_store.database releaseMemory];
    MCRelieveMallocPressureAfterCommit();
}

- (void)noteInitialSyncBranchFinishedForGeneration:(uint64_t)gen {
    if (_sessionGeneration != gen || _pendingInitialSyncs <= 0) return;
    _pendingInitialSyncs--;
    if (_pendingInitialSyncs == 0) {
        [self reclaimMemory];
    }
}

- (void)applicationDidHide:(NSNotification *)notification {
    (void)notification;
    [self reclaimMemory];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [self removeGlobalShortcutMonitor];
    NSNotificationCenter *wsCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    if (_sleepObserver) { [wsCenter removeObserver:_sleepObserver]; _sleepObserver = nil; }
    if (_wakeObserver) { [wsCenter removeObserver:_wakeObserver]; _wakeObserver = nil; }
    [self cancelBootTokens];
    [_mediaKeys deactivate];
    if ([_audioEngine isKindOfClass:SPSoloistEngine.class]) {
        [(SPSoloistEngine *)_audioEngine stopAndWait];
    } else {
        [_audioEngine stop];
    }
    [_connectClient disconnect];
    [_store.database close];
}

#pragma mark - Sign-In Flow

- (void)ensureSignInWindow {
    if (!_signInWindow) {
        NSRect rect = NSMakeRect(0, 0, 500.0, 400.0);
        _signInWindow = [[NSWindow alloc] initWithContentRect:rect
                                                    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView
                                                      backing:NSBackingStoreBuffered
                                                        defer:YES];
        _signInWindow.title = @"Spotify";
        _signInWindow.titleVisibility = NSWindowTitleHidden;
        _signInWindow.titlebarAppearsTransparent = YES;
        _signInWindow.backgroundColor = NSColor.windowBackgroundColor;
        _signInWindow.releasedWhenClosed = NO;

        _signInView = [[SPSignInView alloc] initWithFrame:rect];
        __weak typeof(self) weakSelf = self;
        _signInView.onSignIn = ^{ [weakSelf startBrowserOAuth]; };
        _signInView.onCancel = ^{
            SPAppController *s = weakSelf;
            if (!s) return;
            s->_loginGeneration++;
            [s->_auth cancelAuthorization];
            s->_auth = nil;
            s->_signInView.loading = NO;
            s->_signInView.statusMessage = nil;
        };
        _signInWindow.contentView = _signInView;
    }
    [_signInWindow center];
}

- (void)showSignInWindow {
    [self ensureSignInWindow];
    [_signInWindow makeKeyAndOrderFront:nil];
    [NSApp activate];
}

- (void)handleGrantRevoked {
    BOOL wasWindowOpen = _shell.isWindowOpen;
    BOOL wasActive = NSApp.isActive;
    [self tearDownSignedInSession];
    [self ensureSignInWindow];
    _signInView.errorMessage = @"Session expired — please sign in again.";
    if (wasActive) {
        [_signInWindow makeKeyAndOrderFront:nil];
        [NSApp activate];
    } else if (wasWindowOpen) {
        [_signInWindow orderFront:nil];
    }
}

- (void)startBrowserOAuth {
    if (!_secretStore) _secretStore = [SPKeychain sessionKeychain];
    [_auth cancelAuthorization];
    uint64_t loginGen = ++_loginGeneration;
    _auth = [[SPAuth alloc] initWithSecretStore:_secretStore];
    _signInView.loading = YES;
    _signInView.errorMessage = nil;
    _signInView.statusMessage = @"Complete sign-in in your browser...";

    __weak typeof(self) weakSelf = self;
    [_auth authorizeWithBrowserOpener:nil persist:YES timeout:180.0 completion:^(SPSessionBlob *blob, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SPAppController *s = weakSelf;
            if (!s || s->_loginGeneration != loginGen) return;
            s->_signInView.loading = NO;
            if (error || !blob) {
                s->_signInView.errorMessage = error.localizedDescription ?: @"Sign-in failed. Please try again.";
                return;
            }
            [s->_signInWindow orderOut:nil];
            s->_signInWindow = nil;
            s->_signInView = nil;
            [s openSignedInSession:blob preloadedStore:nil];
        });
    }];
}

#pragma mark - Signed-In Session & First-Frame Boot

- (void)openSignedInSession:(SPSessionBlob *)session preloadedStore:(SPStore *)preloadedStore {
    _sessionGeneration++;
    _pendingInitialSyncs = 0;
    [self cancelBootTokens];
    if (!_hydratingTrackIDs) _hydratingTrackIDs = [NSMutableSet new];
    else [_hydratingTrackIDs removeAllObjects];
    _bootedNetwork = NO;
    if (!_secretStore) _secretStore = [SPKeychain sessionKeychain];
    _auth = [[SPAuth alloc] initWithSecretStore:_secretStore session:session urlSession:nil];
    __weak typeof(self) weakAuthSelf = self;
    uint64_t authSessionGen = _sessionGeneration;
    _auth.onGrantRevoked = ^{
        SPAppController *s = weakAuthSelf;
        if (!s || s->_sessionGeneration != authSessionGen) return;
        [s handleGrantRevoked];
    };
    _netClient = [[SPNetClient alloc] initWithAuth:_auth];

    if (preloadedStore) {
        _store = preloadedStore;
    } else {
        SPDatabase *db = [SPDatabase databaseAtURL:[SPDatabase URLForAccount:session.accountKey]];
        _store = [[SPStore alloc] initWithDatabase:db];
        SPTraceLaunch("launch:database");
    }

    _connectClient = [[SPConnectClient alloc] initWithAuth:_auth netClient:_netClient store:_store];
    _connectClient.delegate = self;

    _router = [[SPPlaybackRouter alloc] initWithConnectClient:_connectClient store:_store];
    [self configureAudioEngine];

    _mediaKeys = [[SPMediaKeysBridge alloc] initWithEngine:_router];

    _shell = [[SPShell alloc] initWithStore:_store
                                audioEngine:_router
                                  netClient:_netClient
                              connectClient:_connectClient
                                   defaults:NSUserDefaults.standardUserDefaults];
    BOOL radioOn = ([NSUserDefaults.standardUserDefaults objectForKey:kSPSongRadioKey] != nil)
        ? [NSUserDefaults.standardUserDefaults boolForKey:kSPSongRadioKey]
        : YES;
    _shell.songRadioEnabled = radioOn;

    __weak typeof(self) weakSelf = self;
    _shell.onOpenPreferences = ^{ [weakSelf openPreferences:nil]; };
    _shell.onSignOut = ^{ [weakSelf signOutAction:nil]; };
    _shell.onWindowClosed = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf reclaimMemory];
        });
    };

    // First frame from SQLite BEFORE any network call!
    [_shell showWindow];
    SPTraceLaunch("launch:window");

    // Defer network boot until right after Core Animation commits the first frame (order 2000000).
    // Capture strong `s` BEFORE invalidating the observer: invalidating releases the block and
    // zeroes its captured `__weak` slot before subsequent lines execute.
    CFRunLoopObserverRef obs = CFRunLoopObserverCreateWithHandler(
        kCFAllocatorDefault,
        kCFRunLoopBeforeWaiting,
        false,
        3000000,
        ^(CFRunLoopObserverRef observer, CFRunLoopActivity activity) {
            (void)activity;
            SPAppController *s = weakSelf;
            SPTraceLaunch("launch:frame");
            CFRunLoopObserverInvalidate(observer);
            if (!s) return;
            [s bootNetworkAndMedia];
        });
    CFRunLoopAddObserver(CFRunLoopGetMain(), obs, kCFRunLoopCommonModes);
    CFRelease(obs);
}

- (void)configureAudioEngine {
    _audioEngine.delegate = nil;
    [_audioEngine stop];
    SPFairPlayEngine *fp = [[SPFairPlayEngine alloc] initWithNetClient:_netClient store:_store];
    id savedVol = [NSUserDefaults.standardUserDefaults objectForKey:@"sp.volumePercent"];
    NSInteger initialVol = savedVol ? MAX(0, MIN(100, [savedVol integerValue])) : 80;
    [fp setVolumePercent:initialVol];
    fp.delegate = self;
    _audioEngine = fp;
    _connectClient.canBePlayer = YES;
    _connectClient.hidden = NO;
    _router.engine = _audioEngine;
}

- (void)bootNetworkAndMedia {
    if (_bootedNetwork) return;
    _bootedNetwork = YES;
    uint64_t gen = _sessionGeneration;

    [_mediaKeys activate];
    [_audioEngine startWithCompletion:nil];
    [_connectClient connect];

    __weak typeof(self) weakSelf = self;
    [self trackBootToken:[_netClient fetchProfileWithCompletion:^(SPUserProfile *profile, NSError *err) {
        if (err || !profile) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPAppController *s = weakSelf;
            if (!s || s->_sessionGeneration != gen) return;
            [s->_store setUserProfile:profile];
        });
    }]];

    _pendingInitialSyncs = 5;
    [self trackBootToken:[_netClient fetchHomeWithCompletion:^(SPHomePage *home, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SPAppController *s = weakSelf;
            if (!s || s->_sessionGeneration != gen) return;
            if (!err && home) {
                [s->_store applyHomePage:home];
            }
            [s noteInitialSyncBranchFinishedForGeneration:gen];
        });
    }]];

    [self syncLikedSongsPageAtOffset:0
                      accumulatedIDs:[NSMutableArray new]
                         addedAtByID:[NSMutableDictionary new]
                         incremental:(_store.libraryTracks.count == 0)
                          generation:gen];

    [self syncLibraryFilter:@"Playlists" offset:0 accumulatedIDs:[NSMutableArray new] generation:gen];
    [self syncLibraryFilter:@"Albums" offset:0 accumulatedIDs:[NSMutableArray new] generation:gen];
    [self syncLibraryFilter:@"Artists" offset:0 accumulatedIDs:[NSMutableArray new] generation:gen];

    SPTraceLaunch("launch:boot");
}

- (void)syncLikedSongsPageAtOffset:(NSInteger)offset
                    accumulatedIDs:(NSMutableArray<NSString *> *)accumulatedIDs
                       addedAtByID:(NSMutableDictionary<NSString *, NSNumber *> *)addedAtByID
                       incremental:(BOOL)incremental
                        generation:(uint64_t)gen {
    if (!_netClient || _sessionGeneration != gen) return;
    static const NSInteger kLikedPageSize = 50;
    static const NSInteger kLikedMaxItems = 50000;
    __weak typeof(self) weakSelf = self;
    [self trackBootToken:[_netClient fetchLikedSongsOffset:offset limit:kLikedPageSize completion:^(NSArray<SPTrack *> *tracks, NSArray<SPPlaylistItem *> *items, NSInteger total, NSInteger rawCount, NSError *err) {
        if (err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf noteInitialSyncBranchFinishedForGeneration:gen];
            });
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            SPAppController *s = weakSelf;
            if (!s || s->_sessionGeneration != gen) return;
            if (tracks.count) {
                [s->_store upsertTracks:tracks];
            }
            NSMutableArray<NSString *> *pageIDs = [NSMutableArray arrayWithCapacity:tracks.count];
            NSMutableDictionary<NSString *, NSNumber *> *pageAdded = [NSMutableDictionary dictionaryWithCapacity:items.count];
            for (SPTrack *t in tracks) {
                [pageIDs addObject:t.trackID];
                [accumulatedIDs addObject:t.trackID];
            }
            for (SPPlaylistItem *it in items) {
                pageAdded[it.trackID] = @(it.addedAt);
                addedAtByID[it.trackID] = @(it.addedAt);
            }
            if (incremental) {
                if (offset == 0) {
                    [s->_store setLibraryTrackIDs:pageIDs addedAtByID:pageAdded];
                } else if (pageIDs.count) {
                    [s->_store appendLibraryTrackIDs:pageIDs addedAtByID:pageAdded];
                }
            }
            NSInteger nextOffset = offset + rawCount;
            BOOL hasMore = (rawCount > 0) && (nextOffset < kLikedMaxItems) &&
                           (total > 0 ? (nextOffset < total) : (rawCount >= kLikedPageSize));
            if (hasMore) {
                [s syncLikedSongsPageAtOffset:nextOffset
                               accumulatedIDs:accumulatedIDs
                                  addedAtByID:addedAtByID
                                  incremental:incremental
                                   generation:gen];
            } else {
                if (!incremental || (offset == 0 && accumulatedIDs.count == 0)) {
                    [s->_store setLibraryTrackIDs:accumulatedIDs addedAtByID:addedAtByID];
                }
                [s noteInitialSyncBranchFinishedForGeneration:gen];
            }
        });
    }]];
}

- (void)syncLibraryFilter:(NSString *)filter
                   offset:(NSInteger)offset
           accumulatedIDs:(NSMutableArray<NSString *> *)accumulatedIDs
               generation:(uint64_t)gen {
    if (!_netClient || _sessionGeneration != gen) return;
    static const NSInteger kLibraryPageSize = 50;
    static const NSInteger kLibraryMaxItems = 20000;
    __weak typeof(self) weakSelf = self;
    [self trackBootToken:[_netClient fetchLibraryFilter:filter offset:offset limit:kLibraryPageSize order:nil completion:^(NSDictionary *dict, NSError *err) {
        if (err || !dict) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf noteInitialSyncBranchFinishedForGeneration:gen];
            });
            return;
        }
        NSArray *items = SPJSONArray(dict[@"items"]) ?: @[];
        NSInteger total = SPJSONInt(dict[@"totalCount"], -1);

        NSMutableArray<SPPlaylist *> *playlists = [filter isEqualToString:@"Playlists"] ? [NSMutableArray new] : nil;
        NSMutableArray<SPAlbum *> *albums = [filter isEqualToString:@"Albums"] ? [NSMutableArray new] : nil;
        NSMutableArray<SPArtist *> *artists = [filter isEqualToString:@"Artists"] ? [NSMutableArray new] : nil;
        NSMutableArray<NSString *> *pageIDs = [NSMutableArray arrayWithCapacity:items.count];

        for (id raw in items) {
            NSDictionary *entry = SPJSONDict(raw);
            NSDictionary *itemWrapper = SPJSONDict(entry[@"item"]);
            NSDictionary *itemData = SPJSONDict(itemWrapper[@"data"]);
            if (!itemData) continue;
            if (playlists) {
                SPPlaylist *pl = [SPPlaylist playlistFromPathfinderDict:itemData];
                if (pl) { [playlists addObject:pl]; [pageIDs addObject:pl.playlistID]; }
            } else if (albums) {
                SPAlbum *al = [SPAlbum albumFromPathfinderDict:itemData];
                if (al) { [albums addObject:al]; [pageIDs addObject:al.albumID]; }
            } else if (artists) {
                SPArtist *ar = [SPArtist artistFromPathfinderDict:itemData];
                if (ar) { [artists addObject:ar]; [pageIDs addObject:ar.artistID]; }
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            SPAppController *s = weakSelf;
            if (!s || s->_sessionGeneration != gen) return;
            if (playlists.count) [s->_store upsertPlaylists:playlists];
            if (albums.count) [s->_store upsertAlbums:albums];
            if (artists.count) [s->_store upsertArtists:artists];
            [accumulatedIDs addObjectsFromArray:pageIDs];

            NSInteger rawCount = (NSInteger)items.count;
            NSInteger nextOffset = offset + rawCount;
            BOOL hasMore = (rawCount > 0) && (nextOffset < kLibraryMaxItems) &&
                           (total >= 0 ? (nextOffset < total) : (rawCount >= kLibraryPageSize));
            if (hasMore) {
                if (offset == 0 && accumulatedIDs.count) {
                    if (playlists && s->_store.libraryPlaylists.count == 0) [s->_store setLibraryPlaylistIDs:accumulatedIDs];
                    else if (albums && s->_store.libraryAlbums.count == 0) [s->_store setLibraryAlbumIDs:accumulatedIDs addedAtByID:nil];
                    else if (artists && s->_store.libraryArtists.count == 0) [s->_store setLibraryArtistIDs:accumulatedIDs];
                }
                [s syncLibraryFilter:filter offset:nextOffset accumulatedIDs:accumulatedIDs generation:gen];
            } else {
                if (playlists) [s->_store setLibraryPlaylistIDs:accumulatedIDs];
                else if (albums) [s->_store setLibraryAlbumIDs:accumulatedIDs addedAtByID:nil];
                else if (artists) [s->_store setLibraryArtistIDs:accumulatedIDs];
                [s noteInitialSyncBranchFinishedForGeneration:gen];
            }
        });
    }]];
}

- (void)hydrateTracksForPlaybackState:(SPPlaybackState *)state {
    if (!state || !_netClient || !_store) return;
    if (!_hydratingTrackIDs) _hydratingTrackIDs = [NSMutableSet new];
    NSMutableArray<NSString *> *missing = [NSMutableArray new];
    if (state.currentTrackID.length && ![_store trackWithID:state.currentTrackID]) {
        [missing addObject:state.currentTrackID];
    }
    NSUInteger queuedLimit = MIN(state.nextTracks.count, (NSUInteger)20);
    for (NSUInteger i = 0; i < queuedLimit; i++) {
        NSString *tid = state.nextTracks[i].trackID;
        if (tid.length && ![_store trackWithID:tid] && ![missing containsObject:tid]) {
            [missing addObject:tid];
        }
    }
    if (!missing.count) return;
    uint64_t gen = _sessionGeneration;
    __weak typeof(self) weakSelf = self;
    for (NSString *tid in missing) {
        if ([_hydratingTrackIDs containsObject:tid]) continue;
        [_hydratingTrackIDs addObject:tid];
        [self trackBootToken:[_netClient fetchTrackMetadataWithID:tid completion:^(NSDictionary *rawMeta, SPTrack *track, NSError *err) {
            (void)rawMeta;
            dispatch_async(dispatch_get_main_queue(), ^{
                SPAppController *s = weakSelf;
                if (!s) return;
                [s->_hydratingTrackIDs removeObject:tid];
                if (s->_sessionGeneration != gen || err || !track) return;
                [s->_store upsertTracks:@[ track ]];
                SPPlaybackState *cur = s->_store.playbackState;
                if (cur && [cur.currentTrackID isEqualToString:tid]) {
                    [s->_mediaKeys updateNowPlayingWithState:cur track:track];
                }
            });
        }]];
    }
}

#pragma mark - SPConnectClientDelegate

- (void)recordLocalPlaybackClaimWithState:(nullable SPPlaybackState *)state {
    _localPlaybackClaimUptime = NSProcessInfo.processInfo.systemUptime;
    int64_t nowMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
    int64_t stateTs = state ? state.timestampMs : 0;
    _localPlaybackClaimEpochMs = MAX(nowMs, stateTs);
    _reassertedLocalClaim = NO;
}

- (void)connectClient:(SPConnectClient *)client didChangeConnected:(BOOL)connected {
    if (client != _connectClient) return;
    if (connected) {
        SPImageResetFailedURLs();
        if (_audioEngine.kind == SPAudioEngineKindFairPlay &&
            (_audioEngine.status == SPAudioEngineStatusPlaying || _audioEngine.status == SPAudioEngineStatusPaused)) {
            uint32_t wireVol = (uint32_t)llround(((double)MAX(0, MIN(100, _audioEngine.volumePercent)) / 100.0) * 65535.0);
            if (_audioEngine.status == SPAudioEngineStatusPlaying) {
                [self recordLocalPlaybackClaimWithState:_audioEngine.playbackState];
                [_connectClient claimActivePlaybackWithState:_audioEngine.playbackState volume:wireVol completion:nil];
            } else {
                [_connectClient publishDeviceStateActive:YES volume:wireVol playbackState:_audioEngine.playbackState completion:nil];
            }
        }
    }
}

- (void)connectClient:(SPConnectClient *)client didUpdateCluster:(SPClusterState *)cluster {
    if (client != _connectClient) return;
    if (cluster.transferData.length) {
        _lastClusterTransferData = cluster.transferData;
    }
    if (_audioEngine.kind == SPAudioEngineKindFairPlay &&
        _audioEngine.status == SPAudioEngineStatusPlaying &&
        cluster.activeDeviceID.length > 0 &&
        ![cluster.activeDeviceID isEqualToString:_connectClient.deviceID] &&
        cluster.playbackState.isPlaying) {
        BOOL withinGrace = (_localPlaybackClaimUptime > 0.0 &&
                            (NSProcessInfo.processInfo.systemUptime - _localPlaybackClaimUptime) < _localTakeoverGraceWindow);
        BOOL staleClusterTimestamp = (_localPlaybackClaimEpochMs > 0 &&
                                      cluster.playbackState.timestampMs > 0 &&
                                      cluster.playbackState.timestampMs <= _localPlaybackClaimEpochMs + 1000);
        if (withinGrace || staleClusterTimestamp) {
            // Ignore in-flight or stale remote cluster updates while our local FairPlay claim settles.
            SPPlaybackState *localPB = _audioEngine.playbackState;
            if (localPB) {
                [_store setPlaybackState:localPB];
                SPTrack *localTrack = localPB.currentTrackID.length ? [_store trackWithID:localPB.currentTrackID] : nil;
                [_mediaKeys updateNowPlayingWithState:localPB track:localTrack];
            }
            if (_connectClient.isConnected && !_reassertedLocalClaim) {
                _reassertedLocalClaim = YES;
                uint32_t wireVol = (uint32_t)llround(((double)MAX(0, MIN(100, _audioEngine.volumePercent)) / 100.0) * 65535.0);
                [_connectClient claimActivePlaybackWithState:localPB volume:wireVol completion:nil];
            }
            return;
        }
        // Another Spotify Connect device took over active playback; pause local audio cleanly.
        [_audioEngine pause];
    }
    SPPlaybackState *pb = cluster.playbackState ?: _store.playbackState;
    if (!pb) return;
    [self hydrateTracksForPlaybackState:pb];
    SPTrack *track = pb.currentTrackID.length ? [_store trackWithID:pb.currentTrackID] : nil;
    [_mediaKeys updateNowPlayingWithState:pb track:track];
}

- (BOOL)connectClient:(SPConnectClient *)client didReceiveCommandPayload:(NSDictionary *)payload {
    if (client != _connectClient || !payload || !_audioEngine) return NO;
    NSDictionary *cmd = SPJSONDict(payload[@"command"]) ?: payload;
    NSString *endpoint = SPJSONString(cmd[@"endpoint"]);

    if ([endpoint isEqualToString:@"pause"]) {
        [_audioEngine pause];
        return YES;
    }
    if ([endpoint isEqualToString:@"resume"]) {
        [_audioEngine resume];
        return YES;
    }
    if ([endpoint isEqualToString:@"skip_next"]) {
        NSDictionary *targetTrack = SPJSONDict(cmd[@"track"]);
        NSString *targetURI = SPJSONString(targetTrack[@"uri"]);
        NSString *targetUID = SPJSONString(targetTrack[@"uid"]);
        if (targetURI.length || targetUID.length) {
            NSArray<SPQueueTrack *> *nextTracks = _audioEngine.playbackState.nextTracks;
            for (NSUInteger i = 0; i < nextTracks.count; i++) {
                SPQueueTrack *qt = nextTracks[i];
                if ((targetUID.length && [qt.uid isEqualToString:targetUID]) ||
                    (targetURI.length && [qt.uri isEqualToString:targetURI])) {
                    [_audioEngine skipToQueueIndex:(NSInteger)i];
                    return YES;
                }
            }
        }
        [_audioEngine skipNext];
        return YES;
    }
    if ([endpoint isEqualToString:@"skip_prev"]) {
        [_audioEngine skipPrevious];
        return YES;
    }
    if ([endpoint isEqualToString:@"seek_to"]) {
        NSNumber *val = SPJSONNumber(cmd[@"value"]);
        if (!val) return NO;
        [_audioEngine seekToMs:val.longLongValue];
        return YES;
    }
    if ([endpoint isEqualToString:@"set_shuffling_context"]) {
        NSNumber *val = SPJSONNumber(cmd[@"value"]);
        if (!val) return NO;
        [_audioEngine setShuffle:val.boolValue];
        return YES;
    }
    if ([endpoint isEqualToString:@"set_repeating_context"]) {
        NSNumber *val = SPJSONNumber(cmd[@"value"]);
        if (!val) return NO;
        [_audioEngine setRepeatMode:(val.boolValue ? SPRepeatContext : SPRepeatOff)];
        return YES;
    }
    if ([endpoint isEqualToString:@"set_repeating_track"]) {
        NSNumber *val = SPJSONNumber(cmd[@"value"]);
        if (!val) return NO;
        [_audioEngine setRepeatMode:(val.boolValue ? SPRepeatTrack : SPRepeatOff)];
        return YES;
    }
    if ([endpoint isEqualToString:@"set_options"]) {
        BOOL handled = NO;
        NSNumber *shuf = SPJSONNumber(cmd[@"shuffling_context"]);
        if (shuf) { [_audioEngine setShuffle:shuf.boolValue]; handled = YES; }
        NSNumber *repTrack = SPJSONNumber(cmd[@"repeating_track"]);
        NSNumber *repCtx = SPJSONNumber(cmd[@"repeating_context"]);
        if (repTrack || repCtx) {
            SPRepeatMode mode = SPRepeatOff;
            if (repTrack.boolValue) mode = SPRepeatTrack;
            else if (repCtx.boolValue) mode = SPRepeatContext;
            [_audioEngine setRepeatMode:mode];
            handled = YES;
        }
        return handled;
    }
    if ([endpoint isEqualToString:@"add_to_queue"]) {
        NSDictionary *trackDict = SPJSONDict(cmd[@"track"]);
        NSString *uri = SPJSONString(trackDict[@"uri"]);
        if (!uri.length) return NO;
        [_audioEngine enqueueTrackURI:uri];
        return YES;
    }
    if ([endpoint isEqualToString:@"set_volume"] || [endpoint isEqualToString:@"volume"] || (!endpoint.length && SPJSONNumber(cmd[@"volume"]) != nil)) {
        NSNumber *volNum = SPJSONNumber(cmd[@"volume"]) ?: SPJSONNumber(cmd[@"value"]);
        if (!volNum) return NO;
        NSInteger wire = MAX(0, MIN(65535, volNum.integerValue));
        NSInteger pct = (NSInteger)llround(((double)wire / 65535.0) * 100.0);
        [_audioEngine setVolumePercent:pct];
        return YES;
    }
    if ([endpoint isEqualToString:@"play"]) {
        NSDictionary *context = SPJSONDict(cmd[@"context"]);
        NSString *contextURI = SPJSONString(context[@"uri"]);
        NSDictionary *options = SPJSONDict(cmd[@"options"]);
        NSDictionary *skipTo = SPJSONDict(options[@"skip_to"]);
        NSString *trackURI = SPJSONString(skipTo[@"track_uri"]);
        NSInteger trackIndex = SPJSONInt(skipTo[@"track_index"], 0);

        NSDictionary *overrides = SPJSONDict(options[@"player_options_override"]);
        if (overrides) {
            NSNumber *shuf = SPJSONNumber(overrides[@"shuffling_context"]);
            if (shuf) [_audioEngine setShuffle:shuf.boolValue];
            NSNumber *repTrack = SPJSONNumber(overrides[@"repeating_track"]);
            NSNumber *repCtx = SPJSONNumber(overrides[@"repeating_context"]);
            if (repTrack || repCtx) {
                [_audioEngine setRepeatMode:(repTrack.boolValue ? SPRepeatTrack : (repCtx.boolValue ? SPRepeatContext : SPRepeatOff))];
            }
        }

        // Inline track list (e.g. `context.pages[].tracks[]`) when no resolvable context URI is given.
        NSMutableArray<NSString *> *inlineURIs = [NSMutableArray new];
        for (id rawPage in SPJSONArray(context[@"pages"]) ?: @[]) {
            NSDictionary *page = SPJSONDict(rawPage);
            for (id rawTrk in SPJSONArray(page[@"tracks"]) ?: @[]) {
                NSString *u = SPJSONString(SPJSONDict(rawTrk)[@"uri"]);
                if (u.length) [inlineURIs addObject:u];
            }
        }
        if (inlineURIs.count > 0 && !contextURI.length) {
            [_audioEngine playTrackURIs:inlineURIs completion:nil];
            return YES;
        }
        if (contextURI.length || trackURI.length) {
            [_audioEngine playTrackURI:(trackURI ?: @"") inContextURI:contextURI trackIndex:trackIndex completion:nil];
            return YES;
        }
        return NO;
    }
    if ([endpoint isEqualToString:@"transfer"]) {
        id rawData = cmd[@"data"];
        SPTransferState *ts = nil;
        if ([rawData isKindOfClass:NSString.class]) {
            ts = [SPTransferState transferStateFromBase64String:(NSString *)rawData];
        } else if ([rawData isKindOfClass:NSDictionary.class]) {
            ts = [SPTransferState transferStateFromJSONDictionary:(NSDictionary *)rawData];
        }
        if (!ts && _lastClusterTransferData.length) {
            ts = [SPTransferState transferStateFromProtobufData:_lastClusterTransferData];
        }
        if (!ts && _store.playbackState) {
            ts = [SPTransferState transferStateFromPlaybackState:_store.playbackState];
        }

        NSDictionary *opts = SPJSONDict(cmd[@"options"]);
        NSString *restorePaused = SPJSONString(opts[@"restore_paused"]);
        BOOL shouldPause = ts ? ts.isPaused : NO;
        if ([restorePaused isEqualToString:@"resume"]) {
            shouldPause = NO;
        } else if ([restorePaused isEqualToString:@"pause"]) {
            shouldPause = YES;
        }
        NSString *restorePos = SPJSONString(opts[@"restore_position"]);
        BOOL extrapolate = ![restorePos isEqualToString:@"last_known"];

        [self recordLocalPlaybackClaimWithState:nil];
        _claimActiveOnNextStateUpdate = YES;

        if ([_audioEngine isKindOfClass:SPFairPlayEngine.class] && ts) {
            int64_t nowMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
            int64_t posMs = [ts effectivePositionMsAt:nowMs extrapolate:extrapolate];
            SPTransferState *adjusted = [[SPTransferState alloc] initWithTrackURI:ts.trackURI
                                                                       contextURI:ts.contextURI
                                                                  inlineTrackURIs:ts.inlineTrackURIs
                                                                  queuedTrackURIs:ts.queuedTrackURIs
                                                                      timestampMs:nowMs
                                                                       positionMs:posMs
                                                                         isPaused:shouldPause
                                                                        shuffling:ts.shuffling
                                                                       repeatMode:ts.repeatMode];
            [(SPFairPlayEngine *)_audioEngine applyTransferState:adjusted paused:shouldPause completion:nil];
            return YES;
        }
        if (ts.trackURI.length || ts.contextURI.length) {
            [_audioEngine playTrackURI:(ts.trackURI ?: @"") inContextURI:ts.contextURI trackIndex:0 completion:nil];
        } else if (_store.playbackState.currentTrackURI.length) {
            [_audioEngine playTrackURI:_store.playbackState.currentTrackURI
                          inContextURI:_store.playbackState.contextURI
                            trackIndex:0
                            completion:nil];
        } else {
            [_audioEngine resume];
        }
        return YES;
    }
    return NO;
}

#pragma mark - SPAudioEngineDelegate

- (void)audioEngine:(id<SPAudioEngine>)engine didUpdatePlaybackState:(SPPlaybackState *)state {
    if (engine != _audioEngine) return;
    BOOL nowPlaying = state.isPlaying;
    if (engine.kind == SPAudioEngineKindFairPlay && nowPlaying) {
        [self recordLocalPlaybackClaimWithState:state];
    }
    [self hydrateTracksForPlaybackState:state];
    SPTrack *track = state.currentTrackID.length ? [_store trackWithID:state.currentTrackID] : nil;
    [_mediaKeys updateNowPlayingWithState:state track:track];
    if (engine.kind == SPAudioEngineKindFairPlay && _connectClient.isConnected) {
        BOOL active = state.isPlaying || state.isPaused;
        BOOL shouldClaim = _claimActiveOnNextStateUpdate || (nowPlaying && !_wasLocalEnginePlaying);
        _claimActiveOnNextStateUpdate = NO;
        uint32_t wireVol = (uint32_t)llround(((double)MAX(0, MIN(100, engine.volumePercent)) / 100.0) * 65535.0);
        if (active && shouldClaim) {
            [_connectClient claimActivePlaybackWithState:state volume:wireVol completion:nil];
        } else {
            [_connectClient publishDeviceStateActive:active volume:wireVol playbackState:(active ? state : nil) completion:nil];
        }
    }
    _wasLocalEnginePlaying = nowPlaying;
}

- (void)audioEngine:(id<SPAudioEngine>)engine didChangeStatus:(SPAudioEngineStatus)status error:(NSError *)error {
    if (engine != _audioEngine) return;
    if (engine.kind == SPAudioEngineKindFairPlay && status == SPAudioEngineStatusPlaying) {
        [self recordLocalPlaybackClaimWithState:engine.playbackState];
    }
    if (status == SPAudioEngineStatusPlaying || status == SPAudioEngineStatusReady || status == SPAudioEngineStatusStarting) {
        _shell.playerBarView.errorMessage = nil;
    } else if (status == SPAudioEngineStatusFailed && error.localizedDescription.length) {
        _shell.playerBarView.errorMessage = error.localizedDescription;
    }

    NSString *soloistPath = [SPSoloistEngine discoverExecutablePath];
    BOOL canFallbackToSoloist = (_auth.session.soloistKey.length > 0 && soloistPath.length > 0);
    if (engine.kind == SPAudioEngineKindFairPlay && status == SPAudioEngineStatusFailed && canFallbackToSoloist) {
        // Automatic FairPlay -> Soloist fallback only when Soloist is actually configured with a key & binary.
        engine.delegate = nil;
        [engine stop];
        SPSoloistEngine *solo = [[SPSoloistEngine alloc] initWithConnectClient:_connectClient netClient:_netClient store:_store];
        solo.executablePath = soloistPath;
        solo.soloistKey = _auth.session.soloistKey;
        solo.delegate = self;
        _audioEngine = solo;
        _router.engine = solo;
        _connectClient.canBePlayer = NO;
        _connectClient.hidden = YES;
        if (_connectClient.isConnected) {
            [_connectClient publishDeviceStateActive:NO volume:0 playbackState:nil completion:nil];
        }
        [solo startWithCompletion:nil];
        _prefsController.activeEngineKind = SPAudioEngineKindSoloist;
        _prefsController.soloistKeyMissingOrFailed = (_auth.session.soloistKey.length == 0);
        [_prefsController refreshState];
    } else if (engine.kind == SPAudioEngineKindSoloist && status == SPAudioEngineStatusFailed) {
        _prefsController.soloistKeyMissingOrFailed = YES;
        [_prefsController refreshState];
    }
}


@end
