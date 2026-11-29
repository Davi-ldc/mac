// SQLite3 WAL + external-content FTS5 persistence engine built on common/mc_db.
// Pure Foundation/C layer: zero AppKit or UI imports.
#import <Foundation/Foundation.h>

#import "data/model.h"

NS_ASSUME_NONNULL_BEGIN

@interface WADatabase : NSObject
+ (nullable instancetype)databaseAtURL:(NSURL *)url;

@property (class, nonatomic, readonly) NSURL *defaultDataDirectoryURL;
@property (class, nonatomic, readonly) NSURL *defaultDatabaseURL;

@property (nonatomic, readonly) NSURL *url;
@property (nonatomic, readonly, copy) NSString *journalMode;
@property (nonatomic, readonly) int schemaVersion;

// Key-value metadata (single-pass preload + individual access)
- (NSDictionary<NSString *, NSString *> *)allKV;
- (nullable NSString *)kvForKey:(NSString *)key;
- (void)setKV:(nullable NSString *)value forKey:(NSString *)key;

// Memory & lifecycle
- (void)trimMemory;
- (void)checkpointPassive;
- (void)checkpointTruncate;
- (void)clearAllData;
- (void)close;
@end

@interface WADatabase (Chats)
// Boot, filter & lookup queries
- (NSArray<WAChat *> *)loadTopChatsLimit:(NSUInteger)limit;
- (NSArray<WAChat *> *)loadTopChatsLimit:(NSUInteger)limit includeArchived:(BOOL)includeArchived;
- (NSArray<WAChat *> *)filteredChatsForFilter:(WAChatFilter)filter query:(nullable NSString *)query;
- (NSArray<WAChat *> *)filteredChatsForFilter:(WAChatFilter)filter
                                        query:(nullable NSString *)query
                                        limit:(NSUInteger)limit;
- (nullable WAChat *)chatWithJID:(NSString *)chatJID;
- (NSInteger)totalUnreadCount;

// Single-transaction WAL chat mutations
- (NSArray<WAChat *> *)upsertChats:(NSArray<WAChat *> *)chats;
/// Single-pass SQL merge for partial chats_batch records; returns the merged WAChat rows.
- (NSArray<WAChat *> *)upsertPartialChats:(NSArray<WAPartialChat *> *)partials;

/// Clears unread_count for `chatJID`; returns YES if a row with unread_count > 0 was updated.
- (BOOL)markChatRead:(NSString *)chatJID;
- (void)setChat:(NSString *)chatJID pinned:(BOOL)pinned;
- (void)setChat:(NSString *)chatJID muted:(BOOL)muted;
- (void)setChat:(NSString *)chatJID archived:(BOOL)archived;
- (void)setChat:(NSString *)chatJID draftText:(nullable NSString *)draftText;
- (void)setChat:(NSString *)chatJID avatarPath:(nullable NSString *)avatarPath;
@end

@interface WADatabase (Messages)
/// Returns messages sorted ascending (oldest -> newest) for timeline rendering.
- (NSArray<WAMessage *> *)loadMessagesForChat:(NSString *)chatJID limit:(NSUInteger)limit;
- (NSArray<WAMessage *> *)loadOlderMessagesForChat:(NSString *)chatJID
                                        beforeTsMs:(int64_t)beforeTsMs
                                       beforeMsgID:(nullable NSString *)beforeMsgID
                                             limit:(NSUInteger)limit;
/// Loads up to `contextBefore` earlier messages plus messages from `msgID` through newest (capped at 2000), sorted ascending.
- (NSArray<WAMessage *> *)loadMessagesUntilMessageID:(NSString *)msgID
                                              inChat:(NSString *)chatJID
                                       contextBefore:(NSUInteger)contextBefore;
/// Loads up to `limit` newest incoming non-read/non-system/non-revoked messages (sorted ascending) for mark-read receipts.
- (NSArray<WAMessage *> *)loadUnreadIncomingMessagesForChat:(NSString *)chatJID
                                                      limit:(NSUInteger)limit;

/// Returns composite "chatJID\x1FmsgID" keys for newly inserted message rows.
- (NSSet<NSString *> *)upsertMessages:(NSArray<WAMessage *> *)messages
                        isHistorySync:(BOOL)isHistorySync;

