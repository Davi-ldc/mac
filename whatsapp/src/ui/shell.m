// Window/root view lifecycle, layout, sidebar resize, pairing/blur sync, and memory reclaim coordination.
#import "ui/shell.h"

#import <QuartzCore/QuartzCore.h>
#include <math.h>

#import "mc_image.h"
#import "mc_view.h"
#import "ui/emoji_picker.h"
#import "ui/text.h"
#import "ui/theme.h"

static const CGFloat kWARightPaneMinWidth = 420.0;
static const CGFloat kWAComposerMarginH = 12.0;
static const CGFloat kWAComposerMarginBottom = 10.0;

#pragma mark - WAShellRootView

@interface WAShellRootView : NSView
@property (nonatomic, copy, nullable) void (^onLayout)(NSRect bounds);
@end

@implementation WAShellRootView

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    self.clipsToBounds = YES;
    [self _syncBackgroundColor];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }

- (void)_syncBackgroundColor {
    if (!self.layer) return;
    const WAColorPalette *palette = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    CGColorRef winBg = WAColorCreateCG(palette->bgWindow);
    self.layer.backgroundColor = winBg;
    CGColorRelease(winBg);
}

- (void)updateLayer { [self _syncBackgroundColor]; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self _syncBackgroundColor]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self _syncBackgroundColor]; }
- (void)layout { [super layout]; if (self.onLayout) self.onLayout(self.bounds); }

@end

#pragma mark - WAShell

@implementation WAShell {
    WAStore *_store;
    id<WAProtocolClient> _protocolClient;
    WAAudioPTTPlayer *_audioPlayer;
    MCMemoryReclaimCoordinator *_reclaimCoordinator;

    WASidebarResizeHandleView *_resizeHandle;
    WAChatHeaderView *_headerView;
    WATimelineView *_timelineView;
    WAComposerView *_composerView;
    WAPairingView *_pairingView;
    WAPrivacyBlurOverlayView *_privacyBlurOverlay;
    WAPrivacyBlurOverlayView *_privacyBlurSidebarOverlay;

    BOOL _sidebarCollapsed;
    CGFloat _sidebarWidth;
    CGFloat _dragStartSidebarWidth;
    BOOL _showingPairingView;
    BOOL _privacyBlurEnabled;
    BOOL _closingWindow;
    BOOL _pendingCloseAfterExitFullScreen;
    BOOL _hasSavedFrame;
    NSRect _savedWindowFrame;
    WAConnectionState _lastConnectionState;
}

@synthesize store = _store;
@synthesize protocolClient = _protocolClient;
@synthesize reclaimCoordinator = _reclaimCoordinator;
@synthesize window = _window;
@synthesize railView = _railView;
@synthesize chatListView = _chatListView;
@synthesize railListView = _railListView;
@synthesize headerView = _headerView;
@synthesize inChatSearchBar = _inChatSearchBar;
@synthesize timelineView = _timelineView;
@synthesize composerView = _composerView;
@synthesize inspectorView = _inspectorView;
@synthesize pairingView = _pairingView;
@synthesize switcherOverlay = _switcherOverlay;
@synthesize lightboxOverlay = _lightboxOverlay;
@synthesize startChatOverlay = _newChatOverlay;
@synthesize forwardOverlay = _forwardOverlay;
@synthesize privacyBlurOverlay = _privacyBlurOverlay;
@synthesize privacyBlurSidebarOverlay = _privacyBlurSidebarOverlay;
@synthesize activeRailTab = _activeRailTab;
@synthesize sidebarCollapsed = _sidebarCollapsed;
@synthesize inspectorOpen = _inspectorOpen;
@synthesize privacyBlurEnabled = _privacyBlurEnabled;
@synthesize inPairingMode = _showingPairingView;
@synthesize sidebarWidth = _sidebarWidth;

- (BOOL)inChatSearchOpen { return _inChatSearchBar != nil && _inChatSearchBar.isOpen; }
- (nullable WAAudioPTTPlayer *)audioPlayer { return _audioPlayer ?: _timelineView.audioPlayer; }
- (nullable WAQuickSwitcherOverlay *)quickSwitcherOverlay { return _switcherOverlay; }
- (nullable NSView *)privacyBlurView { return _privacyBlurOverlay; }
- (BOOL)showingPairingView { return _showingPairingView; }

