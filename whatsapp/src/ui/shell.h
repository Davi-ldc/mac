// Main pure-NSView window shell coordinating navigation rail, flush sidebar, timeline, composer, drawers, overlays, and memory reclaim.
#import <AppKit/AppKit.h>

#import "mc_mem.h"
#import "data/store.h"
#import "data/sync.h"
#import "media/audio_ptt.h"
#import "ui/chatlist.h"
#import "ui/composer.h"
#import "ui/header.h"
#import "ui/inchat_search.h"
#import "ui/inspector.h"
#import "ui/lightbox.h"
#import "ui/navigator.h"
#import "ui/pairing.h"
#import "ui/privacy_blur.h"
#import "ui/rail.h"
#import "ui/rail_lists.h"
#import "ui/sheets.h"
#import "ui/switcher.h"
#import "ui/timeline.h"
#import "ui/window.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAShell : NSObject <WAChangeObserver, NSWindowDelegate> {
  @package
    WAWindow *_window;
    NSView *_rootView;
    WARailView *_railView;
    WAChatListView *_chatListView;
    WARailListView *_railListView;
    WAInChatSearchBar *_inChatSearchBar;
    WAInspectorView *_inspectorView;
    WAMediaLightboxOverlay *_lightboxOverlay;
    WANewChatOverlay *_newChatOverlay;
    WAForwardOverlay *_forwardOverlay;
    WAQuickSwitcherOverlay *_switcherOverlay;

    WARailTab _activeRailTab;
    BOOL _inspectorOpen;
    NSString *_composerChatJID;
    uint64_t _reqSequence;
    NSMutableSet<NSString *> *_requestedAvatarJIDs;
    NSMutableSet<NSString *> *_requestedGroupInfoJIDs;
    NSMutableDictionary<NSString *, NSNumber *> *_lastReadTsByChat;
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *_sentReadIDsByChat;
}

@property (nonatomic, readonly) WAStore *store;
@property (nonatomic, readonly) id<WAProtocolClient> protocolClient;
/// Nil until passed in or lazily resolved on first audio interaction in WATimelineView.
@property (nonatomic, readonly, nullable) WAAudioPTTPlayer *audioPlayer;
@property (nonatomic, readonly) MCMemoryReclaimCoordinator *reclaimCoordinator;

@property (nonatomic, readonly, nullable) WAWindow *window;
@property (nonatomic, readonly, nullable) WARailView *railView;
@property (nonatomic, readonly, nullable) WAChatListView *chatListView;
@property (nonatomic, readonly, nullable) WARailListView *railListView;
@property (nonatomic, readonly, nullable) WAChatHeaderView *headerView;
@property (nonatomic, readonly, nullable) WAInChatSearchBar *inChatSearchBar;
@property (nonatomic, readonly, nullable) WATimelineView *timelineView;
@property (nonatomic, readonly, nullable) WAComposerView *composerView;
@property (nonatomic, readonly, nullable) WAInspectorView *inspectorView;
@property (nonatomic, readonly, nullable) WAPairingView *pairingView;
@property (nonatomic, readonly, nullable) WAQuickSwitcherOverlay *switcherOverlay;
/// Alias for `switcherOverlay`.
@property (nonatomic, readonly, nullable) WAQuickSwitcherOverlay *quickSwitcherOverlay;
@property (nonatomic, readonly, nullable) WAMediaLightboxOverlay *lightboxOverlay;
@property (nonatomic, readonly, nullable) WANewChatOverlay *startChatOverlay;
@property (nonatomic, readonly, nullable) WAForwardOverlay *forwardOverlay;
@property (nonatomic, readonly, nullable) WAPrivacyBlurOverlayView *privacyBlurOverlay;
@property (nonatomic, readonly, nullable) WAPrivacyBlurOverlayView *privacyBlurSidebarOverlay;
/// Alias for `privacyBlurOverlay`.
@property (nonatomic, readonly, nullable) NSView *privacyBlurView;

@property (nonatomic, readonly) WARailTab activeRailTab;
@property (nonatomic, readonly) BOOL sidebarCollapsed;
@property (nonatomic, readonly) BOOL inspectorOpen;
@property (nonatomic, readonly) BOOL inChatSearchOpen;
@property (nonatomic, readonly) BOOL privacyBlurEnabled;
@property (nonatomic, readonly) BOOL inPairingMode;
/// Alias for `inPairingMode`.
@property (nonatomic, readonly) BOOL showingPairingView;
@property (nonatomic, readonly) CGFloat sidebarWidth;

- (instancetype)initWithStore:(WAStore *)store
               protocolClient:(id<WAProtocolClient>)protocolClient
                  audioPlayer:(nullable WAAudioPTTPlayer *)audioPlayer NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Lazily builds the window and all views without ordering on screen (safe for headless tests & bench).
- (void)ensureWindow;
/// Ensures the window exists, brings it to the front, and makes it key.
- (void)showWindow;
/// Releases all views, window, image caches, and text measure caches while keeping store & protocol alive.
- (void)closeWindowReleasingViews;

- (void)toggleSidebar;
- (void)togglePrivacyBlur;
- (void)toggleQuickSwitcher;
- (void)setSidebarWidth:(CGFloat)width persist:(BOOL)persist;
@end

@interface WAShell (Actions) <WANavigator>
- (NSString *)nextReqID;
- (void)focusSearch;
- (void)selectChatWithJID:(NSString *)chatJID targetMessageID:(nullable NSString *)targetMsgID;
- (void)selectPreviousChat;
- (void)selectNextChat;
- (void)selectRelativeChat:(NSInteger)delta;
- (void)selectDisplayedChatAtIndex:(NSUInteger)index;
- (void)jumpToChatAtIndex:(NSUInteger)index;
- (void)togglePinActiveChat;
- (void)toggleMuteActiveChat;
- (void)toggleArchiveActiveChat;
- (void)requestGroupInfoIfNeededForChat:(nullable WAChat *)chat;
- (BOOL)canHandlePasteFromPasteboard:(NSPasteboard *)pasteboard;
- (BOOL)handlePasteFromPasteboard:(NSPasteboard *)pasteboard;
- (void)performLogout;
@end

@interface WAShell (Overlays)
- (void)selectRailTab:(WARailTab)tab;
- (BOOL)isAnyModalOverlayOpen;
- (BOOL)handleModalOverlayKeyEvent:(NSEvent *)event;
- (void)dismissAllModalOverlays;
- (void)syncRailBadgesFromStore;
- (void)syncInspectorFromStore;
- (void)releaseOverlayResources;
- (void)teardownOverlaysAndDrawers;
@end

// Internal coordination between shell.m, shell_actions.m, and shell_overlays.m.
@interface WAShell (ShellCoordination)
- (void)layoutPanesInBounds:(NSRect)bounds;
- (void)syncPairingVisibility;
- (void)syncHeaderFromStore;
- (void)presentQuickSwitcherOverlay;
- (void)stopAudioIfLoaded;
- (void)openSearchHit:(WASearchHit *)hit;
- (void)handleTypingStateChange:(BOOL)typing;
- (void)handleDraftChange:(NSString *)text;
- (void)removeRequestedAvatarJID:(NSString *)jid;
- (void)clearRequestedAvatarCache;
- (void)performLocalLogoutCleanup;
- (void)handleMemoryReclaimLevel:(MCReclaimLevel)level;
@end

NS_ASSUME_NONNULL_END
