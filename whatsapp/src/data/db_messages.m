// Message queries, pagination, upserts, optimistic reconciliation, and receipts/reactions/revocations.
#import "data/db_internal.h"

static const NSUInteger kWAMaxJumpRows = 2000;

static NSString *WACompositeMessageKey(NSString *chatJID, NSString *msgID) {
    return [NSString stringWithFormat:@"%@\x1F%@", chatJID, msgID];
}

@implementation WADatabase (Messages)

#pragma mark - Message Pagination & Queries

- (NSArray<WAMessage *> *)loadMessagesForChat:(NSString *)chatJID limit:(NSUInteger)limit {
    return [self loadOlderMessagesForChat:chatJID beforeTsMs:0 beforeMsgID:nil limit:limit];
}

- (NSArray<WAMessage *> *)loadOlderMessagesForChat:(NSString *)chatJID
                                        beforeTsMs:(int64_t)beforeTsMs
                                       beforeMsgID:(NSString *)beforeMsgID
                                             limit:(NSUInteger)limit {
    if (!chatJID.length) return @[];
    __block NSArray<WAMessage *> *result = @[];
    [_db withLock:^(MCDB *db) {
        BOOL useComposite = (beforeTsMs > 0 && beforeMsgID.length > 0);
        WAStmtSlot slot = WAStmtLoadMsgsLatest;
        const char *sql = NULL;
        if (useComposite) {
            slot = WAStmtLoadMsgsBeforeComposite;
            sql = "SELECT " WA_MSG_COLUMNS " FROM messages "
                  "WHERE chat_jid = ?1 AND (ts_ms < ?2 OR (ts_ms = ?2 AND msg_id < ?3)) "
                  "ORDER BY ts_ms DESC, msg_id DESC LIMIT ?4;";
        } else if (beforeTsMs > 0) {
            slot = WAStmtLoadMsgsBeforeTs;
            sql = "SELECT " WA_MSG_COLUMNS " FROM messages "
                  "WHERE chat_jid = ?1 AND ts_ms < ?2 "
                  "ORDER BY ts_ms DESC, msg_id DESC LIMIT ?3;";
        } else {
            slot = WAStmtLoadMsgsLatest;
            sql = "SELECT " WA_MSG_COLUMNS " FROM messages "
                  "WHERE chat_jid = ?1 "
                  "ORDER BY ts_ms DESC, msg_id DESC LIMIT ?2;";
        }

        sqlite3_stmt *stmt = [db stmtForSlot:slot sql:sql];
        if (!stmt) return;
        int64_t lim = (int64_t)(limit > 0 ? limit : 40);
        MCDBBindText(stmt, 1, chatJID);
        if (useComposite) {
            sqlite3_bind_int64(stmt, 2, beforeTsMs);
            MCDBBindText(stmt, 3, beforeMsgID);
            sqlite3_bind_int64(stmt, 4, lim);
        } else if (beforeTsMs > 0) {
            sqlite3_bind_int64(stmt, 2, beforeTsMs);
            sqlite3_bind_int64(stmt, 3, lim);
        } else {
            sqlite3_bind_int64(stmt, 2, lim);
        }

        NSMutableArray<WAMessage *> *descRows = [NSMutableArray arrayWithCapacity:MIN((NSUInteger)lim, (NSUInteger)64)];
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [descRows addObject:[self messageFromStmt:stmt reactions:@[]]];
        }
        MCDBResetStmt(stmt);

        if (descRows.count > 0) {
            NSMutableArray<WAMessage *> *asc = [NSMutableArray arrayWithCapacity:descRows.count];
            for (NSInteger i = (NSInteger)descRows.count - 1; i >= 0; i--) {
                WAMessage *m = descRows[(NSUInteger)i];
                NSArray<WAReaction *> *rx = [self reactionsInDB:db forChat:chatJID targetMsgID:m.msgID];
                [asc addObject:(rx.count ? [m messageByUpdatingReactions:rx] : m)];
            }
            result = asc;
        }
    }];
    return result;
}

- (NSArray<WAMessage *> *)loadMessagesUntilMessageID:(NSString *)msgID
                                              inChat:(NSString *)chatJID
                                       contextBefore:(NSUInteger)contextBefore {
    if (!msgID.length || !chatJID.length) return @[];
    __block NSArray<WAMessage *> *result = @[];
    [_db withLock:^(MCDB *db) {
        int64_t targetTs = 0;
        BOOL foundTarget = NO;
        sqlite3_stmt *tsStmt = [db stmtForSlot:WAStmtMsgTsByKey
                                           sql:"SELECT ts_ms FROM messages WHERE chat_jid = ?1 AND msg_id = ?2 LIMIT 1;"];
        if (tsStmt) {
            MCDBBindText(tsStmt, 1, chatJID);
            MCDBBindText(tsStmt, 2, msgID);
            if (sqlite3_step(tsStmt) == SQLITE_ROW) {
                targetTs = sqlite3_column_int64(tsStmt, 0);
                foundTarget = YES;
            }
            MCDBResetStmt(tsStmt);
        }
        if (!foundTarget) return;

        NSUInteger ctxLim = MIN(contextBefore, kWAMaxJumpRows - 1);
        NSMutableArray<WAMessage *> *earlierDesc = [NSMutableArray arrayWithCapacity:ctxLim];
        if (ctxLim > 0) {
            sqlite3_stmt *earlierStmt = [db stmtForSlot:WAStmtLoadMsgsBeforeComposite
                                                    sql:"SELECT " WA_MSG_COLUMNS " FROM messages "
                                                        "WHERE chat_jid = ?1 AND (ts_ms < ?2 OR (ts_ms = ?2 AND msg_id < ?3)) "
                                                        "ORDER BY ts_ms DESC, msg_id DESC LIMIT ?4;"];
            if (earlierStmt) {
                MCDBBindText(earlierStmt, 1, chatJID);
                sqlite3_bind_int64(earlierStmt, 2, targetTs);
                MCDBBindText(earlierStmt, 3, msgID);
                sqlite3_bind_int64(earlierStmt, 4, (int64_t)ctxLim);
                while (sqlite3_step(earlierStmt) == SQLITE_ROW) {
                    [earlierDesc addObject:[self messageFromStmt:earlierStmt reactions:@[]]];
                }
                MCDBResetStmt(earlierStmt);
            }
        }

        NSUInteger forwardLim = (kWAMaxJumpRows > earlierDesc.count) ? (kWAMaxJumpRows - earlierDesc.count) : 1;
        NSMutableArray<WAMessage *> *forwardAsc = [NSMutableArray arrayWithCapacity:MIN(forwardLim, (NSUInteger)128)];
        sqlite3_stmt *fwdStmt = [db stmtForSlot:WAStmtLoadMsgsForwardFromComposite
                                            sql:"SELECT " WA_MSG_COLUMNS " FROM messages "
                                                "WHERE chat_jid = ?1 AND (ts_ms > ?2 OR (ts_ms = ?2 AND msg_id >= ?3)) "
                                                "ORDER BY ts_ms ASC, msg_id ASC LIMIT ?4;"];
        if (fwdStmt) {
            MCDBBindText(fwdStmt, 1, chatJID);
            sqlite3_bind_int64(fwdStmt, 2, targetTs);
            MCDBBindText(fwdStmt, 3, msgID);
            sqlite3_bind_int64(fwdStmt, 4, (int64_t)forwardLim);
            while (sqlite3_step(fwdStmt) == SQLITE_ROW) {
                [forwardAsc addObject:[self messageFromStmt:fwdStmt reactions:@[]]];
            }
            MCDBResetStmt(fwdStmt);
        }

        NSMutableArray<WAMessage *> *combined = [NSMutableArray arrayWithCapacity:earlierDesc.count + forwardAsc.count];
        for (NSInteger i = (NSInteger)earlierDesc.count - 1; i >= 0; i--) {
            WAMessage *m = earlierDesc[(NSUInteger)i];
            NSArray<WAReaction *> *rx = [self reactionsInDB:db forChat:chatJID targetMsgID:m.msgID];
            [combined addObject:(rx.count ? [m messageByUpdatingReactions:rx] : m)];
        }
        for (WAMessage *m in forwardAsc) {
            NSArray<WAReaction *> *rx = [self reactionsInDB:db forChat:chatJID targetMsgID:m.msgID];
            [combined addObject:(rx.count ? [m messageByUpdatingReactions:rx] : m)];
        }
        result = combined;
    }];
    return result;
}

