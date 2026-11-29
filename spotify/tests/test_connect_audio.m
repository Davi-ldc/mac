// Spotify Connect dealer WS + connect-state REST, FairPlay engine, Soloist engine, and MediaKeys tests.
#import "test.h"
#import "mockserver.h"
#import "app/app.h"
#import "audio/engine.h"
#import "audio/fairplay.h"
#import "audio/mediakeys.h"
#import "audio/router.h"
#import "audio/soloist.h"
#import "audio/soloist_installer.h"
#import "auth/auth.h"
#import "connect/connect.h"
#import "model/protobuf.h"
#import "net/client.h"
#import "store/store.h"

#import <MediaPlayer/MediaPlayer.h>
#import <zlib.h>

static NSData *GzipCompress(NSData *raw) {
    z_stream zs;
    memset(&zs, 0, sizeof(zs));
    if (deflateInit2(&zs, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 16 + MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) return nil;
    zs.next_in = (Bytef *)raw.bytes;
    zs.avail_in = (uInt)raw.length;
    NSMutableData *out = [NSMutableData dataWithCapacity:raw.length + 64];
    uint8_t buf[4096];
    int rc = Z_OK;
    while (rc == Z_OK) {
        zs.next_out = buf;
        zs.avail_out = sizeof(buf);
        rc = deflate(&zs, Z_FINISH);
        size_t produced = sizeof(buf) - zs.avail_out;
        if (produced > 0) [out appendBytes:buf length:produced];
    }
    deflateEnd(&zs);
    return rc == Z_STREAM_END ? out : nil;
}

static NSData *BuildTestClusterUpdate(NSString *activeID, NSString *deviceName, NSString *trackURI, BOOL playing) {
    return [SPProtobufWriter messageWithBlock:^(SPProtobufWriter *upd) {
        [upd writeMessageField:1 block:^(SPProtobufWriter *cl) {
            [cl writeString:activeID field:2];
            [cl writeMessageField:3 block:^(SPProtobufWriter *ps) {
                [ps writeVarint:1700000000000ULL field:1];
                [ps writeMessageField:7 block:^(SPProtobufWriter *tr) {
                    [tr writeString:trackURI field:1];
                    [tr writeString:@"u1" field:2];
                }];
                [ps writeVarint:12000 field:10];
                [ps writeVarint:210000 field:11];
                [ps writeBool:playing field:12];
                [ps writeBool:!playing field:13];
            }];
            [cl writeMessageField:4 block:^(SPProtobufWriter *entry) {
                [entry writeString:activeID field:1];
                [entry writeMessageField:2 block:^(SPProtobufWriter *di) {
                    [di writeBool:YES field:1];
                    [di writeVarint:49151 field:2]; // 75%
                    [di writeString:deviceName field:3];
                    [di writeVarint:SPDeviceTypeComputer field:7];
                    [di writeString:activeID field:10];
                }];
            }];
        }];
    }];
}

@interface SPTestConnectDelegate : NSObject <SPConnectClientDelegate>
@property (nonatomic, strong) NSMutableArray<SPClusterState *> *clusters;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *connEvents;
@end

@implementation SPTestConnectDelegate
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _clusters = [NSMutableArray new];
    _connEvents = [NSMutableArray new];
    return self;
}
- (void)connectClient:(SPConnectClient *)client didUpdateCluster:(SPClusterState *)cluster {
    (void)client;
    [_clusters addObject:cluster];
}
- (void)connectClient:(SPConnectClient *)client didChangeConnected:(BOOL)connected {
    (void)client;
    [_connEvents addObject:@(connected)];
}
@end

SP_TEST(ConnectDealerWebSocketPutStateGzipClusterAndCommands) {
    SPExpect(SPComputerDeviceName().length > 0, @"computer device name non-empty");

    // Gzip round-trip helper check.
    NSData *sample = [@"spotify-connect-gzip-payload-0123456789" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *gz = GzipCompress(sample);
    SPExpect([SPGunzipData(gz) isEqualToData:sample], @"SPGunzipData round-trips gzip");
    SPExpect([SPGunzipData(sample) isEqualToData:sample], @"SPGunzipData passes through uncompressed bytes");

    SPMockWebSocketServer *wsServer = [SPMockWebSocketServer new];
    SPMockHTTPServer *httpServer = [SPMockHTTPServer new];
    SPExpect([wsServer start] && [httpServer start], @"mock dealer WS & connect-state HTTP started");

    __block NSString *receivedConnID = nil;
    __block NSData *receivedPutStatePB = nil;
    __block NSMutableArray<SPMockRequest *> *cmdRequests = [NSMutableArray new];

    NSData *putStateReplyCluster = [SPProtobufWriter messageWithBlock:^(SPProtobufWriter *cl) {
        [cl writeString:@"dev-remote" field:2];
        [cl writeMessageField:4 block:^(SPProtobufWriter *entry) {
            [entry writeString:@"dev-remote" field:1];
            [entry writeMessageField:2 block:^(SPProtobufWriter *di) {
                [di writeBool:YES field:1];
                [di writeVarint:32768 field:2];
                [di writeString:@"Kitchen Speaker" field:3];
                [di writeVarint:SPDeviceTypeSpeaker field:6];
                [di writeString:@"dev-remote" field:10];
            }];
        }];
    }];

    httpServer.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.method isEqualToString:@"PUT"] && [req.path hasPrefix:@"/connect-state/v1/devices/"]) {
            receivedConnID = req.headers[@"x-spotify-connection-id"];
            receivedPutStatePB = req.body;
            return [SPMockResponse responseWithStatus:200 contentType:@"application/x-protobuf" data:putStateReplyCluster];
        }
        if ([req.path hasPrefix:@"/connect-state/v1/connect/"] || [req.path hasPrefix:@"/connect-state/v1/player/"]) {
            @synchronized(cmdRequests) { [cmdRequests addObject:req]; }
            return [SPMockResponse responseWithStatus:200 json:@{@"ack_id" : @"ack-1"}];
        }
        return [SPMockResponse responseWithStatus:404 json:@{}];
    };

    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"ws-bearer-token"
                                                        refreshToken:@"ref"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                            username:@"davi"
                                                            deviceID:@"0123456789abcdef0123456789abcdef01234567"
                                                         clientToken:@"ct-live"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.spclientBaseURL = httpServer.baseURL;
    net.retryDelays = @[];
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];

    SPConnectClient *connect = [[SPConnectClient alloc] initWithAuth:auth netClient:net store:store];
    connect.dealerWebSocketURL = wsServer.wsURL;
    connect.deviceName = @"Davi's MacBook";
    connect.canBePlayer = YES;
    connect.hidden = NO;
    connect.pingInterval = 60.0;
    connect.heartbeatInterval = 60.0;

    SPTestConnectDelegate *del = [SPTestConnectDelegate new];
    connect.delegate = del;
    [connect connect];

    SPExpect(SPWaitUntil(3.0, ^BOOL { return wsServer.hasClient; }), @"dealer WebSocket connected");
    SPExpect([wsServer.lastRequestPath containsString:@"access_token=ws-bearer-token"], @"access_token passed in WS URL");

    // 1. Server sends connection_id -> client automatically PUTs connect-state device registration.
    [wsServer sendTextFrame:@"{\"type\":\"message\",\"uri\":\"hm://pusher/v1/connections/\",\"headers\":{\"Spotify-Connection-Id\":\"conn-xyz-123\"}}"];
    SPExpect(SPWaitUntil(3.0, ^BOOL {
        return receivedPutStatePB.length > 0 && store.devices.count == 1;
    }), @"PutState sent automatically with connection ID and initial cluster adopted");
    SPExpectEqualStr(receivedConnID, @"conn-xyz-123", "X-Spotify-Connection-Id header sent");
    SPExpectEqualStr(store.devices[0].name, @"Kitchen Speaker", "initial PutState cluster updated store");

    // Verify encoded PutState protobuf carries our device name & COMPUTER type.
    NSData *deviceMsg = SPProtobufFirstBytes(receivedPutStatePB, 2);
    NSData *deviceInfoPB = SPProtobufFirstBytes(deviceMsg, 1);
    SPExpectEqualStr(SPProtobufFirstString(deviceInfoPB, 3), @"Davi's MacBook", "PutState carries Mac name");
    uint64_t devType = 0;
    SPExpect(SPProtobufFirstVarint(deviceInfoPB, 7, &devType) && devType == SPDeviceTypeComputer, @"PutState registers as COMPUTER");

    // 2. Server sends JSON ping -> client responds with JSON pong text frame.
    [wsServer sendTextFrame:@"{\"type\":\"ping\"}"];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        for (NSString *f in wsServer.receivedTextFrames) {
            if ([f containsString:@"\"pong\""]) return YES;
        }
        return NO;
    }), @"dealer JSON ping answered with text pong");

    // 3. Server pushes gzipped base64 ClusterUpdate protobuf -> store updates playback & devices.
    NSData *cuPB = BuildTestClusterUpdate(@"dev-mac-2", @"Studio Mac", @"spotify:track:4cOdK2wGLETKBW3PvgPWqT", YES);
    NSString *cuB64 = [GzipCompress(cuPB) base64EncodedStringWithOptions:0];
    NSString *clusterFrame = [NSString stringWithFormat:
        @"{\"type\":\"message\",\"uri\":\"hm://connect-state/v1/cluster\",\"headers\":{\"Transfer-Encoding\":\"gzip\"},\"payloads\":[\"%@\"]}",
        cuB64];
    [wsServer sendTextFrame:clusterFrame];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        return [store.activeDeviceID isEqualToString:@"dev-mac-2"] && store.playbackState.isPlaying;
    }), @"gzipped ClusterUpdate decoded and applied to store");
    SPExpectEqualStr(store.playbackState.currentTrackID, @"4cOdK2wGLETKBW3PvgPWqT", "cluster track updated");

    // 4. Server sends request -> client acknowledges with text reply frame.
    [wsServer sendTextFrame:@"{\"type\":\"request\",\"key\":\"req-key-7\",\"message_ident\":\"hm://connect-state/v1/player/command\",\"payload\":{\"endpoint\":\"pause\"}}"];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        for (NSString *f in wsServer.receivedTextFrames) {
            if ([f containsString:@"\"reply\""] && [f containsString:@"req-key-7"]) return YES;
        }
        return NO;
    }), @"dealer request acknowledged with text reply frame");

    // 5. Connect-state REST commands: transfer, volume (0..65535), pause, seek, playTrackURIs.
    __block int doneCmds = 0;
    [connect transferPlaybackToDeviceID:@"dev-mac-2" completion:^(NSError *e) { if (!e) doneCmds++; }];
    [connect setVolumePercent:50 onDeviceID:@"dev-mac-2" completion:^(NSError *e) { if (!e) doneCmds++; }];
    [connect pauseOnDeviceID:@"dev-mac-2" completion:^(NSError *e) { if (!e) doneCmds++; }];
    [connect seekToMs:42000 onDeviceID:@"dev-mac-2" completion:^(NSError *e) { if (!e) doneCmds++; }];
    [connect playTrackURIs:@[ @"spotify:track:a", @"spotify:track:b" ] onDeviceID:@"dev-mac-2" completion:^(NSError *e) { if (!e) doneCmds++; }];
    SPExpect(SPWaitUntil(3.0, ^BOOL { return doneCmds == 5; }), @"all 5 connect-state REST commands succeeded");

    BOOL sawTransfer = NO, sawVolume = NO, sawPauseEnvelope = NO, sawSeek = NO, sawPlayList = NO;
    @synchronized(cmdRequests) {
        for (SPMockRequest *r in cmdRequests) {
            if ([r.path containsString:@"/connect/transfer/"] && [r.method isEqualToString:@"POST"]) sawTransfer = YES;
            if ([r.path containsString:@"/connect/volume/"] && [r.method isEqualToString:@"PUT"]) {
                NSInteger vol = [r.jsonBody[@"volume"] integerValue];
                if (vol == 32768) sawVolume = YES;
            }
            NSDictionary *cmd = r.jsonBody[@"command"];
            NSDictionary *ctx = cmd[@"context"];
            if ([cmd[@"endpoint"] isEqualToString:@"pause"]) sawPauseEnvelope = YES;
            if ([cmd[@"endpoint"] isEqualToString:@"seek_to"] && [cmd[@"value"] longLongValue] == 42000) sawSeek = YES;
            if ([cmd[@"endpoint"] isEqualToString:@"play"] && ctx[@"pages"]) sawPlayList = YES;
        }
    }
    SPExpect(sawTransfer && sawVolume && sawPauseEnvelope && sawSeek && sawPlayList,
             @"connect-state REST transfer/volume/command envelopes verified (t=%d v=%d p=%d s=%d pl=%d)",
             sawTransfer, sawVolume, sawPauseEnvelope, sawSeek, sawPlayList);

    [connect disconnect];
    [wsServer stop];
    [httpServer stop];
}

