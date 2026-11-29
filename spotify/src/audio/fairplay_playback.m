// SPFairPlayEngine queue/context resolution, prefetching, track loading, and transport controls.
#import "audio/fairplay_internal.h"

#import <math.h>
#import <stdlib.h>

static NSMutableArray<NSString *> *FisherYatesShuffledCopy(NSArray<NSString *> *source, NSInteger keepFirstIndex) {
    NSMutableArray<NSString *> *pool = [source mutableCopy];
    NSString *pinned = nil;
    if (keepFirstIndex >= 0 && keepFirstIndex < (NSInteger)pool.count) {
        pinned = pool[(NSUInteger)keepFirstIndex];
        [pool removeObjectAtIndex:(NSUInteger)keepFirstIndex];
    }
    for (NSUInteger i = pool.count; i > 1; i--) {
        NSUInteger j = arc4random_uniform((uint32_t)i);
        [pool exchangeObjectAtIndex:(i - 1) withObjectAtIndex:j];
    }
    if (pinned) {
        [pool insertObject:pinned atIndex:0];
    }
    return pool;
}


@implementation SPFairPlayEngine (Playback)

- (id<SPAudioEngineDelegate>)delegate { return _delegate; }
- (void)setDelegate:(id<SPAudioEngineDelegate>)delegate { _delegate = delegate; }
- (SPAudioEngineKind)kind { return SPAudioEngineKindFairPlay; }
- (SPAudioEngineStatus)status { return _status; }
- (NSInteger)volumePercent { return _volumePercent; }
// It only plays here; SPPlaybackRouter reaches the device playing elsewhere.
- (SPDevice *)remoteDevice { return nil; }
- (SPPlaybackState *)playbackState { return _playbackState; }

- (void)startWithCompletion:(void (^)(NSError *))completion {
    if (_dryRunMode) {
        [self setStatus:SPAudioEngineStatusReady error:nil];
        if (completion) completion(nil);
        return;
    }
    // Strict lazy AVFoundation init: never allocate AVQueuePlayer or AVContentKeySession until playback actually starts.
    [self setStatus:SPAudioEngineStatusStarting error:nil];
    if (self.applicationCertificate.length) {
        [self setStatus:SPAudioEngineStatusReady error:nil];
        if (completion) completion(nil);
        return;
    }
    [_certFetchToken cancel];
    _certFetchToken = nil;
    uint64_t startGen = ++_startGeneration;
    __weak typeof(self) weakSelf = self;
    _certFetchToken = [_net fetchFairPlayCertificateWithCompletion:^(NSData *certDER, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SPFairPlayEngine *s = weakSelf;
            if (!s || s->_startGeneration != startGen) {
                if (completion) completion(err);
                return;
            }
            s->_certFetchToken = nil;
            if (err || !certDER.length) {
                if (s->_status == SPAudioEngineStatusStarting) {
                    [s setStatus:SPAudioEngineStatusFailed error:err];
                }
                if (completion) completion(err);
                return;
            }
            s.applicationCertificate = certDER;
            if (s->_status == SPAudioEngineStatusStarting) {
                [s setStatus:SPAudioEngineStatusReady error:nil];
            }
            if (completion) completion(nil);
        });
    }];
}

- (void)stop {
    [self cancelIdlePauseTeardown];
    [self cancelStallWatchdog];
    [self cancelRadioToken];
    _playGeneration++;
    _retryCount = 0;
    _startGeneration++;
    [self cancelAllDRMRequests];
    [_certFetchToken cancel];
    _certFetchToken = nil;
    [self cancelLoadTokens];
    [self cancelPrefetch];
    [self clearPrefetchCache];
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
    _lastHLSAssetURL = nil;
    [_originalQueue removeAllObjects];
    [_queue removeAllObjects];
    [_userQueued removeAllObjects];
    _currentIndex = -1;
    _contextURI = nil;
    _positionMs = 0;
    _durationMs = 0;
    _pendingSeekMs = 0;
    [self setStatus:SPAudioEngineStatusIdle error:nil];
    [self emitPlaybackState];
}

- (nullable NSArray<NSString *> *)localTracksForContextURI:(NSString *)contextURI {
    if (!contextURI.length) return nil;
    if ([contextURI isEqualToString:SPLikedSongsPlaylistURI] ||
        [contextURI isEqualToString:SPLikedSongsCollectionURI] ||
        [contextURI hasSuffix:@":collection"]) {
        if (_store.libraryTracks.count == 0) return nil;
        NSMutableArray<NSString *> *uris = [NSMutableArray arrayWithCapacity:_store.libraryTracks.count];
        for (SPTrack *t in _store.libraryTracks) {
            if (t.uri.length) [uris addObject:t.uri];
        }
        return uris.count ? uris : nil;
    }
    NSString *albumID = SPURIIDFromURIOfKind(contextURI, @"album");
    if (albumID.length) {
        SPAlbum *al = [_store albumWithID:albumID];
        if (al.detailsLoaded && al.trackIDs.count > 0) {
            NSMutableArray<NSString *> *uris = [NSMutableArray arrayWithCapacity:al.trackIDs.count];
            for (NSString *tid in al.trackIDs) {
                [uris addObject:[NSString stringWithFormat:@"spotify:track:%@", tid]];
            }
            return uris;
        }
        return nil;
    }
    NSString *playlistID = SPURIIDFromURIOfKind(contextURI, @"playlist");
    if (playlistID.length) {
        SPPlaylist *pl = [_store playlistWithID:playlistID];
        if (pl.detailsLoaded && pl.items.count > 0) {
            NSMutableArray<NSString *> *uris = [NSMutableArray arrayWithCapacity:pl.items.count];
            for (SPPlaylistItem *item in pl.items) {
                if (item.trackID.length) [uris addObject:[NSString stringWithFormat:@"spotify:track:%@", item.trackID]];
            }
            return uris.count ? uris : nil;
        }
        return nil;
    }
    NSString *artistID = SPURIIDFromURIOfKind(contextURI, @"artist");
    if (artistID.length) {
        SPArtist *ar = [_store artistWithID:artistID];
        if (ar.topTrackIDs.count > 0) {
            NSMutableArray<NSString *> *uris = [NSMutableArray arrayWithCapacity:ar.topTrackIDs.count];
            for (NSString *tid in ar.topTrackIDs) {
                [uris addObject:[NSString stringWithFormat:@"spotify:track:%@", tid]];
            }
            return uris;
        }
        NSMutableArray<NSString *> *local = [NSMutableArray new];
        for (SPTrack *t in _store.libraryTracks) {
            if ([t.artistID isEqualToString:artistID] && t.uri.length) [local addObject:t.uri];
        }
        if (ar.detailsLoaded && local.count > 0) return local;
        return nil;
    }
    if ([contextURI hasPrefix:@"spotify:track:"]) {
        return @[ contextURI ];
    }
    return nil;
}