- (NSArray<WAMessage *> *)loadUnreadIncomingMessagesForChat:(NSString *)chatJID limit:(NSUInteger)limit {
    if (!chatJID.length) return @[];
    __block NSArray<WAMessage *> *result = @[];
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtLoadUnreadIncoming
                                         sql:"SELECT " WA_MSG_COLUMNS " FROM messages "
                                             "WHERE chat_jid = ?1 AND from_me = 0 "
                                             "  AND kind != ?2 AND kind != ?3 "
                                             "  AND status != ?4 AND status != ?5 "
                                             "ORDER BY ts_ms DESC, msg_id DESC LIMIT ?6;"];
        if (!stmt) return;
        int64_t lim = (int64_t)(limit > 0 ? limit : 50);
        MCDBBindText(stmt, 1, chatJID);
        sqlite3_bind_int(stmt, 2, (int)WAMessageKindSystem);
        sqlite3_bind_int(stmt, 3, (int)WAMessageKindRevoked);
        sqlite3_bind_int(stmt, 4, (int)WAMessageStatusRead);
        sqlite3_bind_int(stmt, 5, (int)WAMessageStatusPlayed);
        sqlite3_bind_int64(stmt, 6, lim);

        NSMutableArray<WAMessage *> *descRows = [NSMutableArray arrayWithCapacity:MIN((NSUInteger)lim, (NSUInteger)64)];
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [descRows addObject:[self messageFromStmt:stmt reactions:@[]]];
        }
        MCDBResetStmt(stmt);

        if (descRows.count > 0) {
            NSMutableArray<WAMessage *> *asc = [NSMutableArray arrayWithCapacity:descRows.count];
            for (NSInteger i = (NSInteger)descRows.count - 1; i >= 0; i--) {
                [asc addObject:descRows[(NSUInteger)i]];
            }
            result = asc;
        }
    }];
    return result;
}

#pragma mark - Batched WAL Message Upserts

