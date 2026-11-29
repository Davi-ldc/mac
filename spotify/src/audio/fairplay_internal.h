// Internal shared declarations for SPFairPlayEngine translation units.
#import "audio/fairplay.h"

#import "mc_mem.h"
#import "model/json.h"
#import "model/playlist.h"

#import <CoreMedia/CoreMedia.h>
#import <os/lock.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const kSPFairPlayErrorDomain;
extern void *kSPPlayerItemStatusContext;
extern void *kSPPlayerItemKeepUpContext;
extern void *kSPPlayerTimeControlContext;

static const NSTimeInterval kSPFairPlayPrefetchTTL = 480.0;
static const NSUInteger kSPFairPlayPrefetchMaxEntries = 2;
static const NSUInteger kSPFairPlayMaxAutoRetries = 2;

NSError *SPFairPlayCancelledError(void);
BOOL SPFairPlayIsCancelledError(NSError *_Nullable error);

@interface SPFairPlayPreparedMeta : NSObject
@property (nonatomic, readonly, copy) NSString *trackURI;
@property (nonatomic, readonly, copy) NSString *fileID;
@property (nonatomic, readonly) NSInteger format;
@property (nonatomic, readonly, copy) NSDictionary *seektable;
@property (nonatomic, readonly, copy) NSString *cdnURL;
@property (nonatomic, readonly) NSInteger durationMs;
@property (nonatomic, readonly) NSTimeInterval expiresAt;

- (instancetype)initWithTrackURI:(NSString *)trackURI
                          fileID:(NSString *)fileID
                          format:(NSInteger)format
                       seektable:(NSDictionary *)seektable
                          cdnURL:(NSString *)cdnURL
                      durationMs:(NSInteger)durationMs
                       expiresAt:(NSTimeInterval)expiresAt NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface SPFairPlayEngine () {
  @package
    __weak id<SPAudioEngineDelegate> _delegate;
    SPNetClient *_net;
    SPStore *_store;
    dispatch_queue_t _hlsQueue;
    dispatch_queue_t _drmQueue;
    os_unfair_lock _drmLock;
    os_unfair_lock _hlsLock;
    os_unfair_lock _prefetchLock;

    AVQueuePlayer *_player;
    AVPlayerItem *_observedItem;
    AVContentKeySession *_keySession;
    NSData *_applicationCertificate;
    NSString *_cachedLicenseURL;
    NSMutableSet<SPCancelToken *> *_drmTokens;
    uint64_t _drmGeneration;
    NSMutableDictionary<NSString *, NSData *> *_hlsPlaylists;
    NSMutableArray<NSString *> *_recentFileIDs;
    NSString *_activeFileID;

    NSMutableDictionary<NSString *, SPFairPlayPreparedMeta *> *_prefetchCache;
    NSMutableArray<NSString *> *_prefetchOrder;
    NSMutableArray<SPCancelToken *> *_prefetchTokens;
    NSString *_prefetchingURI;
    uint64_t _prefetchGeneration;

    NSMutableArray<SPCancelToken *> *_loadTokens;
    SPCancelToken *_radioToken;
    SPCancelToken *_certFetchToken;
    uint64_t _startGeneration;

    NSMutableArray<NSString *> *_originalQueue;
    NSMutableArray<NSString *> *_queue;
    NSMutableArray<NSString *> *_userQueued;
    NSInteger _currentIndex;
    NSString *_contextURI;
    BOOL _shuffling;
    SPRepeatMode _repeatMode;
    NSInteger _volumePercent;
    int64_t _positionMs;
    int64_t _durationMs;
    int64_t _timestampMs;
    int64_t _pendingSeekMs;
    SPAudioEngineStatus _status;
    SPPlaybackState *_playbackState;
    uint64_t _playGeneration;
    NSUInteger _retryCount;
    NSURL *_lastHLSAssetURL;
    BOOL _stalledRecoveryPending;

    MCCoalescedTimer *_stallWatchdogTimer;
    NSTimeInterval _stallWatchdogTimeout;
    uint64_t _stallWatchdogGen;
    NSUInteger _stallWatchdogStage;
    BOOL _simulatedStall;

    MCCoalescedTimer *_idlePauseTimer;
    NSTimeInterval _idlePauseTeardownDelay;
    BOOL _idlePausedTornDown;
    BOOL _useUTF16LEAssetID;
    BOOL _dryRunMode;
    BOOL _dryRunResolveNetwork;
}

- (uint64_t)currentDRMGeneration;
- (void)cancelAllDRMRequests;
- (nullable NSString *)cachedLicenseURL;
- (void)setCachedLicenseURL:(nullable NSString *)licenseURL;
- (nullable SPFairPlayPreparedMeta *)cachedPreparedMetaForURI:(NSString *)trackURI;
- (void)storePreparedMeta:(SPFairPlayPreparedMeta *)meta;
- (void)evictPrefetchMetaForURI:(nullable NSString *)uri;
- (void)clearPrefetchCache;
- (void)cancelLoadTokens;
- (void)cancelRadioToken;
- (void)cancelPrefetch;
- (void)removeHLSPlaylistForFileID:(nullable NSString *)fileID;
- (void)clearHLSPlaylists;
- (void)detachObservedItem;
- (void)attachObserversToItem:(AVPlayerItem *)item;
- (void)setStatus:(SPAudioEngineStatus)status error:(nullable NSError *)error;
- (void)emitPlaybackState;
- (void)ensurePlayerAndKeySession;
- (void)detachPlayerObservers;
- (void)reapplyPlayerVolumeIfPlaying;
- (void)cancelIdlePauseTeardown;
- (void)scheduleIdlePauseTeardownIfPaused;
- (void)tearDownIdlePausedPlayer;
- (void)cancelStallWatchdog;
- (void)scheduleStallWatchdogForGeneration:(uint64_t)gen stage:(NSUInteger)stage;
- (void)handlePlaybackFailureWithError:(nullable NSError *)error
                            generation:(uint64_t)gen
                            completion:(nullable void (^)(NSError *_Nullable))completion;
- (void)prefetchNextTrackIfNeeded;
@end

@interface SPFairPlayEngine (PlaybackInternal)
- (void)loadAndPlayCurrentForGeneration:(uint64_t)gen completion:(nullable void (^)(NSError *_Nullable))completion;
- (void)loadAndPlayCurrentForGeneration:(uint64_t)gen
                         bypassPrefetch:(BOOL)bypassPrefetch
                             completion:(nullable void (^)(NSError *_Nullable))completion;
@end

NS_ASSUME_NONNULL_END
