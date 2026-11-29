// Spotify Connect dealer WebSocket + connect-state REST/protobuf client.
#import <Foundation/Foundation.h>

#import "auth/auth.h"
#import "model/device.h"
#import "model/playback.h"
#import "net/client.h"
#import "store/store.h"

NS_ASSUME_NONNULL_BEGIN

/// Returns this Mac's sharing computer name (`scutil` / SCDynamicStore), falling back to hostname.
NSString *SPComputerDeviceName(void);

/// Streams gzip/zlib decompression (arbitrary size). Returns input unchanged if not compressed.
NSData *_Nullable SPGunzipData(NSData *data);

/// Decodes a Spotify dealer `request` frame payload (supports uncompressed JSON dicts,
/// gzip/base64 `payload.compressed` envelopes, and `hm://connect-state/v1/connect/volume` protobufs).
NSDictionary *_Nullable SPConnectDecodeRequestPayload(NSDictionary *frame);

/// Encodes a Connect `PutStateRequest` protobuf payload (with optional `Device.player_state`,
/// `Device.transfer_data`, `started_playing_at`, `put_state_reason`, and last-command ACK metadata).
NSData *SPConnectBuildPutStateProtobufFull(NSString *deviceID,
                                           NSString *deviceName,
                                           BOOL canBePlayer,
                                           BOOL hidden,
                                           BOOL isActive,
                                           uint32_t volume,
                                           uint64_t timestampMs,
                                           uint64_t startedPlayingAtMs,
                                           uint64_t putStateReason,
                                           NSString *_Nullable lastCommandSentBy,
                                           uint32_t lastCommandMessageID,
                                           SPPlaybackState *_Nullable playerState);
NSData *SPConnectBuildPutStateProtobufWithPlayerState(NSString *deviceID,
                                                      NSString *deviceName,
                                                      BOOL canBePlayer,
                                                      BOOL hidden,
                                                      BOOL isActive,
                                                      uint32_t volume,
                                                      uint64_t timestampMs,
                                                      SPPlaybackState *_Nullable playerState);
NSData *SPConnectBuildPutStateProtobuf(NSString *deviceID,
                                       NSString *deviceName,
                                       BOOL canBePlayer,
                                       BOOL hidden,
                                       BOOL isActive,
                                       uint32_t volume,
                                       uint64_t timestampMs);

@class SPConnectClient;

@protocol SPConnectClientDelegate <NSObject>
@optional
- (void)connectClient:(SPConnectClient *)client didUpdateCluster:(SPClusterState *)cluster;
- (void)connectClient:(SPConnectClient *)client didChangeConnected:(BOOL)connected;
/// Return YES if the command was recognized and dispatched; NO sends success:false ACK to dealer.
- (BOOL)connectClient:(SPConnectClient *)client didReceiveCommandPayload:(NSDictionary *)command;
@end

@interface SPConnectClient : NSObject
@property (nonatomic, weak, nullable) id<SPConnectClientDelegate> delegate;
@property (nonatomic, readonly, copy) NSString *deviceID;
@property (atomic, copy) NSString *deviceName;
/// YES when FairPlay engine plays locally on this Mac; NO (hidden observer) when Soloist is the visible speaker.
@property (atomic) BOOL canBePlayer;
@property (atomic) BOOL hidden;
@property (nonatomic, readonly, copy, nullable) NSString *connectionID;
@property (nonatomic, readonly) BOOL isConnected;
@property (nonatomic, readonly) NSUInteger reconnectAttempts;

/// Optional override for dealer WebSocket endpoint (e.g. `ws://127.0.0.1:<port>/` in offline tests).
@property (atomic, copy, nullable) NSURL *dealerWebSocketURL;
@property (nonatomic) NSTimeInterval pingInterval;
@property (nonatomic) NSTimeInterval pongTimeout;
@property (nonatomic) NSTimeInterval heartbeatInterval;
@property (nonatomic) NSTimeInterval baseReconnectDelay;

- (instancetype)initWithAuth:(SPAuth *)auth
                   netClient:(SPNetClient *)netClient
                       store:(SPStore *)store NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)connect;
- (void)disconnect;

/// Registers or refreshes this device's PutState against connect-state and adopts the returned cluster.
- (void)publishDeviceStateActive:(BOOL)active
                          volume:(uint32_t)volume
                      completion:(nullable void (^)(SPClusterState *_Nullable cluster, NSError *_Nullable error))completion;
- (void)publishDeviceStateActive:(BOOL)active
                          volume:(uint32_t)volume
                   playbackState:(nullable SPPlaybackState *)playbackState
                      completion:(nullable void (^)(SPClusterState *_Nullable cluster, NSError *_Nullable error))completion;
/// Claims active playback ownership on Spotify Connect by stamping a fresh `started_playing_at` timestamp.
- (void)claimActivePlaybackWithState:(nullable SPPlaybackState *)playbackState
                              volume:(uint32_t)volume
                          completion:(nullable void (^)(SPClusterState *_Nullable cluster, NSError *_Nullable error))completion;

// Remote Spotify Connect commands
- (SPCancelToken *)transferPlaybackToDeviceID:(NSString *)targetDeviceID
                                   completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)setVolumePercent:(NSInteger)percent
                         onDeviceID:(NSString *)targetDeviceID
                         completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)sendPlayerCommand:(NSDictionary *)command
                          toDeviceID:(NSString *)targetDeviceID
                          completion:(nullable void (^)(NSError *_Nullable error))completion;

- (SPCancelToken *)pauseOnDeviceID:(NSString *)deviceID completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)resumeOnDeviceID:(NSString *)deviceID completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)skipNextOnDeviceID:(NSString *)deviceID completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)skipNextToTrackURI:(NSString *)trackURI
                                  uid:(nullable NSString *)uid
                           onDeviceID:(NSString *)deviceID
                           completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)skipPrevOnDeviceID:(NSString *)deviceID completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)seekToMs:(int64_t)positionMs onDeviceID:(NSString *)deviceID completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)setShuffle:(BOOL)enabled onDeviceID:(NSString *)deviceID completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)setRepeatMode:(SPRepeatMode)mode onDeviceID:(NSString *)deviceID completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)playContextURI:(NSString *)contextURI
               startingAtTrackURI:(nullable NSString *)trackURI
                       trackIndex:(NSInteger)trackIndex
                       onDeviceID:(NSString *)deviceID
                       completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)playTrackURIs:(NSArray<NSString *> *)trackURIs
                      onDeviceID:(NSString *)deviceID
                      completion:(nullable void (^)(NSError *_Nullable error))completion;
- (SPCancelToken *)addToQueueTrackURI:(NSString *)trackURI
                           onDeviceID:(NSString *)deviceID
                           completion:(nullable void (^)(NSError *_Nullable error))completion;
@end

NS_ASSUME_NONNULL_END