- (instancetype)initWithStore:(WAStore *)store
               protocolClient:(id<WAProtocolClient>)protocolClient
                  audioPlayer:(nullable WAAudioPTTPlayer *)audioPlayer {
    if (!(self = [super init])) return nil;
    _store = store;
    _protocolClient = protocolClient;
    _audioPlayer = audioPlayer; // Stay nil on launch unless explicitly passed; WATimelineView resolves lazily.
    _lastConnectionState = _store.connectionState;
    _activeRailTab = WARailTabChats;
    _requestedAvatarJIDs = [NSMutableSet new];
    _requestedGroupInfoJIDs = [NSMutableSet new];
    _lastReadTsByChat = [NSMutableDictionary new];
    _sentReadIDsByChat = [NSMutableDictionary new];

    __weak typeof(self) weakSelf = self;
    _protocolClient.onAvatarFetchFailed = ^(NSString *jid) {
        __strong typeof(weakSelf) s = weakSelf;
        if (s && jid.length) {
            [s removeRequestedAvatarJID:jid];
        }
    };
    _protocolClient.onExternalLogout = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) {
            [s performLocalLogoutCleanup];
        }
    };
    if ([_protocolClient respondsToSelector:@selector(setOnStartChatResolved:)]) {
        _protocolClient.onStartChatResolved = ^(NSString *reqID, NSString * _Nullable chatJID, NSString * _Nullable error) {
            (void)reqID;
            (void)error;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || !chatJID.length) return;
            if (s->_newChatOverlay.visible) {
                [s->_newChatOverlay dismiss];
            }
            [s selectRailTab:WARailTabChats];
            [s selectChatWithJID:chatJID];
        };
    }

    _reclaimCoordinator = [[MCMemoryReclaimCoordinator alloc] initWithOnReclaim:^(MCReclaimLevel level) {
        __strong typeof(weakSelf) s = weakSelf;
        if (s) {
            [s handleMemoryReclaimLevel:level];
        }
    }];
    _reclaimCoordinator.onRestore = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s->_window) return;
        [s->_chatListView reloadChats];
        [s->_railListView reloadData];
        [s->_timelineView reloadActiveChatScrollingToBottom:NO];
        [s syncHeaderFromStore];
        [s syncInspectorFromStore];
    };

    // Read persisted layout state from T0 preloaded KV cache (zero extra SQLite queries during T1).
    const WALayoutMetrics *metrics = WAThemeMetrics();
    CGFloat defaultW = metrics->sidebarWidth;
    NSString *savedW = [_store kvForKey:@"sidebar_width"];
    if (savedW.length) {
        CGFloat parsed = (CGFloat)savedW.doubleValue;
        if (parsed >= metrics->minSidebarWidth && parsed <= metrics->maxSidebarWidth) {
            defaultW = parsed;
        }
    }
    _sidebarWidth = floor(MIN(MAX(defaultW, metrics->minSidebarWidth), metrics->maxSidebarWidth));

    NSString *savedFrameStr = [_store kvForKey:@"window_frame"];
    if (savedFrameStr.length) {
        NSRect parsed = NSRectFromString(savedFrameStr);
        if (NSWidth(parsed) >= 760.0 && NSHeight(parsed) >= 520.0) {
            _savedWindowFrame = parsed;
            _hasSavedFrame = YES;
        }
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_reclaimCoordinator invalidate];
    _protocolClient.onAvatarFetchFailed = nil;
    _protocolClient.onExternalLogout = nil;
    if ([_protocolClient respondsToSelector:@selector(setOnStartChatResolved:)]) {
        _protocolClient.onStartChatResolved = nil;
    }
    [self closeWindowReleasingViews];
}

- (void)stopAudioIfLoaded {
    if (_audioPlayer) {
        [_audioPlayer stop];
    } else if (_timelineView.audioPlayer) {
        [_timelineView.audioPlayer stop];
    }
}

#pragma mark - Memory Reclaim

- (void)handleMemoryReclaimLevel:(MCReclaimLevel)level {
    WATextMeasureEngine *textEngine = _timelineView ? _timelineView.textEngine : [WATextMeasureEngine sharedEngine];
    if (level == MCReclaimLevelCritical) {
        [[MCImageCache sharedCache] evictAll];
        if (_window.contentView) {
            MCReleaseViewImages(_window.contentView);
        }
        [_chatListView releaseRowResources];
        [_timelineView releaseRowResources];
        [self releaseOverlayResources];
        [_headerView releaseImages];
        [textEngine invalidateCache];
        [_store trimMemoryKeepingActiveChat:(_window != nil)];
        [_protocolClient trimMemory];
        return;
    }

    // Soft reclaim (window hidden / minimized / memory pressure warn):
    // drop decoded media images (> 128px) while keeping small avatars warm, clear offscreen pools & caches.
    // Only clear layer backing stores when the window is genuinely hidden/minimized (never on occlusion-only),
    // preventing solid-black blank frames when switching back to an overlapped window.
    [[MCImageCache sharedCache] evictMatching:^BOOL(NSString *path, NSUInteger maxPixelSize) {
        return maxPixelSize > 128;
    }];
    [textEngine invalidateCache];
    [_store trimMemoryKeepingActiveChat:YES];
    [_chatListView releaseRowResources];
    [_timelineView releaseRowResources];
    [self releaseOverlayResources];
    if (_window.contentView) {
        BOOL windowHidden = !_window.visible || _window.miniaturized || (NSApp && NSApp.hidden);
        if (windowHidden) {
            MCClearLayerContentsRecursively(_window.contentView);
        } else {
            MCMarkNeedsDisplayRecursively(_window.contentView);
        }
    }
    [_protocolClient trimMemory];
}

#pragma mark - Window Geometry Helpers

- (BOOL)shouldShowPairingMode {
    WAConnectionState state = _store.connectionState;
    return (state == WAConnectionQR || state == WAConnectionLoggedOut || _store.chats.count == 0);
}

- (BOOL)isFrameVisibleOnAnyScreen:(NSRect)frame {
    NSArray<NSScreen *> *screens = NSScreen.screens;
    if (screens.count == 0) return YES;
    for (NSScreen *screen in screens) {
        NSRect visible = screen.visibleFrame;
        NSRect inter = NSIntersectionRect(frame, visible);
        if (NSWidth(inter) >= 160.0 && NSHeight(inter) >= 100.0 &&
            NSMaxY(frame) <= NSMaxY(visible) + 40.0 &&
            NSMaxY(frame) >= NSMinY(visible) + 60.0) {
            return YES;
        }
    }
    return NO;
}

