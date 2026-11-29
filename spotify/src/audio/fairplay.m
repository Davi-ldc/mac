// SPFairPlayEngine lifecycle, AVQueuePlayer/AVContentKeySession management, KVO observers, and idle-pause teardown.
#import "audio/fairplay_internal.h"

#import <math.h>

@implementation SPFairPlayEngine

- (instancetype)initWithNetClient:(SPNetClient *)netClient store:(SPStore *)store {
    if (!(self = [super init])) return nil;
    _net = netClient;
    _store = store;
    _hlsQueue = dispatch_queue_create("local.spotify-native.fairplay.hls", DISPATCH_QUEUE_SERIAL);
    _drmQueue = dispatch_queue_create("local.spotify-native.fairplay.drm", DISPATCH_QUEUE_SERIAL);
    _drmLock = OS_UNFAIR_LOCK_INIT;
    _hlsLock = OS_UNFAIR_LOCK_INIT;
    _prefetchLock = OS_UNFAIR_LOCK_INIT;
    _drmTokens = [NSMutableSet new];
    _hlsPlaylists = [NSMutableDictionary new];
    _recentFileIDs = [NSMutableArray new];
    _prefetchCache = [NSMutableDictionary new];
    _prefetchOrder = [NSMutableArray new];
    _prefetchTokens = [NSMutableArray new];
    _loadTokens = [NSMutableArray new];
    _originalQueue = [NSMutableArray new];
    _queue = [NSMutableArray new];
    _userQueued = [NSMutableArray new];
    _currentIndex = -1;
    _volumePercent = 80;
    // Verified live against spclient fairplay-license/v1/audio/license?assetId=hex: UTF-8 returns 200 OK CKC (UTF-16LE returns 500).
    _useUTF16LEAssetID = NO;
    _idlePauseTeardownDelay = 20.0;
    _stallWatchdogTimeout = 6.0;
    _status = SPAudioEngineStatusIdle;

    __weak typeof(self) weakSelf = self;
    _idlePauseTimer = [[MCCoalescedTimer alloc] initWithQueue:dispatch_get_main_queue() handler:^{
        [weakSelf tearDownIdlePausedPlayer];
    }];
    _stallWatchdogTimer = [[MCCoalescedTimer alloc] initWithQueue:dispatch_get_main_queue() handler:^{
        [weakSelf handleStallWatchdogFired];
    }];
    return self;
}

- (uint64_t)currentDRMGeneration {
    os_unfair_lock_lock(&_drmLock);
    uint64_t gen = _drmGeneration;
    os_unfair_lock_unlock(&_drmLock);
    return gen;
}

- (void)cancelAllDRMRequests {
    NSSet<SPCancelToken *> *snapshot = nil;
    os_unfair_lock_lock(&_drmLock);
    _drmGeneration++;
    if (_drmTokens.count) {
        snapshot = [_drmTokens copy];
        [_drmTokens removeAllObjects];
    }
    os_unfair_lock_unlock(&_drmLock);
    for (SPCancelToken *t in snapshot) {
        [t cancel];
    }
}

- (void)dealloc {
    [_idlePauseTimer invalidate];
    _idlePauseTimer = nil;
    [_stallWatchdogTimer invalidate];
    _stallWatchdogTimer = nil;
    [self cancelAllDRMRequests];
    [_certFetchToken cancel];
    _certFetchToken = nil;
    [self cancelRadioToken];
    [self cancelLoadTokens];
    [self cancelPrefetch];
    [self detachObservedItem];
    if (_keySession) {
        [_keySession setDelegate:nil queue:nil];
        _keySession = nil;
    }
    [self detachPlayerObservers];
    AVQueuePlayer *player = _player;
    _player = nil;
    if (player) {
        if (NSThread.isMainThread) {
            [player pause];
            [player removeAllItems];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [player pause];
                [player removeAllItems];
            });
        }
    }
    [self clearHLSPlaylists];
    [self clearPrefetchCache];
}

- (NSData *)applicationCertificate {
    os_unfair_lock_lock(&_drmLock);
    NSData *cert = _applicationCertificate;
    os_unfair_lock_unlock(&_drmLock);
    return cert;
}

- (void)setApplicationCertificate:(NSData *)applicationCertificate {
    NSData *copy = [applicationCertificate copy];
    os_unfair_lock_lock(&_drmLock);
    _applicationCertificate = copy;
    os_unfair_lock_unlock(&_drmLock);
}

