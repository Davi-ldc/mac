// 3-stage cold boot app delegate: T0 pre-AppKit DB load, T1 local-first frame, T2 post-CA-commit wa-core bridge.
#import "app/app.h"

#import <CoreFoundation/CoreFoundation.h>
#import <UserNotifications/UserNotifications.h>
#include <sys/stat.h>

#import "data/db.h"
#import "media/audio_ptt.h"

static BOOL WACanUseUserNotifications(void) {
    NSBundle *bundle = NSBundle.mainBundle;
    if (!bundle.bundleIdentifier.length) return NO;
    return [bundle.bundlePath.pathExtension.lowercaseString isEqualToString:@"app"];
}

#pragma mark - WABootPreload

@implementation WABootPreload {
    dispatch_semaphore_t _readySem;
    WAStore *_store;
}

+ (instancetype)startAsyncPreloadWithDatabaseURL:(NSURL *)url {
    WABootPreload *preload = [WABootPreload new];
    preload->_readySem = dispatch_semaphore_create(0);
    NSURL *dbURL = [url copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            WADatabase *db = [WADatabase databaseAtURL:dbURL];
            preload->_store = [[WAStore alloc] initWithDatabase:db];
            dispatch_semaphore_signal(preload->_readySem);
        }
    });
    return preload;
}

- (WAStore *)waitForStore {
    if (_readySem) {
        dispatch_semaphore_wait(_readySem, DISPATCH_TIME_FOREVER);
        _readySem = nil;
    }
    if (!_store) {
        _store = [[WAStore alloc] initWithDatabase:nil];
    }
    return _store;
}

@end

#pragma mark - WAAppDelegate

@interface WAAppDelegate () <UNUserNotificationCenterDelegate, NSMenuItemValidation>
@end

@implementation WAAppDelegate {
    WABootPreload *_bootPreload;
    WAStore *_store;
    id<WAProtocolClient> _protocolClient;
    WAShell *_shell;
    CFRunLoopObserverRef _t2Observer;
    BOOL _t2Scheduled;
    BOOL _notificationsAuthorized;
    NSMutableDictionary<NSString *, NSString *> *_lastNotifiedMsgByChat;
}

@synthesize store = _store;
@synthesize protocolClient = _protocolClient;
@synthesize shell = _shell;

- (instancetype)initWithBootPreload:(WABootPreload *)preload {
    if (!(self = [super init])) return nil;
    _bootPreload = preload;
    _lastNotifiedMsgByChat = [NSMutableDictionary new];
    return self;
}

- (void)dealloc {
    [self cancelPendingStageT2Observer];
}

- (void)cancelPendingStageT2Observer {
    if (_t2Observer) {
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), _t2Observer, kCFRunLoopCommonModes);
        CFRelease(_t2Observer);
        _t2Observer = NULL;
    }
}

#pragma mark - Lifecycle

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;

    // T1: Wait for T0 SQLite preload and render first frame 100% locally before spawning wa-core.
    _store = [_bootPreload waitForStore];
    _bootPreload = nil;

    for (WAChat *c in _store.chats) {
        if (c.lastMessageID.length) {
            _lastNotifiedMsgByChat[c.jid] = c.lastMessageID;
        }
    }

    _protocolClient = [[WASyncBridge alloc] initWithStore:_store];
    // Pass nil audioPlayer so WAAudioPTTPlayer is never instantiated until the user plays audio.
    _shell = [[WAShell alloc] initWithStore:_store
                             protocolClient:_protocolClient
                                audioPlayer:nil];

    [self buildMainMenu];
    [_store addObserver:self];
    [self updateDockBadge];

    [_shell ensureWindow];
    [_shell showWindow];

    // T2: Defer wa-core startup, notifications, and wake observer until AFTER CoreAnimation commits the first frame.
    [self scheduleDeferredStageT2];
}