- (NSRect)initialWindowFrame {
    if (_hasSavedFrame && [self isFrameVisibleOnAnyScreen:_savedWindowFrame]) {
        return _savedWindowFrame;
    }
    NSRect visible = NSScreen.mainScreen ? NSScreen.mainScreen.visibleFrame : NSMakeRect(0.0, 0.0, 1440.0, 900.0);
    CGFloat w = MIN(1120.0, MAX(760.0, NSWidth(visible) - 80.0));
    CGFloat h = MIN(740.0, MAX(520.0, NSHeight(visible) - 80.0));
    CGFloat x = floor(NSMinX(visible) + (NSWidth(visible) - w) * 0.5);
    CGFloat y = floor(NSMinY(visible) + (NSHeight(visible) - h) * 0.5);
    return NSMakeRect(x, y, w, h);
}

- (CGFloat)effectiveRailWidthForWindowWidth:(CGFloat)windowWidth {
    const WALayoutMetrics *metrics = WAThemeMetrics();
    return (windowWidth >= 920.0) ? metrics->railWidth : 76.0;
}

- (CGFloat)effectiveSidebarWidthForWindowWidth:(CGFloat)windowWidth {
    const WALayoutMetrics *metrics = WAThemeMetrics();
    CGFloat railW = [self effectiveRailWidthForWindowWidth:windowWidth];
    CGFloat avail = windowWidth - railW - kWARightPaneMinWidth;
    CGFloat maxAllowed = MIN(metrics->maxSidebarWidth, avail);
    CGFloat minAllowed = metrics->minSidebarWidth;
    if (maxAllowed < minAllowed) {
        maxAllowed = MAX(200.0, avail);
        minAllowed = MIN(minAllowed, maxAllowed);
    }
    return floor(MIN(MAX(_sidebarWidth, minAllowed), maxAllowed));
}

#pragma mark - Window Creation & Teardown

