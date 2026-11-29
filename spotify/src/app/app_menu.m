// Main menu bar, Preferences wiring, Sign Out, and keyboard menu actions.
#import "app/app_internal.h"
#import "theme/theme.h"

@implementation SPAppController (MenusAndActions)

#pragma mark - Menu Bar & Actions

- (NSMenu *)buildMainMenu {
    NSMenu *mainMenu = [NSMenu new];

    // 1. Spotify app menu
    NSMenuItem *appItem = [mainMenu addItemWithTitle:@"Spotify" action:nil keyEquivalent:@""];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"Spotify"];
    [appMenu addItemWithTitle:@"About Spotify" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *prefsItem = [appMenu addItemWithTitle:@"Settings..." action:@selector(openPreferences:) keyEquivalent:@","];
    prefsItem.target = self;
    NSMenuItem *signOutItem = [appMenu addItemWithTitle:@"Sign Out" action:@selector(signOutAction:) keyEquivalent:@""];
    signOutItem.target = self;
    [appMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *hideItem = [appMenu addItemWithTitle:@"Hide Spotify" action:@selector(hide:) keyEquivalent:@""];
    hideItem.keyEquivalentModifierMask = 0;
    NSMenuItem *hideOthers = [appMenu addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"];
    hideOthers.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    [appMenu addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit Spotify" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;

    // 2. Edit menu (standard first-responder wiring so Cmd+C / Cmd+V / Cmd+A / Cmd+Z work everywhere)
    NSMenuItem *editItem = [mainMenu addItemWithTitle:@"Edit" action:nil keyEquivalent:@""];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    NSMenuItem *redo = [editMenu addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    redo.keyEquivalentModifierMask = NSEventModifierFlagShift | NSEventModifierFlagCommand;
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    editItem.submenu = editMenu;

    // 3. View menu
    NSMenuItem *viewItem = [mainMenu addItemWithTitle:@"View" action:nil keyEquivalent:@""];
    NSMenu *viewMenu = [[NSMenu alloc] initWithTitle:@"View"];
    NSMenuItem *back = [viewMenu addItemWithTitle:@"Back" action:@selector(navBack:) keyEquivalent:@"["];
    back.target = self;
    NSMenuItem *fwd = [viewMenu addItemWithTitle:@"Forward" action:@selector(navForward:) keyEquivalent:@"]"];
    fwd.target = self;
    [viewMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *sK = [viewMenu addItemWithTitle:@"Search" action:@selector(focusSearch:) keyEquivalent:@"k"];
    sK.target = self;
    NSMenuItem *sL = [viewMenu addItemWithTitle:@"Focus Search Bar" action:@selector(focusSearch:) keyEquivalent:@"l"];
    sL.target = self;
    NSMenuItem *sF = [viewMenu addItemWithTitle:@"Find..." action:@selector(focusSearch:) keyEquivalent:@"f"];
    sF.target = self;
    [viewMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *home = [viewMenu addItemWithTitle:@"Home" action:@selector(navHome:) keyEquivalent:@"h"];
    home.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    home.target = self;
    NSMenuItem *qPage = [viewMenu addItemWithTitle:@"Queue" action:@selector(navQueue:) keyEquivalent:@"2"];
    qPage.target = self;
    NSMenuItem *spk = [viewMenu addItemWithTitle:@"Connect to a device" action:@selector(navSpeakers:) keyEquivalent:@"3"];
    spk.target = self;
    NSMenuItem *fav = [viewMenu addItemWithTitle:@"Liked Songs" action:@selector(navFavorites:) keyEquivalent:@"4"];
    fav.target = self;
    NSMenuItem *pl = [viewMenu addItemWithTitle:@"Playlists" action:@selector(navPlaylists:) keyEquivalent:@"5"];
    pl.target = self;
    NSMenuItem *alb = [viewMenu addItemWithTitle:@"Albums" action:@selector(navAlbums:) keyEquivalent:@"6"];
    alb.target = self;
    NSMenuItem *art = [viewMenu addItemWithTitle:@"Artists" action:@selector(navArtists:) keyEquivalent:@"7"];
    art.target = self;
    [viewMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *sbToggle = [viewMenu addItemWithTitle:@"Toggle Sidebar" action:@selector(toggleSidebarAction:) keyEquivalent:@"s"];
    sbToggle.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    sbToggle.target = self;
    NSMenuItem *qToggle = [viewMenu addItemWithTitle:@"Now Playing Inspector" action:@selector(toggleQueue:) keyEquivalent:@"i"];
    qToggle.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    qToggle.target = self;
    NSMenuItem *mini = [viewMenu addItemWithTitle:@"Mini Player" action:@selector(toggleMiniPlayerAction:) keyEquivalent:@"m"];
    mini.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    mini.target = self;
    viewItem.submenu = viewMenu;

    // 4. Playback menu
    NSMenuItem *pbItem = [mainMenu addItemWithTitle:@"Playback" action:nil keyEquivalent:@""];
    NSMenu *pbMenu = [[NSMenu alloc] initWithTitle:@"Playback"];
    NSMenuItem *playPause = [pbMenu addItemWithTitle:@"Play / Pause" action:@selector(playbackToggle:) keyEquivalent:@""];
    playPause.target = self;
    NSMenuItem *next = [pbMenu addItemWithTitle:@"Next Track" action:@selector(playbackNext:) keyEquivalent:[NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey]];
    next.target = self;
    NSMenuItem *prev = [pbMenu addItemWithTitle:@"Previous Track" action:@selector(playbackPrev:) keyEquivalent:[NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey]];
    prev.target = self;
    [pbMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *shuf = [pbMenu addItemWithTitle:@"Toggle Shuffle" action:@selector(playbackShuffle:) keyEquivalent:@"s"];
    shuf.target = self;
    NSMenuItem *rep = [pbMenu addItemWithTitle:@"Cycle Repeat" action:@selector(playbackRepeat:) keyEquivalent:@"r"];
    rep.target = self;
    [pbMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *volUp = [pbMenu addItemWithTitle:@"Volume Up" action:@selector(volumeUp:) keyEquivalent:[NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey]];
    volUp.target = self;
    NSMenuItem *volDown = [pbMenu addItemWithTitle:@"Volume Down" action:@selector(volumeDown:) keyEquivalent:[NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey]];
    volDown.target = self;
    NSMenuItem *mute = [pbMenu addItemWithTitle:@"Mute" action:@selector(volumeMute:) keyEquivalent:[NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey]];
    mute.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    mute.target = self;
    pbItem.submenu = pbMenu;

    // 5. Window menu
    NSMenuItem *winItem = [mainMenu addItemWithTitle:@"Window" action:nil keyEquivalent:@""];
    NSMenu *winMenu = [[NSMenu alloc] initWithTitle:@"Window"];
    [winMenu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [winMenu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
    [winMenu addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    [winMenu addItem:[NSMenuItem separatorItem]];
    [winMenu addItemWithTitle:@"Bring All to Front" action:@selector(arrangeInFront:) keyEquivalent:@""];
    winItem.submenu = winMenu;
    NSApp.windowsMenu = winMenu;

    return mainMenu;
}

- (void)openPreferences:(id)sender {
    (void)sender;
    if (!_store) return;
    if (!_prefsController) {
        _prefsController = [[SPPreferencesWindowController alloc] initWithStore:_store];
        __weak typeof(self) weakSelf = self;
        _prefsController.onSaveSoloistKey = ^(NSString *key) {
            SPAppController *s = weakSelf;
            if (!s || !s->_auth.session) return;
            SPSessionBlob *updated = [s->_auth.session withSoloistKey:key];
            [s->_auth adoptSession:updated];
            SPSaveSessionBlobAsync(updated, s->_secretStore, nil);
            if ([s->_audioEngine isKindOfClass:SPSoloistEngine.class]) {
                ((SPSoloistEngine *)s->_audioEngine).soloistKey = key;
                [s->_audioEngine startWithCompletion:nil];
            }
        };
        _prefsController.onSongRadioToggle = ^(BOOL enabled) {
            [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kSPSongRadioKey];
            weakSelf.shell.songRadioEnabled = enabled;
        };
        _prefsController.onSignOut = ^{
            [weakSelf signOutAction:nil];
        };
    }
    _prefsController.activeEngineKind = _audioEngine.kind;
    _prefsController.songRadioEnabled = _shell.songRadioEnabled;
    _prefsController.soloistKeyValue = _auth.session.soloistKey;
    _prefsController.soloistKeyMissingOrFailed = (_audioEngine.kind == SPAudioEngineKindSoloist && _auth.session.soloistKey.length == 0);
    [_prefsController refreshState];
    [_prefsController showWindow:nil];
    [_prefsController.window center];
    [_prefsController.window makeKeyAndOrderFront:nil];
}

- (void)tearDownSignedInSession {
    _sessionGeneration++;
    _wakeGeneration++;
    _reconnectAfterWake = NO;
    _pendingInitialSyncs = 0;
    [self cancelBootTokens];
    [_hydratingTrackIDs removeAllObjects];
    [_prefsController close];
    _prefsController = nil;
    [_mediaKeys deactivate];
    _mediaKeys = nil;
    _audioEngine.delegate = nil;
    [_audioEngine stop];
    _audioEngine = nil;
    _router = nil;
    _connectClient.delegate = nil;
    [_connectClient disconnect];
    _connectClient = nil;
    [_shell closeWindowReleasingViews];
    _shell = nil;
    _auth.onGrantRevoked = nil;
    [_auth signOut];
    _auth = nil;
    _netClient = nil;
    [_store.database close];
    _store = nil;
    _bootedNetwork = NO;
    _localPlaybackClaimUptime = 0;
    _localPlaybackClaimEpochMs = 0;
    _reassertedLocalClaim = NO;
    _wasLocalEnginePlaying = NO;
    _claimActiveOnNextStateUpdate = NO;
    _lastClusterTransferData = nil;
}

- (void)signOutAction:(id)sender {
    (void)sender;
    [self tearDownSignedInSession];
    [self showSignInWindow];
}

- (BOOL)forwardTextNavigationIfEditing:(SEL)selector {
    if (NSApp.currentEvent.type != NSEventTypeKeyDown) return NO;
    NSResponder *fr = NSApp.keyWindow.firstResponder;
    if (![fr isKindOfClass:NSText.class]) return NO;
    if ([fr respondsToSelector:selector]) {
        [fr doCommandBySelector:selector];
    }
    return YES;
}

- (void)installGlobalShortcutMonitor {
    if (_keyEventMonitor) return;
    __weak typeof(self) weakSelf = self;
    // Intercept plain Cmd+H at the top of NSApplication event dispatch so it works across every
    // first responder (search field editor, sidebar, lists, Settings window) without firing Hide.
    _keyEventMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        SPAppController *s = weakSelf;
        return s ? [s handleLocalKeyDownEvent:event] : event;
    }];
}

- (void)removeGlobalShortcutMonitor {
    if (!_keyEventMonitor) return;
    [NSEvent removeMonitor:_keyEventMonitor];
    _keyEventMonitor = nil;
}

- (nullable NSEvent *)handleLocalKeyDownEvent:(NSEvent *)event {
    if (!event || event.type != NSEventTypeKeyDown || !_shell) return event;
    if (NSApp.modalWindow != nil || NSApp.keyWindow.attachedSheet != nil) return event;
    NSEventModifierFlags mods = MCEffectiveModifiers(event);
    if (mods != NSEventModifierFlagCommand) return event;
    NSString *chars = event.charactersIgnoringModifiers.lowercaseString ?: @"";
    BOOL isH = [chars isEqualToString:@"h"] ||
               (chars.length > 0 && [chars characterAtIndex:0] >= 128 && event.keyCode == 4);
    if (isH) {
        [self navHome:nil];
        return nil;
    }
    return event;
}

- (void)ensureShellWindowFront {
    if (!_shell) return;
    if (!_shell.isWindowOpen) {
        [_shell showWindow];
    } else if (_shell.window.miniaturized) {
        [_shell.window deminiaturize:nil];
        [_shell.window makeKeyAndOrderFront:nil];
    } else if (_shell.window.visible && !_shell.window.isKeyWindow) {
        [_shell.window makeKeyAndOrderFront:nil];
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
    SEL action = menuItem.action;
    if (action == @selector(openPreferences:) || action == @selector(signOutAction:)) {
        return _store != nil;
    }
    if (action == @selector(navHome:)) {
        return _shell != nil && NSApp.modalWindow == nil && NSApp.keyWindow.attachedSheet == nil;
    }
    if (action == @selector(navBack:)) {
        return _shell != nil && _shell.canGoBack;
    }
    if (action == @selector(navForward:)) {
        return _shell != nil && _shell.canGoForward;
    }
    if (action == @selector(focusSearch:) ||
        action == @selector(navQueue:) || action == @selector(navSpeakers:) ||
        action == @selector(navFavorites:) || action == @selector(navAlbums:) ||
        action == @selector(navArtists:) || action == @selector(navPlaylists:) ||
        action == @selector(toggleSidebarAction:) || action == @selector(toggleMiniPlayerAction:) ||
        action == @selector(toggleQueue:) || action == @selector(playbackToggle:) ||
        action == @selector(playbackNext:) || action == @selector(playbackPrev:) ||
        action == @selector(playbackShuffle:) || action == @selector(playbackRepeat:) ||
        action == @selector(volumeUp:) || action == @selector(volumeDown:) || action == @selector(volumeMute:)) {
        return _shell != nil;
    }
    return YES;
}

- (void)navBack:(id)sender { (void)sender; [_shell goBack]; }
- (void)navForward:(id)sender { (void)sender; [_shell goForward]; }
- (void)focusSearch:(id)sender { (void)sender; [self ensureShellWindowFront]; [_shell focusSearchFieldSelectingAll:YES]; }
- (void)navHome:(id)sender { (void)sender; if (!_shell) return; [self ensureShellWindowFront]; [_shell openHome]; }
- (void)navQueue:(id)sender { (void)sender; if (!_shell) return; [self ensureShellWindowFront]; [_shell openQueue]; }
- (void)navSpeakers:(id)sender { (void)sender; if (!_shell) return; [self ensureShellWindowFront]; [_shell openSpeakers]; }
- (void)navFavorites:(id)sender { (void)sender; if (!_shell) return; [self ensureShellWindowFront]; [_shell openFavorites]; }
- (void)navAlbums:(id)sender { (void)sender; if (!_shell) return; [self ensureShellWindowFront]; [_shell openAlbums]; }
- (void)navArtists:(id)sender { (void)sender; if (!_shell) return; [self ensureShellWindowFront]; [_shell openArtists]; }
- (void)navPlaylists:(id)sender { (void)sender; if (!_shell) return; [self ensureShellWindowFront]; [_shell openPlaylists]; }
- (void)toggleSidebarAction:(id)sender { (void)sender; if (!_shell.isWindowOpen) [_shell showWindow]; [_shell toggleSidebar]; }
- (void)toggleMiniPlayerAction:(id)sender { (void)sender; if (!_shell.isWindowOpen) [_shell showWindow]; [_shell toggleMiniPlayer]; }
- (void)toggleQueue:(id)sender { (void)sender; if (!_shell.isWindowOpen) [_shell showWindow]; [_shell toggleQueueDrawer]; }
- (void)playbackToggle:(id)sender { (void)sender; [_shell togglePlayPause]; }
- (void)playbackNext:(id)sender {
    (void)sender;
    if ([self forwardTextNavigationIfEditing:@selector(moveToEndOfLine:)]) return;
    [_shell skipNext];
}
- (void)playbackPrev:(id)sender {
    (void)sender;
    if ([self forwardTextNavigationIfEditing:@selector(moveToBeginningOfLine:)]) return;
    [_shell skipPrevious];
}
- (void)playbackShuffle:(id)sender { (void)sender; [_shell toggleShuffle]; }
- (void)playbackRepeat:(id)sender { (void)sender; [_shell cycleRepeatMode]; }
- (void)volumeUp:(id)sender {
    (void)sender;
    if ([self forwardTextNavigationIfEditing:@selector(moveToBeginningOfDocument:)]) return;
    [_shell adjustVolumeBy:10];
}
- (void)volumeDown:(id)sender {
    (void)sender;
    if ([self forwardTextNavigationIfEditing:@selector(moveToEndOfDocument:)]) return;
    [_shell adjustVolumeBy:-10];
}
- (void)volumeMute:(id)sender { (void)sender; [_shell toggleMute]; }

@end