- (NSString *)cachedLicenseURL {
    os_unfair_lock_lock(&_drmLock);
    NSString *url = _cachedLicenseURL;
    os_unfair_lock_unlock(&_drmLock);
    return url;
}

- (void)setCachedLicenseURL:(NSString *)licenseURL {
    NSString *copy = [licenseURL copy];
    os_unfair_lock_lock(&_drmLock);
    _cachedLicenseURL = copy;
    os_unfair_lock_unlock(&_drmLock);
}

- (NSArray<NSString *> *)queueURIs { return [_queue copy]; }
- (NSInteger)currentQueueIndex { return _currentIndex; }
- (BOOL)hasActivePlayer { return (_player != nil || _keySession != nil); }
- (BOOL)isIdlePausedTornDown { return _idlePausedTornDown; }
- (NSUInteger)retryCount { return _retryCount; }
- (NSURL *)lastHLSAssetURL { return _lastHLSAssetURL; }
- (NSTimeInterval)stallWatchdogTimeout { return _stallWatchdogTimeout; }
- (void)setStallWatchdogTimeout:(NSTimeInterval)stallWatchdogTimeout { _stallWatchdogTimeout = stallWatchdogTimeout; }

- (void)cancelStallWatchdog {
    [_stallWatchdogTimer cancel];
    _stallWatchdogStage = 0;
    _simulatedStall = NO;
}

- (void)scheduleStallWatchdogForGeneration:(uint64_t)gen stage:(NSUInteger)stage {
    if (_stallWatchdogTimeout <= 0.0 || _status != SPAudioEngineStatusPlaying || _playGeneration != gen) {
        [_stallWatchdogTimer cancel];
        return;
    }
    if (_stallWatchdogGen == gen && _stallWatchdogTimer.isScheduled && stage <= _stallWatchdogStage) {
        return;
    }
    _stallWatchdogGen = gen;
    _stallWatchdogStage = stage;
    [_stallWatchdogTimer scheduleAfter:_stallWatchdogTimeout];
}

- (void)handleStallWatchdogFired {
    if (_status != SPAudioEngineStatusPlaying || _playGeneration != _stallWatchdogGen) {
        [self cancelStallWatchdog];
        return;
    }
    BOOL stalled = NO;
    if (!_dryRunMode) {
        AVPlayerItem *target = _observedItem;
        if (!target || !_player || _player.currentItem != target) {
            [self cancelStallWatchdog];
            return;
        }
        stalled = (_player.timeControlStatus == AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate ||
                   _player.rate == 0.0f);
    } else {
        stalled = _simulatedStall;
    }
    if (!stalled) {
        _stallWatchdogStage = 0;
        return;
    }
    if (_stallWatchdogStage == 0) {
        _stallWatchdogStage = 1;
        if (!_dryRunMode) {
            [_player play];
        }
        [_stallWatchdogTimer scheduleAfter:_stallWatchdogTimeout];
        return;
    }
    _stallWatchdogStage = 0;
    _simulatedStall = NO;
    NSError *stallErr = [NSError errorWithDomain:kSPFairPlayErrorDomain
                                            code:12
                                        userInfo:@{NSLocalizedDescriptionKey : @"Playback stalled; retrying stream"}];
    [self handlePlaybackFailureWithError:stallErr generation:_playGeneration completion:nil];
}

- (void)simulatePlaybackStall {
    if (_status != SPAudioEngineStatusPlaying) return;
    _simulatedStall = YES;
    _stallWatchdogGen = _playGeneration;
    _stallWatchdogStage = 0;
    if (_stallWatchdogTimeout > 0.0) {
        [_stallWatchdogTimer scheduleAfter:_stallWatchdogTimeout];
    }
}

- (void)cancelIdlePauseTeardown {
    [_idlePauseTimer cancel];
    _idlePausedTornDown = NO;
}

- (void)scheduleIdlePauseTeardownIfPaused {
    if (_status != SPAudioEngineStatusPaused) {
        [_idlePauseTimer cancel];
        return;
    }
    if (_idlePauseTeardownDelay > 0.0) {
        [_idlePauseTimer scheduleAfter:_idlePauseTeardownDelay];
    } else {
        [_idlePauseTimer cancel];
    }
}

- (void)tearDownIdlePausedPlayer {
    if (_status != SPAudioEngineStatusPaused) return;
    _idlePausedTornDown = YES;
    [self cancelStallWatchdog];
    [self cancelAllDRMRequests];
    [self cancelLoadTokens];
    [self cancelPrefetch];
    [self detachObservedItem];
    if (_player) {
        [self detachPlayerObservers];
        [_player pause];
        [_player removeAllItems];
        _player = nil;
    }
    if (_keySession) {
        [_keySession setDelegate:nil queue:nil];
        _keySession = nil;
    }
    [self clearHLSPlaylists];
    MCRelieveMallocPressureAfterCommit();
}

