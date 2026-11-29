// Mock WhatsApp protocol client, shared test fixtures, and WARunSelfTests entry point.
#ifndef MC_RELEASE

#import <Foundation/Foundation.h>

#import "data/model.h"
#import "data/store.h"
#import "data/sync.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAMockProtocolClient : NSObject <WAProtocolClient>
@property (nonatomic, readonly) pid_t corePID;
@property (nonatomic, copy, nullable) void (^onAvatarFetchFailed)(NSString *jid);
@property (nonatomic, copy, nullable) void (^onExternalLogout)(void);
@property (nonatomic, copy, nullable) void (^onStartChatResolved)(NSString *reqID,
                                                              NSString * _Nullable chatJID,
                                                              NSString * _Nullable error);

@property (nonatomic, readonly, weak, nullable) WAStore *store;
@property (nonatomic, assign) BOOL autoAck;
@property (nonatomic, readonly, copy, nullable) NSString *startedDataDirectory;
@property (nonatomic, readonly, copy) NSArray<NSDictionary<NSString *, id> *> *recordedCommands;

- (instancetype)initWithStore:(WAStore *)store NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)resetCommands;
- (void)resetRecordedCommands;

- (void)simulateConnectionState:(WAConnectionState)state
                         qrCode:(nullable NSString *)qrCode
                        selfJID:(nullable NSString *)selfJID
                       pushName:(nullable NSString *)pushName;
- (void)simulateIncomingMessage:(WAMessage *)message;
- (void)simulatePresence:(nullable NSString *)presence forChatJID:(NSString *)chatJID;
@end

// Shared synthetic fixture writers and domain builders for tests and benchmarks.
BOOL WATestWriteSampleWAV(NSString *path, double durationSec, double freqHz, uint32_t sampleRate);
BOOL WATestWriteSampleOggOpus(NSString *path, NSUInteger frameCount);

WAChat *WATestMakeChat(NSString *jid,
                       NSString *name,
                       BOOL isGroup,
                       int64_t lastTsMs,
                       NSInteger unreadCount,
                       BOOL pinned,
                       BOOL muted,
                       BOOL archived,
                       NSString * _Nullable avatarPath);

WAMessage *WATestMakeMessage(NSString *msgID,
                             NSString *chatJID,
                             BOOL fromMe,
                             int64_t tsMs,
                             NSString *text,
                             WAMessageStatus status);

/// Runs all registered MC_TEST suites with WAStore flush hooks. Returns 0 on pass, 1 on failure.
int WARunSelfTests(NSString * _Nullable rootDir, NSArray<NSString *> * _Nullable filters);

NS_ASSUME_NONNULL_END

#endif
