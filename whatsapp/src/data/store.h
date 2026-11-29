// Main-thread observable WhatsApp domain store with bounded chat/message caches and coalesced change delivery.
// Pure Foundation/C layer: zero AppKit or UI imports.
#import <Foundation/Foundation.h>

#import "data/db.h"
#import "data/model.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAChange : NSObject
@property (nonatomic, readonly) BOOL isEmpty;
@property (nonatomic, readonly) BOOL chatsChanged;
@property (nonatomic, readonly) BOOL connectionChanged;
@property (nonatomic, readonly) BOOL activeChatChanged;
@property (nonatomic, readonly) BOOL presenceChanged;
@property (nonatomic, readonly) BOOL messagesChanged;
@property (nonatomic, readonly) BOOL extrasChanged;
@property (nonatomic, readonly) BOOL fromHistorySync;
@property (nonatomic, readonly, nullable) NSSet<NSString *> *changedChatJIDs;
@property (nonatomic, readonly, nullable) NSSet<NSString *> *changedMessageIDs;
@end

@protocol WAChangeObserver <NSObject>
- (void)storeChanged:(WAChange *)change;
@end

/// Synchronously flushes all pending coalesced store changes (for deterministic tests & benchmarks).
void WAFlushStoreChanges(void);

@interface WAStore : NSObject
@property (nonatomic, readonly, nullable) WADatabase *database;

/// Bounded top non-archived chats sorted pinned DESC, lastMessageTimestampMs DESC (capped at 100).
@property (nonatomic, readonly) NSArray<WAChat *> *chats;
@property (nonatomic, readonly, copy, nullable) NSString *activeChatJID;
@property (nonatomic, assign) BOOL activeChatVisible;
@property (nonatomic, readonly, nullable) WAChat *activeChat;
@property (nonatomic, readonly) NSArray<WAMessage *> *activeMessages;
@property (nonatomic, readonly) BOOL hasMoreOlderMessagesForActiveChat;
@property (nonatomic, readonly) NSInteger totalUnreadCount;
@property (nonatomic, readonly) NSInteger archivedChatCount;
@property (nonatomic, readonly) NSInteger archivedUnreadChatCount;
@property (nonatomic, readonly) NSInteger unreadChatCount;
@property (nonatomic, readonly) NSArray<WAContactItem *> *contacts;
@property (nonatomic, readonly) NSArray<WACallRecord *> *callRecords;
@property (nonatomic, readonly) NSArray<WAStatusUpdate *> *statusUpdates;
@property (nonatomic, readonly) NSArray<WAStickerItem *> *stickers;

// Connection, pairing, and presence state
@property (nonatomic, readonly) WAConnectionState connectionState;
@property (nonatomic, readonly, copy, nullable) NSString *qrCode;
@property (nonatomic, readonly, copy, nullable) NSString *pairCode;
@property (nonatomic, readonly, copy, nullable) NSString *selfJID;
@property (nonatomic, readonly, copy, nullable) NSString *pushName;
@property (nonatomic, readonly, copy, nullable) NSString *statusMessage;
@property (nonatomic, readonly) NSDictionary<NSString *, NSString *> *presenceByChatJID;

/// Loads top 50 chats + all KV pairs in one query + last 40 messages of last_active_chat_jid synchronously.
- (instancetype)initWithDatabase:(nullable WADatabase *)database NS_DESIGNATED_INITIALIZER;
- (instancetype)init;

- (void)addObserver:(id<WAChangeObserver>)observer;
- (void)removeObserver:(id<WAChangeObserver>)observer;

// Cached KV access (preloaded at startup; zero extra SQLite queries during UI init)
- (nullable NSString *)kvForKey:(NSString *)key;
- (void)setKV:(nullable NSString *)value forKey:(NSString *)key;

// Queries & filtering
- (nullable WAChat *)chatWithJID:(NSString *)chatJID;
/// Returns cached messages if in the active+2 LRU, falling back to SQLite without evicting LRU entries.
- (NSArray<WAMessage *> *)messagesForChatJID:(NSString *)chatJID;
- (NSArray<WAChat *> *)filteredChatsForFilter:(WAChatFilter)filter query:(nullable NSString *)query;
- (NSArray<WASearchHit *> *)searchMessagesFTS:(NSString *)query limit:(NSUInteger)limit;

// Active chat selection & pagination
- (void)selectChatWithJID:(nullable NSString *)chatJID;
/// Loads up to 40 older messages for the active chat; returns count newly prepended.
- (NSUInteger)loadOlderMessagesForActiveChat;
- (BOOL)loadMessagesUntilMessageID:(NSString *)msgID inChat:(NSString *)chatJID;

/// Trims cached messages + shrinks chat cache to top 50 + shrinks or truncates SQLite WAL.
- (void)trimMemoryKeepingActiveChat:(BOOL)keepActive;
@end

