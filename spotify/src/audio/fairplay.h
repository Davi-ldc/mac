// Native macOS FairPlay CBCS audio engine (AVQueuePlayer + in-memory HLS v6 VOD + AVContentKeySession).
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

#import "audio/engine.h"
#import "net/client.h"
#import "store/store.h"

NS_ASSUME_NONNULL_BEGIN

/// Selects the best CBCS file from spclient `metadata/4/track` JSON (`MP4_256_CBCS`=15 > `MP4_128_CBCS`=14).
BOOL SPFairPlaySelectCBCSFile(NSDictionary *trackMeta, NSString *_Nullable *_Nullable outFileID, NSInteger *_Nullable outFormat);

/// Builds an in-memory HLS v6 VOD playlist from Spotify seektable v2 JSON + CDN URL.
/// Supports both `[{size, duration}]` dict segments and `[[size, duration]]` array segments.
NSString *_Nullable SPFairPlayBuildHLSManifest(NSString *fileID,
                                               NSString *cdnURL,
                                               NSDictionary *seektable,
                                               NSError *_Nullable *_Nullable outError);

/// Generates a local FairPlay Streaming SPC payload offline via macOS AVContentKeySession (no network or entitlements).
NSData *_Nullable SPFairPlayGenerateOfflineSPC(NSData *certDER,
                                               NSString *fileID,
                                               BOOL useUTF16LE,
                                               NSError *_Nullable *_Nullable outError);

@interface SPFairPlayEngine : NSObject
@property (nonatomic, readonly) NSArray<NSString *> *queueURIs;
@property (nonatomic, readonly) NSInteger currentQueueIndex;
/// Safari WebKit uses UTF-16LE hex file_id with `?assetId=hex` (default YES); set NO for UTF-8 hex bytes.
@property (nonatomic) BOOL useUTF16LEAssetID;
/// When YES (unit tests), manages full playback queue/state machine without starting AVPlayer/CoreAudio hardware.
@property (nonatomic) BOOL dryRunMode;
/// When YES alongside `dryRunMode`, runs real stream-resolution & next-track prefetch requests without creating AVPlayer/CoreAudio.
@property (nonatomic) BOOL dryRunResolveNetwork;
/// Optional pre-loaded FairPlay DER application certificate.
@property (nonatomic, copy, nullable) NSData *applicationCertificate;
/// Number of fresh prefetched next-track metadata entries currently cached (bounded to 2).
@property (nonatomic, readonly) NSUInteger prefetchedMetaCount;
/// YES when AVQueuePlayer or AVContentKeySession has been lazily instantiated and not yet torn down.
@property (nonatomic, readonly) BOOL hasActivePlayer;
/// Number of in-memory virtual HLS playlists currently retained.
@property (nonatomic, readonly) NSUInteger cachedHLSPlaylistCount;
/// Idle-pause teardown delay in seconds before releasing AVQueuePlayer, AVContentKeySession, and HLS buffers (default 20.0; <= 0 disables).
@property (nonatomic) NSTimeInterval idlePauseTeardownDelay;
/// YES after the idle-pause teardown timer released AVFoundation/HLS resources while paused (resumed transparently on resume).
@property (nonatomic, readonly, getter=isIdlePausedTornDown) BOOL idlePausedTornDown;
/// Automatic retry count consumed on the current play generation (bounded to 2).
@property (nonatomic, readonly) NSUInteger retryCount;
/// Last virtual HLS asset URL (`sp-hls://track/<fileID>.m3u8?gen=...&r=...`) constructed for playback.
@property (nonatomic, readonly, copy, nullable) NSURL *lastHLSAssetURL;
/// Last resolved FairPlay license URL (cleared automatically on retry/reload).
@property (nonatomic, readonly, copy, nullable) NSString *cachedLicenseURL;
/// Watchdog timeout in seconds before nudging and then retrying a stalled AVPlayerItem (default 6.0; <= 0 disables).
@property (nonatomic) NSTimeInterval stallWatchdogTimeout;

- (instancetype)initWithNetClient:(SPNetClient *)netClient store:(SPStore *)store NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Test hooks for end-of-track advancement and failure/stall recovery in headless dry-run tests.
- (void)simulateCurrentItemDidEnd;
- (void)simulateCurrentItemDidFailWithError:(NSError *)error;
- (void)simulatePlaybackStall;
@end

@interface SPFairPlayEngine (Playback) <SPAudioEngine>
/// Applies a decoded Spotify Connect `TransferState` (track, context, inline tracks, user queue,
/// position, paused state, shuffle, and repeat) cleanly onto this local engine.
- (void)applyTransferState:(SPTransferState *)transfer
                    paused:(BOOL)paused
                completion:(nullable void (^)(NSError *_Nullable error))completion;
@end

@interface SPFairPlayEngine (DRMAndHLS) <AVContentKeySessionDelegate, AVAssetResourceLoaderDelegate>
- (nullable NSData *)hlsPlaylistDataForAssetURL:(NSURL *)url;
- (void)exchangeSPCData:(NSData *)spcData
             completion:(void (^)(NSData *_Nullable ckcData, NSError *_Nullable error))completion;
@end

NS_ASSUME_NONNULL_END
