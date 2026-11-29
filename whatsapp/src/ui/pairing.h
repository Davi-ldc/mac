// Native macOS WhatsApp Multi-Device pairing view (pure-CG QR code, focus auto-retry, Link with Phone Number).
#import <AppKit/AppKit.h>

#import "data/store.h"
#import "mc_view.h"
#import "ui/navigator.h"
#import "ui/qr.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAPairingView : MCDrawnView <WAChangeObserver>
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic, readonly, nullable) WAQRMatrix *qrMatrix;
@property (nonatomic, readonly) BOOL retryButtonVisible;
/// Alias for `retryButtonVisible` kept for existing test compatibility.
@property (nonatomic, readonly) BOOL showingRetryButton;

/// Self-registers with `store` and app/window focus notifications, unregistering cleanly in `dealloc`.
- (instancetype)initWithFrame:(NSRect)frame
                        store:(WAStore *)store
                    navigator:(nullable id<WANavigator>)navigator;

- (void)refreshFromStore;
- (void)triggerRetry;
/// Throttled (3s) automatic retry when the pairing screen regains focus while disconnected.
- (void)autoRetryIfDisconnected;
@end

NS_ASSUME_NONNULL_END