SP_TEST(FairPlaySelectCBCSManifestAndOfflineSPC) {
    // 1. CBCS format preference: MP4_256_CBCS (15) beats MP4_128_CBCS (14).
    NSDictionary *meta = @{
        @"file" : @[
            @{@"file_id" : @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", @"format" : @"OGG_VORBIS_320"},
            @{@"file_id" : @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", @"format" : @"MP4_128_CBCS"},
            @{@"file_id" : @"cccccccccccccccccccccccccccccccccccccccc", @"format" : @"MP4_256_CBCS"},
        ],
    };
    NSString *fid = nil;
    NSInteger fmt = 0;
    SPExpect(SPFairPlaySelectCBCSFile(meta, &fid, &fmt), @"CBCS file selected");
    SPExpectEqualStr(fid, @"cccccccccccccccccccccccccccccccccccccccc", "MP4_256_CBCS chosen over MP4_128_CBCS");
    SPExpectEqualInt(fmt, 15, "format code 15 for MP4_256_CBCS");

    // 2. HLS v6 VOD manifest builder handles both dict and array segment shapes.
    NSDictionary *stDict = @{
        @"offset" : @1024,
        @"timescale" : @44100,
        @"segments" : @[ @{@"size" : @16000, @"duration" : @220500}, @{@"size" : @18000, @"duration" : @220500} ],
    };
    NSError *err = nil;
    NSString *m1 = SPFairPlayBuildHLSManifest(fid, @"https://audio.example/file.mp4", stDict, &err);
    SPExpect(m1 != nil && err == nil, @"HLS manifest built from dict segments");
    SPExpect([m1 containsString:@"#EXT-X-VERSION:6"], @"HLS version 6");
    SPExpect([m1 containsString:@"METHOD=SAMPLE-AES"], @"CBCS SAMPLE-AES key");
    SPExpect([m1 containsString:@"skd://cccccccccccccccccccccccccccccccccccccccc"], @"skd URI matches fileID");
    SPExpect([m1 containsString:@"BYTERANGE=\"1024@0\""], @"init map byte range");
    SPExpect([m1 containsString:@"#EXT-X-BYTERANGE:16000@1024"], @"segment 0 byte range");
    SPExpect([m1 containsString:@"#EXT-X-BYTERANGE:18000@17024"], @"segment 1 byte range");

    NSDictionary *stArr = @{@"offset" : @512, @"timescale" : @48000, @"segments" : @[ @[ @8000, @96000 ] ]};
    NSString *m2 = SPFairPlayBuildHLSManifest(fid, @"https://audio.example/file.mp4", stArr, &err);
    SPExpect(m2 != nil && [m2 containsString:@"#EXT-X-BYTERANGE:8000@512"], @"HLS manifest built from array segments");

    // 3. Offline FairPlay SPC generation via macOS AVContentKeySession for both UTF-8 and UTF-16LE.
    NSString *certPath = [SPTestRepoRoot() stringByAppendingPathComponent:@"tests/fixtures/fairplay-cert.der"];
    NSData *certDER = [NSData dataWithContentsOfFile:certPath];
    SPExpect(certDER.length > 500, @"offline FairPlay cert fixture loaded");
    NSData *spc8 = SPFairPlayGenerateOfflineSPC(certDER, fid, NO, &err);
    SPExpect(spc8.length > 100 && err == nil, @"offline UTF-8 SPC generated (%lu bytes)", (unsigned long)spc8.length);
    NSData *spc16 = SPFairPlayGenerateOfflineSPC(certDER, fid, YES, &err);
    SPExpect(spc16.length > 100 && err == nil, @"offline UTF-16LE SPC generated (%lu bytes)", (unsigned long)spc16.length);

    // 4. Harmony track-playback/v1/media CBCS manifest format (string "15"/"14" format IDs) + UTF-8 default.
    NSDictionary *tpEntry = @{
        @"item" : @{
            @"manifest" : @{
                @"file_ids_mp4_cbcs" : @[
                    @{@"file_id" : @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", @"format" : @"14", @"bitrate" : @128000},
                    @{@"file_id" : @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", @"format" : @"15", @"bitrate" : @256000},
                ],
            },
        },
    };
    NSString *tpFID = nil;
    NSInteger tpFmt = 0;
    SPExpect(SPFairPlaySelectCBCSFile(tpEntry, &tpFID, &tpFmt), @"selects CBCS file from track-playback/v1/media manifest");
    SPExpectEqualStr(tpFID, @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "prefers 256kbps (format \"15\") over 128kbps");
    SPExpectEqualInt(tpFmt, 15, "parsed string format \"15\" to integer 15");
    SPAuth *tmpAuth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new]];
    SPNetClient *tmpNet = [[SPNetClient alloc] initWithAuth:tmpAuth];
    SPStore *tmpStore = [[SPStore alloc] initWithDatabase:nil];
    SPFairPlayEngine *defaultEng = [[SPFairPlayEngine alloc] initWithNetClient:tmpNet store:tmpStore];
    SPExpect(!defaultEng.useUTF16LEAssetID, @"FairPlay engine defaults to UTF-8 contentIdentifier (verified live 200 OK)");
}

SP_TEST(PlaybackRouterCommandsTheDevicePlayingElsewhere) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock connect-state server started");
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        @synchronized(paths) { [paths addObject:req.path]; }
        return [SPMockResponse responseWithStatus:200 json:@{}];
    };
    NSUInteger (^requests)(void) = ^NSUInteger {
        @synchronized(paths) { return paths.count; }
    };
    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"t" refreshToken:@"r"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                            username:@"davi" deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.spclientBaseURL = server.baseURL;
    net.retryDelays = @[];
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];
    SPConnectClient *connect = [[SPConnectClient alloc] initWithAuth:auth netClient:net store:store];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    [engine setVolumePercent:72];
    SPPlaybackRouter *router = [[SPPlaybackRouter alloc] initWithConnectClient:connect store:store];
    router.engine = engine;

    SPDevice * (^device)(NSString *, SPDeviceType, uint32_t) = ^SPDevice *(NSString *deviceID, SPDeviceType type, uint32_t volume) {
        return [[SPDevice alloc] initWithDeviceID:deviceID name:deviceID deviceType:type isActive:YES isHidden:NO canPlay:YES
                                    disableVolume:NO volume:volume];
    };
    SPDevice *mac = device(connect.deviceID, SPDeviceTypeComputer, 65535u), *phone = device(@"phone-1", SPDeviceTypeSmartphone, 19661u);

    [store applyClusterState:[[SPClusterState alloc] initWithActiveDeviceID:connect.deviceID allDevices:@[ mac, phone ] playbackState:nil]];
    SPExpect(router.remoteDevice == nil, @"this Mac active: nothing is remote");
    SPExpectEqualInt(router.volumePercent, 72, "the volume is this Mac's engine's");
    [router setVolumePercent:60];
    SPExpectEqualInt(engine.volumePercent, 60, "and a new one goes to the engine");

    [store applyClusterState:[[SPClusterState alloc] initWithActiveDeviceID:@"phone-1" allDevices:@[ mac, phone ] playbackState:nil]];
    SPExpectEqualStr(router.remoteDevice.deviceID, @"phone-1", "the phone active: it is the remote device");
    SPExpectEqualInt(router.volumePercent, 30, "the volume is the phone's");
    [router pause];
    [router skipNext];
    [router seekToMs:42000];
    [router setVolumePercent:10];
    [router playTrackURIs:@[ @"spotify:track:a" ] completion:nil];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return requests() == 5; }), @"every command became a Connect request (%lu)", (unsigned long)requests());
    @synchronized(paths) {
        for (NSString *path in paths) SPExpect([path hasSuffix:@"/to/phone-1"], @"addressed to the phone (%@)", path);
    }
    SPExpectEqualInt(engine.volumePercent, 60, "this Mac's volume is left alone");
    SPExpect(engine.status != SPAudioEngineStatusPlaying && engine.queueURIs.count == 0, @"and nothing starts playing here");

    [store applyClusterState:[[SPClusterState alloc] initWithActiveDeviceID:nil allDevices:@[ mac, phone ] playbackState:nil]];
    [router setVolumePercent:55];
    SPExpect(router.remoteDevice == nil && engine.volumePercent == 55, @"nothing active: commands are this Mac's again");
    SPExpectEqualInt(requests(), 5, "without a request");
    [server stop];
}

SP_TEST(FairPlayEngineDryRunAndSongRadioContinuation) {
    // Pure radio continuation helper: clicked track first, deduplicated radio after, fallback when empty.
    NSArray<NSString *> *withRadio = SPTrackWithRecommendations(@"spotify:track:seed",
                                                                @[ @"spotify:track:seed", @"spotify:track:r1", @"spotify:track:r2", @"spotify:track:r1" ],
                                                                @[ @"spotify:track:fb1" ]);
    SPExpectEqualInt(withRadio.count, 3, "clicked + 2 unique radio tracks");
    SPExpectEqualStr(withRadio[0], @"spotify:track:seed", "clicked track plays first");
    SPExpectEqualStr(withRadio[1], @"spotify:track:r1", "radio track 1 follows");

    NSArray<NSString *> *withFallback = SPTrackWithRecommendations(@"spotify:track:seed", @[], @[ @"spotify:track:seed", @"spotify:track:fb1" ]);
    SPExpectEqualInt(withFallback.count, 2, "fallback used when radio empty");
    SPExpectEqualStr(withFallback[1], @"spotify:track:fb1", "fallback track follows clicked track");

    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock radio server started");
    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.path hasPrefix:@"/context-resolve/v1/spotify%3Astation%3Atrack%3A"]) {
            return [SPMockResponse responseWithStatus:200 json:@{
                @"pages" : @[ @{@"tracks" : @[ @{@"uri" : @"spotify:track:radioA"}, @{@"uri" : @"spotify:track:radioB"} ]} ],
            }];
        }
        return [SPMockResponse responseWithStatus:404 json:@{}];
    };

    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"t" refreshToken:@"r"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                            username:@"davi" deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.spclientBaseURL = server.baseURL;
    net.retryDelays = @[];
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];

    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    SPExpectEqualInt(engine.kind, SPAudioEngineKindFairPlay, "FairPlay engine kind");

    __block BOOL started = NO;
    [engine startWithCompletion:^(NSError *e) { if (!e) started = YES; }];
    SPExpect(started && engine.status == SPAudioEngineStatusReady, @"FairPlay engine started in dry-run");

    __block BOOL played = NO;
    [engine playTrackURIWithRadio:@"spotify:track:4cOdK2wGLETKBW3PvgPWqT"
                     fallbackURIs:@[ @"spotify:track:fb" ]
                       completion:^(NSError *e) { if (!e) played = YES; }];
    SPExpect(played && engine.status == SPAudioEngineStatusPlaying, @"playTrackURIWithRadio started playing immediately without blocking on radio");
    SPExpect(SPWaitUntil(2.0, ^BOOL { return engine.queueURIs.count == 3; }), @"async Song Radio appended 2 tracks to queue");
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPlaying, "engine playing");
    SPExpectEqualInt(engine.queueURIs.count, 3, "clicked search track + 2 Song Radio tracks queued");
    SPExpectEqualStr(engine.queueURIs[0], @"spotify:track:4cOdK2wGLETKBW3PvgPWqT", "clicked track is index 0");
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:4cOdK2wGLETKBW3PvgPWqT", "store playback state updated");

    [engine enqueueTrackURI:@"spotify:track:upnext"];
    [engine skipNext];
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:upnext", "user-queued track plays next");
    [engine pause];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPaused, "engine paused");
    [engine resume];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPlaying, "engine resumed");
    [engine setVolumePercent:72];
    SPExpectEqualInt(engine.volumePercent, 72, "volume updated");

    [engine stop];

    // Resuming with an empty local queue hydrates from Connect playbackState in store and starts playback.
    SPPlaybackState *remotePaused = [[SPPlaybackState alloc] initWithActiveDeviceID:@"other-dev"
                                                                         contextURI:@"spotify:playlist:p1"
                                                                        contextName:@"Mix"
                                                                    currentTrackURI:@"spotify:track:remote1"
                                                                        timestampMs:1000
                                                            positionAsOfTimestampMs:45000
                                                                         durationMs:180000
                                                                          isPlaying:NO
                                                                           isPaused:YES
                                                                          shuffling:NO
                                                                         repeatMode:SPRepeatOff
                                                                        canSkipNext:YES
                                                                         canShuffle:YES
                                                                   canRepeatContext:YES
                                                                     canRepeatTrack:YES
                                                                         prevTracks:@[]
                                                                         nextTracks:@[ [[SPQueueTrack alloc] initWithURI:@"spotify:track:remote2" uid:@"u2" provider:@"context" isHidden:NO] ]];
    [store setPlaybackState:remotePaused];
    SPFairPlayEngine *coldEngine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    coldEngine.dryRunMode = YES;
    [coldEngine resume];
    SPExpectEqualInt(coldEngine.status, SPAudioEngineStatusPlaying, "resume hydrates from Connect playback state");
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:remote1", "hydrated current track plays");
    SPExpectEqualInt(coldEngine.queueURIs.count, 2, "hydrated current + next track");
    SPExpectEqualInt(store.playbackState.positionAsOfTimestampMs, 45000, "preserves cluster resume offset");
    [coldEngine stop];

    [server stop];
}

SP_TEST(SoloistEngineProtocolVolumePersistenceNetworkRestartAndRadio) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock soloist connect-state server started");
    __block NSArray<NSString *> *playedURIs = nil;
    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.path hasPrefix:@"/context-resolve/v1/spotify%3Astation%3Atrack%3A"]) {
            return [SPMockResponse responseWithStatus:200 json:@{
                @"pages" : @[ @{@"tracks" : @[ @{@"uri" : @"spotify:track:solRad1"} ]} ],
            }];
        }
        if ([req.path hasPrefix:@"/connect-state/v1/player/command/"]) {
            NSDictionary *cmd = req.jsonBody[@"command"];
            NSDictionary *ctx = cmd[@"context"];
            NSArray *pages = ctx[@"pages"];
            NSArray *tracks = [pages.firstObject objectForKey:@"tracks"];
            NSMutableArray *uris = [NSMutableArray new];
            for (NSDictionary *t in tracks) [uris addObject:t[@"uri"]];
            playedURIs = uris;
            return [SPMockResponse responseWithStatus:200 json:@{@"ack_id" : @"ok"}];
        }
        return [SPMockResponse responseWithStatus:200 json:@{}];
    };

    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"t" refreshToken:@"r"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                            username:@"davi" deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.spclientBaseURL = server.baseURL;
    net.retryDelays = @[];
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];
    SPConnectClient *connect = [[SPConnectClient alloc] initWithAuth:auth netClient:net store:store];

    // Isolated NSUserDefaults suite so tests never touch standard defaults.
    NSString *suite = [NSString stringWithFormat:@"local.spotify-native.test.%@", NSUUID.UUID.UUIDString];
    NSUserDefaults *defs = [[NSUserDefaults alloc] initWithSuiteName:suite];

    SPSoloistEngine *solo1 = [[SPSoloistEngine alloc] initWithConnectClient:connect netClient:net store:store];
    solo1.defaults = defs;
    id<SPAudioEngine> asProtocol = solo1;
    SPExpectEqualInt(asProtocol.kind, SPAudioEngineKindSoloist, "Soloist implements SPAudioEngine");
    SPExpectEqualStr(solo1.deviceName, SPComputerDeviceName(), "Soloist device named after this Mac");

    // Persist volume across simulated launches.
    [solo1 setVolumePercent:63];
    SPSoloistEngine *solo2 = [[SPSoloistEngine alloc] initWithConnectClient:connect netClient:net store:store];
    solo2.defaults = defs;
    SPExpectEqualInt(solo2.volumePercent, 63, "Soloist volume persisted across launches");

    // Socket events: logged_in false -> WaitingForPairing, then true -> Ready + device_id + volume sync.
    [solo2 applySocketEventData:[@"{\"logged_in\":false}" dataUsingEncoding:NSUTF8StringEncoding]];
    SPExpectEqualInt(solo2.status, SPAudioEngineStatusWaitingForPairing, "logged_in:false sets WaitingForPairing");

    // Network return restart policy.
    SPExpect([SPSoloistEngine shouldRestartForStatus:SPAudioEngineStatusWaitingForPairing isRunning:YES networkReturned:YES],
             @"restarts when waitingForPairing, running, and network returned");
    SPExpect(![SPSoloistEngine shouldRestartForStatus:SPAudioEngineStatusReady isRunning:YES networkReturned:YES],
             @"does not restart when already ready");

    [solo2 applySocketEventData:[@"{\"logged_in\":true,\"device_id\":\"soloist-mac-id\"}" dataUsingEncoding:NSUTF8StringEncoding]];
    SPExpectEqualInt(solo2.status, SPAudioEngineStatusReady, "logged_in:true transitions to Ready");
    SPExpectEqualStr(solo2.soloistDeviceID, @"soloist-mac-id", "Soloist device ID captured");

    // Clicked search track + Song Radio continuation routes over Connect to Soloist device.
    __block BOOL done = NO;
    [solo2 playTrackURIWithRadio:@"spotify:track:4cOdK2wGLETKBW3PvgPWqT"
                    fallbackURIs:nil
                      completion:^(NSError *e) { if (!e) done = YES; }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return done; }), @"Soloist radio playback dispatched");
    SPExpectEqualInt(playedURIs.count, 2, "clicked track + radio track sent to Soloist");
    SPExpectEqualStr(playedURIs[0], @"spotify:track:4cOdK2wGLETKBW3PvgPWqT", "clicked track first");
    SPExpectEqualStr(playedURIs[1], @"spotify:track:solRad1", "radio track second");

    [defs removePersistentDomainForName:suite];
    [server stop];
}