- (void)startContextTracks:(NSArray<NSString *> *)uris
        startingAtTrackURI:(NSString *)trackURI
                trackIndex:(NSInteger)trackIndex
                generation:(uint64_t)gen
                completion:(void (^)(NSError *))completion {
    if (_playGeneration != gen) {
        if (completion) completion(nil);
        return;
    }
    [self detachObservedItem];
    if (!uris.count) {
        if (trackURI.length) {
            uris = @[ trackURI ];
        } else {
            NSError *err = [NSError errorWithDomain:kSPFairPlayErrorDomain code:6 userInfo:@{NSLocalizedDescriptionKey : @"Context resolved to zero playable tracks"}];
            if (completion) completion(err);
            return;
        }
    }

    [_originalQueue setArray:uris];
    NSInteger startIdx = 0;
    if (trackURI.length) {
        if (trackIndex >= 0 && trackIndex < (NSInteger)uris.count && [uris[(NSUInteger)trackIndex] isEqualToString:trackURI]) {
            startIdx = trackIndex;
        } else {
            NSUInteger found = [uris indexOfObject:trackURI];
            if (found != NSNotFound) {
                startIdx = (NSInteger)found;
            } else {
                [_originalQueue insertObject:trackURI atIndex:0];
                startIdx = 0;
            }
        }
    } else if (trackIndex >= 0 && trackIndex < (NSInteger)uris.count) {
        startIdx = trackIndex;
    }

    if (_shuffling) {
        // When clicking Shuffle Play with no specific track, pick a random first track; when clicking a specific track, keep it first.
        NSInteger pinIdx = trackURI.length ? startIdx : (NSInteger)arc4random_uniform((uint32_t)_originalQueue.count);
        [_queue setArray:FisherYatesShuffledCopy(_originalQueue, pinIdx)];
        _currentIndex = 0;
    } else {
        [_queue setArray:_originalQueue];
        _currentIndex = startIdx;
    }
    [self loadAndPlayCurrentForGeneration:gen completion:completion];
}

- (void)resolveRemoteContextURI:(NSString *)contextURI
             startingAtTrackURI:(NSString *)trackURI
                     trackIndex:(NSInteger)trackIndex
                     generation:(uint64_t)gen
                     completion:(void (^)(NSError *))completion {
    __weak typeof(self) weakSelf = self;
    void (^fallbackFetch)(void) = ^{
        SPFairPlayEngine *s = weakSelf;
        if (!s || s->_playGeneration != gen) { if (completion) completion(nil); return; }
        NSString *albumID = SPURIIDFromURIOfKind(contextURI, @"album");
        if (albumID.length) {
            SPCancelToken *tok = [s->_net fetchAlbumWithID:albumID completion:^(SPAlbum *album, NSArray<SPTrack *> *tracks, NSError *err) {
                (void)err;
                dispatch_async(dispatch_get_main_queue(), ^{
                    SPFairPlayEngine *st = weakSelf;
                    if (!st || st->_playGeneration != gen) { if (completion) completion(nil); return; }
                    if (tracks.count) [st->_store upsertTracks:tracks];
                    if (album) [st->_store upsertAlbums:@[ album ]];
                    NSMutableArray<NSString *> *uris = [NSMutableArray arrayWithCapacity:tracks.count];
                    for (SPTrack *t in tracks) if (t.uri.length) [uris addObject:t.uri];
                    [st startContextTracks:uris startingAtTrackURI:trackURI trackIndex:trackIndex generation:gen completion:completion];
                });
            }];
            if (tok) [s->_loadTokens addObject:tok];
            return;
        }
        NSString *playlistID = SPURIIDFromURIOfKind(contextURI, @"playlist");
        if (playlistID.length) {
            SPCancelToken *tok = [s->_net fetchPlaylistWithID:playlistID offset:0 limit:300 completion:^(SPPlaylist *pl, NSArray<SPTrack *> *tracks, NSError *err) {
                (void)err;
                dispatch_async(dispatch_get_main_queue(), ^{
                    SPFairPlayEngine *st = weakSelf;
                    if (!st || st->_playGeneration != gen) { if (completion) completion(nil); return; }
                    if (tracks.count) [st->_store upsertTracks:tracks];
                    if (pl) [st->_store upsertPlaylists:@[ pl ]];
                    NSMutableArray<NSString *> *uris = [NSMutableArray arrayWithCapacity:tracks.count];
                    for (SPTrack *t in tracks) if (t.uri.length) [uris addObject:t.uri];
                    [st startContextTracks:uris startingAtTrackURI:trackURI trackIndex:trackIndex generation:gen completion:completion];
                });
            }];
            if (tok) [s->_loadTokens addObject:tok];
            return;
        }
        NSString *artistID = SPURIIDFromURIOfKind(contextURI, @"artist");
        if (artistID.length) {
            SPCancelToken *tok = [s->_net fetchArtistOverviewWithID:artistID fullCompletion:^(SPArtist *artist, NSArray<SPAlbum *> *albums, NSArray<SPTrack *> *topTracks, NSError *err) {
                (void)err;
                dispatch_async(dispatch_get_main_queue(), ^{
                    SPFairPlayEngine *st = weakSelf;
                    if (!st || st->_playGeneration != gen) { if (completion) completion(nil); return; }
                    if (albums.count) [st->_store upsertAlbums:albums];
                    if (topTracks.count) [st->_store upsertTracks:topTracks];
                    if (artist) [st->_store upsertArtists:@[ artist ]];
                    NSMutableArray<NSString *> *uris = [NSMutableArray arrayWithCapacity:topTracks.count];
                    for (SPTrack *t in topTracks) if (t.uri.length) [uris addObject:t.uri];
                    [st startContextTracks:uris startingAtTrackURI:trackURI trackIndex:trackIndex generation:gen completion:completion];
                });
            }];
            if (tok) [s->_loadTokens addObject:tok];
            return;
        }
        [s startContextTracks:@[] startingAtTrackURI:trackURI trackIndex:trackIndex generation:gen completion:completion];
    };

    SPCancelToken *ctxTok = [_net resolveContextURI:contextURI deviceID:_net.auth.deviceID maxPages:5 completion:^(NSArray<NSString *> *trackURIs, NSString *nextPageURL, NSError *err) {
        (void)nextPageURL;
        (void)err;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPFairPlayEngine *s = weakSelf;
            if (!s || s->_playGeneration != gen) { if (completion) completion(nil); return; }
            if (trackURIs.count > 0) {
                [s startContextTracks:trackURIs startingAtTrackURI:trackURI trackIndex:trackIndex generation:gen completion:completion];
            } else {
                fallbackFetch();
            }
        });
    }];
    if (ctxTok) [_loadTokens addObject:ctxTok];
}