- (void)ensureWindow {
    if (_window) return;

    const WALayoutMetrics *metrics = WAThemeMetrics();
    _store.activeChatVisible = YES;
    // Reload active chat messages from SQLite if previously trimmed on close (no-op when already warm from T0).
    if (_store.activeChatJID.length) {
        [_store selectChatWithJID:_store.activeChatJID];
    } else if (_store.chats.count > 0) {
        [_store selectChatWithJID:_store.chats.firstObject.jid];
    }

    NSRect frame = [self initialWindowFrame];
    _window = [[WAWindow alloc] initWithContentRect:frame];
    _window.delegate = self;

    __weak typeof(self) weakSelf = self;
    _window.isModalOverlayOpen = ^BOOL { __strong typeof(weakSelf) s = weakSelf; return s ? [s isAnyModalOverlayOpen] : NO; };
    _window.onModalKeyEvent = ^BOOL(NSEvent *event) { __strong typeof(weakSelf) s = weakSelf; return s ? [s handleModalOverlayKeyEvent:event] : NO; };
    _window.onToggleSwitcher = ^{ [weakSelf toggleQuickSwitcher]; };
    _window.onTogglePrivacyBlur = ^{ [weakSelf togglePrivacyBlur]; };
    _window.onFocusSearch = ^{ [weakSelf focusSearch]; };
    _window.onToggleInChatSearch = ^{ [weakSelf toggleInChatSearch]; };
    _window.onToggleInspector = ^{ [weakSelf toggleInspector]; };
    _window.onNewChat = ^{ [weakSelf openNewChatSheet]; };
    _window.onToggleSidebar = ^{ [weakSelf toggleSidebar]; };
    _window.onPrevChat = ^{ [weakSelf selectPreviousChat]; };
    _window.onNextChat = ^{ [weakSelf selectNextChat]; };
    _window.onSelectChatIndex = ^(NSUInteger idx) { [weakSelf selectDisplayedChatAtIndex:idx]; };
    _window.canHandlePaste = ^BOOL(NSPasteboard *pb) { __strong typeof(weakSelf) s = weakSelf; return s ? [s canHandlePasteFromPasteboard:pb] : NO; };
    _window.onPaste = ^BOOL(NSPasteboard *pb) { __strong typeof(weakSelf) s = weakSelf; return s ? [s handlePasteFromPasteboard:pb] : NO; };

    NSRect contentBounds = NSMakeRect(0.0, 0.0, NSWidth(frame), NSHeight(frame));
    WAShellRootView *rootView = [[WAShellRootView alloc] initWithFrame:contentBounds];
    rootView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    rootView.onLayout = ^(NSRect bounds) { [weakSelf layoutPanesInBounds:bounds]; };
    _rootView = rootView;

    // Right detail panes first, then flush rail & chat list sidebar above in z-order.
    _timelineView = [[WATimelineView alloc] initWithFrame:NSZeroRect store:_store audioPlayer:_audioPlayer navigator:self];
    [_rootView addSubview:_timelineView];

    _headerView = [[WAChatHeaderView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 400.0, metrics->headerHeight)];
    _headerView.navigator = self;
    _headerView.sidebarCollapsed = _sidebarCollapsed;
    _headerView.privacyBlurEnabled = _privacyBlurEnabled;
    _headerView.onToggleSidebar = ^{ [weakSelf toggleSidebar]; };
    _headerView.onOpenSearch = ^{ [weakSelf toggleInChatSearch]; };
    _headerView.onTogglePrivacyBlur = ^{ [weakSelf togglePrivacyBlur]; };
    [_rootView addSubview:_headerView];

    _composerView = [[WAComposerView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 400.0, metrics->composerMinHeight)];
    _composerView.navigator = self;
    if (_store.database.url.path.length) {
        NSString *sentDir = [_store.database.url.URLByDeletingLastPathComponent.path stringByAppendingPathComponent:@"media/sent"];
        _composerView.mediaOutputDirectory = sentDir;
        _composerView.recordingOutputDirectory = sentDir;
    }
    _composerView.onPreferredHeightChange = ^(CGFloat newHeight) {
        (void)newHeight;
        __strong typeof(weakSelf) s = weakSelf;
        if (s && s->_rootView) [s layoutPanesInBounds:s->_rootView.bounds];
    };
    _composerView.onSendText = ^(NSString *text, WAMessage * _Nullable replyTo) { [weakSelf sendText:text replyTo:replyTo]; };
    _composerView.onAttachFile = ^(NSString *filePath) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !filePath.length) return;
        NSString *raw = s->_composerView.text ?: @"";
        NSString *caption = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [s sendMediaAtPath:filePath caption:caption.length ? caption : nil];
        if (caption.length) [s->_composerView clearInput];
    };
    _composerView.onTypingStateChange = ^(BOOL typing) { [weakSelf handleTypingStateChange:typing]; };
    _composerView.onDraftChange = ^(NSString *text) { [weakSelf handleDraftChange:text]; };
    [_rootView addSubview:_composerView];

    // Floating Tahoe Liquid Glass navigation sidebar + middle chat list column.
    _railView = [[WARailView alloc] initWithFrame:NSMakeRect(0.0, 0.0, metrics->railWidth, NSHeight(contentBounds))];
    _railView.navigator = self;
    _railView.selectedTab = _activeRailTab;
    _railView.profileName = _store.pushName;
    _railView.profileJID = _store.selfJID;
    _railView.onSelectTab = ^(WARailTab tab) { [weakSelf selectRailTab:tab]; };
    _railView.onSettingsClick = ^(NSView *anchorView) { [weakSelf openSettingsMenuFromView:anchorView]; };
    [_rootView addSubview:_railView];

    CGFloat initialSW = [self effectiveSidebarWidthForWindowWidth:NSWidth(contentBounds)];
    _chatListView = [[WAChatListView alloc] initWithFrame:NSMakeRect(metrics->railWidth, 0.0, initialSW, NSHeight(contentBounds))
                                                    store:_store
                                                navigator:self
                                            hostedInGlass:NO];
    _chatListView.selectedChatJID = _store.activeChatJID;
    _chatListView.onSelectSearchHit = ^(WASearchHit *hit) { [weakSelf openSearchHit:hit]; };
    [_rootView addSubview:_chatListView];

    // 8pt invisible sidebar resize handle
    _resizeHandle = [[WASidebarResizeHandleView alloc] initWithFrame:NSZeroRect];
    _resizeHandle.onDragBegin = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        CGFloat winW = s->_rootView ? NSWidth(s->_rootView.bounds) : 1120.0;
        s->_dragStartSidebarWidth = [s effectiveSidebarWidthForWindowWidth:winW];
    };
    _resizeHandle.onDragDelta = ^(CGFloat deltaX) {
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s setSidebarWidth:(s->_dragStartSidebarWidth + deltaX) persist:NO];
    };
    _resizeHandle.onDragEnd = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s setSidebarWidth:s->_sidebarWidth persist:YES];
    };
    [_rootView addSubview:_resizeHandle];

    // Restore active chat's draft without firing callbacks.
    WAChat *active = _store.activeChat;
    _composerChatJID = [active.jid copy];
    [_composerView setDraftText:active.draftText forChatJID:active.jid];

    // Register only WAShell; _chatListView and _timelineView already self-registered once in init.
    [_store addObserver:self];

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self
           selector:@selector(applicationDidBecomeActive:)
               name:NSApplicationDidBecomeActiveNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(applicationDidResignActive:)
               name:NSApplicationDidResignActiveNotification
             object:nil];

    [_reclaimCoordinator attachWindow:_window];
    _window.contentView = _rootView;

    // Layout FIRST so _timelineView has its true detail width, then perform a single CoreText pass.
    [self syncRailBadgesFromStore];
    [self syncPairingVisibility];
    [self syncHeaderFromStore];
    if (!_showingPairingView) {
        [_timelineView reloadActiveChatScrollingToBottom:YES];
        [self requestGroupInfoIfNeededForChat:_store.activeChat];
    }
}

- (void)showWindow {
    [self ensureWindow];
    _store.activeChatVisible = !_showingPairingView;
    [_window makeKeyAndOrderFront:nil];
    [NSApp activate];
}