SP_TEST(MediaKeysNowPlayingInfoBuilder) {
    SPTrack *track = [[SPTrack alloc] initWithTrackID:@"4cOdK2wGLETKBW3PvgPWqT"
                                                  uri:@"spotify:track:4cOdK2wGLETKBW3PvgPWqT"
                                                 name:@"Never Gonna Give You Up"
                                              albumID:@"alb1"
                                            albumName:@"Whenever You Need Somebody"
                                             artistID:@"art1"
                                           artistName:@"Rick Astley"
                                          artistNames:@[ @"Rick Astley" ]
                                           durationMs:213573
                                          trackNumber:1
                                           discNumber:1
                                           artworkURL:nil
                                      artworkSmallURL:nil
                                             playable:YES
                                     unplayableReason:nil];
    SPPlaybackState *playing = [[SPPlaybackState alloc] initWithActiveDeviceID:@"dev1"
                                                                    contextURI:@"spotify:album:alb1"
                                                                   contextName:nil
                                                               currentTrackURI:track.uri
                                                                   timestampMs:1000000
                                                       positionAsOfTimestampMs:10000
                                                                    durationMs:213573
                                                                     isPlaying:YES
                                                                      isPaused:NO
                                                                     shuffling:NO
                                                                    repeatMode:SPRepeatOff
                                                                   canSkipNext:YES
                                                                    canShuffle:YES
                                                              canRepeatContext:YES
                                                                canRepeatTrack:YES
                                                                    prevTracks:@[]
                                                                    nextTracks:@[]];
    NSDictionary *info = [SPMediaKeysBridge nowPlayingInfoForState:playing track:track nowMs:1005000];
    SPExpectEqualStr(info[MPMediaItemPropertyTitle], @"Never Gonna Give You Up", "Now Playing title");
    SPExpectEqualStr(info[MPMediaItemPropertyArtist], @"Rick Astley", "Now Playing artist");
    SPExpectEqualStr(info[MPMediaItemPropertyAlbumTitle], @"Whenever You Need Somebody", "Now Playing album");
    SPExpect([info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue] == 1.0, @"playing rate is 1.0");
    SPExpect([info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue] == 15.0, @"elapsed time interpolated to 15.0s");

    // Verify SPMediaKeysBridge dispatches remote commands onto the main thread (BP-H5).
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new]];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    SPMediaKeysBridge *bridge = [[SPMediaKeysBridge alloc] initWithEngine:engine];

    __block BOOL ranOnMain = NO;
    __block BOOL done = NO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [bridge dispatchRemoteCommand:^(id<SPAudioEngine> eng) {
            (void)eng;
            ranOnMain = NSThread.isMainThread;
            done = YES;
        }];
    });
    SPExpect(SPWaitUntil(2.0, ^BOOL { return done; }), @"media keys remote command executed");
    SPExpect(ranOnMain, @"media keys remote command marshalled onto main thread");
}

@interface SPTestAudioDelegate : NSObject <SPAudioEngineDelegate>
@property (nonatomic) SPAudioEngineStatus lastStatus;
@property (nonatomic, strong, nullable) NSError *lastError;
@end

@implementation SPTestAudioDelegate
- (void)audioEngine:(id<SPAudioEngine>)engine didChangeStatus:(SPAudioEngineStatus)status error:(NSError *)error {
    (void)engine;
    _lastStatus = status;
    _lastError = error;
}
@end

SP_TEST(FairPlayContextPlayShuffleAdvancementFailureAndConnectBidirectional) {
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];
    NSMutableArray<SPTrack *> *tracks = [NSMutableArray new];
    NSMutableArray<NSString *> *tids = [NSMutableArray new];
    for (int i = 0; i < 4; i++) {
        NSString *tid = [NSString stringWithFormat:@"fpTrk%d", i];
        [tids addObject:tid];
        [tracks addObject:[[SPTrack alloc] initWithTrackID:tid
                                                       uri:[NSString stringWithFormat:@"spotify:track:%@", tid]
                                                      name:[NSString stringWithFormat:@"Song %d", i]
                                                   albumID:@"albFP1"
                                                 albumName:@"FP Album"
                                                  artistID:@"artFP1"
                                                artistName:@"FP Artist"
                                               artistNames:@[ @"FP Artist" ]
                                                durationMs:200000
                                               trackNumber:i + 1
                                                discNumber:1
                                                artworkURL:nil
                                           artworkSmallURL:nil
                                                  playable:YES
                                          unplayableReason:nil]];
    }
    SPAlbum *album = [[SPAlbum alloc] initWithAlbumID:@"albFP1"
                                                  uri:@"spotify:album:albFP1"
                                                 name:@"FP Album"
                                            albumType:@"album"
                                             artistID:@"artFP1"
                                           artistName:@"FP Artist"
                                          artistNames:@[ @"FP Artist" ]
                                          releaseDate:@"2026"
                                           artworkURL:nil
                                      artworkSmallURL:nil
                                             trackIDs:tids
                                      totalTrackCount:4
                                      totalDurationMs:800000
                                        detailsLoaded:YES];
    [store upsertTracks:tracks];
    [store upsertAlbums:@[ album ]];

    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"tok" refreshToken:@"ref"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                            username:@"davi" deviceID:@"dev-fp-1"
                                                         clientToken:@"ct" clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    SPTestAudioDelegate *audioDel = [SPTestAudioDelegate new];
    engine.delegate = audioDel;

    // 1. Context playback with empty trackURI (Album Play button path — BP-C2).
    __block NSError *ctxErr = nil;
    __block BOOL ctxDone = NO;
    [engine playTrackURI:@"" inContextURI:album.uri trackIndex:0 completion:^(NSError *err) {
        ctxErr = err;
        ctxDone = YES;
    }];
    SPExpect(ctxDone && ctxErr == nil, @"FairPlay context play resolved album tracks cleanly");
    SPExpectEqualInt(engine.queueURIs.count, 4, "all 4 album tracks queued");
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:fpTrk0", "started at album track 0");

    // 2. End-of-track automatic advancement (BP-C3).
    [engine simulateCurrentItemDidEnd];
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:fpTrk1", "end-of-track advanced to fpTrk1");

    // Non-destructive skipToQueueIndex (UX-M3): jump over fpTrk2 to fpTrk3 without wiping context.
    [engine skipToQueueIndex:1];
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:fpTrk3", "skipToQueueIndex jumped to fpTrk3");

    // RepeatTrack stays on fpTrk3 on end-of-track.
    [engine setRepeatMode:SPRepeatTrack];
    [engine simulateCurrentItemDidEnd];
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:fpTrk3", "RepeatTrack restarted fpTrk3");

    // RepeatContext wraps back to fpTrk0.
    [engine setRepeatMode:SPRepeatContext];
    [engine simulateCurrentItemDidEnd];
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:fpTrk0", "RepeatContext wrapped to fpTrk0");

    // 3. Shuffle pins current track at index 0 and restores original order on unshuffle (BP-C2).
    [engine setShuffle:YES];
    SPExpectEqualInt(engine.currentQueueIndex, 0, "shuffle pins current track at index 0");
    SPExpectEqualStr(engine.queueURIs[0], @"spotify:track:fpTrk0", "current track preserved at index 0 when shuffled");
    SPExpectEqualInt(engine.queueURIs.count, 4, "all 4 tracks kept when shuffled");
    [engine setShuffle:NO];
    SPExpectEqualStr(engine.queueURIs[0], @"spotify:track:fpTrk0", "original order restored on unshuffle");
    SPExpectEqualStr(engine.queueURIs[3], @"spotify:track:fpTrk3", "original last track restored on unshuffle");

    // 4. PutState encodes Device.player_state protobuf (BP-C5).
    NSData *putPB = SPConnectBuildPutStateProtobufWithPlayerState(@"dev-fp-1", @"Mac", YES, NO, YES, 32768, 1234567, store.playbackState);
    NSData *deviceWrap = SPProtobufFirstBytes(putPB, 2);
    NSData *psBytes = SPProtobufFirstBytes(deviceWrap, 2);
    SPExpect(psBytes.length > 0, @"PutState encoded Device.player_state field 2");
    SPPlaybackState *decodedPS = [SPPlaybackState playbackStateFromProtobufData:psBytes activeDeviceID:@"dev-fp-1"];
    SPExpectEqualStr(decodedPS.currentTrackURI, @"spotify:track:fpTrk0", "PutState player_state round-tripped current track");
    SPExpectEqualStr(decodedPS.contextURI, album.uri, "PutState player_state round-tripped context URI");

    // 5. SPAppController SPConnectClientDelegate command dispatch (BP-C5).
    SPAppController *app = [SPAppController new];
    SPConnectClient *connect = [[SPConnectClient alloc] initWithAuth:auth netClient:net store:store];
    SPMediaKeysBridge *mk = [[SPMediaKeysBridge alloc] initWithEngine:engine];
    [app attachAudioEngine:engine store:store netClient:net connectClient:connect mediaKeys:mk];

    SPExpect([app connectClient:connect didReceiveCommandPayload:@{@"command" : @{@"endpoint" : @"pause"}}], @"pause command handled");
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPaused, "remote Connect pause paused FairPlay");
    SPExpect([app connectClient:connect didReceiveCommandPayload:@{@"command" : @{@"endpoint" : @"resume"}}], @"resume command handled");
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPlaying, "remote Connect resume resumed FairPlay");
    NSDictionary *seekCmd = @{@"command" : @{@"endpoint" : @"seek_to", @"value" : @45000}};
    SPExpect([app connectClient:connect didReceiveCommandPayload:seekCmd], @"seek command handled");
    SPExpectEqualInt(store.playbackState.positionAsOfTimestampMs, 45000, "remote Connect seek updated position");
    NSDictionary *volCmd = @{@"command" : @{@"endpoint" : @"set_volume", @"volume" : @32768}};
    SPExpect([app connectClient:connect didReceiveCommandPayload:volCmd], @"volume command handled");
    SPExpectEqualInt(engine.volumePercent, 50, "remote Connect set_volume updated engine volume");
    NSDictionary *unkCmd = @{@"command" : @{@"endpoint" : @"unknown_op"}};
    SPExpect(![app connectClient:connect didReceiveCommandPayload:unkCmd], @"unknown Connect endpoint returns NO");

    // 6. AVPlayerItem failure notification triggers SPAudioEngineStatusFailed (BP-C3).
    NSError *simErr = [NSError errorWithDomain:@"test" code:403 userInfo:nil];
    [engine simulateCurrentItemDidFailWithError:simErr];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusFailed, "item failure transitions FairPlay to Failed");
    SPExpectEqualInt(audioDel.lastStatus, SPAudioEngineStatusFailed, "delegate notified of item failure");

    // 7. Connect backoff increments across failed attempts without prematurely resetting (BP-H1).
    SPConnectClient *backoffClient = [[SPConnectClient alloc] initWithAuth:auth netClient:net store:store];
    backoffClient.dealerWebSocketURL = [NSURL URLWithString:@"ws://127.0.0.1:1"]; // immediate connection refused
    backoffClient.baseReconnectDelay = 0.02;
    [backoffClient connect];
    SPExpect(SPWaitUntil(1.5, ^BOOL { return backoffClient.reconnectAttempts >= 2; }),
             @"Connect reconnectAttempts incremented across consecutive failures (%lu)",
             (unsigned long)backoffClient.reconnectAttempts);
    [backoffClient disconnect];

    // 8. SPSoloistEngine routes commands to active remote speaker rather than hijacking to local Soloist (BP-H3).
    SPMockHTTPServer *remoteSrv = [SPMockHTTPServer new];
    SPExpect([remoteSrv start], @"mock remote speaker server started");
    NSObject *pathLock = [NSObject new];
    __block NSString *commandedPath = nil;
    remoteSrv.handler = ^SPMockResponse *(SPMockRequest *req) {
        @synchronized(pathLock) { commandedPath = req.path; }
        return [SPMockResponse responseWithStatus:200 json:@{}];
    };
    SPNetClient *remoteNet = [[SPNetClient alloc] initWithAuth:auth];
    remoteNet.spclientBaseURL = [remoteSrv urlForPath:@"/"];
    SPConnectClient *remoteConnect = [[SPConnectClient alloc] initWithAuth:auth netClient:remoteNet store:store];
    SPSoloistEngine *solo = [[SPSoloistEngine alloc] initWithConnectClient:remoteConnect netClient:remoteNet store:store];
    [solo applySocketEventData:[@"{\"event\":\"auth_state\",\"logged_in\":true,\"device_id\":\"solo-local\"}" dataUsingEncoding:NSUTF8StringEncoding]];
    SPDevice *remoteDev = [[SPDevice alloc] initWithDeviceID:@"sonos-living-room"
                                                        name:@"Living Room"
                                                  deviceType:SPDeviceTypeSpeaker
                                                    isActive:YES
                                                    isHidden:NO
                                                     canPlay:YES
                                               disableVolume:NO
                                                      volume:39321u];
    [store applyClusterState:[[SPClusterState alloc] initWithActiveDeviceID:@"sonos-living-room" allDevices:@[ remoteDev ] playbackState:nil]];
    [solo skipNext];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        @synchronized(pathLock) { return commandedPath != nil; }
    }), @"Soloist routed command to active remote speaker");
    SPExpect([commandedPath containsString:@"/to/sonos-living-room"], @"command targeted sonos-living-room, not solo-local (got %@)", commandedPath);
    [remoteSrv stop];
}