- (void)playTrackURI:(NSString *)trackURI
        inContextURI:(NSString *)contextURI
          trackIndex:(NSInteger)trackIndex
          completion:(void (^)(NSError *))completion {
    [self cancelIdlePauseTeardown];
    [self cancelStallWatchdog];
    [self cancelRadioToken];
    _playGeneration++;
    _retryCount = 0;
    uint64_t gen = _playGeneration;
    [self cancelLoadTokens];
    [self detachObservedItem];
    _pendingSeekMs = 0;
    _contextURI = [contextURI copy];

    if (contextURI.length) {
        NSArray<NSString *> *localURIs = [self localTracksForContextURI:contextURI];
        if (localURIs.count > 0) {
            [self startContextTracks:localURIs startingAtTrackURI:trackURI trackIndex:trackIndex generation:gen completion:completion];
            return;
        }
        if (_net) {
            [self resolveRemoteContextURI:contextURI startingAtTrackURI:trackURI trackIndex:trackIndex generation:gen completion:completion];
            return;
        }
    }

    if (trackURI.length) {
        [self startContextTracks:@[ trackURI ] startingAtTrackURI:trackURI trackIndex:0 generation:gen completion:completion];
    } else {
        NSError *err = [NSError errorWithDomain:kSPFairPlayErrorDomain code:6 userInfo:@{NSLocalizedDescriptionKey : @"Invalid track or context URI"}];
        if (completion) completion(err);
    }
}

