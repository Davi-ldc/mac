// Immutable Spotify playback, queue, and Connect cluster models with protobuf decoders.
#import "model/playback.h"
#import "model/json.h"
#import "model/protobuf.h"

SPRepeatMode SPRepeatModeNext(SPRepeatMode mode) {
    switch (mode) {
        case SPRepeatOff: return SPRepeatContext;
        case SPRepeatContext: return SPRepeatTrack;
        case SPRepeatTrack: return SPRepeatOff;
    }
}

@implementation SPQueueTrack

- (instancetype)initWithURI:(NSString *)uri uid:(NSString *)uid provider:(NSString *)provider isHidden:(BOOL)isHidden {
    if (!(self = [super init])) return nil;
    _uri = [uri copy];
    _trackID = SPURIIDFromURIOfKind(uri, @"track");
    _uid = [uid copy];
    _provider = [provider copy];
    _isHidden = isHidden;
    _isDelimiter = [uri isEqualToString:@"spotify:delimiter"];
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

+ (instancetype)queueTrackFromProtobufData:(NSData *)data {
    NSString *uri = @"";
    NSString *uid = @"";
    NSString *provider = @"";
    BOOL hidden = NO;
    for (SPProtobufField *f in SPProtobufReadFields(data)) {
        switch (f.number) {
            case 1: uri = f.stringValue; break;
            case 2: uid = f.stringValue; break;
            case 3: {
                NSString *k = @"", *v = @"";
                [f readMapEntryKey:&k value:&v];
                if ([k isEqualToString:@"hidden"] && [v isEqualToString:@"true"]) hidden = YES;
                break;
            }
            case 6: provider = f.stringValue; break;
            default: break;
        }
    }
    return [[self alloc] initWithURI:uri uid:uid provider:provider isHidden:hidden];
}

@end

@implementation SPPlaybackState

- (instancetype)initWithActiveDeviceID:(NSString *)activeDeviceID
                            contextURI:(NSString *)contextURI
                           contextName:(NSString *)contextName
                       currentTrackURI:(NSString *)currentTrackURI
                           timestampMs:(int64_t)timestampMs
               positionAsOfTimestampMs:(int64_t)positionAsOfTimestampMs
                            durationMs:(int64_t)durationMs
                             isPlaying:(BOOL)isPlaying
                              isPaused:(BOOL)isPaused
                             shuffling:(BOOL)shuffling
                            repeatMode:(SPRepeatMode)repeatMode
                           canSkipNext:(BOOL)canSkipNext
                            canShuffle:(BOOL)canShuffle
                      canRepeatContext:(BOOL)canRepeatContext
                        canRepeatTrack:(BOOL)canRepeatTrack
                            prevTracks:(NSArray<SPQueueTrack *> *)prevTracks
                            nextTracks:(NSArray<SPQueueTrack *> *)nextTracks {
    if (!(self = [super init])) return nil;
    _activeDeviceID = [activeDeviceID copy];
    _contextURI = [contextURI copy];
    _contextName = [contextName copy];
    _currentTrackURI = [currentTrackURI copy];
    _currentTrackID = SPURIIDFromURIOfKind(currentTrackURI, @"track") ?: SPURIIDFromURI(currentTrackURI);
    _timestampMs = timestampMs;
    _positionAsOfTimestampMs = positionAsOfTimestampMs;
    _durationMs = durationMs;
    _isPlaying = isPlaying;
    _isPaused = isPaused;
    _shuffling = shuffling;
    _repeatMode = repeatMode;
    _canSkipNext = canSkipNext;
    _canShuffle = canShuffle;
    _canRepeatContext = canRepeatContext;
    _canRepeatTrack = canRepeatTrack;
    _prevTracks = [prevTracks copy];
    _nextTracks = [nextTracks copy];
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

- (int64_t)interpolatedPositionMsAt:(int64_t)nowMs {
    int64_t pos = _positionAsOfTimestampMs;
    if (_isPlaying && !_isPaused && _timestampMs > 0 && nowMs > _timestampMs) {
        pos += (nowMs - _timestampMs);
    }
    if (pos < 0) pos = 0;
    if (_durationMs > 0 && pos > _durationMs) pos = _durationMs;
    return pos;
}

+ (instancetype)playbackStateFromProtobufData:(NSData *)data activeDeviceID:(NSString *)activeDeviceID {
    int64_t timestamp = 0;
    NSString *contextURI = nil;
    NSString *contextName = nil;
    NSString *trackURI = nil;
    int64_t pos = 0;
    int64_t duration = 0;
    BOOL isPlaying = NO;
    BOOL isPaused = NO;
    BOOL shuffling = NO;
    BOOL repeatingContext = NO;
    BOOL repeatingTrack = NO;
    BOOL canSkipNext = YES;
    BOOL canShuffle = YES;
    BOOL canRepeatContext = YES;
    BOOL canRepeatTrack = YES;
    NSMutableArray<SPQueueTrack *> *prevTracks = [NSMutableArray new];
    NSMutableArray<SPQueueTrack *> *nextTracks = [NSMutableArray new];

    for (SPProtobufField *f in SPProtobufReadFields(data)) {
        switch (f.number) {
            case 1: timestamp = f.int64Value; break;
            case 2:
                if (f.stringValue.length) contextURI = f.stringValue;
                break;
            case 7: {
                SPQueueTrack *t = [SPQueueTrack queueTrackFromProtobufData:f.bytesValue];
                if (t.uri.length) trackURI = t.uri;
                break;
            }
            case 10: pos = f.int64Value; break;
            case 11: duration = f.int64Value; break;
            case 12: isPlaying = f.boolValue; break;
            case 13: isPaused = f.boolValue; break;
            case 16: {
                for (SPProtobufField *opt in [f nestedFields]) {
                    if (opt.number == 1) shuffling = opt.boolValue;
                    else if (opt.number == 2) repeatingContext = opt.boolValue;
                    else if (opt.number == 3) repeatingTrack = opt.boolValue;
                }
                break;
            }
            case 17: {
                for (SPProtobufField *r in [f nestedFields]) {
                    if (r.number == 7 && r.stringValue.length) canSkipNext = NO;
                    else if (r.number == 8 && r.stringValue.length) canRepeatContext = NO;
                    else if (r.number == 9 && r.stringValue.length) canRepeatTrack = NO;
                    else if (r.number == 10 && r.stringValue.length) canShuffle = NO;
                }
                break;
            }
            case 19: [prevTracks addObject:[SPQueueTrack queueTrackFromProtobufData:f.bytesValue]]; break;
            case 20: [nextTracks addObject:[SPQueueTrack queueTrackFromProtobufData:f.bytesValue]]; break;
            case 21: {
                NSString *k = @"", *v = @"";
                [f readMapEntryKey:&k value:&v];
                if ([k isEqualToString:@"context_description"] && v.length) contextName = v;
                break;
            }
            default: break;
        }
    }

    SPRepeatMode repeatMode = repeatingTrack ? SPRepeatTrack : (repeatingContext ? SPRepeatContext : SPRepeatOff);
    return [[self alloc] initWithActiveDeviceID:activeDeviceID
                                     contextURI:contextURI
                                    contextName:contextName
                                currentTrackURI:trackURI
                                    timestampMs:timestamp
                        positionAsOfTimestampMs:pos
                                     durationMs:duration
                                      isPlaying:isPlaying && !isPaused
                                       isPaused:isPaused
                                      shuffling:shuffling
                                     repeatMode:repeatMode
                                    canSkipNext:canSkipNext
                                     canShuffle:canShuffle
                               canRepeatContext:canRepeatContext
                                 canRepeatTrack:canRepeatTrack
                                     prevTracks:prevTracks
                                     nextTracks:nextTracks];
}

@end

NSString *SPTrackURIFromGIDData(NSData *gid) {
    if (gid.length != 16) return nil;
    static const char kBase62[] = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
    uint8_t bytes[16];
    memcpy(bytes, gid.bytes, 16);
    char out[23];
    out[22] = '\0';
    for (int pos = 21; pos >= 0; pos--) {
        uint32_t rem = 0;
        for (int i = 0; i < 16; i++) {
            uint32_t cur = (rem << 8) | bytes[i];
            bytes[i] = (uint8_t)(cur / 62u);
            rem = cur % 62u;
        }
        out[pos] = kBase62[rem];
    }
    return [NSString stringWithFormat:@"spotify:track:%s", out];
}

static NSString *SPExtractContextTrackURI(NSData *trackProto) {
    if (!trackProto.length) return nil;
    NSString *uri = nil;
    NSData *gid = nil;
    for (SPProtobufField *f in SPProtobufReadFields(trackProto)) {
        if (f.number == 1 && f.wireType == 2 && f.stringValue.length) uri = f.stringValue;
        else if (f.number == 3 && f.wireType == 2 && f.bytesValue.length) gid = f.bytesValue;
    }
    if (uri.length) return uri;
    return gid.length == 16 ? SPTrackURIFromGIDData(gid) : nil;
}

static NSData *SPEncodeContextTrackProto(NSString *uri, NSString *uid) {
    return [SPProtobufWriter messageWithBlock:^(SPProtobufWriter *w) {
        [w writeNonEmptyString:uri field:1];
        [w writeNonEmptyString:uid field:2];
    }];
}

@implementation SPTransferState

- (instancetype)initWithTrackURI:(NSString *)trackURI
                      contextURI:(NSString *)contextURI
                 inlineTrackURIs:(NSArray<NSString *> *)inlineTrackURIs
                 queuedTrackURIs:(NSArray<NSString *> *)queuedTrackURIs
                     timestampMs:(int64_t)timestampMs
                      positionMs:(int64_t)positionMs
                        isPaused:(BOOL)isPaused
                       shuffling:(BOOL)shuffling
                      repeatMode:(SPRepeatMode)repeatMode {
    if (!(self = [super init])) return nil;
    _trackURI = trackURI.length ? [trackURI copy] : nil;
    _contextURI = contextURI.length ? [contextURI copy] : nil;
    _inlineTrackURIs = [inlineTrackURIs copy] ?: @[];
    _queuedTrackURIs = [queuedTrackURIs copy] ?: @[];
    _timestampMs = timestampMs;
    _positionMs = MAX(0, positionMs);
    _isPaused = isPaused;
    _shuffling = shuffling;
    _repeatMode = repeatMode;
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

- (int64_t)effectivePositionMsAt:(int64_t)nowMs extrapolate:(BOOL)extrapolate {
    int64_t pos = MAX(0, _positionMs);
    if (extrapolate && !_isPaused && _timestampMs > 0 && nowMs > _timestampMs) {
        int64_t delta = nowMs - _timestampMs;
        if (delta > 0 && delta < 3600000LL) {
            pos += delta;
        }
    }
    return pos;
}

- (NSData *)protobufData {
    return [SPProtobufWriter messageWithBlock:^(SPProtobufWriter *w) {
        // 1: ContextPlayerOptions options
        [w writeMessageField:1 block:^(SPProtobufWriter *opt) {
            [opt writeFlag:self->_shuffling field:1];
            [opt writeFlag:(self->_repeatMode != SPRepeatOff) field:2];
            [opt writeFlag:(self->_repeatMode == SPRepeatTrack) field:3];
        }];
        // 2: Playback playback
        [w writeMessageField:2 block:^(SPProtobufWriter *pb) {
            if (self->_timestampMs > 0) [pb writeVarint:(uint64_t)self->_timestampMs field:1];
            [pb writeVarint:(uint64_t)MAX(0, self->_positionMs) field:2];
            [pb writeDouble:(self->_isPaused ? 0.0 : 1.0) field:3];
            [pb writeBool:self->_isPaused field:4];
            if (self->_trackURI.length) {
                [pb writeBytes:SPEncodeContextTrackProto(self->_trackURI, @"0") field:5];
            }
        }];
        // 3: Session current_session
        NSString *ctxURI = self->_contextURI.length ? self->_contextURI : self->_trackURI;
        if (ctxURI.length || self->_inlineTrackURIs.count > 0) {
            [w writeMessageField:3 block:^(SPProtobufWriter *sess) {
                [sess writeMessageField:2 block:^(SPProtobufWriter *ctx) {
                    if (ctxURI.length) {
                        [ctx writeString:ctxURI field:1];
                        [ctx writeString:[NSString stringWithFormat:@"context://%@", ctxURI] field:2];
                    }
                    if (self->_inlineTrackURIs.count > 0) {
                        [ctx writeMessageField:5 block:^(SPProtobufWriter *pg) {
                            NSUInteger cap = MIN(self->_inlineTrackURIs.count, (NSUInteger)50);
                            for (NSUInteger i = 0; i < cap; i++) {
                                NSString *u = self->_inlineTrackURIs[i];
                                if (u.length) [pg writeBytes:SPEncodeContextTrackProto(u, @"") field:4];
                            }
                        }];
                    }
                }];
                [sess writeString:@"0" field:3];
            }];
        }
        // 4: Queue queue
        if (self->_queuedTrackURIs.count > 0) {
            [w writeMessageField:4 block:^(SPProtobufWriter *q) {
                NSUInteger cap = MIN(self->_queuedTrackURIs.count, (NSUInteger)32);
                for (NSUInteger i = 0; i < cap; i++) {
                    NSString *u = self->_queuedTrackURIs[i];
                    if (u.length) [q writeBytes:SPEncodeContextTrackProto(u, @"") field:1];
                }
            }];
        }
    }];
}

+ (instancetype)transferStateFromProtobufData:(NSData *)data {
    if (!data.length) return nil;
    NSString *trackURI = nil;
    NSString *contextURI = nil;
    NSString *mainContextURI = nil;
    NSMutableArray<NSString *> *inlineURIs = [NSMutableArray new];
    NSMutableArray<NSString *> *queuedURIs = [NSMutableArray new];
    int64_t timestampMs = 0;
    int64_t positionMs = 0;
    BOOL isPaused = NO;
    BOOL shuffling = NO;
    BOOL repeatingContext = NO;
    BOOL repeatingTrack = NO;
    BOOL sawAnyField = NO;

    for (SPProtobufField *f in SPProtobufReadFields(data)) {
        switch (f.number) {
            case 1: { // ContextPlayerOptions options
                sawAnyField = YES;
                for (SPProtobufField *o in [f nestedFields]) {
                    if (o.number == 1) shuffling = o.boolValue;
                    else if (o.number == 2) repeatingContext = o.boolValue;
                    else if (o.number == 3) repeatingTrack = o.boolValue;
                }
                break;
            }
            case 2: { // Playback playback
                sawAnyField = YES;
                for (SPProtobufField *p in [f nestedFields]) {
                    if (p.number == 1) timestampMs = p.int64Value;
                    else if (p.number == 2) positionMs = (int32_t)p.varintValue;
                    else if (p.number == 4) isPaused = p.boolValue;
                    else if (p.number == 5 && p.wireType == 2) {
                        NSString *u = SPExtractContextTrackURI(p.bytesValue);
                        if (u.length) trackURI = u;
                    }
                }
                break;
            }
            case 3: { // Session current_session
                sawAnyField = YES;
                for (SPProtobufField *s in [f nestedFields]) {
                    if (s.number == 2 && s.wireType == 2) { // Context context
                        for (SPProtobufField *c in [s nestedFields]) {
                            if (c.number == 1 && c.stringValue.length) contextURI = c.stringValue;
                            else if (c.number == 5 && c.wireType == 2) { // ContextPage pages
                                for (SPProtobufField *pg in [c nestedFields]) {
                                    if (pg.number == 4 && pg.wireType == 2) { // repeated ContextTrack tracks = 4
                                        NSString *u = SPExtractContextTrackURI(pg.bytesValue);
                                        if (u.length && ![u isEqualToString:@"spotify:delimiter"]) {
                                            [inlineURIs addObject:u];
                                        }
                                    }
                                }
                            }
                        }
                    } else if (s.number == 8 && s.wireType == 2) { // Context main_context
                        NSString *mu = SPProtobufFirstString(s.bytesValue, 1);
                        if (mu.length) mainContextURI = mu;
                    }
                }
                break;
            }
            case 4: { // Queue queue
                sawAnyField = YES;
                for (SPProtobufField *q in [f nestedFields]) {
                    if (q.number == 1 && q.wireType == 2) {
                        NSString *u = SPExtractContextTrackURI(q.bytesValue);
                        if (u.length && ![u isEqualToString:@"spotify:delimiter"]) {
                            [queuedURIs addObject:u];
                        }
                    }
                }
                break;
            }
            default: break;
        }
    }
    if (!sawAnyField) return nil;
    if (!contextURI.length && mainContextURI.length) contextURI = mainContextURI;
    if (!trackURI.length && !contextURI.length && inlineURIs.count == 0) return nil;
    SPRepeatMode repeatMode = repeatingTrack ? SPRepeatTrack : (repeatingContext ? SPRepeatContext : SPRepeatOff);
    return [[self alloc] initWithTrackURI:trackURI
                               contextURI:contextURI
                          inlineTrackURIs:inlineURIs
                          queuedTrackURIs:queuedURIs
                              timestampMs:timestampMs
                               positionMs:positionMs
                                 isPaused:isPaused
                                shuffling:shuffling
                               repeatMode:repeatMode];
}

+ (instancetype)transferStateFromBase64String:(NSString *)base64 {
    if (!base64.length) return nil;
    NSData *raw = [[NSData alloc] initWithBase64EncodedString:base64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!raw.length) return nil;
    return [self transferStateFromProtobufData:raw];
}

+ (instancetype)transferStateFromJSONDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class] || !dict.count) return nil;
    NSDictionary *pb = SPJSONDict(dict[@"playback"]);
    NSDictionary *curTrack = SPJSONDict(pb[@"current_track"]);
    NSString *trackURI = SPJSONString(curTrack[@"uri"]);
    NSDictionary *sess = SPJSONDict(dict[@"current_session"]);
    NSDictionary *ctx = SPJSONDict(sess[@"context"]) ?: SPJSONDict(dict[@"context"]);
    NSString *contextURI = SPJSONString(ctx[@"uri"]);
    NSMutableArray<NSString *> *inlineURIs = [NSMutableArray new];
    for (id rawPage in SPJSONArray(ctx[@"pages"]) ?: @[]) {
        for (id rawTrk in SPJSONArray(SPJSONDict(rawPage)[@"tracks"]) ?: @[]) {
            NSString *u = SPJSONString(SPJSONDict(rawTrk)[@"uri"]);
            if (u.length && ![u isEqualToString:@"spotify:delimiter"]) [inlineURIs addObject:u];
        }
    }
    NSMutableArray<NSString *> *queuedURIs = [NSMutableArray new];
    NSDictionary *q = SPJSONDict(dict[@"queue"]);
    for (id rawTrk in SPJSONArray(q[@"tracks"]) ?: @[]) {
        NSString *u = SPJSONString(SPJSONDict(rawTrk)[@"uri"]);
        if (u.length && ![u isEqualToString:@"spotify:delimiter"]) [queuedURIs addObject:u];
    }
    if (!trackURI.length && !contextURI.length && inlineURIs.count == 0) return nil;
    NSDictionary *opts = SPJSONDict(dict[@"options"]);
    BOOL shuffling = SPJSONBool(opts[@"shuffling_context"], NO);
    BOOL repCtx = SPJSONBool(opts[@"repeating_context"], NO);
    BOOL repTrk = SPJSONBool(opts[@"repeating_track"], NO);
    SPRepeatMode rep = repTrk ? SPRepeatTrack : (repCtx ? SPRepeatContext : SPRepeatOff);
    int64_t tsMs = SPJSONInt64(pb[@"timestamp"], 0);
    int64_t posMs = SPJSONInt64(pb[@"position_as_of_timestamp"], 0);
    BOOL isPaused = SPJSONBool(pb[@"is_paused"], NO);
    return [[self alloc] initWithTrackURI:trackURI
                               contextURI:contextURI
                          inlineTrackURIs:inlineURIs
                          queuedTrackURIs:queuedURIs
                              timestampMs:tsMs
                               positionMs:posMs
                                 isPaused:isPaused
                                shuffling:shuffling
                               repeatMode:rep];
}