- (NSUInteger)cachedHLSPlaylistCount {
    os_unfair_lock_lock(&_hlsLock);
    NSUInteger count = _hlsPlaylists.count;
    os_unfair_lock_unlock(&_hlsLock);
    return count;
}

- (NSUInteger)prefetchedMetaCount {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    os_unfair_lock_lock(&_prefetchLock);
    [self pruneExpiredPrefetchLockedAt:now];
    NSUInteger count = _prefetchCache.count;
    os_unfair_lock_unlock(&_prefetchLock);
    return count;
}

- (void)pruneExpiredPrefetchLockedAt:(NSTimeInterval)now {
    NSMutableArray<NSString *> *expired = nil;
    for (NSString *uri in _prefetchOrder) {
        SPFairPlayPreparedMeta *meta = _prefetchCache[uri];
        if (!meta || meta.expiresAt <= now) {
            if (!expired) expired = [NSMutableArray new];
            [expired addObject:uri];
        }
    }
    for (NSString *uri in expired) {
        [_prefetchCache removeObjectForKey:uri];
        [_prefetchOrder removeObject:uri];
    }
}

- (nullable SPFairPlayPreparedMeta *)cachedPreparedMetaForURI:(NSString *)trackURI {
    if (!trackURI.length) return nil;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    os_unfair_lock_lock(&_prefetchLock);
    SPFairPlayPreparedMeta *meta = _prefetchCache[trackURI];
    if (meta && meta.expiresAt <= now) {
        [_prefetchCache removeObjectForKey:trackURI];
        [_prefetchOrder removeObject:trackURI];
        meta = nil;
    }
    os_unfair_lock_unlock(&_prefetchLock);
    return meta;
}

- (void)storePreparedMeta:(SPFairPlayPreparedMeta *)meta {
    if (!meta.trackURI.length) return;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    os_unfair_lock_lock(&_prefetchLock);
    [self pruneExpiredPrefetchLockedAt:now];
    _prefetchCache[meta.trackURI] = meta;
    [_prefetchOrder removeObject:meta.trackURI];
    [_prefetchOrder addObject:meta.trackURI];
    while (_prefetchOrder.count > kSPFairPlayPrefetchMaxEntries) {
        NSString *evict = _prefetchOrder.firstObject;
        [_prefetchOrder removeObjectAtIndex:0];
        [_prefetchCache removeObjectForKey:evict];
    }
    os_unfair_lock_unlock(&_prefetchLock);
}

- (void)evictPrefetchMetaForURI:(nullable NSString *)uri {
    if (!uri.length) return;
    os_unfair_lock_lock(&_prefetchLock);
    [_prefetchCache removeObjectForKey:uri];
    [_prefetchOrder removeObject:uri];
    os_unfair_lock_unlock(&_prefetchLock);
}

- (void)clearPrefetchCache {
    os_unfair_lock_lock(&_prefetchLock);
    [_prefetchCache removeAllObjects];
    [_prefetchOrder removeAllObjects];
    os_unfair_lock_unlock(&_prefetchLock);
}

- (void)cancelLoadTokens {
    for (SPCancelToken *t in _loadTokens) [t cancel];
    [_loadTokens removeAllObjects];
}

- (void)cancelRadioToken {
    [_radioToken cancel];
    _radioToken = nil;
}

- (void)cancelPrefetch {
    _prefetchGeneration++;
    _prefetchingURI = nil;
    for (SPCancelToken *t in _prefetchTokens) [t cancel];
    [_prefetchTokens removeAllObjects];
}

- (void)removeHLSPlaylistForFileID:(nullable NSString *)fileID {
    if (!fileID.length) return;
    os_unfair_lock_lock(&_hlsLock);
    [_hlsPlaylists removeObjectForKey:fileID];
    [_recentFileIDs removeObject:fileID];
    os_unfair_lock_unlock(&_hlsLock);
}

- (void)clearHLSPlaylists {
    os_unfair_lock_lock(&_hlsLock);
    [_hlsPlaylists removeAllObjects];
    [_recentFileIDs removeAllObjects];
    os_unfair_lock_unlock(&_hlsLock);
}