SP_TEST(FairPlayLazyInitNextTrackPrefetchCacheAndStopCancellation) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock FairPlay prefetch server started");

    NSString *certPath = [SPTestRepoRoot() stringByAppendingPathComponent:@"tests/fixtures/fairplay-cert.der"];
    NSData *certDER = [NSData dataWithContentsOfFile:certPath];
    SPExpect(certDER.length > 500, @"FairPlay cert fixture loaded");

    NSDictionary<NSString *, NSString *> *trackToFile = @{
        @"spotify:track:pf1" : @"1111111111111111111111111111111111111111",
        @"spotify:track:pf2" : @"2222222222222222222222222222222222222222",
        @"spotify:track:pf3" : @"3333333333333333333333333333333333333333",
        @"spotify:track:pf4" : @"4444444444444444444444444444444444444444",
        @"spotify:track:pfFast" : @"5555555555555555555555555555555555555555",
        @"spotify:track:pfSlow" : @"6666666666666666666666666666666666666666",
    };

    NSObject *lock = [NSObject new];
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary new];
    __block BOOL slowManifestRequested = NO;

    NSInteger (^countFor)(NSString *) = ^NSInteger(NSString *key) {
        @synchronized(lock) { return [counts[key] integerValue]; }
    };
    void (^bumpCount)(NSString *) = ^(NSString *key) {
        @synchronized(lock) { counts[key] = @([counts[key] integerValue] + 1); }
    };

    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.path isEqualToString:@"/fairplay-license/v1/application-certificate"]) {
            return [SPMockResponse responseWithStatus:200 contentType:@"application/octet-stream" data:certDER];
        }
        if ([req.path hasPrefix:@"/melody/v1/license_url"]) {
            return [SPMockResponse responseWithStatus:200 json:@{@"uri" : @"fairplay-license/v1/audio/license"}];
        }
        if ([req.path hasPrefix:@"/track-playback/v1/media/"]) {
            NSString *rest = [req.path substringFromIndex:@"/track-playback/v1/media/".length];
            NSRange q = [rest rangeOfString:@"?"];
            NSString *uri = (q.location != NSNotFound) ? [rest substringToIndex:q.location] : rest;
            uri = [uri stringByRemovingPercentEncoding] ?: uri;
            NSString *fid = trackToFile[uri];
            if (!fid.length) return [SPMockResponse responseWithStatus:404 json:@{}];
            bumpCount([@"manifest:" stringByAppendingString:uri]);
            SPMockResponse *resp = [SPMockResponse responseWithStatus:200 json:@{
                @"media" : @{
                    uri : @{
                        @"item" : @{
                            @"metadata" : @{@"duration" : @180000},
                            @"manifest" : @{
                                @"file_ids_mp4_cbcs" : @[ @{@"file_id" : fid, @"format" : @"15", @"bitrate" : @256000} ],
                            },
                        },
                    },
                },
            }];
            if ([uri isEqualToString:@"spotify:track:pfSlow"]) {
                @synchronized(lock) { slowManifestRequested = YES; }
                resp.delaySeconds = 0.45;
            }
            return resp;
        }
        if ([req.path hasPrefix:@"/v1/seektable/"]) {
            NSString *fid = [req.path substringFromIndex:@"/v1/seektable/".length];
            bumpCount([@"seektable:" stringByAppendingString:fid]);
            return [SPMockResponse responseWithStatus:200 json:@{
                @"offset" : @1024,
                @"timescale" : @44100,
                @"segments" : @[ @[ @16000, @220500 ], @[ @18000, @220500 ] ],
            }];
        }
        if ([req.path hasPrefix:@"/storage-resolve/v2/files/audio/interactive/"]) {
            NSString *rest = [req.path substringFromIndex:@"/storage-resolve/v2/files/audio/interactive/".length];
            NSRange q = [rest rangeOfString:@"?"];
            NSString *clean = (q.location != NSNotFound) ? [rest substringToIndex:q.location] : rest;
            NSString *fid = clean.lastPathComponent;
            bumpCount([@"storage:" stringByAppendingString:fid]);
            return [SPMockResponse responseWithStatus:200 json:@{
                @"cdnurl" : @[ [NSString stringWithFormat:@"https://cdn.example/%@.mp4", fid] ],
            }];
        }
        return [SPMockResponse responseWithStatus:404 json:@{}];
    };

    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"t" refreshToken:@"r"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                            username:@"davi" deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.spclientBaseURL = server.baseURL;
    net.seektableBaseURL = server.baseURL;
    net.retryDelays = @[];
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];

    // 1. Strict lazy AVFoundation init: init & startWithCompletion: never allocate AVQueuePlayer or AVContentKeySession.
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    SPExpect(!engine.hasActivePlayer, @"initWithNetClient:store: does not allocate AVQueuePlayer/AVContentKeySession");

    __block BOOL started = NO;
    [engine startWithCompletion:^(NSError *err) { if (!err) started = YES; }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return started; }), @"startWithCompletion: fetched certificate and became Ready");
    SPExpectEqualInt(engine.status, SPAudioEngineStatusReady, "engine status Ready after cert warm");
    SPExpect(!engine.hasActivePlayer, @"startWithCompletion: never instantiates AVQueuePlayer/AVContentKeySession");

    // 2. Enable dryRunResolveNetwork to exercise full manifest + seektable + storage-resolve + prefetch pipeline headlessly.
    engine.dryRunMode = YES;
    engine.dryRunResolveNetwork = YES;

    __block BOOL playedFirst = NO;
    [engine playTrackURIs:@[ @"spotify:track:pf1", @"spotify:track:pf2", @"spotify:track:pf3", @"spotify:track:pf4" ]
               completion:^(NSError *err) { if (!err) playedFirst = YES; }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return playedFirst; }), @"pf1 resolved and started playing");
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:pf1", "pf1 is current track");
    SPExpectEqualInt(engine.cachedHLSPlaylistCount, 1, "exactly 1 active virtual HLS playlist retained");

    // Background prefetch should populate pf2 automatically.
    SPExpect(SPWaitUntil(2.0, ^BOOL { return engine.prefetchedMetaCount == 1; }), @"next track pf2 prefetched into cache");
    SPExpectEqualInt(countFor(@"manifest:spotify:track:pf2"), 1, "pf2 manifest prefetched once");
    SPExpectEqualInt(countFor(@"seektable:2222222222222222222222222222222222222222"), 1, "pf2 seektable prefetched once");
    SPExpectEqualInt(countFor(@"storage:2222222222222222222222222222222222222222"), 1, "pf2 CDN URL prefetched once");

    // 3. Skipping to pf2 hits prefetch cache synchronously with ZERO additional network calls, then prefetches pf3.
    [engine skipNext];
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:pf2", "skipNext switched immediately to pf2 via cache hit");
    SPExpectEqualInt(engine.cachedHLSPlaylistCount, 1, "old pf1 HLS playlist evicted on skip");
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        return engine.prefetchedMetaCount == 2 && countFor(@"storage:3333333333333333333333333333333333333333") == 1;
    }), @"pf3 prefetched after switching to pf2");
    SPExpectEqualInt(countFor(@"manifest:spotify:track:pf2"), 1, "pf2 cache hit skipped manifest request");
    SPExpectEqualInt(countFor(@"seektable:2222222222222222222222222222222222222222"), 1, "pf2 cache hit skipped seektable request");
    SPExpectEqualInt(countFor(@"storage:2222222222222222222222222222222222222222"), 1, "pf2 cache hit skipped storage-resolve request");

    // 4. Auto-advance (simulateCurrentItemDidEnd) hits prefetch cache for pf3 with ZERO extra network calls, and bounds cache at 2.
    [engine simulateCurrentItemDidEnd];
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:pf3", "auto-advance switched immediately to pf3 via cache hit");
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        return countFor(@"storage:4444444444444444444444444444444444444444") == 1;
    }), @"pf4 prefetched after auto-advancing to pf3");
    SPExpectEqualInt(countFor(@"manifest:spotify:track:pf3"), 1, "pf3 auto-advance hit skipped manifest request");
    SPExpectEqualInt(countFor(@"seektable:3333333333333333333333333333333333333333"), 1, "pf3 auto-advance hit skipped seektable request");
    SPExpectEqualInt(countFor(@"storage:3333333333333333333333333333333333333333"), 1, "pf3 auto-advance hit skipped storage-resolve request");
    SPExpect(engine.prefetchedMetaCount <= 2, @"prefetch cache stays bounded to 2 entries (got %lu)", (unsigned long)engine.prefetchedMetaCount);

    // 5. RepeatContext wraps prefetch from last track pf4 back to pf1; RepeatTrack skips prefetch.
    [engine skipNext];
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:pf4", "switched to last track pf4 via cache hit");
    NSInteger pf1ManifestBeforeWrap = countFor(@"manifest:spotify:track:pf1");
    [engine setRepeatMode:SPRepeatTrack];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    SPExpectEqualInt(countFor(@"manifest:spotify:track:pf1"), pf1ManifestBeforeWrap, "RepeatTrack does not prefetch next track");
    [engine setRepeatMode:SPRepeatContext];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        return countFor(@"manifest:spotify:track:pf1") == pf1ManifestBeforeWrap + 1;
    }), @"RepeatContext on last track wrapped prefetch to pf1");

    // 6. Clean cancellation on stop: cancel in-flight slow prefetch and clear cache + HLS playlists.
    [engine setRepeatMode:SPRepeatOff];
    __block BOOL playedFast = NO;
    [engine playTrackURIs:@[ @"spotify:track:pfFast", @"spotify:track:pfSlow" ]
               completion:^(NSError *err) { if (!err) playedFast = YES; }];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        @synchronized(lock) { return playedFast && slowManifestRequested; }
    }), @"pfFast started and slow prefetch for pfSlow entered flight");

    [engine stop];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusIdle, "engine idle after stop");
    SPExpectEqualInt(engine.prefetchedMetaCount, 0, "stop cleared prefetch cache");
    SPExpectEqualInt(engine.cachedHLSPlaylistCount, 0, "stop cleared virtual HLS playlists");
    SPExpect(!engine.hasActivePlayer, @"stop released player and key session");

    // Wait past the delayed server response to ensure cancelled prefetch never repopulates cache.
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.55]];
    SPExpectEqualInt(engine.prefetchedMetaCount, 0, "cancelled prefetch did not repopulate cache after stop");

    [server stop];
}

SP_TEST(SoloistInstallerVersionExpiryAndSignatureVerification) {
    // 1. Constants and default Application Support paths.
    SPExpectEqualStr(SPSoloistDownloadURLString, @"https://soloist-builds.spotifycdn.com/soloist_release_osx_arm64.tar.gz", "official Soloist URL");
    SPExpectEqualStr(SPSoloistExpectedTeamID, @"2FNC3A47ZF", "Spotify Apple Developer Team ID");
    SPExpectEqualStr(SPSoloistExpectedIdentifier, @"com.spotify.soloist", "Soloist signing identifier");
    SPExpect([SPSoloistInstaller.defaultInstallDirectory.path hasSuffix:@"/Library/Application Support/Spotify Native/soloist"],
             @"default install directory path (%@)", SPSoloistInstaller.defaultInstallDirectory.path);
    SPExpect([SPSoloistInstaller.defaultBinaryURL.path hasSuffix:@"/Library/Application Support/Spotify Native/soloist/soloist"],
             @"default binary URL path (%@)", SPSoloistInstaller.defaultBinaryURL.path);

    // 2. Build date parsing from `--version` output.
    NSCalendar *utc = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    utc.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];

    NSDate *d1 = [SPSoloistInstaller parseBuildDateFromVersionOutput:@"soloist 1.4.2 (2026-09-15)"];
    SPExpect(d1 != nil, @"parsed parenthesized build date");
    NSDateComponents *c1 = [utc components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:d1];
    SPExpect(c1.year == 2026 && c1.month == 9 && c1.day == 15, @"parsed 2026-09-15 accurately");

    NSDate *d2 = [SPSoloistInstaller parseBuildDateFromVersionOutput:@"soloist 0.9.0-abc123 built 2026-10-01T14:22:10Z\n"];
    SPExpect(d2 != nil, @"parsed ISO timestamp build date");
    NSDateComponents *c2 = [utc components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:d2];
    SPExpect(c2.year == 2026 && c2.month == 10 && c2.day == 1, @"parsed 2026-10-01 from ISO string");

    SPExpect([SPSoloistInstaller parseBuildDateFromVersionOutput:@""] == nil, @"empty output returns nil");
    SPExpect([SPSoloistInstaller parseBuildDateFromVersionOutput:@"soloist 1.0.0"] == nil, @"output without date returns nil");
    SPExpect([SPSoloistInstaller parseBuildDateFromVersionOutput:@"soloist 2026-02-30"] == nil, @"invalid calendar date returns nil");
    SPExpect([SPSoloistInstaller parseBuildDateFromVersionOutput:@"soloist 2026-13-01"] == nil, @"invalid month returns nil");

    // 3. 90-day build expiry & days-remaining calculation.
    NSDate *expiry = [SPSoloistInstaller expiryDateForBuildDate:d1];
    SPExpectEqualInt((NSInteger)llround([expiry timeIntervalSinceDate:d1]), 90 * 86400, "expiry is exactly buildDate + 90 days");
    SPExpectEqualInt([SPSoloistInstaller daysRemainingForBuildDate:d1 now:d1], 90, "90 days remaining on build day");
    SPExpectEqualInt([SPSoloistInstaller daysRemainingForBuildDate:d1 now:[d1 dateByAddingTimeInterval:10.0 * 86400.0]], 80, "80 days remaining after 10 days");
    SPExpectEqualInt([SPSoloistInstaller daysRemainingForBuildDate:d1 now:[d1 dateByAddingTimeInterval:90.0 * 86400.0]], 0, "0 days remaining on expiry day");
    SPExpectEqualInt([SPSoloistInstaller daysRemainingForBuildDate:d1 now:[d1 dateByAddingTimeInterval:95.0 * 86400.0]], -5, "-5 days remaining 5 days past expiry");

    // 4. Security.framework signature verification rejects an unsigned temp binary without spawning codesign.
    NSURL *tmpDir = SPTestTempDirectory(@"soloist-installer");
    NSURL *unsignedBin = [tmpDir URLByAppendingPathComponent:@"soloist"];
    NSData *dummyBytes = [@"#!/bin/sh\necho unsigned\n" dataUsingEncoding:NSUTF8StringEncoding];
    SPExpect([dummyBytes writeToURL:unsignedBin atomically:YES], @"wrote unsigned temp binary");
    [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions : @0755} ofItemAtPath:unsignedBin.path error:nil];

    NSError *sigErr = nil;
    BOOL valid = [SPSoloistInstaller verifyCodeSignatureAtPath:unsignedBin.path
                                                expectedTeamID:SPSoloistExpectedTeamID
                                            expectedIdentifier:SPSoloistExpectedIdentifier
                                                         error:&sigErr];
    SPExpect(!valid && sigErr != nil, @"Security.framework rejected unsigned binary");
    SPExpectEqualStr(sigErr.domain, SPSoloistInstallerErrorDomain, "error uses installer domain");
    SPExpectEqualInt(sigErr.code, SPSoloistInstallerErrorSignatureInvalid, "error code is SignatureInvalid");

    NSError *missingErr = nil;
    SPExpect(![SPSoloistInstaller verifyCodeSignatureAtPath:[tmpDir URLByAppendingPathComponent:@"missing"].path
                                             expectedTeamID:SPSoloistExpectedTeamID
                                         expectedIdentifier:SPSoloistExpectedIdentifier
                                                      error:&missingErr] && missingErr != nil,
             @"missing file rejected with error");

    NSError *badReqErr = nil;
    SPExpect(![SPSoloistInstaller verifyCodeSignatureAtPath:unsignedBin.path
                                             expectedTeamID:@"BAD\"TEAM"
                                         expectedIdentifier:SPSoloistExpectedIdentifier
                                                      error:&badReqErr] && badReqErr != nil,
             @"malformed team ID rejected before building SecRequirement");

    // 5. End-to-end installer rejects unsigned archive BEFORE installing and removes staging directory.
    NSURL *tarURL = [tmpDir URLByAppendingPathComponent:@"soloist_release_osx_arm64.tar.gz"];
    NSTask *pack = [NSTask new];
    pack.executableURL = [NSURL fileURLWithPath:@"/usr/bin/tar"];
    pack.arguments = @[ @"-czf", tarURL.path, @"-C", tmpDir.path, @"soloist" ];
    SPExpect([pack launchAndReturnError:nil], @"packed test tar.gz");
    [pack waitUntilExit];
    SPExpectEqualInt(pack.terminationStatus, 0, "tar archive creation succeeded");
    NSData *tarData = [NSData dataWithContentsOfURL:tarURL];
    SPExpect(tarData.length > 20, @"test tar.gz non-empty");

    SPMockHTTPServer *dlServer = [SPMockHTTPServer new];
    SPExpect([dlServer start], @"mock soloist download server started");
    dlServer.handler = ^SPMockResponse *(SPMockRequest *req) {
        (void)req;
        return [SPMockResponse responseWithStatus:200 contentType:@"application/gzip" data:tarData];
    };

    NSURL *installDir = [tmpDir URLByAppendingPathComponent:@"install-target" isDirectory:YES];
    SPSoloistInstaller *installer = [SPSoloistInstaller new];
    installer.downloadURL = [dlServer urlForPath:@"/soloist_release_osx_arm64.tar.gz"];

    __block BOOL done = NO;
    __block NSString *installedPath = nil;
    __block NSError *installErr = nil;
    SPCancelToken *tok = [installer downloadAndInstallToDirectory:installDir urlSession:nil completion:^(NSString *path, NSError *err) {
        installedPath = path;
        installErr = err;
        done = YES;
    }];
    SPExpect(tok != nil, @"installer returned cancel token");
    SPExpect(SPWaitUntil(5.0, ^BOOL { return done; }), @"installer download + extract + verify completed");
    SPExpect(installedPath == nil && installErr != nil, @"unsigned archive rejected before installation");
    SPExpectEqualInt(installErr.code, SPSoloistInstallerErrorSignatureInvalid, "installer returned SignatureInvalid");
    SPExpect(![NSFileManager.defaultManager fileExistsAtPath:[installDir URLByAppendingPathComponent:@"soloist"].path],
             @"unverified binary never moved into install directory");
    NSArray<NSString *> *leftover = [NSFileManager.defaultManager contentsOfDirectoryAtPath:installDir.path error:nil];
    SPExpectEqualInt(leftover.count, 0, "staging directory cleaned up completely on verification error");

    [dlServer stop];
    [NSFileManager.defaultManager removeItemAtURL:tmpDir error:nil];
}