- (void)closeWindowReleasingViews {
    if (_closingWindow || !_window) return;
    _closingWindow = YES;
    _pendingCloseAfterExitFullScreen = NO;

    WAWindow *win = _window;

    // Stop active audio (only if already instantiated) so PCM ring buffers are freed.
    [self stopAudioIfLoaded];

    // Flush composer typing 'paused' presence and debounced draft BEFORE clearing callbacks/views.
    if (_composerView) {
        [_composerView stopTypingPresence];
        [_composerView flushDraftNow];
    }
    if (_store.activeChatJID.length && _composerView) {
        NSString *draft = _composerView.text;
        [_store setChat:_store.activeChatJID draftText:draft.length ? draft : nil];
    }

    _savedWindowFrame = win.frame;
    _hasSavedFrame = YES;
    [_store setKV:NSStringFromRect(_savedWindowFrame) forKey:@"window_frame"];

    // Detach memory reclaim coordinator from closing window.
    [_reclaimCoordinator attachWindow:nil];

    // Remove app activation and store observers belonging to window/views.
    [NSNotificationCenter.defaultCenter removeObserver:self
                                                  name:NSApplicationDidBecomeActiveNotification
                                                object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self
                                                  name:NSApplicationDidResignActiveNotification
                                                object:nil];
    [_store removeObserver:self];
    if (_chatListView) [_store removeObserver:_chatListView];
    if (_timelineView) [_store removeObserver:_timelineView];
    if (_pairingView) [_store removeObserver:_pairingView];

    // Break all closures and delegates to guarantee zero retain cycles.
    win.delegate = nil;
    win.onKeyStateChange = nil;
    win.isModalOverlayOpen = nil;
    win.onModalKeyEvent = nil;
    win.onToggleSwitcher = nil;
    win.onTogglePrivacyBlur = nil;
    win.onFocusSearch = nil;
    win.onToggleInChatSearch = nil;
    win.onToggleInspector = nil;
    win.onNewChat = nil;
    win.onToggleSidebar = nil;
    win.onPrevChat = nil;
    win.onNextChat = nil;
    win.onSelectChatIndex = nil;
    win.canHandlePaste = nil;
    win.onPaste = nil;

    _privacyBlurOverlay.onUnlock = nil;
    [_privacyBlurOverlay removeFromSuperview];
    _privacyBlurSidebarOverlay.onUnlock = nil;
    [_privacyBlurSidebarOverlay removeFromSuperview];

    if ([_rootView isKindOfClass:[WAShellRootView class]]) {
        ((WAShellRootView *)_rootView).onLayout = nil;
    }
    _resizeHandle.onDragBegin = nil;
    _resizeHandle.onDragDelta = nil;
    _resizeHandle.onDragEnd = nil;

    _headerView.navigator = nil;
    _headerView.onToggleSidebar = nil;
    _headerView.onOpenSearch = nil;
    _headerView.onTogglePrivacyBlur = nil;

    _chatListView.navigator = nil;
    _chatListView.onSelectSearchHit = nil;

    _timelineView.navigator = nil;

    [_composerView cancelVoiceNoteRecording];
    [_composerView clearPendingAttachment];
    _composerView.navigator = nil;
    _composerView.onPreferredHeightChange = nil;
    _composerView.onHeightChange = nil;
    _composerView.onSendText = nil;
    _composerView.onAttachFile = nil;
    _composerView.onTypingStateChange = nil;
    _composerView.onDraftChange = nil;

    _pairingView.navigator = nil;

    _switcherOverlay.navigator = nil;
    _switcherOverlay.onDismiss = nil;
    _switcherOverlay.onSelectSearchHit = nil;

    [self teardownOverlaysAndDrawers];

    // Release view-owned images & row pools.
    [_chatListView releaseRowResources];
    [_timelineView releaseRowResources];
    [_switcherOverlay releaseRowResources];
    [_headerView releaseImages];
    if (win.contentView) {
        MCReleaseViewImages(win.contentView);
    }

    // Detach view hierarchy and release window before flushing CoreAnimation & caches.
    win.contentView = nil;
    _switcherOverlay = nil;
    _privacyBlurOverlay = nil;
    _privacyBlurSidebarOverlay = nil;
    _pairingView = nil;
    _composerView = nil;
    _timelineView = nil;
    _headerView = nil;
    _resizeHandle = nil;
    _chatListView = nil;
    _rootView = nil;
    _window = nil;
    _composerChatJID = nil;
    _showingPairingView = NO;

    [win orderOut:nil];
    win = nil;
    [CATransaction flush];

    // Reclaim bitmap cache, CoreText measure cache, store LRU caches, Go helper heap, and malloc pages.
    [[MCImageCache sharedCache] evictAll];
    [[WATextMeasureEngine sharedEngine] invalidateCache];
    _store.activeChatVisible = NO;
    [_store trimMemoryKeepingActiveChat:NO];
    [_protocolClient trimMemory];
    MCRelieveMallocPressureAfterCommit();

    _closingWindow = NO;
}

#pragma mark - Layout, Pairing & Privacy Blur

- (void)setSidebarWidth:(CGFloat)width persist:(BOOL)persist {
    const WALayoutMetrics *metrics = WAThemeMetrics();
    CGFloat winW = _rootView ? NSWidth(_rootView.bounds) : 1120.0;
    CGFloat railW = [self effectiveRailWidthForWindowWidth:winW];
    CGFloat maxAllowed = MIN(metrics->maxSidebarWidth, winW - railW - kWARightPaneMinWidth);
    if (maxAllowed < metrics->minSidebarWidth) {
        maxAllowed = metrics->minSidebarWidth;
    }
    CGFloat clamped = floor(MIN(MAX(width, metrics->minSidebarWidth), maxAllowed));
    if (fabs(clamped - _sidebarWidth) >= 0.5) {
        _sidebarWidth = clamped;
        if (_rootView) [self layoutPanesInBounds:_rootView.bounds];
    }
    if (persist) {
        [_store setKV:[NSString stringWithFormat:@"%.0f", _sidebarWidth] forKey:@"sidebar_width"];
    }
}