- (void)detachObservedItem {
    _stalledRecoveryPending = NO;
    [self cancelStallWatchdog];
    AVPlayerItem *item = _observedItem;
    _observedItem = nil;
    NSString *oldFileID = _activeFileID;
    _activeFileID = nil;
    if (item) {
        [NSNotificationCenter.defaultCenter removeObserver:self name:AVPlayerItemDidPlayToEndTimeNotification object:item];
        [NSNotificationCenter.defaultCenter removeObserver:self name:AVPlayerItemFailedToPlayToEndTimeNotification object:item];
        [NSNotificationCenter.defaultCenter removeObserver:self name:AVPlayerItemPlaybackStalledNotification object:item];
        [item removeObserver:self forKeyPath:@"status" context:kSPPlayerItemStatusContext];
        [item removeObserver:self forKeyPath:@"playbackLikelyToKeepUp" context:kSPPlayerItemKeepUpContext];
        if ([item.asset isKindOfClass:AVURLAsset.class]) {
            AVURLAsset *oldAsset = (AVURLAsset *)item.asset;
            [oldAsset.resourceLoader setDelegate:nil queue:nil];
            if (_keySession) {
                [_keySession removeContentKeyRecipient:oldAsset];
            }
            NSString *assetFileID = [oldAsset.URL.lastPathComponent stringByDeletingPathExtension];
            if (assetFileID.length) {
                [self removeHLSPlaylistForFileID:assetFileID];
            }
        }
    }
    if (oldFileID.length) {
        [self removeHLSPlaylistForFileID:oldFileID];
    }
}

- (void)attachObserversToItem:(AVPlayerItem *)item {
    if (_observedItem) [self detachObservedItem];
    if (!item) return;
    _observedItem = item;
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(playerItemDidPlayToEnd:)
                                               name:AVPlayerItemDidPlayToEndTimeNotification
                                             object:item];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(playerItemFailedToPlayToEnd:)
                                               name:AVPlayerItemFailedToPlayToEndTimeNotification
                                             object:item];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(playerItemPlaybackStalled:)
                                               name:AVPlayerItemPlaybackStalledNotification
                                             object:item];
    [item addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionNew context:kSPPlayerItemStatusContext];
    [item addObserver:self forKeyPath:@"playbackLikelyToKeepUp" options:NSKeyValueObservingOptionNew context:kSPPlayerItemKeepUpContext];
}

- (void)playerItemDidPlayToEnd:(NSNotification *)note {
    AVPlayerItem *endedItem = note.object;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        SPFairPlayEngine *s = weakSelf;
        if (!s || !s->_observedItem || (endedItem && endedItem != s->_observedItem)) return;
        [s handleCurrentTrackEnded];
    });
}

- (void)playerItemFailedToPlayToEnd:(NSNotification *)note {
    AVPlayerItem *failedItem = note.object;
    NSError *err = note.userInfo[AVPlayerItemFailedToPlayToEndTimeErrorKey] ?: failedItem.error;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        SPFairPlayEngine *s = weakSelf;
        if (!s || !s->_observedItem || (failedItem && failedItem != s->_observedItem)) return;
        [s handlePlaybackFailureWithError:err];
    });
}

