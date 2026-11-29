// Async NDJSON subprocess bridge to the wa-core Go whatsmeow helper.
// Pure Foundation/C layer: zero AppKit or UI imports.
#import <Foundation/Foundation.h>

#import "data/model.h"
#import "data/store.h"

NS_ASSUME_NONNULL_BEGIN

@protocol WAProtocolClient <NSObject>
@property (nonatomic, readonly) pid_t corePID;
@property (nonatomic, copy, nullable) void (^onAvatarFetchFailed)(NSString *jid);
@property (nonatomic, copy, nullable) void (^onExternalLogout)(void);

- (void)startWithDataDirectory:(NSString *)dataDir;
- (void)reconnect;
- (void)stop;
- (void)stopAndWaitWithTimeout:(NSTimeInterval)timeout;
- (void)trimMemory;
- (void)requestPairPhone:(NSString *)phone;
- (void)sendText:(NSString *)text
          toChat:(NSString *)chatJID
         replyTo:(nullable WAMessage *)replyTo
           reqID:(NSString *)reqID;
- (void)sendReaction:(NSString *)emoji
           toMessage:(WAMessage *)message
               reqID:(NSString *)reqID;
- (void)sendMediaAtPath:(NSString *)filePath
               mimeType:(NSString *)mime
                caption:(nullable NSString *)caption
                 toChat:(NSString *)chatJID
                  reqID:(NSString *)reqID;
- (void)markChatRead:(NSString *)chatJID
          messageIDs:(NSArray<NSString *> *)msgIDs
           senderJID:(nullable NSString *)senderJID;
- (void)sendPresence:(NSString *)state forChat:(nullable NSString *)chatJID;
- (void)fetchAvatarForJID:(NSString *)jid;
- (void)downloadMediaForMessage:(WAMessage *)message;
- (void)deleteMessage:(WAMessage *)message
          forEveryone:(BOOL)forEveryone
                reqID:(NSString *)reqID;
- (void)pinChat:(NSString *)chatJID pinned:(BOOL)pinned;
- (void)muteChat:(NSString *)chatJID muted:(BOOL)muted;
- (void)archiveChat:(NSString *)chatJID archived:(BOOL)archived;
- (void)subscribePresenceForJID:(NSString *)jid;
- (void)logout;

@optional
@property (nonatomic, copy, nullable) void (^onStartChatResolved)(NSString *reqID,
                                                              NSString * _Nullable chatJID,
                                                              NSString * _Nullable error);
- (void)sendPTTAudioAtPath:(NSString *)filePath
               durationSec:(NSInteger)durationSec
                  waveform:(nullable NSData *)waveform
                    toChat:(NSString *)chatJID
                     reqID:(NSString *)reqID;
- (void)editMessage:(WAMessage *)message
            newText:(NSString *)newText
              reqID:(NSString *)reqID;
- (void)starMessage:(WAMessage *)message
            starred:(BOOL)starred
              reqID:(NSString *)reqID;
- (void)forwardMessage:(WAMessage *)message
                toChat:(NSString *)targetChatJID
                 reqID:(NSString *)reqID;
- (void)favoriteChat:(NSString *)chatJID favorite:(BOOL)favorite;
- (void)requestGroupInfoForJID:(NSString *)chatJID;
- (void)requestContactsListWithReqID:(NSString *)reqID;
- (void)startChatWithPhone:(NSString *)phone reqID:(NSString *)reqID;
- (void)sendSticker:(WAStickerItem *)sticker
             toChat:(NSString *)chatJID
            replyTo:(nullable WAMessage *)replyTo
              reqID:(NSString *)reqID;
- (void)favoriteSticker:(WAStickerItem *)sticker
               favorite:(BOOL)favorite
                  reqID:(NSString *)reqID;
- (void)removeRecentSticker:(WAStickerItem *)sticker reqID:(NSString *)reqID;
- (void)downloadSticker:(WAStickerItem *)sticker;
- (void)syncStickers;
@end

/// Manages the wa-core Go child process over async non-blocking stdin/stdout NDJSON pipes
/// and ingests sync batches off the main thread directly into WADatabase.
@interface WASyncBridge : NSObject <WAProtocolClient>
@property (nonatomic, readonly) WAStore *store;
/// Overrides the default Contents/Helpers/wa-core executable path (for tests/dev).
@property (nonatomic, copy, nullable) NSString *helperPath;
@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) pid_t corePID;
@property (nonatomic, copy, nullable) void (^onStartChatResolved)(NSString *reqID,
                                                              NSString * _Nullable chatJID,
                                                              NSString * _Nullable error);

- (instancetype)initWithStore:(WAStore *)store NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface WASyncBridge (Commands)
- (void)sendPTTAudioAtPath:(NSString *)filePath
               durationSec:(NSInteger)durationSec
                  waveform:(nullable NSData *)waveform
                    toChat:(NSString *)chatJID
                     reqID:(NSString *)reqID;
- (void)editMessage:(WAMessage *)message
            newText:(NSString *)newText
              reqID:(NSString *)reqID;
- (void)starMessage:(WAMessage *)message
            starred:(BOOL)starred
              reqID:(NSString *)reqID;
- (void)forwardMessage:(WAMessage *)message
                toChat:(NSString *)targetChatJID
                 reqID:(NSString *)reqID;
- (void)favoriteChat:(NSString *)chatJID favorite:(BOOL)favorite;
- (void)requestGroupInfoForJID:(NSString *)chatJID;
- (void)requestContactsListWithReqID:(NSString *)reqID;
- (void)startChatWithPhone:(NSString *)phone reqID:(NSString *)reqID;
- (void)sendSticker:(WAStickerItem *)sticker
             toChat:(NSString *)chatJID
            replyTo:(nullable WAMessage *)replyTo
              reqID:(NSString *)reqID;
- (void)favoriteSticker:(WAStickerItem *)sticker
               favorite:(BOOL)favorite
                  reqID:(NSString *)reqID;
- (void)removeRecentSticker:(WAStickerItem *)sticker reqID:(NSString *)reqID;
- (void)downloadSticker:(WAStickerItem *)sticker;
- (void)syncStickers;
@end

@interface WASyncBridge (Ingest)
/// Feeds a single NDJSON event string into the sync ingestion pipeline (exposed for unit tests).
- (void)ingestNDJSONLine:(NSString *)line;
/// Feeds raw UTF-8 NDJSON line bytes into the sync ingestion pipeline.
- (void)handleEventLineData:(NSData *)lineData;
@end

NS_ASSUME_NONNULL_END