@interface SPFairPlayEngine (SPReviewTestAccess)
- (void)ensurePlayerAndKeySession;
@end

SP_TEST(FairPlayReviewFixesActionAtItemEndSupersededCompletionPrefetchEvictAndStop) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock FairPlay review-fix server started");

    NSObject *lock = [NSObject new];
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary new];
    void (^bump)(NSString *) = ^(NSString *k) {
        @synchronized(lock) { counts[k] = @([counts[k] integerValue] + 1); }
    };
    NSInteger (^countFor)(NSString *) = ^NSInteger(NSString *k) {
        @synchronized(lock) { return [counts[k] integerValue]; }
    };

    NSDictionary<NSString *, NSString *> *fileIDs = @{
        @"spotify:track:slowA"  : @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        @"spotify:track:fastB"  : @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        @"spotify:track:evict1" : @"cccccccccccccccccccccccccccccccccccccccc",
        @"spotify:track:evict2" : @"dddddddddddddddddddddddddddddddddddddddd",
    };

    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.path hasPrefix:@"/fairplay-license/v1/audio/license"]) {
            return [SPMockResponse responseWithStatus:200 json:@{@"uri" : @"https://lic.example/fp"}];
        }
        if ([req.path hasPrefix:@"/track-playback/v1/media/"]) {
            NSString *rest = [req.path substringFromIndex:@"/track-playback/v1/media/".length];
            NSRange q = [rest rangeOfString:@"?"];
            NSString *uri = (q.location != NSNotFound) ? [rest substringToIndex:q.location] : rest;
            uri = [uri stringByRemovingPercentEncoding] ?: uri;
            NSString *fid = fileIDs[uri];
            if (!fid) return [SPMockResponse responseWithStatus:404 json:@{}];
            bump([@"manifest:" stringByAppendingString:uri]);
            SPMockResponse *resp = [SPMockResponse responseWithStatus:200 json:@{
                @"media" : @{
                    uri : @{
                        @"item" : @{
                            @"metadata" : @{@"duration" : @180000},
                            @"manifest" : @{@"file_ids_mp4_cbcs" : @[ @{@"file_id" : fid, @"format" : @"15", @"bitrate" : @256000} ]},
                        },
                    },
                },
            }];
            if ([uri isEqualToString:@"spotify:track:slowA"]) resp.delaySeconds = 0.20;
            return resp;
        }
        if ([req.path hasPrefix:@"/v1/seektable/"]) {
            return [SPMockResponse responseWithStatus:200 json:@{
                @"offset" : @1024,
                @"timescale" : @44100,
                @"segments" : @[ @[ @16000, @220500 ] ],
            }];
        }
        if ([req.path hasPrefix:@"/storage-resolve/v2/files/audio/interactive/"]) {
            return [SPMockResponse responseWithStatus:200 json:@{@"cdnurl" : @[ @"https://cdn.example/file.mp4" ]}];
        }
        return [SPMockResponse responseWithStatus:404 json:@{}];
    };

    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"t" refreshToken:@"r"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                            username:@"davi" deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.spclientBaseURL = server.baseURL;
    net.seektableBaseURL = server.baseURL;
    net.retryDelays = @[];
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];

    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];

    // 1. AVQueuePlayer.actionAtItemEnd must be Pause so Repeat Track does not pop the item at EOF.
    [engine ensurePlayerAndKeySession];
    AVQueuePlayer *player = [engine valueForKey:@"_player"];
    SPExpect(player != nil, @"ensurePlayerAndKeySession created AVQueuePlayer");
    SPExpectEqualInt(player.actionAtItemEnd, AVPlayerActionAtItemEndPause, "AVQueuePlayer actionAtItemEnd is Pause");
    [engine stop];
    SPExpect(!engine.hasActivePlayer, @"stop released player after actionAtItemEnd check");

    // 2. Superseded loadAndPlayCurrentForGeneration: invokes completion(nil) rather than hanging.
    engine.dryRunMode = YES;
    engine.dryRunResolveNetwork = YES;
    __block BOOL slowDone = NO;
    __block NSError *slowErr = nil;
    __block BOOL fastDone = NO;
    __block NSError *fastErr = nil;
    [engine playTrackURIs:@[ @"spotify:track:slowA" ] completion:^(NSError *err) {
        slowErr = err;
        slowDone = YES;
    }];
    [engine playTrackURIs:@[ @"spotify:track:fastB" ] completion:^(NSError *err) {
        fastErr = err;
        fastDone = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return fastDone && slowDone; }), @"both fast and superseded play completions invoked");
    SPExpect(fastErr == nil && slowErr == nil, @"superseded play completed cleanly with nil error");
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:fastB", "fastB won playback");

    // 3. Failure evicts poisoned prefetch cache entry for the failed track so subsequent reload refetches.
    __block BOOL evict1Ready = NO;
    [engine playTrackURIs:@[ @"spotify:track:evict1", @"spotify:track:evict2" ] completion:^(NSError *err) {
        if (!err) evict1Ready = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return evict1Ready && engine.prefetchedMetaCount == 1; }), @"evict2 prefetched");
    SPExpectEqualInt(countFor(@"manifest:spotify:track:evict2"), 1, "evict2 prefetched once");

    [engine skipNext];
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:evict2", "switched to evict2 from prefetch cache");
    SPExpectEqualInt(countFor(@"manifest:spotify:track:evict2"), 1, "evict2 reused prefetch cache without refetch");

    [engine simulateCurrentItemDidFailWithError:[NSError errorWithDomain:@"test" code:500 userInfo:nil]];
    SPExpectEqualInt(engine.prefetchedMetaCount, 0, "playback failure evicted evict2 from prefetch cache");

    __block BOOL reloadDone = NO;
    [engine playTrackURIs:@[ @"spotify:track:evict2" ] completion:^(NSError *err) {
        if (!err) reloadDone = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return reloadDone; }), @"evict2 reloaded after failure");
    SPExpect(countFor(@"manifest:spotify:track:evict2") >= 2,
             @"evict2 refetched fresh metadata instead of reusing evicted cache (count=%ld)",
             (long)countFor(@"manifest:spotify:track:evict2"));

    // 4. stop clears currentTrackURI in emitted playback state.
    [engine stop];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusIdle, "engine idle after stop");
    SPExpect(engine.playbackState.currentTrackURI == nil, @"stop cleared currentTrackURI on playbackState");
    SPExpect(store.playbackState.currentTrackURI == nil, @"stop cleared currentTrackURI in store");

    // 5. SPAppController ignores stale Connect client delegate calls.
    SPAppController *app = [SPAppController new];
    SPConnectClient *activeConnect = [[SPConnectClient alloc] initWithAuth:auth netClient:net store:store];
    SPConnectClient *staleConnect = [[SPConnectClient alloc] initWithAuth:auth netClient:net store:store];
    SPMediaKeysBridge *mk = [[SPMediaKeysBridge alloc] initWithEngine:engine];
    [app attachAudioEngine:engine store:store netClient:net connectClient:activeConnect mediaKeys:mk];
    SPExpect(![app connectClient:staleConnect didReceiveCommandPayload:@{@"command" : @{@"endpoint" : @"pause"}}],
             @"stale Connect client command ignored");

    // 6. SPSoloistInstaller rejects non-HTTPS remote URLs while allowing loopback in tests.
    SPSoloistInstaller *installer = [SPSoloistInstaller new];
    installer.downloadURL = [NSURL URLWithString:@"http://example.com/soloist_release_osx_arm64.tar.gz"];
    __block BOOL rejectedNonHTTPS = NO;
    __block NSError *schemeErr = nil;
    [installer downloadAndInstallToDirectory:[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] urlSession:nil completion:^(NSString *path, NSError *err) {
        rejectedNonHTTPS = (path == nil && err != nil);
        schemeErr = err;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return rejectedNonHTTPS; }), @"non-HTTPS remote download URL rejected");
    SPExpectEqualInt(schemeErr.code, SPSoloistInstallerErrorDownloadFailed, "non-HTTPS URL returns DownloadFailed");

    [server stop];
}

SP_TEST(FairPlayIdlePauseTeardownAndResumeRestore) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock FairPlay idle-pause server started");

    NSObject *lock = [NSObject new];
    __block int manifestCalls = 0;
    NSString *const fileID = @"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee";

    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.path hasPrefix:@"/fairplay-license/v1/audio/license"]) {
            return [SPMockResponse responseWithStatus:200 json:@{
                @"uri" : @"https://spclient.wg.spotify.com/fairplay-license/v1/audio/license",
            }];
        }
        if ([req.path hasPrefix:@"/track-playback/v1/media/"]) {
            @synchronized(lock) { manifestCalls++; }
            return [SPMockResponse responseWithStatus:200 json:@{
                @"media" : @{
                    @"spotify:track:idle1" : @{
                        @"item" : @{
                            @"metadata" : @{@"duration" : @210000},
                            @"manifest" : @{
                                @"file_ids_mp4_cbcs" : @[
                                    @{@"file_id" : fileID, @"bitrate" : @256000, @"format" : @"15"},
                                ],
                            },
                        },
                    },
                },
            }];
        }
        if ([req.path hasPrefix:@"/v1/seektable/"]) {
            return [SPMockResponse responseWithStatus:200 json:@{
                @"timescale" : @44100,
                @"offset" : @1024,
                @"segments" : @[ @[ @4096, @441000 ], @[ @4096, @441000 ] ],
            }];
        }
        if ([req.path hasPrefix:@"/storage-resolve/v2/files/audio/interactive/"]) {
            return [SPMockResponse responseWithStatus:200 json:@{
                @"result" : @"CDN",
                @"cdnurl" : @[ @"https://cdn.example.invalid/idle1.mp4" ],
            }];
        }
        return [SPMockResponse responseWithStatus:404 json:@{}];
    };

    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"tok"
                                                        refreshToken:@"ref"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                            username:@"davi"
                                                            deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.spclientBaseURL = server.baseURL;
    net.seektableBaseURL = server.baseURL;
    net.retryDelays = @[];
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];

    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    engine.dryRunResolveNetwork = YES;
    engine.idlePauseTeardownDelay = 0.08;

    __block BOOL started = NO;
    [engine playTrackURIs:@[ @"spotify:track:idle1", @"spotify:track:idle2" ] completion:^(NSError *err) {
        if (!err) started = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return started; }), @"idle1 loaded and started playing");
    SPExpectEqualInt(engine.cachedHLSPlaylistCount, 1, "active track populated HLS playlist");

    // Seek to 42s and pause: teardown should NOT happen immediately, then trigger after 80ms.
    [engine seekToMs:42000];
    [engine pause];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPaused, "engine status is Paused");
    SPExpect(!engine.isIdlePausedTornDown, @"idle-pause teardown deferred while timer counts down");
    SPExpectEqualInt(engine.cachedHLSPlaylistCount, 1, "HLS playlist still resident before idle timeout");

    SPExpect(SPWaitUntil(1.0, ^BOOL { return engine.isIdlePausedTornDown; }), @"idle-pause teardown fired after delay");
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPaused, "status remains Paused after idle teardown");
    SPExpect(!engine.hasActivePlayer, @"AVQueuePlayer and AVContentKeySession released on idle pause");
    SPExpectEqualInt(engine.cachedHLSPlaylistCount, 0, "virtual HLS playlists cleared on idle pause");
    SPExpectEqualInt(engine.queueURIs.count, 2, "queue preserved across idle-pause teardown");
    SPExpectEqualInt(engine.playbackState.positionAsOfTimestampMs, 42000, "saved playback position preserved across teardown");

    // Resume transparently recreates HLS/player and restores saved 42s position.
    [engine resume];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        return engine.status == SPAudioEngineStatusPlaying && engine.cachedHLSPlaylistCount == 1;
    }), @"resume transparently reloaded track after idle-pause teardown");
    SPExpect(!engine.isIdlePausedTornDown, @"idlePausedTornDown cleared on resume");
    SPExpectEqualInt(engine.playbackState.positionAsOfTimestampMs, 42000, "resume restored saved 42000ms playback position");
    @synchronized(lock) {
        SPExpect(manifestCalls >= 2, @"resume re-resolved stream after idle teardown (calls=%d)", manifestCalls);
    }

    [engine stop];
    [server stop];
}

@interface SPAppController (SPConnectTakeoverTestAccess)
@property (nonatomic) NSTimeInterval localTakeoverGraceWindow;
@end

static SPFairPlayEngine *MakeTestFairPlayEngine(SPMockHTTPServer *server,
                                                SPAuth **outAuth,
                                                SPNetClient **outNet,
                                                SPStore **outStore) {
    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"tok-initial"
                                                        refreshToken:@"ref-initial"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                            username:@"davi"
                                                            deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct-initial"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    auth.tokenEndpoint = [server urlForPath:@"/api/token"];
    auth.clientTokenEndpoint = [server urlForPath:@"/v1/clienttoken"];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.spclientBaseURL = server.baseURL;
    net.seektableBaseURL = server.baseURL;
    net.retryDelays = @[];
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    if (outAuth) *outAuth = auth;
    if (outNet) *outNet = net;
    if (outStore) *outStore = store;
    return engine;
}