- (void)playerItemPlaybackStalled:(NSNotification *)note {
    AVPlayerItem *stalledItem = [note.object isKindOfClass:AVPlayerItem.class] ? (AVPlayerItem *)note.object : nil;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        SPFairPlayEngine *s = weakSelf;
        if (!s || !s->_observedItem || (stalledItem && stalledItem != s->_observedItem)) return;
        if (s->_status != SPAudioEngineStatusPlaying) return;
        AVPlayerItem *target = stalledItem ?: s->_observedItem;
        if (!target || s->_player.currentItem != target) return;
        s->_stalledRecoveryPending = YES;
        uint64_t gen = s->_playGeneration;
        [s scheduleStallWatchdogForGeneration:gen stage:0];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            SPFairPlayEngine *st = weakSelf;
            if (!st || st->_playGeneration != gen || !st->_stalledRecoveryPending) return;
            if (st->_status != SPAudioEngineStatusPlaying || st->_player.currentItem != target) {
                st->_stalledRecoveryPending = NO;
                return;
            }
            if (st->_player.timeControlStatus != AVPlayerTimeControlStatusPlaying) {
                [st->_player play];
            }
            if (target.isPlaybackLikelyToKeepUp || st->_player.timeControlStatus == AVPlayerTimeControlStatusPlaying) {
                st->_stalledRecoveryPending = NO;
            }
        });
    });
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context == kSPPlayerTimeControlContext) {
        AVQueuePlayer *p = [object isKindOfClass:AVQueuePlayer.class] ? (AVQueuePlayer *)object : nil;
        if (!p) return;
        AVPlayerTimeControlStatus tcs = p.timeControlStatus;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPFairPlayEngine *s = weakSelf;
            if (!s || p != s->_player) return;
            if (tcs == AVPlayerTimeControlStatusPlaying && s->_status == SPAudioEngineStatusPlaying) {
                [s cancelStallWatchdog];
                [s reapplyPlayerVolumeIfPlaying];
                uint64_t gen = s->_playGeneration;
                // Re-apply once more after Bluetooth HAL AudioDeviceStart (~250ms) so the initial
                // clear-lead 'aac ' AudioQueue never stays stuck at volume 0.000.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    SPFairPlayEngine *st = weakSelf;
                    if (!st || st->_playGeneration != gen || st->_status != SPAudioEngineStatusPlaying) return;
                    [st reapplyPlayerVolumeIfPlaying];
                });
            }
        });
        return;
    }
    if (context == kSPPlayerItemKeepUpContext) {
        AVPlayerItem *item = [object isKindOfClass:AVPlayerItem.class] ? (AVPlayerItem *)object : nil;
        if (!item || !item.isPlaybackLikelyToKeepUp) return;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPFairPlayEngine *s = weakSelf;
            if (!s || item != s->_observedItem) return;
            if (s->_stalledRecoveryPending) {
                s->_stalledRecoveryPending = NO;
                if (s->_status == SPAudioEngineStatusPlaying && s->_player.currentItem == item) {
                    [s->_player play];
                }
            }
            if (s->_status == SPAudioEngineStatusPlaying &&
                s->_player.currentItem == item &&
                s->_player.timeControlStatus == AVPlayerTimeControlStatusPlaying &&
                s->_player.rate > 0.0f) {
                [s cancelStallWatchdog];
                [s reapplyPlayerVolumeIfPlaying];
            }
        });
        return;
    }
    if (context != kSPPlayerItemStatusContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    AVPlayerItem *item = [object isKindOfClass:AVPlayerItem.class] ? (AVPlayerItem *)object : nil;
    if (!item) return;
    AVPlayerItemStatus st = item.status;
    NSError *err = item.error;
    CMTime dur = item.duration;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        SPFairPlayEngine *s = weakSelf;
        if (!s || item != s->_observedItem) return;
        if (st == AVPlayerItemStatusFailed) {
            [s handlePlaybackFailureWithError:err generation:s->_playGeneration completion:nil];
        } else if (st == AVPlayerItemStatusReadyToPlay) {
            BOOL stateChanged = NO;
            if (s->_durationMs <= 0 && CMTIME_IS_NUMERIC(dur)) {
                double sec = CMTimeGetSeconds(dur);
                if (isfinite(sec) && sec > 0) {
                    s->_durationMs = (int64_t)llround(sec * 1000.0);
                    stateChanged = YES;
                }
            }
            if (s->_pendingSeekMs > 0) {
                int64_t target = s->_pendingSeekMs;
                s->_pendingSeekMs = 0;
                if (s->_durationMs <= 0 || target + 1500 < s->_durationMs) {
                    CMTime tol = CMTimeMake(250, 1000);
                    [s->_player seekToTime:CMTimeMake(target, 1000) toleranceBefore:tol toleranceAfter:tol];
                    s->_positionMs = target;
                    s->_timestampMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
                    stateChanged = YES;
                }
            }
            if (s->_status == SPAudioEngineStatusPlaying) {
                [s reapplyPlayerVolumeIfPlaying];
            }
            if (stateChanged) {
                [s emitPlaybackState];
            }
            [s prefetchNextTrackIfNeeded];
        }
    });
}

- (void)handleCurrentTrackEnded {
    _stalledRecoveryPending = NO;
    [self cancelStallWatchdog];
    if (_repeatMode == SPRepeatTrack && _currentIndex >= 0 && _currentIndex < (NSInteger)_queue.count) {
        if (_player) {
            if (_player.currentItem) {
                [_player seekToTime:kCMTimeZero];
                [_player play];
                _positionMs = 0;
                _timestampMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
                [self setStatus:SPAudioEngineStatusPlaying error:nil];
                [self emitPlaybackState];
                return;
            }
            // Defensive fallback if the queue item was evicted before EOF handling.
            _pendingSeekMs = 0;
            _playGeneration++;
            _retryCount = 0;
            [self cancelLoadTokens];
            [self detachObservedItem];
            [_player removeAllItems];
            [self loadAndPlayCurrentForGeneration:_playGeneration completion:nil];
            return;
        }
        _positionMs = 0;
        _timestampMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
        [self emitPlaybackState];
        return;
    }
    [self detachObservedItem];
    [_player removeAllItems];
    [self skipNext];
}