- (BOOL)upsertSingleMessageInDB:(MCDB *)db message:(WAMessage *)m isHistorySync:(BOOL)isHistorySync {
    if (!m.chatJID.length || !m.msgID.length) return NO;

    int64_t existingTsMs = 0;
    int64_t existingRowID = [self rowIDInDB:db forChat:m.chatJID msgID:m.msgID outTsMs:&existingTsMs];
    BOOL isNewMessage = (existingRowID == 0);

    // If an incoming message carries a localReqID matching an optimistic placeholder, reconcile in place.
    if (isNewMessage && m.localReqID.length) {
        int64_t optRowID = 0;
        sqlite3_stmt *findOpt = [db stmtForSlot:WAStmtFindMsgByLocalReq
                                            sql:"SELECT rowid, msg_id FROM messages WHERE local_req_id = ?1 LIMIT 1;"];
        if (findOpt) {
            MCDBBindText(findOpt, 1, m.localReqID);
            if (sqlite3_step(findOpt) == SQLITE_ROW) {
                optRowID = sqlite3_column_int64(findOpt, 0);
            }
            MCDBResetStmt(findOpt);
        }
        if (optRowID > 0) {
            sqlite3_stmt *delOpt = [db stmtForSlot:WAStmtDeleteMsgByRowID
                                               sql:"DELETE FROM messages WHERE rowid = ?1;"];
            if (delOpt) {
                sqlite3_bind_int64(delOpt, 1, optRowID);
                [db checkResult:sqlite3_step(delOpt)];
                MCDBResetStmt(delOpt);
            }
            isNewMessage = NO;
        }
    }

    sqlite3_stmt *stmt = [db stmtForSlot:WAStmtUpsertMessage
        sql:"INSERT INTO messages ("
            "  chat_jid, msg_id, sender_jid, sender_name, from_me, ts_ms, kind, status, text, caption,"
            "  reply_to_id, reply_sender_name, reply_preview,"
            "  media_type, media_mime, media_direct_path, media_key_b64, media_file_enc_sha256_b64,"
            "  media_file_sha256_b64, media_file_length, media_width, media_height, media_duration_sec,"
            "  media_file_name, media_local_path, media_waveform, edited, local_req_id,"
            "  starred, forwarded, pinned_in_chat, extra_json, media_thumb_path, media_is_animated"
            ") VALUES ("
            "  ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10,"
            "  ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18,"
            "  ?19, ?20, ?21, ?22, ?23, ?24, ?25, ?26, ?27, ?28, ?29, ?30, ?31, ?32, ?33, ?34"
            ") ON CONFLICT(chat_jid, msg_id) DO UPDATE SET "
            "  sender_jid = COALESCE(excluded.sender_jid, messages.sender_jid),"
            "  sender_name = COALESCE(excluded.sender_name, messages.sender_name),"
            "  ts_ms = CASE WHEN excluded.edited = 1 AND messages.ts_ms > 0 THEN messages.ts_ms "
            "               WHEN excluded.ts_ms > 0 THEN excluded.ts_ms ELSE messages.ts_ms END,"
            "  kind = excluded.kind,"
            "  status = CASE WHEN " WA_SQL_STATUS_RANK("excluded.status") " > " WA_SQL_STATUS_RANK("messages.status")
            "                THEN excluded.status ELSE messages.status END,"
            "  text = excluded.text,"
            "  caption = excluded.caption,"
            "  reply_to_id = COALESCE(excluded.reply_to_id, messages.reply_to_id),"
            "  reply_sender_name = COALESCE(excluded.reply_sender_name, messages.reply_sender_name),"
            "  reply_preview = COALESCE(excluded.reply_preview, messages.reply_preview),"
            "  media_type = COALESCE(excluded.media_type, messages.media_type),"
            "  media_mime = COALESCE(excluded.media_mime, messages.media_mime),"
            "  media_direct_path = COALESCE(excluded.media_direct_path, messages.media_direct_path),"
            "  media_key_b64 = COALESCE(excluded.media_key_b64, messages.media_key_b64),"
            "  media_file_enc_sha256_b64 = COALESCE(excluded.media_file_enc_sha256_b64, messages.media_file_enc_sha256_b64),"
            "  media_file_sha256_b64 = COALESCE(excluded.media_file_sha256_b64, messages.media_file_sha256_b64),"
            "  media_file_length = CASE WHEN excluded.media_file_length > 0 THEN excluded.media_file_length ELSE messages.media_file_length END,"
            "  media_width = CASE WHEN excluded.media_width > 0 THEN excluded.media_width ELSE messages.media_width END,"
            "  media_height = CASE WHEN excluded.media_height > 0 THEN excluded.media_height ELSE messages.media_height END,"
            "  media_duration_sec = CASE WHEN excluded.media_duration_sec > 0 THEN excluded.media_duration_sec ELSE messages.media_duration_sec END,"
            "  media_file_name = CASE WHEN excluded.kind = 8 THEN NULL ELSE COALESCE(excluded.media_file_name, messages.media_file_name) END,"
            "  media_local_path = COALESCE(excluded.media_local_path, messages.media_local_path),"
            "  media_waveform = COALESCE(excluded.media_waveform, messages.media_waveform),"
            "  edited = MAX(messages.edited, excluded.edited),"
            "  local_req_id = COALESCE(excluded.local_req_id, messages.local_req_id),"
            "  starred = CASE WHEN excluded.kind = 8 THEN 0 ELSE MAX(messages.starred, excluded.starred) END,"
            "  forwarded = CASE WHEN excluded.kind = 8 THEN 0 ELSE MAX(messages.forwarded, excluded.forwarded) END,"
            "  pinned_in_chat = CASE WHEN excluded.kind = 8 THEN 0 ELSE MAX(messages.pinned_in_chat, excluded.pinned_in_chat) END,"
            "  extra_json = CASE WHEN excluded.kind = 8 THEN NULL ELSE COALESCE(excluded.extra_json, messages.extra_json) END,"
            "  media_thumb_path = CASE WHEN excluded.kind = 8 THEN NULL ELSE COALESCE(excluded.media_thumb_path, messages.media_thumb_path) END,"
            "  media_is_animated = CASE WHEN excluded.kind = 8 THEN 0 ELSE MAX(messages.media_is_animated, excluded.media_is_animated) END;"];
    if (!stmt) return NO;

    BOOL isRevoked = (m.kind == WAMessageKindRevoked);
    WAMediaDescriptor *med = isRevoked ? nil : m.media;
    NSString *thumbPath = isRevoked ? nil : m.effectiveThumbPath;
    MCDBBindText(stmt, 1, m.chatJID);
    MCDBBindText(stmt, 2, m.msgID);
    MCDBBindOptText(stmt, 3, m.senderJID);
    MCDBBindOptText(stmt, 4, m.senderName);
    sqlite3_bind_int(stmt, 5, m.fromMe ? 1 : 0);
    sqlite3_bind_int64(stmt, 6, m.timestampMs);
    sqlite3_bind_int(stmt, 7, (int)m.kind);
    sqlite3_bind_int(stmt, 8, (int)m.status);
    MCDBBindOptText(stmt, 9, isRevoked ? nil : m.text);
    MCDBBindOptText(stmt, 10, isRevoked ? nil : m.caption);
    MCDBBindOptText(stmt, 11, isRevoked ? nil : m.replyToID);
    MCDBBindOptText(stmt, 12, isRevoked ? nil : m.replySenderName);
    MCDBBindOptText(stmt, 13, isRevoked ? nil : m.replyPreview);
    MCDBBindOptText(stmt, 14, med.mediaType);
    MCDBBindOptText(stmt, 15, med.mimeType);
    MCDBBindOptText(stmt, 16, med.directPath);
    MCDBBindOptText(stmt, 17, med.mediaKeyB64);
    MCDBBindOptText(stmt, 18, med.fileEncSha256B64);
    MCDBBindOptText(stmt, 19, med.fileSha256B64);
    sqlite3_bind_int64(stmt, 20, (int64_t)med.fileLength);
    sqlite3_bind_int(stmt, 21, med.width);
    sqlite3_bind_int(stmt, 22, med.height);
    sqlite3_bind_int(stmt, 23, med.durationSec);
    MCDBBindOptText(stmt, 24, med.fileName);
    MCDBBindOptText(stmt, 25, med.localPath);
    MCDBBindOptBlob(stmt, 26, med.waveformData);
    sqlite3_bind_int(stmt, 27, (!isRevoked && m.edited) ? 1 : 0);
    MCDBBindOptText(stmt, 28, isRevoked ? nil : m.localReqID);
    sqlite3_bind_int(stmt, 29, (!isRevoked && m.starred) ? 1 : 0);
    sqlite3_bind_int(stmt, 30, (!isRevoked && m.forwarded) ? 1 : 0);
    sqlite3_bind_int(stmt, 31, (!isRevoked && m.pinnedInChat) ? 1 : 0);
    MCDBBindOptText(stmt, 32, isRevoked ? nil : m.extraJSON);
    MCDBBindOptText(stmt, 33, thumbPath);
    sqlite3_bind_int(stmt, 34, (!isRevoked && med.isAnimated) ? 1 : 0);

    int stepRc = sqlite3_step(stmt);
    MCDBResetStmt(stmt);
    if (![db checkResult:stepRc]) {
        return NO;
    }

    if (m.kind == WAMessageKindSticker && !isRevoked) {
        WAStickerItem *stickerItem = WAStickerItemFromMessage(m);
        if (stickerItem) {
            [self upsertStickerInDB:db sticker:stickerItem preserveFavorite:YES];
        }
    }

    if (m.reactions.count && !isRevoked) {
        sqlite3_stmt *rxStmt = [db stmtForSlot:WAStmtUpsertReaction
            sql:"INSERT INTO reactions (chat_jid, target_msg_id, sender_jid, emoji, ts_ms) "
                "VALUES (?1, ?2, ?3, ?4, ?5) "
                "ON CONFLICT(chat_jid, target_msg_id, sender_jid) DO UPDATE SET "
                "  emoji = excluded.emoji, ts_ms = excluded.ts_ms;"];
        if (rxStmt) {
            for (WAReaction *rx in m.reactions) {
                if (!rx.emoji.length || !rx.senderJID.length) continue;
                MCDBResetStmt(rxStmt);
                MCDBBindText(rxStmt, 1, m.chatJID);
                MCDBBindText(rxStmt, 2, m.msgID);
                MCDBBindText(rxStmt, 3, rx.senderJID);
                MCDBBindText(rxStmt, 4, rx.emoji);
                sqlite3_bind_int64(rxStmt, 5, rx.timestampMs);
                [db checkResult:sqlite3_step(rxStmt)];
            }
            MCDBResetStmt(rxStmt);
        }
    }

    [self ensureChatRowInDB:db chatJID:m.chatJID fallbackName:(!m.fromMe ? m.senderName : nil)];

    int64_t prevLastTs = 0;
    NSString *prevLastID = nil;
    sqlite3_stmt *chatQuery = [db stmtForSlot:WAStmtChatLastMsgMeta
                                          sql:"SELECT last_msg_ts, last_msg_id FROM chats WHERE jid = ?1;"];
    if (chatQuery) {
        MCDBBindText(chatQuery, 1, m.chatJID);
        if (sqlite3_step(chatQuery) == SQLITE_ROW) {
            prevLastTs = sqlite3_column_int64(chatQuery, 0);
            prevLastID = MCDBColString(chatQuery, 1);
        }
        MCDBResetStmt(chatQuery);
    }

    int64_t effectiveTsMs = (m.edited && existingTsMs > 0) ? existingTsMs : m.timestampMs;
    BOOL shouldIncUnread = (!isHistorySync && isNewMessage && !m.fromMe &&
                            m.kind != WAMessageKindSystem && m.kind != WAMessageKindRevoked &&
                            m.status != WAMessageStatusRead && m.status != WAMessageStatusPlayed);
    BOOL shouldUpdateLast = (effectiveTsMs >= prevLastTs || !prevLastID.length || [prevLastID isEqualToString:m.msgID]);

    if (shouldUpdateLast) {
        NSString *lastSenderName = (!m.fromMe && WAIsGroupJID(m.chatJID) && m.senderName.length)
            ? m.senderName
            : nil;
        sqlite3_stmt *updChat = [db stmtForSlot:WAStmtUpdateChatLastMsg
            sql:"UPDATE chats SET "
                "  last_msg_id = ?1, last_msg_preview = ?2, last_msg_ts = ?3, "
                "  last_msg_from_me = ?4, "
                "  last_msg_status = CASE WHEN last_msg_id = ?1 AND "
                                     WA_SQL_STATUS_RANK("last_msg_status") " > " WA_SQL_STATUS_RANK("?5")
                "                    THEN last_msg_status ELSE ?5 END, "
                "  last_msg_sender_name = ?6, "
                "  last_msg_kind = ?7, "
                "  unread_count = unread_count + ?8 "
                "WHERE jid = ?9;"];
        if (updChat) {
            MCDBBindText(updChat, 1, m.msgID);
            MCDBBindText(updChat, 2, m.displayPreviewText);
            sqlite3_bind_int64(updChat, 3, effectiveTsMs);
            sqlite3_bind_int(updChat, 4, m.fromMe ? 1 : 0);
            sqlite3_bind_int(updChat, 5, (int)m.status);
            MCDBBindOptText(updChat, 6, lastSenderName);
            sqlite3_bind_int(updChat, 7, (int)m.kind);
            sqlite3_bind_int(updChat, 8, shouldIncUnread ? 1 : 0);
            MCDBBindText(updChat, 9, m.chatJID);
            [db checkResult:sqlite3_step(updChat)];
            MCDBResetStmt(updChat);
        }
    } else if (shouldIncUnread) {
        sqlite3_stmt *incStmt = [db stmtForSlot:WAStmtIncChatUnread
                                            sql:"UPDATE chats SET unread_count = unread_count + 1 WHERE jid = ?1;"];
        if (incStmt) {
            MCDBBindText(incStmt, 1, m.chatJID);
            [db checkResult:sqlite3_step(incStmt)];
            MCDBResetStmt(incStmt);
        }
    }
    return isNewMessage;
}