- (void)applyTransferState:(SPTransferState *)transfer
                    paused:(BOOL)paused
                completion:(void (^)(NSError *))completion {
    if (!transfer || (!transfer.trackURI.length && !transfer.contextURI.length && transfer.inlineTrackURIs.count == 0)) {
        if (!paused) [self resume];
        if (completion) completion(nil);
        return;
    }
    [self cancelIdlePauseTeardown];
    [self cancelStallWatchdog];
    [self cancelRadioToken];
    _playGeneration++;
    _retryCount = 0;
    uint64_t gen = _playGeneration;
    [self cancelLoadTokens];
    [self detachObservedItem];

    _shuffling = transfer.shuffling;
    _repeatMode = transfer.repeatMode;
    [_userQueued setArray:transfer.queuedTrackURIs ?: @[]];
    _contextURI = [transfer.contextURI copy];

    NSString *trackURI = transfer.trackURI ?: @"";
    NSString *contextURI = transfer.contextURI;
    int64_t posMs = MAX(0, transfer.positionMs);

    if (paused) {
        NSArray<NSString *> *uris = nil;
        if (contextURI.length) uris = [self localTracksForContextURI:contextURI];
        if (transfer.inlineTrackURIs.count > 1 && uris.count < transfer.inlineTrackURIs.count) {
            uris = transfer.inlineTrackURIs;
        }
        if (!uris.count && transfer.inlineTrackURIs.count) uris = transfer.inlineTrackURIs;
        if (!uris.count && trackURI.length) uris = @[ trackURI ];
        if (!uris.count) {
            if (completion) completion(nil);
            return;
        }
        [_originalQueue setArray:uris];
        NSInteger startIdx = 0;
        if (trackURI.length) {
            NSUInteger found = [uris indexOfObject:trackURI];
            if (found != NSNotFound) {
                startIdx = (NSInteger)found;
            } else {
                [_originalQueue insertObject:trackURI atIndex:0];
                startIdx = 0;
            }
        }
        if (_shuffling) {
            [_queue setArray:FisherYatesShuffledCopy(_originalQueue, startIdx)];
            _currentIndex = 0;
        } else {
            [_queue setArray:_originalQueue];
            _currentIndex = startIdx;
        }
        NSString *curURI = _queue[(NSUInteger)_currentIndex];
        NSString *tid = SPURITrackIDFromString(curURI);
        SPTrack *cached = tid ? [_store trackWithID:tid] : nil;
        _durationMs = (cached && cached.durationMs > 0) ? cached.durationMs : 0;
        _positionMs = (_durationMs > 0 && posMs > _durationMs) ? _durationMs : posMs;
        _pendingSeekMs = 0;
        _timestampMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
        if (_player) {
            [_player pause];
            [_player removeAllItems];
        }
        _idlePausedTornDown = YES;
        [self setStatus:SPAudioEngineStatusPaused error:nil];
        [self emitPlaybackState];
        if (completion) completion(nil);
        return;
    }

    _pendingSeekMs = posMs;
    if (contextURI.length) {
        NSArray<NSString *> *localURIs = [self localTracksForContextURI:contextURI];
        if (localURIs.count > 0 && localURIs.count >= transfer.inlineTrackURIs.count) {
            [self startContextTracks:localURIs startingAtTrackURI:trackURI trackIndex:0 generation:gen completion:completion];
            return;
        }
        // TransferState from phone already includes the resolved context page tracks (including mixes/radio);
        // start immediately with them instead of waiting on an extra context-resolve round-trip.
        if (transfer.inlineTrackURIs.count > 1) {
            [self startContextTracks:transfer.inlineTrackURIs startingAtTrackURI:trackURI trackIndex:0 generation:gen completion:completion];
            return;
        }
        if (localURIs.count > 0) {
            [self startContextTracks:localURIs startingAtTrackURI:trackURI trackIndex:0 generation:gen completion:completion];
            return;
        }
        if (_net) {
            [self resolveRemoteContextURI:contextURI startingAtTrackURI:trackURI trackIndex:0 generation:gen completion:completion];
            return;
        }
        if (transfer.inlineTrackURIs.count > 0) {
            [self startContextTracks:transfer.inlineTrackURIs startingAtTrackURI:trackURI trackIndex:0 generation:gen completion:completion];
            return;
        }
    }
    if (transfer.inlineTrackURIs.count > 0) {
        [self startContextTracks:transfer.inlineTrackURIs startingAtTrackURI:trackURI trackIndex:0 generation:gen completion:completion];
        return;
    }
    if (trackURI.length) {
        [self startContextTracks:@[ trackURI ] startingAtTrackURI:trackURI trackIndex:0 generation:gen completion:completion];
    } else {
        NSError *err = [NSError errorWithDomain:kSPFairPlayErrorDomain code:6 userInfo:@{NSLocalizedDescriptionKey : @"Invalid transfer track or context URI"}];
        if (completion) completion(err);
    }
}

- (void)playTrackURIs:(NSArray<NSString *> *)trackURIs completion:(void (^)(NSError *))completion {
    if (!trackURIs.count) {
        if (completion) completion(nil);
        return;
    }
    [self cancelIdlePauseTeardown];
    [self cancelStallWatchdog];
    [self cancelRadioToken];
    _playGeneration++;
    _retryCount = 0;
    uint64_t gen = _playGeneration;
    [self cancelLoadTokens];
    [self detachObservedItem];
    _pendingSeekMs = 0;
    _contextURI = nil;
    [_originalQueue setArray:trackURIs];
    if (_shuffling) {
        [_queue setArray:FisherYatesShuffledCopy(trackURIs, 0)];
    } else {
        [_queue setArray:trackURIs];
    }
    _currentIndex = 0;
    [self loadAndPlayCurrentForGeneration:gen completion:completion];
}

- (void)applyRadioRecommendations:(NSArray<NSString *> *)radioURIs {
    if (!radioURIs.count || _currentIndex < 0 || _currentIndex >= (NSInteger)_queue.count) return;
    NSUInteger keepCount = (NSUInteger)(_currentIndex + 1);
    NSArray<NSString *> *prefix = [_queue subarrayWithRange:NSMakeRange(0, keepCount)];
    NSMutableSet<NSString *> *seen = [NSMutableSet setWithArray:prefix];
    NSMutableArray<NSString *> *tail = [NSMutableArray arrayWithCapacity:radioURIs.count];
    for (NSString *uri in radioURIs) {
        if (!uri.length || [seen containsObject:uri]) continue;
        [seen addObject:uri];
        [tail addObject:uri];
    }
    if (!tail.count) return;

    [_originalQueue setArray:prefix];
    [_originalQueue addObjectsFromArray:tail];

    NSRange oldTailRange = NSMakeRange(keepCount, _queue.count - keepCount);
    NSArray<NSString *> *newTail = _shuffling ? FisherYatesShuffledCopy(tail, -1) : tail;
    [_queue replaceObjectsInRange:oldTailRange withObjectsFromArray:newTail];

    [self emitPlaybackState];
    [self prefetchNextTrackIfNeeded];
}