- (void)handlePlaybackFailureWithError:(nullable NSError *)error
                            generation:(uint64_t)gen
                            completion:(nullable void (^)(NSError *_Nullable))completion {
    if (_playGeneration != gen) {
        if (completion) completion(nil);
        return;
    }
    _stalledRecoveryPending = NO;
    [self cancelStallWatchdog];

    if (_player && _player.currentItem && CMTIME_IS_NUMERIC(_player.currentTime)) {
        double secs = CMTimeGetSeconds(_player.currentTime);
        if (isfinite(secs) && secs > 0.5) {
            _positionMs = (int64_t)llround(secs * 1000.0);
        }
    }
    if (_currentIndex >= 0 && _currentIndex < (NSInteger)_queue.count) {
        [self evictPrefetchMetaForURI:_queue[(NSUInteger)_currentIndex]];
    }

    NSError *outErr = error ?: [NSError errorWithDomain:kSPFairPlayErrorDomain
                                                   code:11
                                               userInfo:@{NSLocalizedDescriptionKey : @"AVPlayerItem playback failed"}];
    BOOL isCancelled = SPFairPlayIsCancelledError(error);
    BOOL isUnplayableTrack = (error && [error.domain isEqualToString:kSPFairPlayErrorDomain] && error.code == 7);
    BOOL canAutoRetry = (!isCancelled &&
                         !isUnplayableTrack &&
                         (!_dryRunMode || _dryRunResolveNetwork) &&
                         _currentIndex >= 0 && _currentIndex < (NSInteger)_queue.count &&
                         _retryCount < kSPFairPlayMaxAutoRetries);

    if (canAutoRetry) {
        _retryCount++;
        [self cancelAllDRMRequests];
        [self cancelLoadTokens];
        self.cachedLicenseURL = nil;
        if (_retryCount >= 2) {
            self.applicationCertificate = nil;
        }
        if (_positionMs > 1500 && (_durationMs <= 0 || _positionMs + 2000 < _durationMs)) {
            _pendingSeekMs = _positionMs;
        } else {
            _pendingSeekMs = 0;
        }
        [self detachObservedItem];
        [_player removeAllItems];
        [self loadAndPlayCurrentForGeneration:gen bypassPrefetch:YES completion:completion];
        return;
    }

    _pendingSeekMs = 0;
    [_player pause];
    [self setStatus:SPAudioEngineStatusFailed error:outErr];
    [self emitPlaybackState];
    if (completion) completion(outErr);
}

- (void)handlePlaybackFailureWithError:(NSError *)error {
    [self handlePlaybackFailureWithError:error generation:_playGeneration completion:nil];
}

- (void)simulateCurrentItemDidEnd {
    [self handleCurrentTrackEnded];
}

- (void)simulateCurrentItemDidFailWithError:(NSError *)error {
    [self handlePlaybackFailureWithError:error];
}

- (void)setStatus:(SPAudioEngineStatus)status error:(NSError *)error {
    _status = status;
    if ([self.delegate respondsToSelector:@selector(audioEngine:didChangeStatus:error:)]) {
        [self.delegate audioEngine:self didChangeStatus:status error:error];
    }
}

