// Owns the choice between this Mac's engine and the Connect device playing elsewhere.
#import "audio/router.h"
#import "audio/fairplay.h"

#import <math.h>

@implementation SPPlaybackRouter {
    SPConnectClient *_connect;
    SPStore *_store;
}

- (instancetype)initWithConnectClient:(SPConnectClient *)connect store:(SPStore *)store {
    if (!(self = [super init])) return nil;
    _connect = connect;
    _store = store;
    return self;
}

- (SPDevice *)remoteDevice {
    // Soloist is itself a Connect device, which its engine already tells from the others.
    if (_engine.kind != SPAudioEngineKindFairPlay) return _engine.remoteDevice;
    SPDevice *active = _store.activeDevice;
    return active && ![active.deviceID isEqualToString:_connect.deviceID] ? active : nil;
}

- (NSString *)remoteID { return self.remoteDevice.deviceID; }

#pragma mark This Mac's engine

- (SPAudioEngineKind)kind { return _engine.kind; }
- (SPAudioEngineStatus)status { return _engine.status; }
- (SPPlaybackState *)playbackState { return _engine.playbackState; }
- (id<SPAudioEngineDelegate>)delegate { return _engine.delegate; }
- (void)setDelegate:(id<SPAudioEngineDelegate>)delegate { _engine.delegate = delegate; }
- (void)startWithCompletion:(void (^)(NSError *))completion { [_engine startWithCompletion:completion]; }
- (void)stop { [_engine stop]; }

#pragma mark Commands

- (NSInteger)volumePercent {
    SPDevice *remote = self.remoteDevice;
    return remote ? remote.volumePercent : _engine.volumePercent;
}

- (void)playTrackURI:(NSString *)trackURI inContextURI:(NSString *)contextURI trackIndex:(NSInteger)trackIndex completion:(void (^)(NSError *))completion {
    NSString *remote = self.remoteID;
    if (!remote) return [_engine playTrackURI:trackURI inContextURI:contextURI trackIndex:trackIndex completion:completion];
    [_connect playContextURI:contextURI.length ? contextURI : trackURI
          startingAtTrackURI:trackURI
                  trackIndex:trackURI.length ? -1 : trackIndex
                  onDeviceID:remote
                  completion:completion];
}

- (void)playTrackURIs:(NSArray<NSString *> *)trackURIs completion:(void (^)(NSError *))completion {
    NSString *remote = self.remoteID;
    if (!remote) return [_engine playTrackURIs:trackURIs completion:completion];
    [_connect playTrackURIs:trackURIs onDeviceID:remote completion:completion];
}

- (void)playTrackURIWithRadio:(NSString *)trackURI fallbackURIs:(NSArray<NSString *> *)fallbackURIs completion:(void (^)(NSError *))completion {
    NSString *remote = self.remoteID;
    if (!remote) return [_engine playTrackURIWithRadio:trackURI fallbackURIs:fallbackURIs completion:completion];
    // The device continues with its own autoplay once these end; the radio is not resolved for it.
    [_connect playTrackURIs:SPTrackWithRecommendations(trackURI, nil, fallbackURIs) onDeviceID:remote completion:completion];
}

- (void)pause {
    NSString *remote = self.remoteID;
    if (remote) [_connect pauseOnDeviceID:remote completion:nil];
    else [_engine pause];
}

- (void)resume {
    NSString *remote = self.remoteID;
    if (remote) [_connect resumeOnDeviceID:remote completion:nil];
    else [_engine resume];
}

- (void)togglePlayPause {
    if (!self.remoteID) return [_engine togglePlayPause];
    if (_store.playbackState.isPlaying) [self pause];
    else [self resume];
}

- (void)skipNext {
    NSString *remote = self.remoteID;
    if (remote) [_connect skipNextOnDeviceID:remote completion:nil];
    else [_engine skipNext];
}

- (void)skipPrevious {
    NSString *remote = self.remoteID;
    if (remote) [_connect skipPrevOnDeviceID:remote completion:nil];
    else [_engine skipPrevious];
}

- (void)seekToMs:(int64_t)positionMs {
    NSString *remote = self.remoteID;
    if (remote) [_connect seekToMs:positionMs onDeviceID:remote completion:nil];
    else [_engine seekToMs:positionMs];
}

- (void)setVolumePercent:(NSInteger)percent {
    NSString *remote = self.remoteID;
    if (remote) [_connect setVolumePercent:percent onDeviceID:remote completion:nil];
    else [_engine setVolumePercent:percent];
}

- (void)setShuffle:(BOOL)enabled {
    NSString *remote = self.remoteID;
    if (remote) [_connect setShuffle:enabled onDeviceID:remote completion:nil];
    else [_engine setShuffle:enabled];
}

- (void)setRepeatMode:(SPRepeatMode)mode {
    NSString *remote = self.remoteID;
    if (remote) [_connect setRepeatMode:mode onDeviceID:remote completion:nil];
    else [_engine setRepeatMode:mode];
}

- (void)enqueueTrackURI:(NSString *)trackURI {
    NSString *remote = self.remoteID;
    if (remote) [_connect addToQueueTrackURI:trackURI onDeviceID:remote completion:nil];
    else [_engine enqueueTrackURI:trackURI];
}

- (void)skipToQueueIndex:(NSInteger)queueIndex {
    NSString *remote = self.remoteID;
    if (!remote) return [_engine skipToQueueIndex:queueIndex];
    NSArray<SPQueueTrack *> *next = _store.playbackState.nextTracks;
    if (queueIndex < 0 || queueIndex >= (NSInteger)next.count) return;
    SPQueueTrack *track = next[(NSUInteger)queueIndex];
    [_connect skipNextToTrackURI:track.uri uid:track.uid onDeviceID:remote completion:nil];
}

- (void)takeOverLocalPlaybackFromState:(SPPlaybackState *)state {
    if (![_engine isKindOfClass:SPFairPlayEngine.class]) return;
    SPFairPlayEngine *fp = (SPFairPlayEngine *)_engine;
    SPPlaybackState *src = state ?: _store.playbackState;
    SPTransferState *ts = src ? [SPTransferState transferStateFromPlaybackState:src] : nil;
    if (!ts) {
        [fp resume];
        return;
    }
    int64_t nowMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
    int64_t posMs = [ts effectivePositionMsAt:nowMs extrapolate:YES];
    SPTransferState *adjusted = [[SPTransferState alloc] initWithTrackURI:ts.trackURI
                                                               contextURI:ts.contextURI
                                                          inlineTrackURIs:ts.inlineTrackURIs
                                                          queuedTrackURIs:ts.queuedTrackURIs
                                                              timestampMs:nowMs
                                                               positionMs:posMs
                                                                 isPaused:ts.isPaused
                                                                shuffling:ts.shuffling
                                                               repeatMode:ts.repeatMode];
    [fp applyTransferState:adjusted paused:ts.isPaused completion:nil];
    if (_connect.isConnected && (ts.isPaused || (!fp.delegate && fp.playbackState.isPlaying))) {
        uint32_t wireVol = (uint32_t)llround(((double)MAX(0, MIN(100, fp.volumePercent)) / 100.0) * 65535.0);
        [_connect claimActivePlaybackWithState:fp.playbackState volume:wireVol completion:nil];
    }
}

@end