- (void)syncPairingVisibility {
    if (!_rootView) return;
    BOOL wasPairing = _showingPairingView;
    BOOL showPairing = [self shouldShowPairingMode];
    _showingPairingView = showPairing;

    if (showPairing) {
        if (_sidebarCollapsed) {
            _sidebarCollapsed = NO;
            _headerView.sidebarCollapsed = NO;
        }
        if (!_pairingView) {
            // WAPairingView self-registers with _store and focus notifications in init.
            _pairingView = [[WAPairingView alloc] initWithFrame:NSZeroRect
                                                          store:_store
                                                      navigator:self];
            if (_switcherOverlay && _switcherOverlay.superview == _rootView) {
                [_rootView addSubview:_pairingView positioned:NSWindowBelow relativeTo:_switcherOverlay];
            } else {
                [_rootView addSubview:_pairingView];
            }
        }
        [_pairingView refreshFromStore];
        _pairingView.hidden = NO;
        _headerView.hidden = YES;
        _timelineView.hidden = YES;
        _composerView.hidden = YES;
        _inChatSearchBar.hidden = YES;
        _inspectorView.hidden = YES;
    } else {
        _pairingView.hidden = YES;
        _headerView.hidden = NO;
        _timelineView.hidden = NO;
        _composerView.hidden = NO;
    }

    [self layoutPanesInBounds:_rootView.bounds];
    [self syncPrivacyBlurView];

    if (wasPairing && !showPairing && _timelineView.displayedMessages.count == 0 && _store.activeMessages.count > 0) {
        [_timelineView reloadActiveChatScrollingToBottom:YES];
    }
}

- (void)syncPrivacyBlurView {
    BOOL shouldShow = _privacyBlurEnabled && !_showingPairingView && _rootView != nil && _timelineView != nil;
    _headerView.privacyBlurEnabled = shouldShow;
    if (shouldShow) {
        if (!_privacyBlurOverlay) {
            _privacyBlurOverlay = [[WAPrivacyBlurOverlayView alloc] initWithFrame:_timelineView.frame];
            _privacyBlurOverlay.showPill = YES;
            _privacyBlurOverlay.hoverToReveal = YES;
            __weak typeof(self) weakSelf = self;
            _privacyBlurOverlay.onUnlock = ^{
                [weakSelf togglePrivacyBlur];
            };
            // Z-ordered strictly above _timelineView and strictly below _headerView & _composerView.
            [_rootView addSubview:_privacyBlurOverlay positioned:NSWindowAbove relativeTo:_timelineView];
        }
        _privacyBlurOverlay.frame = _timelineView.frame;
        _privacyBlurOverlay.hidden = NO;

        NSView *sidebarAnchor = (_railListView && !_railListView.hidden) ? (NSView *)_railListView : (NSView *)_chatListView;
        if (sidebarAnchor && !_sidebarCollapsed) {
            if (!_privacyBlurSidebarOverlay) {
                _privacyBlurSidebarOverlay = [[WAPrivacyBlurOverlayView alloc] initWithFrame:sidebarAnchor.frame];
                _privacyBlurSidebarOverlay.showPill = NO;
                _privacyBlurSidebarOverlay.hoverToReveal = YES;
                [_rootView addSubview:_privacyBlurSidebarOverlay positioned:NSWindowAbove relativeTo:sidebarAnchor];
            }
            _privacyBlurSidebarOverlay.frame = sidebarAnchor.frame;
            _privacyBlurSidebarOverlay.hidden = NO;
        } else if (_privacyBlurSidebarOverlay) {
            _privacyBlurSidebarOverlay.hidden = YES;
        }
    } else {
        if (_privacyBlurOverlay) {
            _privacyBlurOverlay.onUnlock = nil;
            [_privacyBlurOverlay removeFromSuperview];
            _privacyBlurOverlay = nil;
        }
        if (_privacyBlurSidebarOverlay) {
            _privacyBlurSidebarOverlay.onUnlock = nil;
            [_privacyBlurSidebarOverlay removeFromSuperview];
            _privacyBlurSidebarOverlay = nil;
        }
    }
}

- (void)syncHeaderFromStore {
    if (!_headerView) return;
    WAChat *chat = _store.activeChat;
    NSString *presence = chat.jid.length ? _store.presenceByChatJID[chat.jid] : nil;
    [_headerView updateWithChat:chat
                connectionState:_store.connectionState
                  statusMessage:_store.statusMessage
                   presenceText:presence];
    _headerView.sidebarCollapsed = _sidebarCollapsed;
}