- (void)emitPlaybackState {
    BOOL isIdle = (_status == SPAudioEngineStatusIdle);
    NSString *currentURI = (!isIdle && _currentIndex >= 0 && _currentIndex < (NSInteger)_queue.count)
        ? _queue[(NSUInteger)_currentIndex]
        : nil;
    NSMutableArray<SPQueueTrack *> *prev = [NSMutableArray new];
    NSMutableArray<SPQueueTrack *> *next = [NSMutableArray new];
    if (!isIdle) {
        for (NSInteger i = 0; i < _currentIndex && i < (NSInteger)_queue.count; i++) {
            [prev addObject:[[SPQueueTrack alloc] initWithURI:_queue[(NSUInteger)i] uid:@"" provider:@"context" isHidden:NO]];
        }
        for (NSString *quri in _userQueued) {
            [next addObject:[[SPQueueTrack alloc] initWithURI:quri uid:@"" provider:@"queue" isHidden:NO]];
        }
        for (NSInteger i = _currentIndex + 1; i < (NSInteger)_queue.count; i++) {
            [next addObject:[[SPQueueTrack alloc] initWithURI:_queue[(NSUInteger)i] uid:@"" provider:@"context" isHidden:NO]];
        }
    }

    SPPlaybackState *state = [[SPPlaybackState alloc] initWithActiveDeviceID:_net.auth.deviceID
                                                                  contextURI:(isIdle ? nil : _contextURI)
                                                                 contextName:nil
                                                             currentTrackURI:currentURI
                                                                 timestampMs:_timestampMs
                                                     positionAsOfTimestampMs:(isIdle ? 0 : _positionMs)
                                                                  durationMs:(isIdle ? 0 : _durationMs)
                                                                   isPlaying:(_status == SPAudioEngineStatusPlaying)
                                                                    isPaused:(_status == SPAudioEngineStatusPaused)
                                                                   shuffling:_shuffling
                                                                  repeatMode:_repeatMode
                                                                 canSkipNext:(!isIdle && (next.count > 0 || _repeatMode != SPRepeatOff))
                                                                  canShuffle:YES
                                                            canRepeatContext:YES
                                                              canRepeatTrack:YES
                                                                  prevTracks:prev
                                                                  nextTracks:next];
    _playbackState = state;
    [_store setPlaybackState:state];
    if ([self.delegate respondsToSelector:@selector(audioEngine:didUpdatePlaybackState:)]) {
        [self.delegate audioEngine:self didUpdatePlaybackState:state];
    }
}

- (void)detachPlayerObservers {
    if (_player) {
        [_player removeObserver:self forKeyPath:@"timeControlStatus" context:kSPPlayerTimeControlContext];
    }
}

- (void)reapplyPlayerVolumeIfPlaying {
    if (!_player || _status != SPAudioEngineStatusPlaying) return;
    float target = (float)_volumePercent / 100.0f;
    BOOL muted = (_volumePercent <= 0);
    _player.muted = muted;
    if (!muted && target > 0.0f) {
        // CoreMedia on macOS can initialize the clear-lead 'aac ' AudioQueue at volume 0.000
        // when AVPlayer.volume was configured before the render pipeline existed; nudging forces
        // FigStreamPlayer to push AudioQueueSetParameter(kAudioQueueParam_Volume) immediately.
        float nudge = (target >= 0.005f) ? (target - 0.002f) : (target + 0.002f);
        _player.volume = nudge;
        uint64_t gen = _playGeneration;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPFairPlayEngine *s = weakSelf;
            if (!s || !s->_player || s->_playGeneration != gen) return;
            s->_player.volume = (float)s->_volumePercent / 100.0f;
            s->_player.muted = (s->_volumePercent <= 0);
        });
    } else {
        _player.volume = target;
    }
}

- (void)ensurePlayerAndKeySession {
    if (!_player) {
        _player = [AVQueuePlayer new];
        _player.actionAtItemEnd = AVPlayerActionAtItemEndPause;
        _player.automaticallyWaitsToMinimizeStalling = YES;
        _player.volume = (float)_volumePercent / 100.0f;
        _player.muted = (_volumePercent <= 0);
        [_player addObserver:self
                  forKeyPath:@"timeControlStatus"
                     options:NSKeyValueObservingOptionNew
                     context:kSPPlayerTimeControlContext];
    }
    if (!_keySession) {
        _keySession = [AVContentKeySession contentKeySessionWithKeySystem:AVContentKeySystemFairPlayStreaming];
        [_keySession setDelegate:self queue:_drmQueue];
    }
}

- (nullable NSString *)nextTrackURIToPrefetch {
    if (_repeatMode == SPRepeatTrack) return nil;
    if (_userQueued.count > 0) {
        NSString *u = _userQueued.firstObject;
        return u.length ? u : nil;
    }
    if (_queue.count == 0) return nil;
    if (_currentIndex >= 0 && _currentIndex + 1 < (NSInteger)_queue.count) {
        return _queue[(NSUInteger)(_currentIndex + 1)];
    }
    if (_repeatMode == SPRepeatContext && _queue.count > 0) {
        return _queue[0];
    }
    return nil;
}