SP_TEST(FairPlayRadioNonBlockingAsyncTailAndSoloistTimeout) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock non-blocking radio server started");

    dispatch_semaphore_t radioGate = dispatch_semaphore_create(0);
    NSObject *lock = [NSObject new];
    __block BOOL radioRequested = NO;
    __block BOOL failRadio = NO;
    __block BOOL blockRadio = YES;
    NSMutableArray<NSString *> *soloistPlayedURIs = [NSMutableArray new];

    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.path hasPrefix:@"/melody/v1/license_url"]) {
            return [SPMockResponse responseWithStatus:200 json:@{@"uri" : @"fairplay-license/v1/audio/license"}];
        }
        if ([req.path hasPrefix:@"/track-playback/v1/media/"]) {
            NSString *rest = [req.path substringFromIndex:@"/track-playback/v1/media/".length];
            NSRange q = [rest rangeOfString:@"?"];
            NSString *uri = (q.location != NSNotFound) ? [rest substringToIndex:q.location] : rest;
            uri = [uri stringByRemovingPercentEncoding] ?: uri;
            return [SPMockResponse responseWithStatus:200 json:@{
                @"media" : @{
                    uri : @{
                        @"item" : @{
                            @"metadata" : @{@"duration" : @200000},
                            @"manifest" : @{
                                @"file_ids_mp4_cbcs" : @[ @{@"file_id" : @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", @"bitrate" : @256000, @"format" : @"15"} ],
                            },
                        },
                    },
                },
            }];
        }
        if ([req.path hasPrefix:@"/v1/seektable/"]) {
            return [SPMockResponse responseWithStatus:200 json:@{
                @"timescale" : @44100,
                @"offset" : @1024,
                @"segments" : @[ @[ @4096, @441000 ], @[ @4096, @441000 ] ],
            }];
        }
        if ([req.path hasPrefix:@"/storage-resolve/v2/files/audio/interactive/"]) {
            return [SPMockResponse responseWithStatus:200 json:@{
                @"result" : @"CDN",
                @"cdnurl" : @[ @"https://cdn.example.invalid/radio-track.mp4" ],
            }];
        }
        if ([req.path hasPrefix:@"/context-resolve/v1/spotify%3Astation%3Atrack%3A"]) {
            BOOL shouldBlock = NO;
            BOOL shouldFail = NO;
            @synchronized(lock) {
                radioRequested = YES;
                shouldBlock = blockRadio;
                shouldFail = failRadio;
            }
            if (shouldBlock) {
                dispatch_semaphore_wait(radioGate, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)));
            }
            if (shouldFail) {
                return [SPMockResponse responseWithStatus:500 json:@{@"error" : @"radio_down"}];
            }
            return [SPMockResponse responseWithStatus:200 json:@{
                @"pages" : @[ @{
                    @"tracks" : @[
                        @{@"uri" : @"spotify:track:clicked1"},
                        @{@"uri" : @"spotify:track:radA"},
                        @{@"uri" : @"spotify:track:radB"},
                        @{@"uri" : @"spotify:track:radA"},
                    ],
                } ],
            }];
        }
        if ([req.path hasPrefix:@"/connect-state/v1/player/command/from/"]) {
            NSDictionary *cmd = [req.jsonBody[@"command"] isKindOfClass:NSDictionary.class] ? (NSDictionary *)req.jsonBody[@"command"] : nil;
            NSDictionary *ctx = [cmd[@"context"] isKindOfClass:NSDictionary.class] ? (NSDictionary *)cmd[@"context"] : nil;
            NSArray *pages = [ctx[@"pages"] isKindOfClass:NSArray.class] ? (NSArray *)ctx[@"pages"] : nil;
            NSDictionary *firstPage = (pages.count && [pages[0] isKindOfClass:NSDictionary.class]) ? (NSDictionary *)pages[0] : nil;
            NSArray *tracks = [firstPage[@"tracks"] isKindOfClass:NSArray.class] ? (NSArray *)firstPage[@"tracks"] : nil;
            @synchronized(lock) {
                [soloistPlayedURIs removeAllObjects];
                for (NSDictionary *t in tracks) {
                    if (t[@"uri"]) [soloistPlayedURIs addObject:t[@"uri"]];
                }
            }
            return [SPMockResponse responseWithStatus:200 json:@{}];
        }
        return [SPMockResponse responseWithStatus:404 json:@{}];
    };

    SPAuth *auth = nil;
    SPNetClient *net = nil;
    SPStore *store = nil;
    SPFairPlayEngine *engine = MakeTestFairPlayEngine(server, &auth, &net, &store);
    engine.dryRunMode = YES;
    engine.dryRunResolveNetwork = YES;

    __block BOOL started = NO;
    __block NSError *startErr = nil;
    [engine playTrackURIWithRadio:@"spotify:track:clicked1"
                     fallbackURIs:@[ @"spotify:track:fb1" ]
                       completion:^(NSError *err) {
        startErr = err;
        started = YES;
    }];

    // Clicked track must start playing immediately while the radio HTTP request is still blocked.
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        @synchronized(lock) { return started && radioRequested; }
    }), @"clicked1 started playing while radio request was still blocked");
    SPExpect(startErr == nil, @"playTrackURIWithRadio started with nil error");
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPlaying, "engine playing before radio resolves");
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:clicked1", "clicked track playing immediately");
    SPExpectEqualInt(engine.queueURIs.count, 2, "initial queue has clicked track + fallback");

    // User-queued track added before radio resolves must be preserved when radio tail arrives.
    [engine enqueueTrackURI:@"spotify:track:userNext"];

    // Release the blocked radio response; queue tail updates asynchronously without interrupting playback.
    dispatch_semaphore_signal(radioGate);
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        return engine.queueURIs.count == 3 && [engine.queueURIs[1] isEqualToString:@"spotify:track:radA"];
    }), @"async radio response updated queue tail with deduplicated tracks");
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPlaying, "playback stayed Playing across radio tail update");
    SPExpectEqualStr(engine.queueURIs[0], @"spotify:track:clicked1", "current track preserved at index 0");
    SPExpectEqualStr(engine.queueURIs[2], @"spotify:track:radB", "second deduplicated radio track queued");
    SPExpect(store.playbackState.nextTracks.count == 3, @"nextTracks has user-queued track + 2 radio tracks");
    SPExpectEqualStr(store.playbackState.nextTracks[0].uri, @"spotify:track:userNext", "user-queued track preserved ahead of radio tail");
    SPExpectEqualStr(store.playbackState.nextTracks[1].uri, @"spotify:track:radA", "radio track follows user-queued track");

    // Radio endpoint failure must never fail playback; fallback tracks remain intact.
    @synchronized(lock) {
        blockRadio = NO;
        failRadio = YES;
    }
    __block BOOL started2 = NO;
    [engine playTrackURIWithRadio:@"spotify:track:clicked2"
                     fallbackURIs:@[ @"spotify:track:fb2" ]
                       completion:^(NSError *err) {
        if (!err) started2 = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return started2; }), @"clicked2 played despite failing radio endpoint");
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPlaying, "radio HTTP 500 did not fail playback");
    SPExpectEqualInt(engine.queueURIs.count, 2, "fallback track preserved when radio failed");
    SPExpectEqualStr(engine.queueURIs[1], @"spotify:track:fb2", "fallback track remains queued");

    // SPSoloistEngine falls back cleanly when radio endpoint stalls past radioSeedTimeout.
    @synchronized(lock) {
        blockRadio = YES;
        failRadio = NO;
    }
    SPConnectClient *connect = [[SPConnectClient alloc] initWithAuth:auth netClient:net store:store];
    SPSoloistEngine *solo = [[SPSoloistEngine alloc] initWithConnectClient:connect netClient:net store:store];
    solo.radioSeedTimeout = 0.06;
    [solo applySocketEventData:[@"{\"logged_in\":true,\"device_id\":\"solo-timeout-dev\"}" dataUsingEncoding:NSUTF8StringEncoding]];
    __block BOOL soloDispatched = NO;
    [solo playTrackURIWithRadio:@"spotify:track:soloClick"
                   fallbackURIs:@[ @"spotify:track:soloFallback" ]
                     completion:^(NSError *err) {
        if (!err) soloDispatched = YES;
    }];
    SPExpect(SPWaitUntil(1.0, ^BOOL { return soloDispatched; }), @"Soloist fell back promptly when radio stalled");
    @synchronized(lock) {
        SPExpectEqualInt(soloistPlayedURIs.count, 2, "Soloist dispatched clicked + fallback URIs on radio timeout");
        SPExpectEqualStr(soloistPlayedURIs[0], @"spotify:track:soloClick", "Soloist clicked track first");
        SPExpectEqualStr(soloistPlayedURIs[1], @"spotify:track:soloFallback", "Soloist fallback track second");
    }
    dispatch_semaphore_signal(radioGate);

    [engine stop];
    [server stop];
}

SP_TEST(FairPlayAutoRetryMidTrackSeekCacheBustingStallAndResumeAfterFailure) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock FairPlay retry server started");

    NSObject *lock = [NSObject new];
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary new];
    __block BOOL failStorageOnce = NO;
    void (^bump)(NSString *) = ^(NSString *k) {
        @synchronized(lock) { counts[k] = @([counts[k] integerValue] + 1); }
    };
    NSInteger (^countFor)(NSString *) = ^NSInteger(NSString *k) {
        @synchronized(lock) { return [counts[k] integerValue]; }
    };

    NSString *fileID = @"1234567890abcdef1234567890abcdef12345678";
    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.path hasPrefix:@"/melody/v1/license_url"]) {
            bump(@"license_url");
            return [SPMockResponse responseWithStatus:200 json:@{@"uri" : @"fairplay-license/v1/audio/license"}];
        }
        if ([req.path hasPrefix:@"/track-playback/v1/media/"]) {
            if ([req.path containsString:@"nocbcs"]) {
                bump(@"manifest:nocbcs");
                return [SPMockResponse responseWithStatus:200 json:@{@"media" : @{@"spotify:track:nocbcs" : @{@"item" : @{@"manifest" : @{}}}}}];
            }
            bump(@"manifest");
            return [SPMockResponse responseWithStatus:200 json:@{
                @"media" : @{
                    @"spotify:track:retry1" : @{
                        @"item" : @{
                            @"metadata" : @{@"duration" : @210000},
                            @"manifest" : @{
                                @"file_ids_mp4_cbcs" : @[ @{@"file_id" : fileID, @"bitrate" : @256000, @"format" : @"15"} ],
                            },
                        },
                    },
                },
            }];
        }
        if ([req.path hasPrefix:@"/metadata/4/track/"]) {
            bump(@"metadata:nocbcs");
            return [SPMockResponse responseWithStatus:200 json:@{@"name" : @"No CBCS Track", @"file" : @[]}];
        }
        if ([req.path hasPrefix:@"/v1/seektable/"]) {
            bump(@"seektable");
            return [SPMockResponse responseWithStatus:200 json:@{
                @"timescale" : @44100,
                @"offset" : @1024,
                @"segments" : @[ @[ @4096, @441000 ], @[ @4096, @441000 ] ],
            }];
        }
        if ([req.path hasPrefix:@"/storage-resolve/v2/files/audio/interactive/"]) {
            bump(@"storage");
            BOOL shouldFail = NO;
            @synchronized(lock) {
                if (failStorageOnce) {
                    failStorageOnce = NO;
                    shouldFail = YES;
                }
            }
            if (shouldFail) {
                return [SPMockResponse responseWithStatus:500 json:@{@"error" : @"transient_cdn"}];
            }
            return [SPMockResponse responseWithStatus:200 json:@{
                @"result" : @"CDN",
                @"cdnurl" : @[ [NSString stringWithFormat:@"https://cdn.example.invalid/r%ld.mp4", (long)countFor(@"storage")] ],
            }];
        }
        return [SPMockResponse responseWithStatus:404 json:@{}];
    };

    SPAuth *auth = nil;
    SPNetClient *net = nil;
    SPStore *store = nil;
    SPFairPlayEngine *engine = MakeTestFairPlayEngine(server, &auth, &net, &store);
    engine.dryRunMode = YES;
    engine.dryRunResolveNetwork = YES;
    engine.applicationCertificate = [@"cert-bytes" dataUsingEncoding:NSUTF8StringEncoding];
    SPTestAudioDelegate *audioDel = [SPTestAudioDelegate new];
    engine.delegate = audioDel;

    __block BOOL loaded = NO;
    [engine playTrackURIs:@[ @"spotify:track:retry1" ] completion:^(NSError *err) {
        if (!err) loaded = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return loaded; }), @"retry1 initially loaded");
    SPExpectEqualInt(engine.retryCount, 0, "initial retryCount is 0");
    SPExpect(engine.lastHLSAssetURL != nil, @"lastHLSAssetURL populated");
    SPExpect([engine.lastHLSAssetURL.absoluteString containsString:@".m3u8?gen="], @"HLS URL includes cache-busting gen query");
    SPExpect([engine.lastHLSAssetURL.absoluteString hasSuffix:@"&r=0"], @"initial HLS URL has r=0");
    NSData *m3u8Bytes = [engine hlsPlaylistDataForAssetURL:engine.lastHLSAssetURL];
    SPExpect(m3u8Bytes.length > 0 && [[[NSString alloc] initWithData:m3u8Bytes encoding:NSUTF8StringEncoding] hasPrefix:@"#EXTM3U"],
             @"resourceLoader helper strips ?gen=...&r=... and serves virtual HLS playlist");

    // Mid-track failure #1 -> automatic retry #1 preserves 48s seek position, invalidates license URL, keeps cert.
    [engine seekToMs:48000];
    [engine simulateCurrentItemDidFailWithError:[NSError errorWithDomain:@"test" code:403 userInfo:nil]];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        return engine.retryCount == 1 && countFor(@"storage") == 2 && engine.status == SPAudioEngineStatusPlaying;
    }), @"auto-retry #1 re-resolved stream fresh");
    SPExpectEqualInt(countFor(@"manifest"), 2, "retry #1 refetched manifest");
    SPExpectEqualInt(countFor(@"license_url"), 2, "retry #1 invalidated and refetched license URL");
    SPExpect(engine.applicationCertificate.length > 0, @"retry #1 kept applicationCertificate");
    SPExpectEqualInt(engine.playbackState.positionAsOfTimestampMs, 48000, "retry #1 preserved 48000ms mid-track position");
    SPExpect([engine.lastHLSAssetURL.absoluteString hasSuffix:@"&r=1"], @"retry #1 cache-busted HLS URL with r=1");
    SPExpect([engine hlsPlaylistDataForAssetURL:engine.lastHLSAssetURL].length > 0, @"retry #1 HLS URL resolves cleanly");

    // Mid-track failure #2 -> automatic retry #2 also clears applicationCertificate for a fresh cert fetch.
    [engine simulateCurrentItemDidFailWithError:[NSError errorWithDomain:@"test" code:500 userInfo:nil]];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        return engine.retryCount == 2 && countFor(@"storage") == 3 && engine.status == SPAudioEngineStatusPlaying;
    }), @"auto-retry #2 re-resolved stream fresh");
    SPExpectEqualInt(countFor(@"manifest"), 3, "retry #2 refetched manifest");
    SPExpectEqualInt(countFor(@"license_url"), 3, "retry #2 refetched license URL");
    SPExpect(engine.applicationCertificate == nil, @"retry #2 cleared applicationCertificate to force fresh cert");
    SPExpectEqualInt(engine.playbackState.positionAsOfTimestampMs, 48000, "retry #2 preserved 48000ms mid-track position");
    SPExpect([engine.lastHLSAssetURL.absoluteString hasSuffix:@"&r=2"], @"retry #2 cache-busted HLS URL with r=2");

    // Failure #3 -> bounded max retries (2) exhausted, transitions cleanly to Failed without further fetches.
    [engine simulateCurrentItemDidFailWithError:[NSError errorWithDomain:@"test" code:502 userInfo:nil]];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusFailed, "failure after max retries transitions to Failed");
    SPExpectEqualInt(audioDel.lastStatus, SPAudioEngineStatusFailed, "delegate notified of Failed status");
    SPExpectEqualInt(engine.retryCount, 2, "retryCount stayed bounded at 2");
    SPExpectEqualInt(countFor(@"manifest"), 3, "no extra manifest fetch after retries exhausted");

    // Resume from Failed status must force a clean reload (resetting retryCount and refetching stream).
    [engine resume];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        return engine.status == SPAudioEngineStatusPlaying && countFor(@"storage") == 4;
    }), @"resume after Failed forced a fresh stream reload");
    SPExpectEqualInt(engine.retryCount, 0, "resume after failure reset retryCount to 0");
    SPExpectEqualInt(engine.playbackState.positionAsOfTimestampMs, 48000, "resume after failure preserved 48000ms position");
    SPExpect([engine.lastHLSAssetURL.absoluteString hasSuffix:@"&r=0"], @"resume reload bumped gen with r=0");

    // Stall watchdog: two consecutive stalled ticks escalate into auto-retry preserving position.
    [engine seekToMs:33000];
    engine.stallWatchdogTimeout = 0.04;
    [engine simulatePlaybackStall];
    SPExpect(SPWaitUntil(1.5, ^BOOL {
        return engine.retryCount == 1 && countFor(@"storage") == 5 && engine.status == SPAudioEngineStatusPlaying;
    }), @"stall watchdog escalated into bounded auto-retry");
    SPExpectEqualInt(engine.playbackState.positionAsOfTimestampMs, 33000, "stall retry preserved 33000ms position");

    // Stream resolution transient error (storage-resolve 500) auto-retries once and completes cleanly.
    @synchronized(lock) { failStorageOnce = YES; }
    __block BOOL resolvedAfterRetry = NO;
    __block NSError *resolveErr = nil;
    [engine playTrackURIs:@[ @"spotify:track:retry1" ] completion:^(NSError *err) {
        resolveErr = err;
        resolvedAfterRetry = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return resolvedAfterRetry; }), @"transient storage-resolve 500 recovered via auto-retry");
    SPExpect(resolveErr == nil && engine.status == SPAudioEngineStatusPlaying, @"playback succeeded after storage-resolve retry");
    SPExpectEqualInt(engine.retryCount, 1, "transient storage-resolve failure consumed 1 auto-retry");

    // Fatal unplayable track (no CBCS file) transitions straight to Failed without wasting retries.
    __block BOOL unplayableDone = NO;
    __block NSError *unplayableErr = nil;
    [engine playTrackURIs:@[ @"spotify:track:nocbcs" ] completion:^(NSError *err) {
        unplayableErr = err;
        unplayableDone = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return unplayableDone; }), @"unplayable track completed");
    SPExpect(unplayableErr != nil && engine.status == SPAudioEngineStatusFailed, @"unplayable track failed cleanly");
    SPExpectEqualInt(engine.retryCount, 0, "unplayable track with no CBCS file did not auto-retry");
    SPExpectEqualInt(countFor(@"manifest:nocbcs"), 1, "unplayable track fetched manifest only once");

    [engine stop];
    [server stop];
}