- (void)layoutPanesInBounds:(NSRect)bounds {
    CGFloat w = NSWidth(bounds);
    CGFloat h = NSHeight(bounds);
    if (w <= 0.0 || h <= 0.0) return;

    const WALayoutMetrics *metrics = WAThemeMetrics();

    if (_showingPairingView) {
        _railView.hidden = YES;
        _chatListView.hidden = YES;
        _railListView.hidden = YES;
        _resizeHandle.hidden = YES;
        _inChatSearchBar.hidden = YES;
        _inspectorView.hidden = YES;
        if (_pairingView) _pairingView.frame = bounds;
        if (_switcherOverlay && _switcherOverlay.superview == _rootView) _switcherOverlay.frame = bounds;
        if (_newChatOverlay && _newChatOverlay.superview == _rootView) _newChatOverlay.frame = bounds;
        if (_forwardOverlay && _forwardOverlay.superview == _rootView) _forwardOverlay.frame = bounds;
        if (_lightboxOverlay && _lightboxOverlay.superview == _rootView) _lightboxOverlay.frame = bounds;
        return;
    }

    CGFloat detailX = 0.0;
    if (_sidebarCollapsed) {
        _railView.hidden = YES;
        _chatListView.hidden = YES;
        _railListView.hidden = YES;
        _resizeHandle.hidden = YES;
        if (_privacyBlurSidebarOverlay) _privacyBlurSidebarOverlay.hidden = YES;
        detailX = 0.0;
    } else {
        CGFloat railW = [self effectiveRailWidthForWindowWidth:w];
        _railView.hidden = NO;
        _railView.frame = NSMakeRect(0.0, 0.0, railW, h);

        CGFloat sw = [self effectiveSidebarWidthForWindowWidth:w];
        NSRect sidebarFrame = NSMakeRect(railW, 0.0, sw, h);
        BOOL usingChatList = (_activeRailTab == WARailTabChats || _activeRailTab == WARailTabArchived);
        _chatListView.hidden = !usingChatList;
        _chatListView.frame = sidebarFrame;
        if (_railListView) {
            _railListView.hidden = usingChatList;
            _railListView.frame = sidebarFrame;
        }
        if (_privacyBlurSidebarOverlay) {
            _privacyBlurSidebarOverlay.frame = sidebarFrame;
            _privacyBlurSidebarOverlay.hidden = !_privacyBlurEnabled;
        }
        _resizeHandle.hidden = NO;
        _resizeHandle.frame = NSMakeRect(railW + sw - 4.0, 0.0, kWASidebarResizeHandleWidth, h);
        detailX = railW + sw;
    }

    CGFloat inspectorW = (_inspectorOpen && _inspectorView && (w - detailX) >= 580.0) ? metrics->inspectorWidth : 0.0;
    if (_inspectorView) {
        _inspectorView.hidden = (inspectorW <= 0.0);
        if (inspectorW > 0.0) {
            _inspectorView.frame = NSMakeRect(w - inspectorW, 0.0, inspectorW, h);
        }
    }

    CGFloat detailW = MAX(0.0, w - detailX - inspectorW);
    CGFloat headerH = metrics->headerHeight;
    _headerView.frame = NSMakeRect(detailX, 0.0, detailW, headerH);

    CGFloat searchBarH = (_inChatSearchBar && _inChatSearchBar.isOpen) ? kWAInChatSearchBarHeight : 0.0;
    if (_inChatSearchBar) {
        _inChatSearchBar.hidden = (searchBarH <= 0.0);
        if (searchBarH > 0.0) {
            _inChatSearchBar.frame = NSMakeRect(detailX, headerH, detailW, searchBarH);
        }
    }

    CGFloat timelineTop = headerH + searchBarH;
    CGFloat rawCompH = _composerView.preferredHeight;
    CGFloat compH = MIN(MAX(rawCompH, metrics->composerMinHeight), metrics->composerMaxHeight);
    CGFloat compY = MAX(timelineTop, h - compH - kWAComposerMarginBottom);
    _composerView.frame = NSMakeRect(detailX + kWAComposerMarginH,
                                     compY,
                                     MAX(0.0, detailW - 2.0 * kWAComposerMarginH),
                                     compH);

    // Extend timeline behind the floating Liquid Glass composer while inset keeps messages resting above it.
    _timelineView.composerBottomInset = compH + kWAComposerMarginBottom + 8.0;
    _timelineView.frame = NSMakeRect(detailX, timelineTop, detailW, MAX(0.0, h - timelineTop));
    if (_privacyBlurOverlay) {
        _privacyBlurOverlay.frame = _timelineView.frame;
    }

    if (_switcherOverlay && _switcherOverlay.superview == _rootView) _switcherOverlay.frame = bounds;
    if (_newChatOverlay && _newChatOverlay.superview == _rootView) _newChatOverlay.frame = bounds;
    if (_forwardOverlay && _forwardOverlay.superview == _rootView) _forwardOverlay.frame = bounds;
    if (_lightboxOverlay && _lightboxOverlay.superview == _rootView) _lightboxOverlay.frame = bounds;
}

#pragma mark - Toggles & Overlays

- (void)toggleSidebar {
    if (_showingPairingView) return;
    _sidebarCollapsed = !_sidebarCollapsed;
    _headerView.sidebarCollapsed = _sidebarCollapsed;
    if (_rootView) {
        [self layoutPanesInBounds:_rootView.bounds];
    }
}

- (void)togglePrivacyBlur {
    if (_showingPairingView) return;
    _privacyBlurEnabled = !_privacyBlurEnabled;
    [self syncPrivacyBlurView];
}

- (void)toggleQuickSwitcher {
    if (!_window || !_rootView) return;
    if (_switcherOverlay.isOpen) {
        [_switcherOverlay dismiss];
        return;
    }
    [self presentQuickSwitcherOverlay];
}