- (void)scheduleDeferredStageT2 {
    if (_t2Scheduled) return;
    _t2Scheduled = YES;

    __weak typeof(self) weakSelf = self;
    // Order 2500001 runs strictly after CoreAnimation's transaction commit (order 2000000) on kCFRunLoopBeforeWaiting.
    _t2Observer = CFRunLoopObserverCreateWithHandler(
        kCFAllocatorDefault,
        kCFRunLoopBeforeWaiting,
        false,
        2500001,
        ^(CFRunLoopObserverRef observer, CFRunLoopActivity activity) {
            (void)activity;
            __strong typeof(weakSelf) s = weakSelf;
            if (s) {
                [s cancelPendingStageT2Observer];
                [s runDeferredStageT2];
            } else if (observer) {
                CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, kCFRunLoopCommonModes);
            }
        });
    if (_t2Observer) {
        CFRunLoopAddObserver(CFRunLoopGetMain(), _t2Observer, kCFRunLoopCommonModes);
    } else {
        [self runDeferredStageT2];
    }
}

- (void)runDeferredStageT2 {
    NSURL *dataDir = WADatabase.defaultDataDirectoryURL;
    [NSFileManager.defaultManager createDirectoryAtURL:dataDir
                           withIntermediateDirectories:YES
                                            attributes:@{ NSFilePosixPermissions: @(0700) }
                                                 error:nil];
    if (dataDir.fileSystemRepresentation) {
        chmod(dataDir.fileSystemRepresentation, 0700);
    }

    [_protocolClient startWithDataDirectory:dataDir.path];
    [self setupNotificationsIfBundled];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self
                                                       selector:@selector(systemDidWake:)
                                                           name:NSWorkspaceDidWakeNotification
                                                         object:nil];
}

- (void)systemDidWake:(NSNotification *)notification {
    (void)notification;
    // Reconnect strictly when disconnected; never fight WAConnectionStreamReplaced or logged-out states.
    if (_store.connectionState == WAConnectionDisconnected) {
        [_protocolClient reconnect];
    }
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return NO;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    if (!flag) {
        [_shell ensureWindow];
        [_shell showWindow];
    }
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [self cancelPendingStageT2Observer];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    [_store removeObserver:self];
    [_protocolClient stopAndWaitWithTimeout:2.0];
    WAAudioPTTPlayer *activeAudio = _shell.audioPlayer;
    [_shell closeWindowReleasingViews];
    if (activeAudio) {
        [activeAudio stop];
    }
    [_store.database checkpointTruncate];
    [_store.database close];
}

#pragma mark - Menu Bar