- (NSSet<NSString *> *)upsertMessages:(NSArray<WAMessage *> *)messages
                        isHistorySync:(BOOL)isHistorySync {
    if (!messages.count) return [NSSet set];
    NSMutableSet<NSString *> *newKeys = [NSMutableSet setWithCapacity:messages.count];
    [_db transaction:^(MCDB *db) {
        for (WAMessage *m in messages) {
            if ([self upsertSingleMessageInDB:db message:m isHistorySync:isHistorySync]) {
                [newKeys addObject:WACompositeMessageKey(m.chatJID, m.msgID)];
            }
        }
    }];
    return newKeys;
}

#pragma mark - Optimistic Send & Server Reconciliation

- (void)insertOptimisticMessage:(WAMessage *)message {
    if (!message.chatJID.length || !message.msgID.length) return;
    [_db transaction:^(MCDB *db) {
        [self upsertSingleMessageInDB:db message:message isHistorySync:NO];
    }];
}

- (WAMessage *)reconcileOptimisticRequestID:(NSString *)reqID
                            withServerMsgID:(NSString *)msgID
                                timestampMs:(int64_t)tsMs
                                     status:(WAMessageStatus)status {
    return [self reconcileOptimisticRequestID:reqID
                              withServerMsgID:msgID
                                  timestampMs:tsMs
                                       status:status
                                  mediaUpload:nil
                                  outOldMsgID:NULL];
}