SP_TEST(FairPlayExchangeSPCRetryOn401_403_500AndBearerRefresh) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock FairPlay SPC license server started");

    NSObject *lock = [NSObject new];
    __block int tokenRefreshCalls = 0;
    __block int melodyCalls = 0;
    __block int spcCalls = 0;
    __block NSString *nextLicensePath = @"/fairplay-license/v1/audio/license?v=fresh";
    __block NSInteger failFirstStatus = 0;
    __block BOOL requireRefreshedBearer = NO;
    NSData *expectedCKC = [@"MOCK_FAIRPLAY_CKC_PAYLOAD" dataUsingEncoding:NSUTF8StringEncoding];

    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.path isEqualToString:@"/api/token"]) {
            @synchronized(lock) { tokenRefreshCalls++; }
            return [SPMockResponse responseWithStatus:200 json:@{
                @"access_token" : @"tok-refreshed-2",
                @"refresh_token" : @"ref-rotated-2",
                @"expires_in" : @3600,
            }];
        }
        if ([req.path hasPrefix:@"/melody/v1/license_url"]) {
            NSString *uri = nil;
            @synchronized(lock) {
                melodyCalls++;
                uri = [nextLicensePath hasPrefix:@"/"] ? [nextLicensePath substringFromIndex:1] : nextLicensePath;
            }
            return [SPMockResponse responseWithStatus:200 json:@{@"uri" : uri}];
        }
        if ([req.path hasPrefix:@"/fairplay-license/v1/audio/license"]) {
            NSString *authHdr = req.headers[@"authorization"] ?: @"";
            NSInteger forcedFail = 0;
            BOOL needFreshBearer = NO;
            @synchronized(lock) {
                spcCalls++;
                forcedFail = failFirstStatus;
                needFreshBearer = requireRefreshedBearer;
                if (forcedFail > 0 && !needFreshBearer) {
                    failFirstStatus = 0;
                }
            }
            if (needFreshBearer && ![authHdr isEqualToString:@"Bearer tok-refreshed-2"]) {
                return [SPMockResponse responseWithStatus:401 json:@{@"error" : @"expired_bearer"}];
            }
            if (forcedFail > 0) {
                return [SPMockResponse responseWithStatus:forcedFail json:@{@"error" : @"stale_license_url"}];
            }
            return [SPMockResponse responseWithStatus:200 contentType:@"application/octet-stream" data:expectedCKC];
        }
        return [SPMockResponse responseWithStatus:404 json:@{}];
    };

    SPAuth *auth = nil;
    SPNetClient *net = nil;
    SPStore *store = nil;
    SPFairPlayEngine *engine = MakeTestFairPlayEngine(server, &auth, &net, &store);
    NSData *fakeSPC = [@"FAKE_SPC_BYTES" dataUsingEncoding:NSUTF8StringEncoding];

    // 1. HTTP 401 on exchangeFairPlaySPC (retryReads:NO) triggers Bearer access-token refresh + single retry in SPNetClient.
    @synchronized(lock) {
        requireRefreshedBearer = YES;
        failFirstStatus = 0;
    }
    __block NSData *gotCKC = nil;
    __block NSError *gotErr = nil;
    __block BOOL done = NO;
    [engine exchangeSPCData:fakeSPC completion:^(NSData *ckc, NSError *err) {
        gotCKC = ckc;
        gotErr = err;
        done = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return done; }), @"SPC exchange completed after 401 Bearer refresh");
    SPExpect(gotErr == nil && [gotCKC isEqualToData:expectedCKC], @"401 refreshed Bearer token and returned CKC");
    @synchronized(lock) {
        SPExpectEqualInt(tokenRefreshCalls, 1, "SPNetClient refreshed OAuth access token on plain 401");
        SPExpectEqualInt(spcCalls, 2, "exchangeFairPlaySPC retried once with refreshed Bearer token");
    }

    // 2. HTTP 403 triggers melody license URL refresh + single retry in exchangeSPC:.
    @synchronized(lock) {
        requireRefreshedBearer = NO;
        failFirstStatus = 403;
        nextLicensePath = @"/fairplay-license/v1/audio/license?v=after403";
        melodyCalls = 0;
        spcCalls = 0;
    }
    done = NO; gotCKC = nil; gotErr = nil;
    [engine exchangeSPCData:fakeSPC completion:^(NSData *ckc, NSError *err) {
        gotCKC = ckc; gotErr = err; done = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return done; }), @"SPC exchange retried after 403");
    SPExpect(gotErr == nil && [gotCKC isEqualToData:expectedCKC], @"403 retry returned CKC");
    @synchronized(lock) {
        SPExpectEqualInt(melodyCalls, 1, "403 refreshed license URL via melody");
        SPExpectEqualInt(spcCalls, 2, "403 retried SPC exchange once");
    }
    SPExpect([engine.cachedLicenseURL containsString:@"v=after403"], @"cachedLicenseURL updated after 403 refresh");

    // 3. HTTP 500 triggers melody license URL refresh + single retry in exchangeSPC:.
    @synchronized(lock) {
        failFirstStatus = 500;
        nextLicensePath = @"/fairplay-license/v1/audio/license?v=after500";
        melodyCalls = 0;
        spcCalls = 0;
    }
    done = NO; gotCKC = nil; gotErr = nil;
    [engine exchangeSPCData:fakeSPC completion:^(NSData *ckc, NSError *err) {
        gotCKC = ckc; gotErr = err; done = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return done; }), @"SPC exchange retried after 500");
    SPExpect(gotErr == nil && [gotCKC isEqualToData:expectedCKC], @"500 retry returned CKC");
    @synchronized(lock) {
        SPExpectEqualInt(melodyCalls, 1, "500 refreshed license URL via melody");
        SPExpectEqualInt(spcCalls, 2, "500 retried SPC exchange once");
    }
    SPExpect([engine.cachedLicenseURL containsString:@"v=after500"], @"cachedLicenseURL updated after 500 refresh");

    // 4. Persistent HTTP 401 on stale license URL also refreshes melody license URL and succeeds on retry.
    @synchronized(lock) {
        failFirstStatus = 0;
        nextLicensePath = @"/fairplay-license/v1/audio/license?v=after401";
        melodyCalls = 0;
        spcCalls = 0;
    }
    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.path isEqualToString:@"/api/token"]) {
            return [SPMockResponse responseWithStatus:200 json:@{
                @"access_token" : @"tok-refreshed-3",
                @"refresh_token" : @"ref-rotated-3",
                @"expires_in" : @3600,
            }];
        }
        if ([req.path hasPrefix:@"/melody/v1/license_url"]) {
            @synchronized(lock) { melodyCalls++; }
            return [SPMockResponse responseWithStatus:200 json:@{@"uri" : @"fairplay-license/v1/audio/license?v=after401"}];
        }
        if ([req.path containsString:@"v=after401"]) {
            return [SPMockResponse responseWithStatus:200 contentType:@"application/octet-stream" data:expectedCKC];
        }
        if ([req.path hasPrefix:@"/fairplay-license/v1/audio/license"]) {
            return [SPMockResponse responseWithStatus:401 json:@{@"error" : @"stale_license_endpoint"}];
        }
        return [SPMockResponse responseWithStatus:404 json:@{}];
    };
    done = NO; gotCKC = nil; gotErr = nil;
    [engine exchangeSPCData:fakeSPC completion:^(NSData *ckc, NSError *err) {
        gotCKC = ckc; gotErr = err; done = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return done; }), @"SPC exchange recovered from stale-URL 401 via melody refresh");
    SPExpect(gotErr == nil && [gotCKC isEqualToData:expectedCKC], @"401 license URL refresh returned CKC");
    @synchronized(lock) {
        SPExpectEqualInt(melodyCalls, 1, "401 refreshed license URL via melody when endpoint stayed 401");
    }
    SPExpect([engine.cachedLicenseURL containsString:@"v=after401"], @"cachedLicenseURL updated after 401 refresh");

    [engine stop];
    [server stop];
}

SP_TEST(ConnectTakeoverRaceGraceAndTimestampGuard) {
    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"tok"
                                                        refreshToken:@"ref"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                            username:@"davi"
                                                            deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600.0
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];
    SPConnectClient *connect = [[SPConnectClient alloc] initWithAuth:auth netClient:net store:store];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    SPMediaKeysBridge *mk = [[SPMediaKeysBridge alloc] initWithEngine:engine];

    SPAppController *app = [SPAppController new];
    [app attachAudioEngine:engine store:store netClient:net connectClient:connect mediaKeys:mk];
    engine.delegate = app;

    __block BOOL started = NO;
    [engine playTrackURIs:@[ @"spotify:track:localPlay1" ] completion:^(NSError *err) {
        if (!err) started = YES;
    }];
    SPExpect(started && engine.status == SPAudioEngineStatusPlaying, @"local FairPlay started playing");
    int64_t claimMs = engine.playbackState.timestampMs;

    // 1. In-flight remote CLUSTER_UPDATE arriving right after local play claim must NOT pause local FairPlay.
    SPPlaybackState *staleRemotePB = [[SPPlaybackState alloc] initWithActiveDeviceID:@"remote-iphone"
                                                                          contextURI:nil
                                                                         contextName:nil
                                                                     currentTrackURI:@"spotify:track:oldRemote"
                                                                         timestampMs:claimMs - 500
                                                             positionAsOfTimestampMs:10000
                                                                          durationMs:180000
                                                                           isPlaying:YES
                                                                            isPaused:NO
                                                                           shuffling:NO
                                                                          repeatMode:SPRepeatOff
                                                                         canSkipNext:YES
                                                                          canShuffle:YES
                                                                    canRepeatContext:YES
                                                                      canRepeatTrack:YES
                                                                          prevTracks:@[]
                                                                          nextTracks:@[]];
    SPClusterState *staleCluster = [[SPClusterState alloc] initWithActiveDeviceID:@"remote-iphone"
                                                                       allDevices:@[]
                                                                    playbackState:staleRemotePB];
    [app connectClient:connect didUpdateCluster:staleCluster];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPlaying, "in-flight remote cluster update inside grace window did NOT pause local FairPlay");
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:localPlay1", "local playback state preserved in store");

    // 2. Even after grace window elapses, a delayed cluster with timestamp <= claimMs + 1000 must NOT pause local playback.
    app.localTakeoverGraceWindow = 0.03;
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.06]];
    SPPlaybackState *delayedOldPB = [[SPPlaybackState alloc] initWithActiveDeviceID:@"remote-iphone"
                                                                         contextURI:nil
                                                                        contextName:nil
                                                                    currentTrackURI:@"spotify:track:oldRemote"
                                                                        timestampMs:claimMs + 500
                                                            positionAsOfTimestampMs:12000
                                                                         durationMs:180000
                                                                          isPlaying:YES
                                                                           isPaused:NO
                                                                          shuffling:NO
                                                                         repeatMode:SPRepeatOff
                                                                        canSkipNext:YES
                                                                         canShuffle:YES
                                                                   canRepeatContext:YES
                                                                     canRepeatTrack:YES
                                                                         prevTracks:@[]
                                                                         nextTracks:@[]];
    SPClusterState *delayedCluster = [[SPClusterState alloc] initWithActiveDeviceID:@"remote-iphone"
                                                                         allDevices:@[]
                                                                      playbackState:delayedOldPB];
    [app connectClient:connect didUpdateCluster:delayedCluster];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPlaying, "delayed stale cluster timestamp did NOT pause local FairPlay");

    // 3. A genuinely newer remote device takeover after the grace window DOES pause local FairPlay.
    SPPlaybackState *newerRemotePB = [[SPPlaybackState alloc] initWithActiveDeviceID:@"remote-iphone"
                                                                          contextURI:nil
                                                                         contextName:nil
                                                                     currentTrackURI:@"spotify:track:newRemote"
                                                                         timestampMs:claimMs + 5000
                                                             positionAsOfTimestampMs:0
                                                                          durationMs:200000
                                                                           isPlaying:YES
                                                                            isPaused:NO
                                                                           shuffling:NO
                                                                          repeatMode:SPRepeatOff
                                                                         canSkipNext:YES
                                                                          canShuffle:YES
                                                                    canRepeatContext:YES
                                                                      canRepeatTrack:YES
                                                                          prevTracks:@[]
                                                                          nextTracks:@[]];
    SPClusterState *takeoverCluster = [[SPClusterState alloc] initWithActiveDeviceID:@"remote-iphone"
                                                                          allDevices:@[]
                                                                       playbackState:newerRemotePB];
    [app connectClient:connect didUpdateCluster:takeoverCluster];
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPaused, "genuinely newer remote Connect takeover paused local FairPlay");

    [engine stop];
}