// Optimistic send & server reconciliation
- (void)insertOptimisticMessage:(WAMessage *)message;
- (nullable WAMessage *)reconcileOptimisticRequestID:(NSString *)reqID
                                     withServerMsgID:(NSString *)msgID
                                         timestampMs:(int64_t)tsMs
                                              status:(WAMessageStatus)status;
- (nullable WAMessage *)reconcileOptimisticRequestID:(NSString *)reqID
                                     withServerMsgID:(NSString *)msgID
                                         timestampMs:(int64_t)tsMs
                                              status:(WAMessageStatus)status
                                         mediaUpload:(nullable WAMediaDescriptor *)mediaUpload
                                         outOldMsgID:(NSString * _Nullable * _Nullable)outOldMsgID;

// Receipts, reactions, revocations, local deletes & media path
- (void)applyReceiptForChat:(NSString *)chatJID
                     msgIDs:(NSArray<NSString *> *)msgIDs
                     status:(WAMessageStatus)status;
/// Empty emoji removes the sender's reaction. Returns the updated reaction list for targetMsgID.
- (NSArray<WAReaction *> *)applyReaction:(WAReaction *)reaction
                                 chatJID:(NSString *)chatJID
                             targetMsgID:(NSString *)targetMsgID;
- (void)revokeMessageInChat:(NSString *)chatJID msgID:(NSString *)msgID;
- (void)deleteMessageLocallyInChat:(NSString *)chatJID msgID:(NSString *)msgID;
- (void)setMessageMediaLocalPath:(nullable NSString *)localPath
                         forChat:(NSString *)chatJID
                           msgID:(NSString *)msgID;
@end

@interface WADatabase (Extras)
// Favorites, starring, pinning & message edits
- (void)setChat:(NSString *)chatJID favorite:(BOOL)favorite;
- (void)setMessageStarred:(BOOL)starred forChat:(NSString *)chatJID msgID:(NSString *)msgID;
- (void)setMessagePinned:(BOOL)pinned forChat:(NSString *)chatJID msgID:(NSString *)msgID;
- (void)editMessageText:(NSString *)newText forChat:(NSString *)chatJID msgID:(NSString *)msgID;

// Starred, media, community & badge count queries
- (NSArray<WAMessage *> *)loadStarredMessagesLimit:(NSUInteger)limit;
- (NSArray<WAMessage *> *)loadStarredMessagesForChat:(NSString *)chatJID limit:(NSUInteger)limit;
/// Pass chatJID == nil for global media across all chats.
- (NSArray<WAMessage *> *)loadMediaMessagesForChat:(nullable NSString *)chatJID limit:(NSUInteger)limit;
- (NSArray<WAChat *> *)loadCommunityGroups;
- (NSInteger)archivedChatCount;
- (NSInteger)archivedUnreadChatCount;
- (NSInteger)unreadChatCount;
- (nullable NSString *)resolveContactAvatarPathForJID:(NSString *)jid;

// Full-text search (global & in-chat FTS5 unicode61 with diacritic folding + emoji/symbol fallback)
- (NSArray<WASearchHit *> *)searchFTS:(NSString *)query limit:(NSUInteger)limit;
- (NSArray<WASearchHit *> *)searchMessagesInChat:(NSString *)chatJID
                                           query:(NSString *)query
                                           limit:(NSUInteger)limit;

// Calls, status updates & stickers
- (void)upsertCallRecord:(WACallRecord *)record;
- (NSArray<WACallRecord *> *)loadCallRecordsLimit:(NSUInteger)limit;
- (void)upsertStatusUpdate:(WAStatusUpdate *)update;
- (NSArray<WAStatusUpdate *> *)loadStatusUpdatesLimit:(NSUInteger)limit;
- (void)markStatusViewed:(NSString *)statusID;

- (void)upsertStickers:(NSArray<WAStickerItem *> *)stickers;
- (NSArray<WAStickerItem *> *)loadStickersLimit:(NSUInteger)limit;
- (void)setStickerFavorite:(BOOL)favorite forStickerID:(NSString *)stickerID;
- (void)setStickerLocalPath:(nullable NSString *)localPath forStickerID:(NSString *)stickerID;
- (void)touchStickerUsed:(NSString *)stickerID timestampMs:(int64_t)timestampMs;
- (void)deleteStickersWithIDs:(NSArray<NSString *> *)stickerIDs;
@end

NS_ASSUME_NONNULL_END