- (WAMessage *)reconcileOptimisticRequestID:(NSString *)reqID
                            withServerMsgID:(NSString *)msgID
                                timestampMs:(int64_t)tsMs
                                     status:(WAMessageStatus)status
                                mediaUpload:(WAMediaDescriptor *)mediaUpload
                                outOldMsgID:(NSString * _Nullable * _Nullable)outOldMsgID {
    if (outOldMsgID) *outOldMsgID = nil;
    if (!reqID.length || !msgID.length) return nil;

    __block WAMessage *reconciled = nil;
    __block NSString *capturedOldMsgID = nil;

    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *findStmt = [db stmtForSlot:WAStmtReconcileFindOpt
            sql:"SELECT rowid, " WA_MSG_COLUMNS " FROM messages WHERE local_req_id = ?1 LIMIT 1;"];
        if (!findStmt) return;
        MCDBBindText(findStmt, 1, reqID);
        if (sqlite3_step(findStmt) != SQLITE_ROW) {
            MCDBResetStmt(findStmt);
            return;
        }

        int64_t optRowID = sqlite3_column_int64(findStmt, 0);
        NSString *chatJID = MCDBColString(findStmt, 1) ?: @"";
        NSString *oldMsgID = MCDBColString(findStmt, 2) ?: @"";
        capturedOldMsgID = oldMsgID;
        NSString *senderJID = MCDBColString(findStmt, 3);
        NSString *senderName = MCDBColString(findStmt, 4);
        BOOL fromMe = sqlite3_column_int(findStmt, 5) != 0;
        int64_t oldTs = sqlite3_column_int64(findStmt, 6);
        int64_t finalTs = tsMs > 0 ? tsMs : oldTs;
        WAMessageKind kind = (WAMessageKind)sqlite3_column_int(findStmt, 7);
        WAMessageStatus oldStatus = (WAMessageStatus)sqlite3_column_int(findStmt, 8);
        NSString *text = MCDBColString(findStmt, 9);
        NSString *caption = MCDBColString(findStmt, 10);
        NSString *replyToID = MCDBColString(findStmt, 11);
        NSString *replySender = MCDBColString(findStmt, 12);
        NSString *replyPreview = MCDBColString(findStmt, 13);
        NSString *mediaType = MCDBColString(findStmt, 14);
        NSString *mediaMime = MCDBColString(findStmt, 15);
        NSString *mediaDirectPath = MCDBColString(findStmt, 16);
        NSString *mediaKey = MCDBColString(findStmt, 17);
        NSString *mediaEncSha = MCDBColString(findStmt, 18);
        NSString *mediaSha = MCDBColString(findStmt, 19);
        uint64_t mediaLen = (uint64_t)MAX((int64_t)0, sqlite3_column_int64(findStmt, 20));
        int32_t mediaW = sqlite3_column_int(findStmt, 21);
        int32_t mediaH = sqlite3_column_int(findStmt, 22);
        int32_t mediaDur = sqlite3_column_int(findStmt, 23);
        NSString *mediaFileName = MCDBColString(findStmt, 24);
        NSString *mediaLocalPath = MCDBColString(findStmt, 25);
        NSData *mediaWaveform = MCDBColBlob(findStmt, 26);
        BOOL edited = sqlite3_column_int(findStmt, 27) != 0;
        BOOL starred = sqlite3_column_int(findStmt, 29) != 0;
        BOOL forwarded = sqlite3_column_int(findStmt, 30) != 0;
        BOOL pinnedInChat = sqlite3_column_int(findStmt, 31) != 0;
        NSString *extraJSON = MCDBColString(findStmt, 32);
        NSString *mediaThumbPath = MCDBColString(findStmt, 33);
        BOOL mediaIsAnimated = sqlite3_column_int(findStmt, 34) != 0;
        MCDBResetStmt(findStmt);

        NSString *upDirectPath = mediaUpload.directPath.length ? mediaUpload.directPath : nil;
        NSString *upMediaKey = mediaUpload.mediaKeyB64.length ? mediaUpload.mediaKeyB64 : nil;
        NSString *upEncSha = mediaUpload.fileEncSha256B64.length ? mediaUpload.fileEncSha256B64 : nil;
        NSString *upSha = mediaUpload.fileSha256B64.length ? mediaUpload.fileSha256B64 : nil;
        uint64_t upLen = mediaUpload.fileLength;

        if (upDirectPath) mediaDirectPath = upDirectPath;
        if (upMediaKey) mediaKey = upMediaKey;
        if (upEncSha) mediaEncSha = upEncSha;
        if (upSha) mediaSha = upSha;
        if (upLen > 0) mediaLen = upLen;

        WAMessageStatus effectiveStatus = (WAStatusRank(status) > WAStatusRank(oldStatus)) ? status : oldStatus;

        int64_t serverRowID = [self rowIDInDB:db forChat:chatJID msgID:msgID outTsMs:NULL];
        if (serverRowID > 0 && serverRowID != optRowID) {
            sqlite3_stmt *srvSt = [db stmtForSlot:WAStmtMsgStatusByRowID
                                              sql:"SELECT status FROM messages WHERE rowid = ?1;"];
            if (srvSt) {
                sqlite3_bind_int64(srvSt, 1, serverRowID);
                if (sqlite3_step(srvSt) == SQLITE_ROW) {
                    WAMessageStatus srvStatus = (WAMessageStatus)sqlite3_column_int(srvSt, 0);
                    if (WAStatusRank(srvStatus) > WAStatusRank(effectiveStatus)) {
                        effectiveStatus = srvStatus;
                    }
                }
                MCDBResetStmt(srvSt);
            }

            // Server echo already inserted (chat_jid, msgID); delete placeholder (trigger cleans FTS) and merge metadata.
            sqlite3_stmt *delStmt = [db stmtForSlot:WAStmtDeleteMsgByRowID
                                                sql:"DELETE FROM messages WHERE rowid = ?1;"];
            if (delStmt) {
                sqlite3_bind_int64(delStmt, 1, optRowID);
                [db checkResult:sqlite3_step(delStmt)];
                MCDBResetStmt(delStmt);
            }

            sqlite3_stmt *updSrv = [db stmtForSlot:WAStmtReconcileUpdateServerRow
                sql:"UPDATE messages SET "
                    "  status = CASE WHEN " WA_SQL_STATUS_RANK("?1") " > " WA_SQL_STATUS_RANK("status") " THEN ?1 ELSE status END, "
                    "  media_local_path = COALESCE(media_local_path, ?2), "
                    "  media_direct_path = COALESCE(media_direct_path, ?3), "
                    "  media_key_b64 = COALESCE(media_key_b64, ?4), "
                    "  media_file_enc_sha256_b64 = COALESCE(media_file_enc_sha256_b64, ?5), "
                    "  media_file_sha256_b64 = COALESCE(media_file_sha256_b64, ?6), "
                    "  media_file_length = CASE WHEN media_file_length > 0 THEN media_file_length ELSE ?7 END, "
                    "  media_width = CASE WHEN media_width > 0 THEN media_width ELSE ?8 END, "
                    "  media_height = CASE WHEN media_height > 0 THEN media_height ELSE ?9 END, "
                    "  media_mime = COALESCE(media_mime, ?10), "
                    "  media_file_name = COALESCE(media_file_name, ?11), "
                    "  forwarded = MAX(forwarded, ?12) "
                    "WHERE rowid = ?13;"];
            if (updSrv) {
                sqlite3_bind_int(updSrv, 1, (int)effectiveStatus);
                MCDBBindOptText(updSrv, 2, mediaLocalPath);
                MCDBBindOptText(updSrv, 3, upDirectPath);
                MCDBBindOptText(updSrv, 4, upMediaKey);
                MCDBBindOptText(updSrv, 5, upEncSha);
                MCDBBindOptText(updSrv, 6, upSha);
                sqlite3_bind_int64(updSrv, 7, (int64_t)(upLen > 0 ? upLen : mediaLen));
                sqlite3_bind_int(updSrv, 8, mediaW);
                sqlite3_bind_int(updSrv, 9, mediaH);
                MCDBBindOptText(updSrv, 10, mediaMime);
                MCDBBindOptText(updSrv, 11, mediaFileName);
                sqlite3_bind_int(updSrv, 12, forwarded ? 1 : 0);
                sqlite3_bind_int64(updSrv, 13, serverRowID);
                [db checkResult:sqlite3_step(updSrv)];
                MCDBResetStmt(updSrv);
            }
        } else {
            sqlite3_stmt *updStmt = [db stmtForSlot:WAStmtReconcileUpdateOptRow
                sql:"UPDATE messages SET "
                    "  msg_id = ?1, ts_ms = ?2, "
                    "  status = CASE WHEN " WA_SQL_STATUS_RANK("?3") " > " WA_SQL_STATUS_RANK("status") " THEN ?3 ELSE status END, "
                    "  media_direct_path = COALESCE(?4, media_direct_path), "
                    "  media_key_b64 = COALESCE(?5, media_key_b64), "
                    "  media_file_enc_sha256_b64 = COALESCE(?6, media_file_enc_sha256_b64), "
                    "  media_file_sha256_b64 = COALESCE(?7, media_file_sha256_b64), "
                    "  media_file_length = CASE WHEN ?8 > 0 THEN ?8 ELSE media_file_length END, "
                    "  local_req_id = NULL "
                    "WHERE rowid = ?9;"];
            if (updStmt) {
                MCDBBindText(updStmt, 1, msgID);
                sqlite3_bind_int64(updStmt, 2, finalTs);
                sqlite3_bind_int(updStmt, 3, (int)effectiveStatus);
                MCDBBindOptText(updStmt, 4, upDirectPath);
                MCDBBindOptText(updStmt, 5, upMediaKey);
                MCDBBindOptText(updStmt, 6, upEncSha);
                MCDBBindOptText(updStmt, 7, upSha);
                sqlite3_bind_int64(updStmt, 8, (int64_t)upLen);
                sqlite3_bind_int64(updStmt, 9, optRowID);
                [db checkResult:sqlite3_step(updStmt)];
                MCDBResetStmt(updStmt);
            }
        }

        WAMediaDescriptor *media = nil;
        if (mediaType.length || mediaMime.length || mediaDirectPath.length || mediaLocalPath.length || mediaFileName.length) {
            media = [[WAMediaDescriptor alloc] initWithMediaType:mediaType ?: WAMessageKindToString(kind)
                                                        mimeType:mediaMime
                                                      directPath:mediaDirectPath
                                                     mediaKeyB64:mediaKey
                                                fileEncSha256B64:mediaEncSha
                                                   fileSha256B64:mediaSha
                                                      fileLength:mediaLen
                                                           width:mediaW
                                                          height:mediaH
                                                     durationSec:mediaDur
                                                        fileName:mediaFileName
                                                       localPath:mediaLocalPath
                                                    waveformData:mediaWaveform
                                                      isAnimated:mediaIsAnimated
                                                       thumbPath:mediaThumbPath];
        }
        NSArray<WAReaction *> *rx = [self reactionsInDB:db forChat:chatJID targetMsgID:msgID];
        reconciled = [[WAMessage alloc] initWithMsgID:msgID
                                              chatJID:chatJID
                                            senderJID:senderJID
                                           senderName:senderName
                                               fromMe:fromMe
                                          timestampMs:finalTs
                                                 kind:kind
                                               status:effectiveStatus
                                                 text:text
                                              caption:caption
                                            replyToID:replyToID
                                      replySenderName:replySender
                                         replyPreview:replyPreview
                                                media:media
                                            reactions:rx
                                               edited:edited
                                              starred:starred
                                            forwarded:forwarded
                                         pinnedInChat:pinnedInChat
                                           localReqID:nil
                                            extraJSON:extraJSON
                                            thumbPath:mediaThumbPath];
        if (kind == WAMessageKindSticker && reconciled) {
            WAStickerItem *stickerItem = WAStickerItemFromMessage(reconciled);
            if (stickerItem) {
                [self upsertStickerInDB:db sticker:stickerItem preserveFavorite:YES];
            }
        }

        sqlite3_stmt *updChat = [db stmtForSlot:WAStmtReconcileUpdateChat
            sql:"UPDATE chats SET last_msg_id = ?1, last_msg_ts = MAX(last_msg_ts, ?2), "
                "  last_msg_status = CASE WHEN " WA_SQL_STATUS_RANK("?3") " > " WA_SQL_STATUS_RANK("last_msg_status")
                "                    THEN ?3 ELSE last_msg_status END "
                "WHERE jid = ?4 AND (last_msg_id = ?5 OR last_msg_id = ?1);"];
        if (updChat) {
            MCDBBindText(updChat, 1, msgID);
            sqlite3_bind_int64(updChat, 2, finalTs);
            sqlite3_bind_int(updChat, 3, (int)effectiveStatus);
            MCDBBindText(updChat, 4, chatJID);
            MCDBBindText(updChat, 5, oldMsgID);
            [db checkResult:sqlite3_step(updChat)];
            MCDBResetStmt(updChat);
        }
    }];

    if (outOldMsgID) *outOldMsgID = capturedOldMsgID;
    return reconciled;
}