- (void)presentQuickSwitcherOverlay {
    if (!_window || !_rootView) return;
    if (!_switcherOverlay) {
        __weak typeof(self) weakSelf = self;
        _switcherOverlay = [[WAQuickSwitcherOverlay alloc] initWithFrame:_rootView.bounds
                                                                   store:_store
                                                               navigator:self];
        _switcherOverlay.onDismiss = ^{
            // Focus returns cleanly when dismissed.
        };
        _switcherOverlay.onSelectSearchHit = ^(WASearchHit *hit) {
            [weakSelf openSearchHit:hit];
        };
        [_rootView addSubview:_switcherOverlay];
    }
    _switcherOverlay.frame = _rootView.bounds;
    [_switcherOverlay present];
}

#pragma mark - WAChangeObserver

- (void)storeChanged:(WAChange *)change {
    if (!_window || !change || change.isEmpty) return;

    if (change.connectionChanged) {
        WAConnectionState nextState = _store.connectionState;
        if (nextState == WAConnectionConnected && _lastConnectionState != WAConnectionConnected) {
            [self clearRequestedAvatarCache];
            [_requestedGroupInfoJIDs removeAllObjects];
        }
        _lastConnectionState = nextState;
        _railView.profileName = _store.pushName;
        _railView.profileJID = _store.selfJID;
    }

    // Auto-select top chat once initial chats sync in if none selected yet.
    if (!_store.activeChatJID.length && _store.chats.count > 0) {
        [_store selectChatWithJID:_store.chats.firstObject.jid];
        _chatListView.selectedChatJID = _store.activeChatJID;
        [_composerView setDraftText:_store.activeChat.draftText forChatJID:_store.activeChatJID];
        _composerChatJID = [_store.activeChatJID copy];
    }

    if (change.connectionChanged ||
        (change.chatsChanged && (_showingPairingView || _store.chats.count == 0))) {
        [self syncPairingVisibility];
    }

    if (change.activeChatChanged) {
        _chatListView.selectedChatJID = _store.activeChatJID;
        [_composerView setDraftText:_store.activeChat.draftText forChatJID:_store.activeChatJID];
        _composerChatJID = [_store.activeChatJID copy];
        if (_inChatSearchBar && _inChatSearchBar.isOpen) {
            [_inChatSearchBar closeSearch];
            [self layoutPanesInBounds:_rootView.bounds];
        }
    }

    if (change.chatsChanged || change.messagesChanged || change.extrasChanged) {
        [self syncRailBadgesFromStore];
    }
    if (change.extrasChanged && _newChatOverlay && _newChatOverlay.visible) {
        [_newChatOverlay reloadContacts];
    }
    if (change.extrasChanged && [WAEmojiPickerPopover sharedPicker].isShown) {
        [[WAEmojiPickerPopover sharedPicker] updateStickers:_store.stickers];
    }

    NSString *activeJID = _store.activeChatJID;
    if (change.activeChatChanged ||
        change.connectionChanged ||
        change.presenceChanged ||
        change.chatsChanged ||
        change.messagesChanged ||
        change.extrasChanged ||
        (activeJID.length && [change.changedChatJIDs containsObject:activeJID])) {
        [self syncHeaderFromStore];
        [self syncInspectorFromStore];
    }
}

#pragma mark - Window Focus & NSWindowDelegate

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    (void)notification;
    BOOL visible = (_window != nil && _window.isKeyWindow && !_window.isMiniaturized && !_showingPairingView);
    _store.activeChatVisible = visible;
    if (visible && _store.activeChat.unreadCount > 0 && _store.connectionState == WAConnectionConnected) {
        [self markChatRead:_store.activeChat.jid];
    }
}

- (void)applicationDidResignActive:(NSNotification *)notification {
    (void)notification;
    _store.activeChatVisible = NO;
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    if ((sender.styleMask & NSWindowStyleMaskFullScreen) != 0) {
        _pendingCloseAfterExitFullScreen = YES;
        [sender toggleFullScreen:nil];
        return NO;
    }
    [self closeWindowReleasingViews];
    return NO;
}

- (void)windowDidExitFullScreen:(NSNotification *)notification {
    (void)notification;
    if (_pendingCloseAfterExitFullScreen) {
        _pendingCloseAfterExitFullScreen = NO;
        [self closeWindowReleasingViews];
    }
}

- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    _pendingCloseAfterExitFullScreen = NO;
    if (!_closingWindow) {
        [self closeWindowReleasingViews];
    }
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
    (void)notification;
    BOOL visible = (_window != nil && !_window.isMiniaturized && !_showingPairingView);
    _store.activeChatVisible = visible;
    if (visible && _store.activeChat.unreadCount > 0 && _store.connectionState == WAConnectionConnected) {
        [self markChatRead:_store.activeChat.jid];
    }
}

- (void)windowDidResignKey:(NSNotification *)notification {
    (void)notification;
    _store.activeChatVisible = NO;
}

- (void)windowDidMiniaturize:(NSNotification *)notification {
    (void)notification;
    _store.activeChatVisible = NO;
}

- (void)windowDidDeminiaturize:(NSNotification *)notification {
    (void)notification;
    BOOL visible = (_window != nil && _window.isKeyWindow && !_showingPairingView);
    _store.activeChatVisible = visible;
    if (visible && _store.activeChat.unreadCount > 0 && _store.connectionState == WAConnectionConnected) {
        [self markChatRead:_store.activeChat.jid];
    }
}

@end