- (void)playTrackURIWithRadio:(NSString *)trackURI
                 fallbackURIs:(NSArray<NSString *> *)fallbackURIs
                   completion:(void (^)(NSError *))completion {
    if (!trackURI.length) {
        if (completion) completion(nil);
        return;
    }
    [self cancelIdlePauseTeardown];
    [self cancelStallWatchdog];
    [self cancelRadioToken];
    _playGeneration++;
    _retryCount = 0;
    uint64_t gen = _playGeneration;
    [self cancelLoadTokens];
    [self detachObservedItem];
    _pendingSeekMs = 0;
    _contextURI = nil;

    NSArray<NSString *> *initialQueue = SPTrackWithRecommendations(trackURI, nil, fallbackURIs);
    [_originalQueue setArray:initialQueue];
    if (_shuffling && initialQueue.count > 1) {
        [_queue setArray:FisherYatesShuffledCopy(initialQueue, 0)];
    } else {
        [_queue setArray:initialQueue];
    }
    _currentIndex = 0;

    // Start playing the clicked track immediately; never stall audio waiting for the radio endpoint.
    [self loadAndPlayCurrentForGeneration:gen completion:completion];

    if (_net) {
        __weak typeof(self) weakSelf = self;
        _radioToken = [_net fetchRadioSeedForTrackURI:trackURI deviceID:_net.auth.deviceID completion:^(NSArray<NSString *> *radioURIs, NSError *err) {
            (void)err;
            dispatch_async(dispatch_get_main_queue(), ^{
                SPFairPlayEngine *s = weakSelf;
                if (!s || s->_playGeneration != gen) return;
                s->_radioToken = nil;
                if (radioURIs.count) {
                    [s applyRadioRecommendations:radioURIs];
                }
            });
        }];
    }
}

- (void)finishLoadWithFileID:(NSString *)fileID
                      cdnURL:(NSString *)cdnURL
                   seektable:(NSDictionary *)seektable
                       track:(nullable SPTrack *)track
              metaDurationMs:(NSInteger)metaDurationMs
                  generation:(uint64_t)gen
                  completion:(void (^)(NSError *))completion {
    if (_playGeneration != gen) {
        if (completion) completion(nil);
        return;
    }
    [_loadTokens removeAllObjects];

    NSError *m3u8Err = nil;
    NSString *m3u8 = SPFairPlayBuildHLSManifest(fileID, cdnURL, seektable, &m3u8Err);
    if (!m3u8) {
        [self handlePlaybackFailureWithError:m3u8Err generation:gen completion:completion];
        return;
    }
    if (track) [_store upsertTracks:@[ track ]];
    if (track && track.durationMs > 0) _durationMs = track.durationMs;
    else if (metaDurationMs > 0 && _durationMs <= 0) _durationMs = metaDurationMs;

    [self detachObservedItem];
    [_player removeAllItems];

    NSData *m3u8Data = [m3u8 dataUsingEncoding:NSUTF8StringEncoding];
    os_unfair_lock_lock(&_hlsLock);
    _hlsPlaylists[fileID] = m3u8Data;
    [_recentFileIDs removeObject:fileID];
    [_recentFileIDs addObject:fileID];
    while (_recentFileIDs.count > 2) {
        NSString *evict = _recentFileIDs.firstObject;
        [_recentFileIDs removeObjectAtIndex:0];
        [_hlsPlaylists removeObjectForKey:evict];
    }
    os_unfair_lock_unlock(&_hlsLock);
    _activeFileID = [fileID copy];

    // Cache-busting query prevents AVFoundation/CoreMedia from reusing a stale negative-cached HLS asset across retries/replays.
    NSURL *assetURL = [NSURL URLWithString:[NSString stringWithFormat:@"sp-hls://track/%@.m3u8?gen=%llu&r=%lu",
                                            fileID, (unsigned long long)_playGeneration, (unsigned long)_retryCount]];
    _lastHLSAssetURL = assetURL;

    if (!_dryRunMode) {
        // Lazily initialize AVQueuePlayer & AVContentKeySession only when real playback starts.
        [self ensurePlayerAndKeySession];

        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:assetURL options:nil];
        [asset.resourceLoader setDelegate:self queue:_hlsQueue];
        [_keySession addContentKeyRecipient:asset];
        AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:asset];
        item.preferredForwardBufferDuration = 15.0;
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = NO;
        [self attachObserversToItem:item];
        [_player insertItem:item afterItem:nil];
        _player.volume = (float)_volumePercent / 100.0f;
        _player.muted = (_volumePercent <= 0);
        [_player play];
    } else {
        _pendingSeekMs = 0;
    }

    [self cancelIdlePauseTeardown];
    _timestampMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
    [self setStatus:SPAudioEngineStatusPlaying error:nil];
    [self emitPlaybackState];
    if (!_dryRunMode) {
        [self scheduleStallWatchdogForGeneration:gen stage:0];
    }
    if (completion) completion(nil);
    [self prefetchNextTrackIfNeeded];
}

- (void)loadAndPlayCurrentForGeneration:(uint64_t)gen completion:(void (^)(NSError *))completion {
    [self loadAndPlayCurrentForGeneration:gen bypassPrefetch:NO completion:completion];
}