@interface WAStore (Mutations)
// Store mutations (SQLite WAL + bounded in-memory cache + coalesced WAChange)
- (void)upsertChats:(NSArray<WAChat *> *)chats;
- (void)upsertPartialChats:(NSArray<WAPartialChat *> *)partials;
- (void)upsertMessages:(NSArray<WAMessage *> *)messages;
- (void)upsertMessages:(NSArray<WAMessage *> *)messages isHistorySync:(BOOL)isHistorySync;
- (void)insertOptimisticMessage:(WAMessage *)message;
- (void)reconcileOptimisticRequestID:(NSString *)reqID
                     withServerMsgID:(NSString *)msgID
                         timestampMs:(int64_t)tsMs
                              status:(WAMessageStatus)status;
- (void)reconcileOptimisticRequestID:(NSString *)reqID
                     withServerMsgID:(NSString *)msgID
                         timestampMs:(int64_t)tsMs
                              status:(WAMessageStatus)status
                         mediaUpload:(nullable WAMediaDescriptor *)mediaUpload;
- (void)applyReceiptForChat:(NSString *)chatJID
                     msgIDs:(NSArray<NSString *> *)msgIDs
                     status:(WAMessageStatus)status;
- (void)applyReaction:(WAReaction *)reaction
              chatJID:(NSString *)chatJID
          targetMsgID:(NSString *)targetMsgID;
- (void)revokeMessageInChat:(NSString *)chatJID msgID:(NSString *)msgID;
- (void)deleteMessageLocallyInChat:(NSString *)chatJID msgID:(NSString *)msgID;
- (void)markChatRead:(NSString *)chatJID;
- (void)setChat:(NSString *)chatJID pinned:(BOOL)pinned;
- (void)setChat:(NSString *)chatJID muted:(BOOL)muted;
- (void)setChat:(NSString *)chatJID archived:(BOOL)archived;
- (void)setChat:(NSString *)chatJID avatarPath:(nullable NSString *)avatarPath;
- (void)setChat:(NSString *)chatJID draftText:(nullable NSString *)draftText;
- (void)setMessageMediaLocalPath:(nullable NSString *)localPath
                         forChat:(NSString *)chatJID
                           msgID:(NSString *)msgID;

- (void)setConnectionState:(WAConnectionState)state
                    qrCode:(nullable NSString *)qrCode
                  pairCode:(nullable NSString *)pairCode
                   selfJID:(nullable NSString *)selfJID
                  pushName:(nullable NSString *)pushName
             statusMessage:(nullable NSString *)statusMessage;
- (void)setPresence:(nullable NSString *)presenceText forChatJID:(NSString *)chatJID;

/// Refreshes bounded in-memory caches on main thread after WASyncBridge persists a batch on its I/O queue.
- (void)reloadFromDatabaseAfterSyncChats:(nullable NSSet<NSString *> *)chatJIDs
                                messages:(nullable NSSet<NSString *> *)msgIDs
                           isHistorySync:(BOOL)isHistorySync;

- (void)clearAllDataForLogout;
@end

@interface WAStore (Extras)
// Starred, media, community, in-chat search & contact avatar lookup
- (NSArray<WAMessage *> *)loadStarredMessagesLimit:(NSUInteger)limit;
- (NSArray<WAMessage *> *)loadStarredMessagesForChat:(NSString *)chatJID limit:(NSUInteger)limit;
- (NSArray<WAMessage *> *)loadMediaMessagesForChat:(nullable NSString *)chatJID limit:(NSUInteger)limit;
- (NSArray<WAChat *> *)loadCommunityGroups;
- (NSArray<WASearchHit *> *)searchMessagesInChat:(NSString *)chatJID
                                           query:(NSString *)query
                                           limit:(NSUInteger)limit;
- (nullable NSString *)avatarPathForJID:(NSString *)jid;

// Favorites, starring, pinning, edits, calls, status updates & contacts
- (void)setChat:(NSString *)chatJID favorite:(BOOL)favorite;
- (void)setMessageStarred:(BOOL)starred forChat:(NSString *)chatJID msgID:(NSString *)msgID;
- (void)setMessagePinned:(BOOL)pinned forChat:(NSString *)chatJID msgID:(NSString *)msgID;
- (void)applyEditText:(NSString *)newText forChat:(NSString *)chatJID msgID:(NSString *)msgID;
- (void)upsertCallRecord:(WACallRecord *)record;
- (void)upsertStatusUpdate:(WAStatusUpdate *)update;
- (void)markStatusViewed:(NSString *)statusID;
- (void)setContacts:(NSArray<WAContactItem *> *)contacts;

// Stickers library (synced favorites + recents from chat history)
- (void)upsertStickers:(NSArray<WAStickerItem *> *)stickers;
- (void)setStickerFavorite:(BOOL)favorite forStickerID:(NSString *)stickerID;
- (void)setStickerLocalPath:(nullable NSString *)localPath forStickerID:(NSString *)stickerID;
- (void)touchStickerUsed:(NSString *)stickerID timestampMs:(int64_t)timestampMs;
- (void)removeStickersWithIDs:(NSArray<NSString *> *)stickerIDs;
- (void)reloadStickersFromDatabase;
- (BOOL)isStickerFavoritedWithID:(NSString *)stickerID;
@end

NS_ASSUME_NONNULL_END
