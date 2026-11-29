// Internal shared declarations for the WADatabase storage engine translation units.
#import "data/db.h"

#import "mc_db.h"

NS_ASSUME_NONNULL_BEGIN

// Explicit rank mapping: Pending(0)->0, Failed(5)->1, Sent(1)->2, Delivered(2)->3, Read(3)->4, Played(4)->5.
#define WA_SQL_STATUS_RANK(expr) \
    "(CASE (" expr ") WHEN 0 THEN 0 WHEN 5 THEN 1 WHEN 1 THEN 2 WHEN 2 THEN 3 WHEN 3 THEN 4 WHEN 4 THEN 5 ELSE 0 END)"

#define WA_CHAT_COLUMNS \
    "jid, name, phone_number, is_group, avatar_path, last_msg_id, last_msg_preview, " \
    "last_msg_ts, last_msg_from_me, last_msg_status, unread_count, pinned, muted, archived, draft_text, " \
    "last_msg_sender_name, last_msg_kind, topic, participants_json, favorite, linked_parent_jid, is_community"

#define WA_MSG_COLUMNS \
    "chat_jid, msg_id, sender_jid, sender_name, from_me, ts_ms, kind, status, text, caption, " \
    "reply_to_id, reply_sender_name, reply_preview, media_type, media_mime, media_direct_path, " \
    "media_key_b64, media_file_enc_sha256_b64, media_file_sha256_b64, media_file_length, " \
    "media_width, media_height, media_duration_sec, media_file_name, media_local_path, " \
    "media_waveform, edited, local_req_id, starred, forwarded, pinned_in_chat, " \
    "extra_json, media_thumb_path, media_is_animated"

typedef NS_ENUM(NSUInteger, WAStmtSlot) {
    WAStmtLoadTopChats = 0,
    WAStmtLoadTopChatsIncArchived,
    WAStmtTotalUnread,
    WAStmtFilterAllQuery,
    WAStmtFilterUnread,
    WAStmtFilterUnreadQuery,
    WAStmtFilterFavorites,
    WAStmtFilterFavoritesQuery,
    WAStmtFilterGroups,
    WAStmtFilterGroupsQuery,
    WAStmtFilterArchived,
    WAStmtFilterArchivedQuery,
    WAStmtChatByJID,
    WAStmtLoadMsgsLatest,
    WAStmtLoadMsgsBeforeTs,
    WAStmtLoadMsgsBeforeComposite,
    WAStmtLoadMsgsForwardFromComposite,
    WAStmtMsgTsByKey,
    WAStmtLoadUnreadIncoming,
    WAStmtReactionsForMsg,
    WAStmtUpsertPartialChat,
    WAStmtEnsureChatRow,
    WAStmtMsgRowIDAndTs,
    WAStmtFindMsgByLocalReq,
    WAStmtDeleteMsgByRowID,
    WAStmtUpsertMessage,
    WAStmtUpsertReaction,
    WAStmtDeleteReaction,
    WAStmtChatLastMsgMeta,
    WAStmtUpdateChatLastMsg,
    WAStmtIncChatUnread,
    WAStmtReconcileFindOpt,
    WAStmtMsgStatusByRowID,
    WAStmtReconcileUpdateServerRow,
    WAStmtReconcileUpdateOptRow,
    WAStmtReconcileUpdateChat,
    WAStmtReceiptSelectStatus,
    WAStmtReceiptUpdateMsg,
    WAStmtReceiptUpdateChat,
    WAStmtSelectMsgMediaPath,
    WAStmtRevokeMsg,
    WAStmtDeleteMsgReactions,
    WAStmtRevokeUpdateChat,
    WAStmtDeleteMsgByKey,
    WAStmtSelectNewestMsgInChat,
    WAStmtResetChatLastMsg,
    WAStmtMarkChatRead,
    WAStmtSetChatPinned,
    WAStmtSetChatMuted,
    WAStmtSetChatArchived,
    WAStmtSetChatFavorite,
    WAStmtSetChatAvatar,
    WAStmtSetChatDraft,
    WAStmtSetMsgMediaLocalPath,
    WAStmtSetMsgStarred,
    WAStmtSetMsgPinned,
    WAStmtEditMsgText,
    WAStmtEditChatLastPreview,
    WAStmtLoadStarredAll,
    WAStmtLoadStarredChat,
    WAStmtLoadMediaAll,
    WAStmtLoadMediaChat,
    WAStmtLoadCommunityGroups,
    WAStmtArchivedChatCount,
    WAStmtArchivedUnreadChatCount,
    WAStmtUnreadChatCount,
    WAStmtResolveAvatarPath,
    WAStmtSearchFTS,
    WAStmtSearchLike,
    WAStmtSearchFTSInChat,
    WAStmtSearchLikeInChat,
    WAStmtUpsertCallRecord,
    WAStmtLoadCallRecords,
    WAStmtUpsertStatusUpdate,
    WAStmtLoadStatusUpdates,
    WAStmtMarkStatusViewed,
    WAStmtUpsertSticker,
    WAStmtFindStickerByHash,
    WAStmtDeleteSticker,
    WAStmtLoadStickers,
    WAStmtSetStickerFavorite,
    WAStmtSetStickerLocalPath,
    WAStmtTouchStickerUsed,
    WAStmtSyncStickerPathForMsg,
    WAStmtKVGet,
    WAStmtKVGetAll,
    WAStmtKVSet,
    WAStmtKVDelete,
    WAStmtSlotCount,
};

NSString *WASanitizeSearchQuery(NSString * _Nullable rawQuery);
NSString *WAEscapeLikePattern(NSString *raw);
NSString *WABuildFTSMatchQuery(NSString *cleanedQuery);

@interface WADatabase () {
  @package
    MCDB *_db;
}
- (void)unlinkManagedMediaPathIfSafe:(nullable NSString *)mediaLocalPath;
- (WAChat *)chatFromStmt:(sqlite3_stmt *)stmt;
- (WAMessage *)messageFromStmt:(sqlite3_stmt *)stmt reactions:(NSArray<WAReaction *> *)reactions;
- (int64_t)rowIDInDB:(MCDB *)db
             forChat:(NSString *)chatJID
               msgID:(NSString *)msgID
             outTsMs:(int64_t * _Nullable)outTsMs;
- (NSArray<WAReaction *> *)reactionsInDB:(MCDB *)db
                                 forChat:(NSString *)chatJID
                             targetMsgID:(NSString *)targetMsgID;
- (void)ensureChatRowInDB:(MCDB *)db
                  chatJID:(NSString *)chatJID
             fallbackName:(nullable NSString *)fallbackName;
- (void)upsertStickerInDB:(MCDB *)db sticker:(WAStickerItem *)sticker preserveFavorite:(BOOL)preserveFavorite;
@end

NS_ASSUME_NONNULL_END