#pragma mark - Receipts, Reactions, Revocations, Local Delete & Media Path

- (void)applyReceiptForChat:(NSString *)chatJID
                     msgIDs:(NSArray<NSString *> *)msgIDs
                     status:(WAMessageStatus)status {
    if (!chatJID.length || !msgIDs.count) return;
    int newRank = WAStatusRank(status);
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *selStmt = [db stmtForSlot:WAStmtReceiptSelectStatus
                                            sql:"SELECT status FROM messages WHERE chat_jid = ?1 AND msg_id = ?2;"];
        sqlite3_stmt *updMsg = [db stmtForSlot:WAStmtReceiptUpdateMsg
                                           sql:"UPDATE messages SET status = ?1 WHERE chat_jid = ?2 AND msg_id = ?3;"];
        sqlite3_stmt *updChat = [db stmtForSlot:WAStmtReceiptUpdateChat
            sql:"UPDATE chats SET "
                "  last_msg_status = CASE WHEN " WA_SQL_STATUS_RANK("?1") " > " WA_SQL_STATUS_RANK("last_msg_status")
                "                    THEN ?1 ELSE last_msg_status END "
                "WHERE jid = ?2 AND last_msg_id = ?3;"];
        if (!selStmt || !updMsg || !updChat) {
            MCDBResetStmt(selStmt);
            MCDBResetStmt(updMsg);
            MCDBResetStmt(updChat);
            return;
        }

        for (NSString *mid in msgIDs) {
            if (!mid.length) continue;
            MCDBResetStmt(selStmt);
            MCDBBindText(selStmt, 1, chatJID);
            MCDBBindText(selStmt, 2, mid);
            BOOL shouldUpdate = YES;
            if (sqlite3_step(selStmt) == SQLITE_ROW) {
                WAMessageStatus cur = (WAMessageStatus)sqlite3_column_int(selStmt, 0);
                if (WAStatusRank(cur) >= newRank) {
                    shouldUpdate = NO;
                }
            }
            MCDBResetStmt(selStmt);
            if (!shouldUpdate) continue;

            MCDBResetStmt(updMsg);
            sqlite3_bind_int(updMsg, 1, (int)status);
            MCDBBindText(updMsg, 2, chatJID);
            MCDBBindText(updMsg, 3, mid);
            [db checkResult:sqlite3_step(updMsg)];
            MCDBResetStmt(updMsg);

            MCDBResetStmt(updChat);
            sqlite3_bind_int(updChat, 1, (int)status);
            MCDBBindText(updChat, 2, chatJID);
            MCDBBindText(updChat, 3, mid);
            [db checkResult:sqlite3_step(updChat)];
            MCDBResetStmt(updChat);
        }
    }];
}