- (void)prefetchNextTrackIfNeeded {
    if (_dryRunMode && !_dryRunResolveNetwork) return;
    if (!_net) return;
    if (_status != SPAudioEngineStatusPlaying && _status != SPAudioEngineStatusPaused) return;

    NSString *nextURI = [self nextTrackURIToPrefetch];
    if (!nextURI.length) {
        [self cancelPrefetch];
        return;
    }
    if ([self cachedPreparedMetaForURI:nextURI]) {
        if (_prefetchingURI && ![_prefetchingURI isEqualToString:nextURI]) {
            [self cancelPrefetch];
        }
        return;
    }
    if (_prefetchingURI && [_prefetchingURI isEqualToString:nextURI]) {
        return;
    }

    [self cancelPrefetch];
    NSString *nextTrackID = SPURITrackIDFromString(nextURI);
    if (!nextTrackID.length) return;

    _prefetchingURI = [nextURI copy];
    uint64_t pgen = _prefetchGeneration;
    __weak typeof(self) weakSelf = self;

    void (^fetchDetails)(NSString *, NSInteger, SPTrack *, NSInteger) = ^(NSString *fileID, NSInteger fileFmt, SPTrack *track, NSInteger metaDurationMs) {
        SPFairPlayEngine *s = weakSelf;
        if (!s || s->_prefetchGeneration != pgen) return;

        dispatch_group_t grp = dispatch_group_create();
        __block NSDictionary *st = nil;
        __block NSString *cdn = nil;

        dispatch_group_enter(grp);
        SPCancelToken *stTok = [s->_net fetchSeektableForFileID:fileID completion:^(NSDictionary *seektable, NSError *err) {
            (void)err;
            st = seektable;
            dispatch_group_leave(grp);
        }];
        if (stTok) [s->_prefetchTokens addObject:stTok];

        dispatch_group_enter(grp);
        SPCancelToken *cdnTok = [s->_net resolveStorageForFileID:fileID format:fileFmt completion:^(NSString *cdnURL, NSError *err) {
            (void)err;
            cdn = cdnURL;
            dispatch_group_leave(grp);
        }];
        if (cdnTok) [s->_prefetchTokens addObject:cdnTok];

        dispatch_group_notify(grp, dispatch_get_main_queue(), ^{
            SPFairPlayEngine *doneSelf = weakSelf;
            if (!doneSelf || doneSelf->_prefetchGeneration != pgen) return;
            doneSelf->_prefetchingURI = nil;
            [doneSelf->_prefetchTokens removeAllObjects];
            if (!st || !cdn.length) return;
            if (!SPFairPlayBuildHLSManifest(fileID, cdn, st, nil)) return;
            if (track) [doneSelf->_store upsertTracks:@[ track ]];
            NSInteger durMs = (track && track.durationMs > 0) ? track.durationMs : metaDurationMs;
            SPFairPlayPreparedMeta *meta = [[SPFairPlayPreparedMeta alloc]
                initWithTrackURI:nextURI
                          fileID:fileID
                          format:fileFmt
                       seektable:st
                          cdnURL:cdn
                      durationMs:durMs
                       expiresAt:NSProcessInfo.processInfo.systemUptime + kSPFairPlayPrefetchTTL];
            [doneSelf storePreparedMeta:meta];
        });
    };

    SPCancelToken *manifestTok = [_net fetchTrackCBCSManifestForURI:nextURI completion:^(NSDictionary *manifestEntry, NSError *manifestErr) {
        (void)manifestErr;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPFairPlayEngine *s = weakSelf;
            if (!s || s->_prefetchGeneration != pgen) return;
            NSString *fileID = nil;
            NSInteger fileFmt = 0;
            if (manifestEntry && SPFairPlaySelectCBCSFile(manifestEntry, &fileID, &fileFmt)) {
                NSInteger durMs = SPJSONInt(SPJSONDict(SPJSONDict(manifestEntry[@"item"])[@"metadata"])[@"duration"], 0);
                fetchDetails(fileID, fileFmt, nil, durMs);
                return;
            }
            SPCancelToken *metaTok = [s->_net fetchTrackMetadataWithID:nextTrackID completion:^(NSDictionary *rawMeta, SPTrack *track, NSError *err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    SPFairPlayEngine *s2 = weakSelf;
                    if (!s2 || s2->_prefetchGeneration != pgen) return;
                    NSString *fbID = nil;
                    NSInteger fbFmt = 0;
                    if (!err && rawMeta && SPFairPlaySelectCBCSFile(rawMeta, &fbID, &fbFmt)) {
                        fetchDetails(fbID, fbFmt, track, track ? track.durationMs : 0);
                    } else {
                        s2->_prefetchingURI = nil;
                        [s2->_prefetchTokens removeAllObjects];
                    }
                });
            }];
            if (metaTok) [s->_prefetchTokens addObject:metaTok];
        });
    }];
    if (manifestTok) [_prefetchTokens addObject:manifestTok];
}


@end