+ (instancetype)transferStateFromPlaybackState:(SPPlaybackState *)state {
    if (!state || (!state.currentTrackURI.length && !state.contextURI.length)) return nil;
    NSMutableArray<NSString *> *queued = [NSMutableArray new];
    for (SPQueueTrack *qt in state.nextTracks) {
        if ([qt.provider isEqualToString:@"queue"] && qt.uri.length && !qt.isDelimiter) {
            [queued addObject:qt.uri];
        }
    }
    return [[self alloc] initWithTrackURI:state.currentTrackURI
                               contextURI:state.contextURI
                          inlineTrackURIs:@[]
                          queuedTrackURIs:queued
                              timestampMs:state.timestampMs
                               positionMs:state.positionAsOfTimestampMs
                                 isPaused:(!state.isPlaying || state.isPaused)
                                shuffling:state.shuffling
                               repeatMode:state.repeatMode];
}

@end

@implementation SPClusterState

- (instancetype)initWithActiveDeviceID:(NSString *)activeDeviceID
                            allDevices:(NSArray<SPDevice *> *)allDevices
                         playbackState:(SPPlaybackState *)playbackState {
    return [self initWithActiveDeviceID:activeDeviceID allDevices:allDevices playbackState:playbackState transferData:nil];
}

- (instancetype)initWithActiveDeviceID:(NSString *)activeDeviceID
                            allDevices:(NSArray<SPDevice *> *)allDevices
                         playbackState:(SPPlaybackState *)playbackState
                          transferData:(NSData *)transferData {
    if (!(self = [super init])) return nil;
    _activeDeviceID = activeDeviceID.length ? [activeDeviceID copy] : nil;
    _allDevices = [allDevices copy];
    NSMutableArray<SPDevice *> *visible = [NSMutableArray arrayWithCapacity:allDevices.count];
    for (SPDevice *d in allDevices) {
        if (!d.isHidden) [visible addObject:d];
    }
    _devices = [visible copy];
    _playbackState = playbackState;
    _transferData = transferData.length ? [transferData copy] : nil;
    return self;
}