- (void)loadAndPlayCurrentForGeneration:(uint64_t)gen
                         bypassPrefetch:(BOOL)bypassPrefetch
                             completion:(void (^)(NSError *))completion {
    if (_playGeneration != gen) {
        if (completion) completion(nil);
        return;
    }
    if (_currentIndex < 0 || _currentIndex >= (NSInteger)_queue.count) {
        if (completion) completion(nil);
        return;
    }
    NSString *uri = _queue[(NSUInteger)_currentIndex];
    NSString *trackID = SPURITrackIDFromString(uri);
    SPTrack *cached = trackID ? [_store trackWithID:trackID] : nil;
    _positionMs = (_pendingSeekMs > 0) ? _pendingSeekMs : 0;
    _durationMs = (cached && cached.durationMs > 0) ? cached.durationMs : (_durationMs > 0 && _pendingSeekMs > 0 ? _durationMs : 0);
    _timestampMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);

    if (_dryRunMode && !_dryRunResolveNetwork) {
        _pendingSeekMs = 0;
        [self cancelIdlePauseTeardown];
        [self setStatus:SPAudioEngineStatusPlaying error:nil];
        [self emitPlaybackState];
        if (completion) completion(nil);
        return;
    }

    if (!trackID.length) {
        NSError *err = [NSError errorWithDomain:kSPFairPlayErrorDomain code:6 userInfo:@{NSLocalizedDescriptionKey : @"Invalid track URI"}];
        if (completion) completion(err);
        return;
    }

    // Fast path: reuse fresh prefetched manifest + seektable + CDN URL and skip all 3 network round-trips.
    SPFairPlayPreparedMeta *prefetched = bypassPrefetch ? nil : [self cachedPreparedMetaForURI:uri];
    if (prefetched) {
        [self cancelLoadTokens];
        [self finishLoadWithFileID:prefetched.fileID
                            cdnURL:prefetched.cdnURL
                         seektable:prefetched.seektable
                             track:nil
                    metaDurationMs:prefetched.durationMs
                        generation:gen
                        completion:completion];
        return;
    }

    [self cancelLoadTokens];
    [self cancelPrefetch];
    __weak typeof(self) weakSelf = self;

    void (^resolveStream)(NSString *, NSInteger, SPTrack *, NSInteger) = ^(NSString *fileID, NSInteger fileFmt, SPTrack *track, NSInteger metaDurationMs) {
        SPFairPlayEngine *s = weakSelf;
        if (!s || s->_playGeneration != gen) {
            if (completion) completion(nil);
            return;
        }

        dispatch_group_t grp = dispatch_group_create();
        NSString *existingLic = s.cachedLicenseURL;
        __block NSDictionary *st = nil;
        __block NSString *cdn = nil;
        __block NSString *lic = existingLic;
        __block NSError *stErr = nil;
        __block NSError *cdnErr = nil;
        __block NSError *licErr = nil;

        dispatch_group_enter(grp);
        SPCancelToken *stTok = [s->_net fetchSeektableForFileID:fileID completion:^(NSDictionary *seektable, NSError *e) {
            st = seektable;
            stErr = e;
            dispatch_group_leave(grp);
        }];
        if (stTok) [s->_loadTokens addObject:stTok];

        dispatch_group_enter(grp);
        SPCancelToken *cdnTok = [s->_net resolveStorageForFileID:fileID format:fileFmt completion:^(NSString *u, NSError *e) {
            cdn = u;
            cdnErr = e;
            dispatch_group_leave(grp);
        }];
        if (cdnTok) [s->_loadTokens addObject:cdnTok];

        if (!existingLic.length) {
            dispatch_group_enter(grp);
            SPCancelToken *licTok = [s->_net fetchFairPlayLicenseURLWithCompletion:^(NSString *u, NSError *e) {
                lic = u;
                licErr = e;
                dispatch_group_leave(grp);
            }];
            if (licTok) [s->_loadTokens addObject:licTok];
        }

        dispatch_group_notify(grp, dispatch_get_main_queue(), ^{
            SPFairPlayEngine *doneSelf = weakSelf;
            if (!doneSelf || doneSelf->_playGeneration != gen) {
                if (completion) completion(nil);
                return;
            }
            NSError *stepErr = stErr ?: cdnErr ?: licErr;
            if (stepErr || !st || !cdn) {
                [doneSelf->_loadTokens removeAllObjects];
                NSError *failErr = stepErr ?: [NSError errorWithDomain:kSPFairPlayErrorDomain
                                                                  code:13
                                                              userInfo:@{NSLocalizedDescriptionKey : @"Failed to resolve seektable or CDN stream"}];
                [doneSelf handlePlaybackFailureWithError:failErr generation:gen completion:completion];
                return;
            }
            if (!existingLic.length && lic.length) {
                doneSelf.cachedLicenseURL = lic;
            }
            [doneSelf finishLoadWithFileID:fileID
                                    cdnURL:cdn
                                 seektable:st
                                     track:track
                            metaDurationMs:metaDurationMs
                                generation:gen
                                completion:completion];
        });
    };

    SPCancelToken *manifestTok = [_net fetchTrackCBCSManifestForURI:uri completion:^(NSDictionary *manifestEntry, NSError *manifestErr) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SPFairPlayEngine *s = weakSelf;
            if (!s || s->_playGeneration != gen) {
                if (completion) completion(nil);
                return;
            }
            NSString *fileID = nil;
            NSInteger fileFmt = 0;
            if (manifestEntry && SPFairPlaySelectCBCSFile(manifestEntry, &fileID, &fileFmt)) {
                NSInteger durMs = SPJSONInt(SPJSONDict(SPJSONDict(manifestEntry[@"item"])[@"metadata"])[@"duration"], 0);
                resolveStream(fileID, fileFmt, nil, durMs);
                return;
            }
            // Fallback to metadata/4/track when track-playback/v1/media does not supply CBCS files.
            SPCancelToken *metaTok = [s->_net fetchTrackMetadataWithID:trackID completion:^(NSDictionary *rawMeta, SPTrack *track, NSError *err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    SPFairPlayEngine *s2 = weakSelf;
                    if (!s2 || s2->_playGeneration != gen) {
                        if (completion) completion(nil);
                        return;
                    }
                    NSString *fbID = nil;
                    NSInteger fbFmt = 0;
                    if (!err && rawMeta && SPFairPlaySelectCBCSFile(rawMeta, &fbID, &fbFmt)) {
                        resolveStream(fbID, fbFmt, track, track ? track.durationMs : 0);
                        return;
                    }
                    [s2->_loadTokens removeAllObjects];
                    NSError *finalErr = manifestErr ?: err ?: [NSError errorWithDomain:kSPFairPlayErrorDomain code:7 userInfo:@{NSLocalizedDescriptionKey : @"Track has no MP4_*_CBCS FairPlay audio file"}];
                    [s2 handlePlaybackFailureWithError:finalErr generation:gen completion:completion];
                });
            }];
            if (metaTok) [s->_loadTokens addObject:metaTok];
        });
    }];
    if (manifestTok) [_loadTokens addObject:manifestTok];
}