- (void)buildMainMenu {
    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"MainMenu"];

    // WhatsApp menu (preserves standard macOS Cmd+H for Hide WhatsApp)
    NSMenuItem *appItem = [[NSMenuItem alloc] initWithTitle:@"WhatsApp" action:nil keyEquivalent:@""];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"WhatsApp"];
    [appMenu addItemWithTitle:@"About WhatsApp" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Hide WhatsApp" action:@selector(hide:) keyEquivalent:@"h"];
    NSMenuItem *hideOthers = [appMenu addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"];
    hideOthers.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    [appMenu addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *logoutItem = [appMenu addItemWithTitle:@"Log Out" action:@selector(menuLogout:) keyEquivalent:@""];
    logoutItem.target = self;
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit WhatsApp" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    [mainMenu addItem:appItem];

    // File menu
    NSMenuItem *fileItem = [[NSMenuItem alloc] initWithTitle:@"File" action:nil keyEquivalent:@""];
    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:@"File"];
    NSMenuItem *newChatFile = [fileMenu addItemWithTitle:@"New Chat" action:@selector(menuNewChat:) keyEquivalent:@"n"];
    newChatFile.target = self;
    NSMenuItem *quickSwitchFile = [fileMenu addItemWithTitle:@"Quick Switcher" action:@selector(menuQuickSwitcher:) keyEquivalent:@"k"];
    quickSwitchFile.target = self;
    [fileMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *closeWin = [fileMenu addItemWithTitle:@"Close Window" action:@selector(menuCloseWindow:) keyEquivalent:@"w"];
    closeWin.target = self;
    fileItem.submenu = fileMenu;
    [mainMenu addItem:fileItem];

    // Edit menu
    NSMenuItem *editItem = [[NSMenuItem alloc] initWithTitle:@"Edit" action:nil keyEquivalent:@""];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    NSMenuItem *redo = [editMenu addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    redo.keyEquivalentModifierMask = NSEventModifierFlagShift | NSEventModifierFlagCommand;
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Delete" action:@selector(delete:) keyEquivalent:@""];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [editMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *findItem = [editMenu addItemWithTitle:@"Find in Chats" action:@selector(menuFocusSearch:) keyEquivalent:@"f"];
    findItem.target = self;
    NSMenuItem *findInChatItem = [editMenu addItemWithTitle:@"Find in Active Chat" action:@selector(menuInChatSearch:) keyEquivalent:@"F"];
    findInChatItem.keyEquivalentModifierMask = NSEventModifierFlagShift | NSEventModifierFlagCommand;
    findInChatItem.target = self;
    editItem.submenu = editMenu;
    [mainMenu addItem:editItem];

    // View menu
    NSMenuItem *viewItem = [[NSMenuItem alloc] initWithTitle:@"View" action:nil keyEquivalent:@""];
    NSMenu *viewMenu = [[NSMenu alloc] initWithTitle:@"View"];
    NSMenuItem *toggleSidebar = [viewMenu addItemWithTitle:@"Toggle Sidebar" action:@selector(menuToggleSidebar:) keyEquivalent:@"\\"];
    toggleSidebar.target = self;
    NSMenuItem *toggleInspector = [viewMenu addItemWithTitle:@"Contact / Group Info" action:@selector(menuToggleInspector:) keyEquivalent:@"i"];
    toggleInspector.target = self;
    NSMenuItem *toggleBlur = [viewMenu addItemWithTitle:@"Blur Conversation" action:@selector(menuTogglePrivacyBlur:) keyEquivalent:@"H"];
    toggleBlur.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    toggleBlur.target = self;
    [viewMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *fullScreen = [viewMenu addItemWithTitle:@"Enter Full Screen" action:@selector(toggleFullScreen:) keyEquivalent:@"f"];
    fullScreen.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagCommand;
    viewItem.submenu = viewMenu;
    [mainMenu addItem:viewItem];

    // Chat menu
    NSMenuItem *chatItem = [[NSMenuItem alloc] initWithTitle:@"Chat" action:nil keyEquivalent:@""];
    NSMenu *chatMenu = [[NSMenu alloc] initWithTitle:@"Chat"];
    NSMenuItem *prevChat = [chatMenu addItemWithTitle:@"Previous Chat" action:@selector(menuPreviousChat:) keyEquivalent:@"["];
    prevChat.target = self;
    NSMenuItem *nextChat = [chatMenu addItemWithTitle:@"Next Chat" action:@selector(menuNextChat:) keyEquivalent:@"]"];
    nextChat.target = self;
    [chatMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *markRead = [chatMenu addItemWithTitle:@"Mark as Read" action:@selector(menuMarkActiveChatRead:) keyEquivalent:@""];
    markRead.target = self;
    NSMenuItem *pinChat = [chatMenu addItemWithTitle:@"Pin / Unpin Chat" action:@selector(menuTogglePinActiveChat:) keyEquivalent:@""];
    pinChat.target = self;
    NSMenuItem *muteChat = [chatMenu addItemWithTitle:@"Mute / Unmute Chat" action:@selector(menuToggleMuteActiveChat:) keyEquivalent:@""];
    muteChat.target = self;
    NSMenuItem *archiveChat = [chatMenu addItemWithTitle:@"Archive / Unarchive Chat" action:@selector(menuToggleArchiveActiveChat:) keyEquivalent:@""];
    archiveChat.target = self;
    chatItem.submenu = chatMenu;
    [mainMenu addItem:chatItem];

    // Window menu
    NSMenuItem *windowItem = [[NSMenuItem alloc] initWithTitle:@"Window" action:nil keyEquivalent:@""];
    NSMenu *windowMenu = [[NSMenu alloc] initWithTitle:@"Window"];
    [windowMenu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [windowMenu addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    [windowMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *showMain = [windowMenu addItemWithTitle:@"WhatsApp" action:@selector(menuShowMainWindow:) keyEquivalent:@"0"];
    showMain.target = self;
    [windowMenu addItem:[NSMenuItem separatorItem]];
    [windowMenu addItemWithTitle:@"Bring All to Front" action:@selector(arrangeInFront:) keyEquivalent:@""];
    windowItem.submenu = windowMenu;
    [mainMenu addItem:windowItem];

    NSApp.mainMenu = mainMenu;
    NSApp.windowsMenu = windowMenu;
}

- (void)menuNewChat:(id)sender {
    (void)sender;
    [_shell ensureWindow];
    [_shell showWindow];
    [_shell openNewChatSheet];
}

- (void)menuQuickSwitcher:(id)sender {
    (void)sender;
    [_shell ensureWindow];
    [_shell showWindow];
    [_shell toggleQuickSwitcher];
}

- (void)menuCloseWindow:(id)sender {
    (void)sender;
    [_shell closeWindowReleasingViews];
}

- (void)menuFocusSearch:(id)sender {
    (void)sender;
    [_shell ensureWindow];
    [_shell showWindow];
    [_shell focusSearch];
}

- (void)menuInChatSearch:(id)sender {
    (void)sender;
    [_shell ensureWindow];
    [_shell showWindow];
    [_shell toggleInChatSearch];
}

- (void)menuToggleSidebar:(id)sender {
    (void)sender;
    [_shell ensureWindow];
    [_shell toggleSidebar];
}

- (void)menuToggleInspector:(id)sender {
    (void)sender;
    [_shell ensureWindow];
    [_shell toggleInspector];
}

- (void)menuTogglePrivacyBlur:(id)sender {
    (void)sender;
    [_shell ensureWindow];
    [_shell togglePrivacyBlur];
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
    if (menuItem.action == @selector(menuTogglePrivacyBlur:)) {
        menuItem.state = _shell.privacyBlurEnabled ? NSControlStateValueOn : NSControlStateValueOff;
        return !_shell.inPairingMode;
    }
    if (menuItem.action == @selector(menuToggleInspector:)) {
        menuItem.state = _shell.inspectorOpen ? NSControlStateValueOn : NSControlStateValueOff;
        return !_shell.inPairingMode && _store.activeChatJID.length > 0;
    }
    if (menuItem.action == @selector(menuToggleSidebar:) ||
        menuItem.action == @selector(menuNewChat:)) {
        return !_shell.inPairingMode;
    }
    if (menuItem.action == @selector(menuInChatSearch:)) {
        return !_shell.inPairingMode && _store.activeChatJID.length > 0;
    }
    if (menuItem.action == @selector(menuPreviousChat:) ||
        menuItem.action == @selector(menuNextChat:)) {
        return !_shell.inPairingMode && _store.chats.count > 0;
    }
    if (menuItem.action == @selector(menuMarkActiveChatRead:) ||
        menuItem.action == @selector(menuTogglePinActiveChat:) ||
        menuItem.action == @selector(menuToggleMuteActiveChat:) ||
        menuItem.action == @selector(menuToggleArchiveActiveChat:)) {
        return !_shell.inPairingMode && _store.activeChatJID.length > 0;
    }
    return YES;
}

- (void)menuPreviousChat:(id)sender {
    (void)sender;
    [_shell selectPreviousChat];
}

- (void)menuNextChat:(id)sender {
    (void)sender;
    [_shell selectNextChat];
}

- (void)menuMarkActiveChatRead:(id)sender {
    (void)sender;
    [_shell markActiveChatRead];
}

- (void)menuTogglePinActiveChat:(id)sender {
    (void)sender;
    [_shell togglePinActiveChat];
}

- (void)menuToggleMuteActiveChat:(id)sender {
    (void)sender;
    [_shell toggleMuteActiveChat];
}

- (void)menuToggleArchiveActiveChat:(id)sender {
    (void)sender;
    [_shell toggleArchiveActiveChat];
}

- (void)menuLogout:(id)sender {
    (void)sender;
    [_shell performLogout];
}

- (void)menuShowMainWindow:(id)sender {
    (void)sender;
    [_shell ensureWindow];
    [_shell showWindow];
}

#pragma mark - Dock Badge & Local Notifications

- (void)updateDockBadge {
    NSInteger unread = _store.totalUnreadCount;
    NSApp.dockTile.badgeLabel = (unread > 0) ? [NSString stringWithFormat:@"%ld", (long)unread] : nil;
}

- (void)setupNotificationsIfBundled {
    if (!WACanUseUserNotifications()) return;
    @try {
        UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
        center.delegate = self;
        __weak typeof(self) weakSelf = self;
        [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                              completionHandler:^(BOOL granted, NSError * _Nullable error) {
            (void)error;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s) s->_notificationsAuthorized = granted;
            });
        }];
    } @catch (NSException *exception) {
        (void)exception;
        _notificationsAuthorized = NO;
    }
}

- (void)notifyIncomingMessagesForChange:(WAChange *)change {
    if (!_notificationsAuthorized || !WACanUseUserNotifications()) return;
    if (!change.messagesChanged || change.fromHistorySync) return;
    if (!change.changedChatJIDs.count) return;

    if (_lastNotifiedMsgByChat.count > 1000) {
        [_lastNotifiedMsgByChat removeAllObjects];
        for (WAChat *c in _store.chats) {
            if (c.lastMessageID.length) {
                _lastNotifiedMsgByChat[c.jid] = c.lastMessageID;
            }
        }
    }

    BOOL windowActive = (_shell.window != nil && _shell.window.isKeyWindow && NSApp.isActive);

    for (NSString *chatJID in change.changedChatJIDs) {
        WAChat *chat = [_store chatWithJID:chatJID];
        if (!chat || chat.muted || chat.archived || chat.unreadCount <= 0) continue;
        if (chat.lastMessageFromMe || !chat.lastMessageID.length) continue;

        NSString *prevNotified = _lastNotifiedMsgByChat[chatJID];
        if (prevNotified && [prevNotified isEqualToString:chat.lastMessageID]) continue;
        _lastNotifiedMsgByChat[chatJID] = chat.lastMessageID;

        if (windowActive && [chatJID isEqualToString:_store.activeChatJID]) continue;

        @try {
            UNMutableNotificationContent *content = [UNMutableNotificationContent new];
            content.title = chat.displayTitle;
            content.body = chat.lastMessagePreview.length ? chat.lastMessagePreview : @"New message";
            content.sound = [UNNotificationSound defaultSound];
            content.userInfo = @{ @"chat_jid": chatJID };

            NSString *reqID = [NSString stringWithFormat:@"wa-%@-%@", chatJID, chat.lastMessageID];
            UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:reqID
                                                                                  content:content
                                                                                  trigger:nil];
            [[UNUserNotificationCenter currentNotificationCenter] addNotificationRequest:request
                                                                   withCompletionHandler:nil];
        } @catch (NSException *exception) {
            (void)exception;
        }
    }
}

- (void)storeChanged:(WAChange *)change {
    if (!change || change.isEmpty) return;
    if (change.connectionChanged && _store.connectionState == WAConnectionLoggedOut) {
        [_lastNotifiedMsgByChat removeAllObjects];
        [self updateDockBadge];
        return;
    }
    if (change.chatsChanged || change.changedChatJIDs.count > 0) {
        [self updateDockBadge];
    }
    if (change.fromHistorySync) {
        for (NSString *chatJID in change.changedChatJIDs) {
            WAChat *chat = [_store chatWithJID:chatJID];
            if (chat.lastMessageID.length) {
                _lastNotifiedMsgByChat[chatJID] = chat.lastMessageID;
            }
        }
        return;
    }
    if (change.messagesChanged) {
        [self notifyIncomingMessagesForChange:change];
    }
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    (void)center;
    if (!completionHandler) return;
    NSString *chatJID = notification.request.content.userInfo[@"chat_jid"];
    BOOL isActiveKeyChat = (_shell.window != nil &&
                            _shell.window.isKeyWindow &&
                            NSApp.isActive &&
                            [chatJID isKindOfClass:[NSString class]] &&
                            [chatJID isEqualToString:_store.activeChatJID]);
    if (isActiveKeyChat) {
        completionHandler(UNNotificationPresentationOptionNone);
    } else {
        completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound);
    }
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler {
    (void)center;
    NSString *chatJID = response.notification.request.content.userInfo[@"chat_jid"];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_shell ensureWindow];
        [self->_shell showWindow];
        if ([chatJID isKindOfClass:[NSString class]] && chatJID.length) {
            [self->_shell selectChatWithJID:chatJID];
        }
        if (completionHandler) completionHandler();
    });
}

@end