+ (instancetype)clusterFromProtobufData:(NSData *)data {
    NSString *activeDeviceID = nil;
    NSData *playerStateBytes = nil;
    NSData *transferData = nil;
    NSMutableArray<NSArray *> *rawDevices = [NSMutableArray new];

    for (SPProtobufField *f in SPProtobufReadFields(data)) {
        switch (f.number) {
            case 2:
                if (f.stringValue.length) activeDeviceID = f.stringValue;
                break;
            case 3: playerStateBytes = f.bytesValue; break;
            case 4: {
                NSArray<SPProtobufField *> *entry = [f nestedFields];
                SPProtobufField *k = SPProtobufLastField(entry, 1);
                SPProtobufField *v = SPProtobufLastField(entry, 2);
                [rawDevices addObject:@[ k ? k.stringValue : @"", v ? v.bytesValue : [NSData data] ]];
                break;
            }
            case 5:
                if (f.wireType == 2 && f.bytesValue.length) transferData = f.bytesValue;
                break;
            default: break;
        }
    }

    NSMutableArray<SPDevice *> *devices = [NSMutableArray arrayWithCapacity:rawDevices.count];
    for (NSArray *pair in rawDevices) {
        SPDevice *dev = [SPDevice deviceFromConnectInfoData:pair[1]
                                           fallbackDeviceID:pair[0]
                                             activeDeviceID:activeDeviceID];
        [devices addObject:dev];
    }
    [devices sortUsingComparator:^NSComparisonResult(SPDevice *a, SPDevice *b) {
        return [a.deviceID compare:b.deviceID];
    }];

    SPPlaybackState *ps = playerStateBytes.length
        ? [SPPlaybackState playbackStateFromProtobufData:playerStateBytes activeDeviceID:activeDeviceID]
        : nil;
    return [[self alloc] initWithActiveDeviceID:activeDeviceID allDevices:devices playbackState:ps transferData:transferData];
}

+ (instancetype)clusterUpdateFromProtobufData:(NSData *)data {
    NSData *clusterBytes = SPProtobufFirstBytes(data, 1);
    return [self clusterFromProtobufData:clusterBytes ?: [NSData data]];
}

@end