SP_TEST(MainMenuCmdHHomeOfficialNamingAndInspectorShortcut) {
    SPAppController *app = [SPAppController new];
    NSMenu *mainMenu = [app buildMainMenu];
    SPExpectEqualInt(mainMenu.numberOfItems, 5, "main menu has 5 top-level menus");

    NSMenu *appMenu = [mainMenu itemWithTitle:@"Spotify"].submenu;
    NSMenuItem *hideItem = [appMenu itemWithTitle:@"Hide Spotify"];
    SPExpect(hideItem != nil, @"Hide Spotify menu item present");
    SPExpectEqualStr(hideItem.keyEquivalent, @"", "Hide Spotify unbound from Cmd+H");
    SPExpectEqualInt(hideItem.keyEquivalentModifierMask, 0, "Hide Spotify modifier mask cleared");
    NSMenuItem *hideOthers = [appMenu itemWithTitle:@"Hide Others"];
    SPExpect(hideOthers != nil, @"Hide Others menu item present");
    SPExpectEqualStr(hideOthers.keyEquivalent, @"h", "Hide Others keeps h keyEquivalent");
    SPExpectEqualInt(hideOthers.keyEquivalentModifierMask, NSEventModifierFlagOption | NSEventModifierFlagCommand,
                     "Hide Others keeps Opt+Cmd+H");

    NSMenu *viewMenu = [mainMenu itemWithTitle:@"View"].submenu;
    SPExpect([viewMenu itemWithTitle:@"Startpage"] == nil, @"Startpage renamed to Home");
    SPExpect([viewMenu itemWithTitle:@"Playing On"] == nil, @"Playing On renamed to Connect to a device");
    SPExpect([viewMenu itemWithTitle:@"Favorites"] == nil, @"Favorites renamed to Liked Songs");

    NSMenuItem *homeItem = [viewMenu itemWithTitle:@"Home"];
    SPExpect(homeItem != nil, @"Home menu item present");
    SPExpectEqualStr(homeItem.keyEquivalent, @"h", "Home bound to Cmd+H");
    SPExpectEqualInt(homeItem.keyEquivalentModifierMask, NSEventModifierFlagCommand, "Home uses plain Command modifier");
    SPExpect(homeItem.action == @selector(navHome:), @"Home targets navHome:");

    NSMenuItem *connectItem = [viewMenu itemWithTitle:@"Connect to a device"];
    SPExpect(connectItem != nil, @"Connect to a device menu item present");
    SPExpect(connectItem.action == @selector(navSpeakers:), @"Connect to a device targets navSpeakers:");

    NSMenuItem *likedItem = [viewMenu itemWithTitle:@"Liked Songs"];
    SPExpect(likedItem != nil, @"Liked Songs menu item present");
    SPExpect(likedItem.action == @selector(navFavorites:), @"Liked Songs targets navFavorites:");

    NSMenuItem *inspectorItem = [viewMenu itemWithTitle:@"Now Playing Inspector"];
    SPExpect(inspectorItem != nil, @"Now Playing Inspector menu item present");
    SPExpectEqualStr(inspectorItem.keyEquivalent, @"i", "Now Playing Inspector uses lowercase i (no Shift)");
    SPExpectEqualInt(inspectorItem.keyEquivalentModifierMask, NSEventModifierFlagOption | NSEventModifierFlagCommand,
                     "Now Playing Inspector uses Opt+Cmd+I");
}

SP_TEST(ConnectTransferProtocolCompressedPayloadPutStateAndLocalHandoff) {
    // 1. 16-byte binary track GID -> canonical 22-char base62 spotify:track: URI.
    const uint8_t gidBytes[16] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 62};
    NSString *gidURI = SPTrackURIFromGIDData([NSData dataWithBytes:gidBytes length:16]);
    SPExpectEqualStr(gidURI, @"spotify:track:0000000000000000000010", "16-byte GID converts to 22-char base62 track URI");

    // 2. SPTransferState protobuf round-trip (options, playback, current_session inline tracks, queue, GID fallback).
    int64_t tsMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0) - 4000;
    SPTransferState *orig = [[SPTransferState alloc] initWithTrackURI:@"spotify:track:phoneTrk2"
                                                           contextURI:@"spotify:playlist:phonePL1"
                                                      inlineTrackURIs:@[ @"spotify:track:phoneTrk1", @"spotify:track:phoneTrk2", @"spotify:track:phoneTrk3" ]
                                                      queuedTrackURIs:@[ @"spotify:track:phoneQ1" ]
                                                          timestampMs:tsMs
                                                           positionMs:45000
                                                             isPaused:NO
                                                            shuffling:YES
                                                           repeatMode:SPRepeatContext];
    NSData *proto = [orig protobufData];
    SPExpect(proto.length > 20, @"TransferState serialized to protobuf");
    SPTransferState *decoded = [SPTransferState transferStateFromProtobufData:proto];
    SPExpect(decoded != nil, @"TransferState decoded from protobuf");
    SPExpectEqualStr(decoded.trackURI, @"spotify:track:phoneTrk2", "decoded track URI");
    SPExpectEqualStr(decoded.contextURI, @"spotify:playlist:phonePL1", "decoded context URI");
    SPExpectEqualInt(decoded.inlineTrackURIs.count, 3, "decoded 3 inline page tracks");
    SPExpectEqualInt(decoded.queuedTrackURIs.count, 1, "decoded 1 queued track");
    SPExpectEqualStr(decoded.queuedTrackURIs.firstObject, @"spotify:track:phoneQ1", "decoded queued track URI");
    SPExpectEqualInt(decoded.positionMs, 45000, "decoded base positionMs");
    SPExpect(!decoded.isPaused && decoded.shuffling && decoded.repeatMode == SPRepeatContext, @"decoded playback flags");
    int64_t extrap = [decoded effectivePositionMsAt:(tsMs + 4000) extrapolate:YES];
    SPExpectEqualInt(extrap, 49000, "extrapolated playing position advanced by elapsed 4000ms");
    int64_t noExtrap = [decoded effectivePositionMsAt:(tsMs + 4000) extrapolate:NO];
    SPExpectEqualInt(noExtrap, 45000, "non-extrapolated position kept at 45000ms");

    // 3. SPConnectDecodeRequestPayload decompresses gzip+base64 `payload.compressed` dealer `transfer` frame.
    NSDictionary *transferBody = @{
        @"sent_by_device_id" : @"iphone-remote-99",
        @"message_id" : @42,
        @"command" : @{
            @"endpoint" : @"transfer",
            @"data" : [proto base64EncodedStringWithOptions:0],
            @"options" : @{@"restore_paused" : @"restore", @"restore_position" : @"extrapolate"},
        },
    };
    NSData *jsonRaw = [NSJSONSerialization dataWithJSONObject:transferBody options:0 error:nil];
    NSData *gz = GzipCompress(jsonRaw);
    SPExpect(gz.length > 10, @"gzip compressed dealer transfer body");
    NSDictionary *dealerFrame = @{
        @"type" : @"request",
        @"key" : @"1/req-42",
        @"message_ident" : @"hm://connect-state/v1/player/command",
        @"headers" : @{@"Transfer-Encoding" : @"gzip"},
        @"payload" : @{@"compressed" : [gz base64EncodedStringWithOptions:0]},
    };
    NSDictionary *decodedReq = SPConnectDecodeRequestPayload(dealerFrame);
    SPExpect(decodedReq != nil, @"decoded compressed dealer request payload");
    SPExpectEqualStr(decodedReq[@"sent_by_device_id"], @"iphone-remote-99", "preserved sent_by_device_id");
    SPExpectEqualInt([decodedReq[@"message_id"] integerValue], 42, "preserved message_id");
    NSDictionary *decodedReqCmd = decodedReq[@"command"];
    SPExpectEqualStr(decodedReqCmd[@"endpoint"], @"transfer", "decoded transfer endpoint");

    // Also verify SetVolumeCommand protobuf decoding for hm://connect-state/v1/connect/volume.
    NSData *volProto = [SPProtobufWriter messageWithBlock:^(SPProtobufWriter *v) {
        [v writeVarint:32768 field:1];
        [v writeMessageField:2 block:^(SPProtobufWriter *o) { [o writeVarint:77 field:1]; }];
        [v writeString:@"iphone-remote-99" field:5];
    }];
    NSDictionary *volFrame = @{
        @"type" : @"request",
        @"message_ident" : @"hm://connect-state/v1/connect/volume",
        @"payload" : [volProto base64EncodedStringWithOptions:0],
    };
    NSDictionary *decodedVol = SPConnectDecodeRequestPayload(volFrame);
    SPExpectEqualStr(decodedVol[@"endpoint"], @"set_volume", "decoded SetVolumeCommand endpoint");
    SPExpectEqualInt([decodedVol[@"volume"] integerValue], 32768, "decoded SetVolumeCommand volume");
    SPExpectEqualInt([decodedVol[@"message_id"] integerValue], 77, "decoded SetVolumeCommand message_id");
    SPExpectEqualStr(decodedVol[@"sent_by_device_id"], @"iphone-remote-99", "decoded SetVolumeCommand sender");

    // 4. PutStateRequest protobuf includes put_state_reason (5), last_command_sent_by (7),
    //    last_command_message_id (8), started_playing_at (9), has_been_playing_for_ms (11),
    //    client_side_timestamp (12), Device.transfer_data (4), and PlayerState.playback_speed (9 = 1.0).
    SPPlaybackState *localPB = [[SPPlaybackState alloc] initWithActiveDeviceID:@"mac-self-1"
                                                                    contextURI:@"spotify:playlist:phonePL1"
                                                                   contextName:nil
                                                               currentTrackURI:@"spotify:track:phoneTrk2"
                                                                   timestampMs:tsMs + 4000
                                                       positionAsOfTimestampMs:49000
                                                                    durationMs:200000
                                                                     isPlaying:YES
                                                                      isPaused:NO
                                                                     shuffling:YES
                                                                    repeatMode:SPRepeatContext
                                                                   canSkipNext:YES
                                                                    canShuffle:YES
                                                              canRepeatContext:YES
                                                                canRepeatTrack:YES
                                                                    prevTracks:@[]
                                                                    nextTracks:@[]];
    NSData *putProto = SPConnectBuildPutStateProtobufFull(@"mac-self-1", @"Mac", YES, NO, YES, 48000,
                                                          (uint64_t)(tsMs + 4000), (uint64_t)(tsMs + 3500),
                                                          4, @"iphone-remote-99", 42, localPB);
    NSArray<SPProtobufField *> *putFields = SPProtobufReadFields(putProto);
    SPExpectEqualInt((NSInteger)SPProtobufLastField(putFields, 5).varintValue, 4, "put_state_reason = PLAYER_STATE_CHANGED (4)");
    SPExpectEqualInt((NSInteger)SPProtobufLastField(putFields, 9).varintValue, (NSInteger)(tsMs + 3500), "started_playing_at (field 9) populated");
    SPExpectEqualInt((NSInteger)SPProtobufLastField(putFields, 11).varintValue, 500, "has_been_playing_for_ms (field 11) populated");
    SPExpectEqualInt((NSInteger)SPProtobufLastField(putFields, 12).varintValue, (NSInteger)(tsMs + 4000), "client_side_timestamp (field 12) populated");
    SPExpectEqualStr(SPProtobufLastField(putFields, 7).stringValue, @"iphone-remote-99", "last_command_sent_by_device_id (field 7)");
    SPExpectEqualInt((NSInteger)SPProtobufLastField(putFields, 8).varintValue, 42, "last_command_message_id (field 8)");
    NSArray<SPProtobufField *> *devFields = [SPProtobufLastField(putFields, 2) nestedFields];
    SPExpect(SPProtobufLastField(devFields, 4).bytesValue.length > 0, @"Device.transfer_data (field 4) encoded");
    NSArray<SPProtobufField *> *psFields = [SPProtobufLastField(devFields, 2) nestedFields];
    SPExpect(fabs(SPProtobufLastField(psFields, 9).doubleValue - 1.0) < 0.001, @"PlayerState.playback_speed (field 9) == 1.0");

    // 5. transferPlaybackToDeviceID: uses active remote device as `from` (NOT `from/<self>/to/<self>`).
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock transfer REST server started");
    NSMutableArray<SPMockRequest *> *reqs = [NSMutableArray new];
    NSObject *reqLock = [NSObject new];
    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        @synchronized(reqLock) { [reqs addObject:req]; }
        return [SPMockResponse responseWithStatus:200 json:@{}];
    };

    SPAuth *auth = nil;
    SPNetClient *net = nil;
    SPStore *store = nil;
    SPFairPlayEngine *engine = MakeTestFairPlayEngine(server, &auth, &net, &store);
    engine.dryRunMode = YES;
    SPConnectClient *connect = [[SPConnectClient alloc] initWithAuth:auth netClient:net store:store];

    // Seed store with active phone device -> pulling to This Mac must POST /transfer/from/iphone-remote-99/to/<selfID>.
    SPClusterState *phoneCluster = [SPClusterState clusterUpdateFromProtobufData:BuildTestClusterUpdate(@"iphone-remote-99", @"Davi iPhone", @"spotify:track:phoneTrk2", YES)];
    [store applyClusterState:phoneCluster];
    __block BOOL donePull = NO;
    __block NSError *pullErr = nil;
    [connect transferPlaybackToDeviceID:connect.deviceID completion:^(NSError *err) {
        pullErr = err;
        donePull = YES;
    }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return donePull; }), @"pull transfer completed");
    SPExpect(pullErr == nil, @"pull transfer returned 200");
    NSString *expectedPath = [NSString stringWithFormat:@"/connect-state/v1/connect/transfer/from/iphone-remote-99/to/%@", connect.deviceID];
    SPMockRequest *pullReq = nil;
    @synchronized(reqLock) { pullReq = reqs.firstObject; }
    SPExpectEqualStr(pullReq.path, expectedPath, "transfer to This Mac uses active phone as source device");
    SPExpectEqualInt(pullReq.body.length, 0, "transfer with active source sends empty body");

    // When no device is active, transfer sends without_active_device:true.
    [store applyClusterState:[[SPClusterState alloc] initWithActiveDeviceID:nil allDevices:@[] playbackState:nil]];
    __block BOOL doneCold = NO;
    [connect transferPlaybackToDeviceID:connect.deviceID completion:^(NSError *err) { (void)err; doneCold = YES; }];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return doneCold; }), @"cold transfer completed");
    SPMockRequest *coldReq = nil;
    @synchronized(reqLock) { coldReq = reqs.lastObject; }
    NSDictionary *coldJSON = coldReq.body.length ? [NSJSONSerialization JSONObjectWithData:coldReq.body options:0 error:nil] : nil;
    SPExpect([coldJSON[@"without_active_device"] boolValue], @"cold transfer sends without_active_device:true");

    // 6. End-to-end SPAppController handling decoded transfer payload hands off track, context, queue, shuffle, repeat, and position.
    SPMediaKeysBridge *mk = [[SPMediaKeysBridge alloc] initWithEngine:engine];
    SPAppController *app = [SPAppController new];
    [app attachAudioEngine:engine store:store netClient:net connectClient:connect mediaKeys:mk];
    engine.delegate = app;

    SPExpect([app connectClient:connect didReceiveCommandPayload:decodedReq], @"SPAppController handled decoded transfer payload");
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPlaying, "FairPlay started playing transferred track");
    SPExpectEqualStr(engine.playbackState.currentTrackURI, @"spotify:track:phoneTrk2", "FairPlay playing exact transferred track");
    SPExpectEqualStr(engine.playbackState.contextURI, @"spotify:playlist:phonePL1", "FairPlay preserved transferred context URI");
    SPExpect(engine.playbackState.shuffling && engine.playbackState.repeatMode == SPRepeatContext,
             @"FairPlay preserved shuffle & repeat mode");
    SPExpect(engine.playbackState.positionAsOfTimestampMs >= 48000,
             @"FairPlay extrapolated playback position (%lldms)", (long long)engine.playbackState.positionAsOfTimestampMs);
    SPExpect(engine.playbackState.nextTracks.count > 0 &&
             [engine.playbackState.nextTracks.firstObject.uri isEqualToString:@"spotify:track:phoneQ1"],
             @"FairPlay restored transferred user queue at head of nextTracks");

    // Also verify paused transfer restores paused state cleanly without starting playback.
    NSDictionary *pausedTransfer = @{
        @"command" : @{
            @"endpoint" : @"transfer",
            @"data" : [proto base64EncodedStringWithOptions:0],
            @"options" : @{@"restore_paused" : @"pause", @"restore_position" : @"last_known"},
        },
    };
    SPExpect([app connectClient:connect didReceiveCommandPayload:pausedTransfer], @"SPAppController handled paused transfer");
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPaused, "paused transfer kept engine paused");
    SPExpectEqualInt(engine.playbackState.positionAsOfTimestampMs, 45000, "last_known paused transfer kept exact 45000ms position");

    [engine stop];
    [server stop];
}