- (NSArray<WAReaction *> *)applyReaction:(WAReaction *)reaction
                                 chatJID:(NSString *)chatJID
                             targetMsgID:(NSString *)targetMsgID {
    if (!chatJID.length || !targetMsgID.length || !reaction.senderJID.length) return @[];
    __block NSArray<WAReaction *> *updated = @[];
    [_db transaction:^(MCDB *db) {
        if (!reaction.emoji.length) {
            sqlite3_stmt *delStmt = [db stmtForSlot:WAStmtDeleteReaction
                sql:"DELETE FROM reactions WHERE chat_jid = ?1 AND target_msg_id = ?2 AND sender_jid = ?3;"];
            if (delStmt) {
                MCDBBindText(delStmt, 1, chatJID);
                MCDBBindText(delStmt, 2, targetMsgID);
                MCDBBindText(delStmt, 3, reaction.senderJID);
                [db checkResult:sqlite3_step(delStmt)];
                MCDBResetStmt(delStmt);
            }
        } else {
            sqlite3_stmt *insStmt = [db stmtForSlot:WAStmtUpsertReaction
                sql:"INSERT INTO reactions (chat_jid, target_msg_id, sender_jid, emoji, ts_ms) "
                    "VALUES (?1, ?2, ?3, ?4, ?5) "
                    "ON CONFLICT(chat_jid, target_msg_id, sender_jid) DO UPDATE SET "
                    "  emoji = excluded.emoji, ts_ms = excluded.ts_ms;"];
            if (insStmt) {
                MCDBBindText(insStmt, 1, chatJID);
                MCDBBindText(insStmt, 2, targetMsgID);
                MCDBBindText(insStmt, 3, reaction.senderJID);
                MCDBBindText(insStmt, 4, reaction.emoji);
                sqlite3_bind_int64(insStmt, 5, reaction.timestampMs);
                [db checkResult:sqlite3_step(insStmt)];
                MCDBResetStmt(insStmt);
            }
        }
        updated = [self reactionsInDB:db forChat:chatJID targetMsgID:targetMsgID];
    }];
    return updated;
}

- (void)revokeMessageInChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    __block NSString *oldMediaPath = nil;
    BOOL committed = [_db transaction:^(MCDB *db) {
        sqlite3_stmt *selMedia = [db stmtForSlot:WAStmtSelectMsgMediaPath
            sql:"SELECT media_local_path FROM messages WHERE chat_jid = ?1 AND msg_id = ?2;"];
        if (selMedia) {
            MCDBBindText(selMedia, 1, chatJID);
            MCDBBindText(selMedia, 2, msgID);
            if (sqlite3_step(selMedia) == SQLITE_ROW) {
                oldMediaPath = MCDBColString(selMedia, 0);
            }
            MCDBResetStmt(selMedia);
        }

        // Clearing text/caption/media_file_name automatically strips FTS5 entries via messages_au trigger.
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtRevokeMsg
            sql:"UPDATE messages SET "
                "  kind = ?1, text = NULL, caption = NULL, "
                "  reply_to_id = NULL, reply_sender_name = NULL, reply_preview = NULL, "
                "  media_type = NULL, media_mime = NULL, media_direct_path = NULL, "
                "  media_key_b64 = NULL, media_file_enc_sha256_b64 = NULL, media_file_sha256_b64 = NULL, "
                "  media_file_length = 0, media_width = 0, media_height = 0, media_duration_sec = 0, "
                "  media_file_name = NULL, media_local_path = NULL, media_waveform = NULL, "
                "  edited = 0, local_req_id = NULL, starred = 0, forwarded = 0, pinned_in_chat = 0, "
                "  extra_json = NULL, media_thumb_path = NULL, media_is_animated = 0 "
                "WHERE chat_jid = ?2 AND msg_id = ?3;"];
        if (stmt) {
            sqlite3_bind_int(stmt, 1, (int)WAMessageKindRevoked);
            MCDBBindText(stmt, 2, chatJID);
            MCDBBindText(stmt, 3, msgID);
            [db checkResult:sqlite3_step(stmt)];
            MCDBResetStmt(stmt);
        }

        sqlite3_stmt *delRx = [db stmtForSlot:WAStmtDeleteMsgReactions
            sql:"DELETE FROM reactions WHERE chat_jid = ?1 AND target_msg_id = ?2;"];
        if (delRx) {
            MCDBBindText(delRx, 1, chatJID);
            MCDBBindText(delRx, 2, msgID);
            [db checkResult:sqlite3_step(delRx)];
            MCDBResetStmt(delRx);
        }

        sqlite3_stmt *updChat = [db stmtForSlot:WAStmtRevokeUpdateChat
            sql:"UPDATE chats SET last_msg_preview = 'This message was deleted', last_msg_kind = 8 "
                "WHERE jid = ?1 AND last_msg_id = ?2;"];
        if (updChat) {
            MCDBBindText(updChat, 1, chatJID);
            MCDBBindText(updChat, 2, msgID);
            [db checkResult:sqlite3_step(updChat)];
            MCDBResetStmt(updChat);
        }
    }];
    if (committed && oldMediaPath.length) {
        [self unlinkManagedMediaPathIfSafe:oldMediaPath];
    }
}

