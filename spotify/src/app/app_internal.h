// Internal shared declarations for SPAppController translation units.
#import "app/app.h"
#import "audio/router.h"
#import "ui/auth/signin.h"

NS_ASSUME_NONNULL_BEGIN

extern NSString *const kSPSongRadioKey;

@interface SPAppController () {
  @package
    id<SPSecretStore> _secretStore;
    SPAuth *_auth;
    SPNetClient *_netClient;
    SPConnectClient *_connectClient;
    SPStore *_store;
    id<SPAudioEngine> _audioEngine;
    /// What the window and the media keys command: `_audioEngine`, or the device playing elsewhere.
    SPPlaybackRouter *_router;
    SPMediaKeysBridge *_mediaKeys;
    SPShell *_shell;
    SPPreferencesWindowController *_prefsController;
    NSWindow *_signInWindow;
    SPSignInView *_signInView;
    BOOL _bootedNetwork;
    uint64_t _loginGeneration;
    uint64_t _sessionGeneration;
    NSInteger _pendingInitialSyncs;
    NSMutableArray<SPCancelToken *> *_bootTokens;
    NSMutableSet<NSString *> *_hydratingTrackIDs;
    dispatch_source_t _termSignal;
    NSTimeInterval _localPlaybackClaimUptime;
    int64_t _localPlaybackClaimEpochMs;
    NSTimeInterval _localTakeoverGraceWindow;
    BOOL _reassertedLocalClaim;
    BOOL _wasLocalEnginePlaying;
    BOOL _claimActiveOnNextStateUpdate;
    NSData *_lastClusterTransferData;
    BOOL _reconnectAfterWake;
    uint64_t _wakeGeneration;
    id _sleepObserver;
    id _wakeObserver;
    id _keyEventMonitor;
}

@property (nonatomic) NSTimeInterval localTakeoverGraceWindow;

- (void)cancelBootTokens;
- (void)configureAudioEngine;
- (void)ensureSignInWindow;
- (void)showSignInWindow;
- (void)handleGrantRevoked;
@end

@interface SPAppController (MenusAndActionsInternal)
- (void)openPreferences:(nullable id)sender;
- (void)tearDownSignedInSession;
- (void)signOutAction:(nullable id)sender;
@end

NS_ASSUME_NONNULL_END