#pragma mark - Transport Controls

- (void)pause {
    if (_status != SPAudioEngineStatusPlaying) return;
    _stalledRecoveryPending = NO;
    [self cancelStallWatchdog];
    int64_t nowMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
    if (_player && _player.currentItem && CMTIME_IS_NUMERIC(_player.currentTime)) {
        double secs = CMTimeGetSeconds(_player.currentTime);
        if (isfinite(secs) && secs >= 0.0) {
            _positionMs = (int64_t)llround(secs * 1000.0);
        }
    } else if (_playbackState) {
        _positionMs = [_playbackState interpolatedPositionMsAt:nowMs];
    }
    _timestampMs = nowMs;
    [_player pause];
    [self setStatus:SPAudioEngineStatusPaused error:nil];
    [self emitPlaybackState];
    _idlePausedTornDown = NO;
    [self scheduleIdlePauseTeardownIfPaused];
}

- (BOOL)hydrateQueueFromStorePlaybackState {
    if (_queue.count > 0) return YES;
    SPPlaybackState *pb = _store.playbackState;
    if (!pb || !pb.currentTrackURI.length) return NO;
    NSMutableArray<NSString *> *uris = [NSMutableArray arrayWithObject:pb.currentTrackURI];
    for (SPQueueTrack *qt in pb.nextTracks) {
        if (qt.uri.length) [uris addObject:qt.uri];
    }
    _contextURI = [pb.contextURI copy];
    [_originalQueue setArray:uris];
    [_queue setArray:uris];
    _currentIndex = 0;
    if (pb.durationMs > 0) _durationMs = pb.durationMs;
    return YES;
}

- (void)resume {
    BOOL wasIdleTornDown = _idlePausedTornDown;
    [self cancelIdlePauseTeardown];
    [self cancelStallWatchdog];
    if (_currentIndex < 0 && _queue.count > 0) _currentIndex = 0;
    if (_currentIndex < 0) {
        SPPlaybackState *pb = _store.playbackState;
        if ([self hydrateQueueFromStorePlaybackState]) {
            int64_t nowMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
            int64_t pos = pb.isPlaying ? [pb interpolatedPositionMsAt:nowMs] : pb.positionAsOfTimestampMs;
            _pendingSeekMs = (pos > 0 && (pb.durationMs <= 0 || pos + 2000 < pb.durationMs)) ? pos : 0;
            _playGeneration++;
            _retryCount = 0;
            [self cancelLoadTokens];
            [self detachObservedItem];
            [self loadAndPlayCurrentForGeneration:_playGeneration completion:nil];
            return;
        }
        if (_store.libraryTracks.count > 0) {
            [self playTrackURI:@"" inContextURI:SPLikedSongsPlaylistURI trackIndex:0 completion:nil];
        }
        return;
    }
    if (wasIdleTornDown ||
        _status == SPAudioEngineStatusFailed ||
        (!_dryRunMode && (!_player || !_player.currentItem || _player.currentItem.status == AVPlayerItemStatusFailed))) {
        BOOL failedReload = (_status == SPAudioEngineStatusFailed || _player.currentItem.status == AVPlayerItemStatusFailed);
        if (failedReload && _currentIndex >= 0 && _currentIndex < (NSInteger)_queue.count) {
            [self evictPrefetchMetaForURI:_queue[(NSUInteger)_currentIndex]];
            self.cachedLicenseURL = nil;
        }
        _pendingSeekMs = (_positionMs > 0 && (_durationMs <= 0 || _positionMs + 2000 < _durationMs)) ? _positionMs : 0;
        _playGeneration++;
        _retryCount = 0;
        [self cancelLoadTokens];
        [self detachObservedItem];
        [_player removeAllItems];
        [self loadAndPlayCurrentForGeneration:_playGeneration bypassPrefetch:failedReload completion:nil];
        return;
    }
    _timestampMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
    if (_player) {
        _player.volume = (float)_volumePercent / 100.0f;
        _player.muted = (_volumePercent <= 0);
        [_player play];
    }
    [self setStatus:SPAudioEngineStatusPlaying error:nil];
    [self emitPlaybackState];
    if (!_dryRunMode) {
        [self scheduleStallWatchdogForGeneration:_playGeneration stage:0];
    }
}

- (void)togglePlayPause {
    if (_status == SPAudioEngineStatusPlaying) [self pause];
    else [self resume];
}

- (void)skipNext {
    [self cancelIdlePauseTeardown];
    [self cancelStallWatchdog];
    [self cancelRadioToken];
    if (_queue.count == 0) [self hydrateQueueFromStorePlaybackState];
    _pendingSeekMs = 0;
    if (_userQueued.count > 0) {
        NSString *nextURI = _userQueued.firstObject;
        [_userQueued removeObjectAtIndex:0];
        NSInteger insertAt = _currentIndex + 1;
        [_queue insertObject:nextURI atIndex:(NSUInteger)MIN(insertAt, (NSInteger)_queue.count)];
        _currentIndex = insertAt;
    } else if (_repeatMode == SPRepeatTrack && _currentIndex >= 0) {
        // Stay on same track and restart.
    } else if (_currentIndex + 1 < (NSInteger)_queue.count) {
        _currentIndex++;
    } else if (_repeatMode == SPRepeatContext && _queue.count > 0) {
        _currentIndex = 0;
    } else {
        [self pause];
        return;
    }
    _playGeneration++;
    _retryCount = 0;
    [self cancelLoadTokens];
    [self detachObservedItem];
    [_player removeAllItems];
    [self loadAndPlayCurrentForGeneration:_playGeneration completion:nil];
}