- (void)deleteMessageLocallyInChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    __block NSString *oldMediaPath = nil;
    BOOL committed = [_db transaction:^(MCDB *db) {
        sqlite3_stmt *selMedia = [db stmtForSlot:WAStmtSelectMsgMediaPath
            sql:"SELECT media_local_path FROM messages WHERE chat_jid = ?1 AND msg_id = ?2;"];
        if (selMedia) {
            MCDBBindText(selMedia, 1, chatJID);
            MCDBBindText(selMedia, 2, msgID);
            if (sqlite3_step(selMedia) == SQLITE_ROW) {
                oldMediaPath = MCDBColString(selMedia, 0);
            }
            MCDBResetStmt(selMedia);
        }

        sqlite3_stmt *delMsg = [db stmtForSlot:WAStmtDeleteMsgByKey
            sql:"DELETE FROM messages WHERE chat_jid = ?1 AND msg_id = ?2;"];
        if (delMsg) {
            MCDBBindText(delMsg, 1, chatJID);
            MCDBBindText(delMsg, 2, msgID);
            [db checkResult:sqlite3_step(delMsg)];
            MCDBResetStmt(delMsg);
        }

        sqlite3_stmt *delRx = [db stmtForSlot:WAStmtDeleteMsgReactions
            sql:"DELETE FROM reactions WHERE chat_jid = ?1 AND target_msg_id = ?2;"];
        if (delRx) {
            MCDBBindText(delRx, 1, chatJID);
            MCDBBindText(delRx, 2, msgID);
            [db checkResult:sqlite3_step(delRx)];
            MCDBResetStmt(delRx);
        }

        WAMessage *newest = nil;
        sqlite3_stmt *selNewest = [db stmtForSlot:WAStmtSelectNewestMsgInChat
            sql:"SELECT " WA_MSG_COLUMNS " FROM messages "
                "WHERE chat_jid = ?1 ORDER BY ts_ms DESC, msg_id DESC LIMIT 1;"];
        if (selNewest) {
            MCDBBindText(selNewest, 1, chatJID);
            if (sqlite3_step(selNewest) == SQLITE_ROW) {
                newest = [self messageFromStmt:selNewest reactions:@[]];
            }
            MCDBResetStmt(selNewest);
        }

        sqlite3_stmt *updChat = [db stmtForSlot:WAStmtResetChatLastMsg
            sql:"UPDATE chats SET "
                "  last_msg_id = ?1, last_msg_preview = ?2, last_msg_ts = ?3, "
                "  last_msg_from_me = ?4, last_msg_status = ?5, "
                "  last_msg_sender_name = ?6, last_msg_kind = ?7 "
                "WHERE jid = ?8;"];
        if (updChat) {
            if (newest) {
                NSString *senderName = (!newest.fromMe && WAIsGroupJID(chatJID) && newest.senderName.length)
                    ? newest.senderName
                    : nil;
                MCDBBindText(updChat, 1, newest.msgID);
                MCDBBindText(updChat, 2, newest.displayPreviewText);
                sqlite3_bind_int64(updChat, 3, newest.timestampMs);
                sqlite3_bind_int(updChat, 4, newest.fromMe ? 1 : 0);
                sqlite3_bind_int(updChat, 5, (int)newest.status);
                MCDBBindOptText(updChat, 6, senderName);
                sqlite3_bind_int(updChat, 7, (int)newest.kind);
            } else {
                sqlite3_bind_null(updChat, 1);
                sqlite3_bind_null(updChat, 2);
                sqlite3_bind_int64(updChat, 3, 0);
                sqlite3_bind_int(updChat, 4, 0);
                sqlite3_bind_int(updChat, 5, 0);
                sqlite3_bind_null(updChat, 6);
                sqlite3_bind_int(updChat, 7, 0);
            }
            MCDBBindText(updChat, 8, chatJID);
            [db checkResult:sqlite3_step(updChat)];
            MCDBResetStmt(updChat);
        }
    }];
    if (committed && oldMediaPath.length) {
        [self unlinkManagedMediaPathIfSafe:oldMediaPath];
    }
}

- (void)setMessageMediaLocalPath:(NSString *)localPath forChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetMsgMediaLocalPath
            sql:"UPDATE messages SET media_local_path = ?1 WHERE chat_jid = ?2 AND msg_id = ?3;"];
        if (!stmt) return;
        MCDBBindOptText(stmt, 1, localPath);
        MCDBBindText(stmt, 2, chatJID);
        MCDBBindText(stmt, 3, msgID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);

        if (localPath.length) {
            sqlite3_stmt *syncSt = [db stmtForSlot:WAStmtSyncStickerPathForMsg
                sql:"UPDATE stickers SET local_path = ?1 "
                    "WHERE sticker_id IN ("
                    "  SELECT COALESCE(NULLIF(media_file_enc_sha256_b64, ''), NULLIF(media_file_sha256_b64, ''), msg_id) "
                    "  FROM messages WHERE chat_jid = ?2 AND msg_id = ?3 AND kind = 5"
                    ");"];
            if (syncSt) {
                MCDBBindText(syncSt, 1, localPath);
                MCDBBindText(syncSt, 2, chatJID);
                MCDBBindText(syncSt, 3, msgID);
                [db checkResult:sqlite3_step(syncSt)];
                MCDBResetStmt(syncSt);
            }
        }
    }];
}

@end