- (void)skipPrevious {
    if (_queue.count == 0) [self hydrateQueueFromStorePlaybackState];
    _pendingSeekMs = 0;
    int64_t livePosMs = _positionMs;
    if (_player && _player.currentItem && CMTIME_IS_NUMERIC(_player.currentTime)) {
        double secs = CMTimeGetSeconds(_player.currentTime);
        if (isfinite(secs) && secs >= 0.0) livePosMs = (int64_t)llround(secs * 1000.0);
    } else if (_playbackState) {
        int64_t nowMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
        livePosMs = [_playbackState interpolatedPositionMsAt:nowMs];
    }
    if (livePosMs > 3000) {
        [self seekToMs:0];
        return;
    }
    if (_currentIndex > 0) {
        [self cancelIdlePauseTeardown];
        [self cancelStallWatchdog];
        [self cancelRadioToken];
        _currentIndex--;
        _playGeneration++;
        _retryCount = 0;
        [self cancelLoadTokens];
        [self detachObservedItem];
        [_player removeAllItems];
        [self loadAndPlayCurrentForGeneration:_playGeneration completion:nil];
    } else {
        [self seekToMs:0];
    }
}

- (void)seekToMs:(int64_t)positionMs {
    int64_t clamped = MAX(0, positionMs);
    if (_durationMs > 0 && clamped > _durationMs) clamped = _durationMs;
    _positionMs = clamped;
    _retryCount = 0;
    _timestampMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
    if (_queue.count == 0 && [self hydrateQueueFromStorePlaybackState]) {
        _pendingSeekMs = clamped;
        _playGeneration++;
        [self cancelLoadTokens];
        [self loadAndPlayCurrentForGeneration:_playGeneration completion:nil];
        return;
    }
    if (_player && _player.currentItem) {
        [_player seekToTime:CMTimeMake(clamped, 1000)];
        if (_status == SPAudioEngineStatusPaused && !_idlePausedTornDown) {
            [self scheduleIdlePauseTeardownIfPaused];
        }
    } else {
        _pendingSeekMs = clamped;
    }
    [self emitPlaybackState];
}

- (void)setVolumePercent:(NSInteger)percent {
    _volumePercent = MIN(100, MAX(0, percent));
    if (_player) {
        _player.volume = (float)_volumePercent / 100.0f;
        _player.muted = (_volumePercent <= 0);
    }
}

- (void)setShuffle:(BOOL)enabled {
    if (_shuffling == enabled) return;
    _shuffling = enabled;
    NSString *currentURI = (_currentIndex >= 0 && _currentIndex < (NSInteger)_queue.count) ? _queue[(NSUInteger)_currentIndex] : nil;
    if (_originalQueue.count > 1) {
        if (enabled) {
            NSInteger curOrig = currentURI ? (NSInteger)[_originalQueue indexOfObject:currentURI] : -1;
            [_queue setArray:FisherYatesShuffledCopy(_originalQueue, curOrig)];
            if (currentURI) _currentIndex = 0;
        } else {
            [_queue setArray:_originalQueue];
            if (currentURI) {
                NSUInteger idx = [_queue indexOfObject:currentURI];
                _currentIndex = (idx != NSNotFound) ? (NSInteger)idx : 0;
            }
        }
    }
    [self emitPlaybackState];
    [self prefetchNextTrackIfNeeded];
}

- (void)setRepeatMode:(SPRepeatMode)mode {
    _repeatMode = mode;
    [self emitPlaybackState];
    [self prefetchNextTrackIfNeeded];
}

- (void)enqueueTrackURI:(NSString *)trackURI {
    if (!trackURI.length) return;
    [_userQueued addObject:trackURI];
    [self emitPlaybackState];
    [self prefetchNextTrackIfNeeded];
}

- (void)skipToQueueIndex:(NSInteger)queueIndex {
    if (queueIndex < 0) return;
    [self cancelIdlePauseTeardown];
    [self cancelStallWatchdog];
    [self cancelRadioToken];
    if (_queue.count == 0) [self hydrateQueueFromStorePlaybackState];
    _pendingSeekMs = 0;
    if (queueIndex < (NSInteger)_userQueued.count) {
        if (queueIndex > 0) {
            [_userQueued removeObjectsInRange:NSMakeRange(0, (NSUInteger)queueIndex)];
        }
        NSString *target = _userQueued.firstObject;
        [_userQueued removeObjectAtIndex:0];
        NSInteger insertAt = _currentIndex + 1;
        [_queue insertObject:target atIndex:(NSUInteger)MIN(insertAt, (NSInteger)_queue.count)];
        _currentIndex = insertAt;
    } else {
        NSInteger queueOffset = queueIndex - (NSInteger)_userQueued.count;
        NSInteger targetIdx = _currentIndex + 1 + queueOffset;
        if (targetIdx < 0 || targetIdx >= (NSInteger)_queue.count) return;
        [_userQueued removeAllObjects];
        _currentIndex = targetIdx;
    }
    _playGeneration++;
    _retryCount = 0;
    [self cancelLoadTokens];
    [self detachObservedItem];
    [_player removeAllItems];
    [self loadAndPlayCurrentForGeneration:_playGeneration completion:nil];
}


@end
