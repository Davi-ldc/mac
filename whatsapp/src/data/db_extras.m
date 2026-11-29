// Favorites, starring, pinning, edits, media/starred/community queries, global & in-chat search, calls, and statuses.
#import "data/db_internal.h"

@implementation WADatabase (Extras)

#pragma mark - Favorites, Starring, Pinning & Message Edits

- (void)setChat:(NSString *)chatJID favorite:(BOOL)favorite {
    if (!chatJID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetChatFavorite
                                         sql:"UPDATE chats SET favorite = ?1 WHERE jid = ?2;"];
        if (!stmt) return;
        sqlite3_bind_int(stmt, 1, favorite ? 1 : 0);
        MCDBBindText(stmt, 2, chatJID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (void)setMessageStarred:(BOOL)starred forChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetMsgStarred
            sql:"UPDATE messages SET starred = ?1 WHERE chat_jid = ?2 AND msg_id = ?3;"];
        if (!stmt) return;
        sqlite3_bind_int(stmt, 1, starred ? 1 : 0);
        MCDBBindText(stmt, 2, chatJID);
        MCDBBindText(stmt, 3, msgID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (void)setMessagePinned:(BOOL)pinned forChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetMsgPinned
            sql:"UPDATE messages SET pinned_in_chat = ?1 WHERE chat_jid = ?2 AND msg_id = ?3;"];
        if (!stmt) return;
        sqlite3_bind_int(stmt, 1, pinned ? 1 : 0);
        MCDBBindText(stmt, 2, chatJID);
        MCDBBindText(stmt, 3, msgID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (void)editMessageText:(NSString *)newText forChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *updMsg = [db stmtForSlot:WAStmtEditMsgText
            sql:"UPDATE messages SET text = ?1, edited = 1 WHERE chat_jid = ?2 AND msg_id = ?3;"];
        if (updMsg) {
            MCDBBindText(updMsg, 1, newText);
            MCDBBindText(updMsg, 2, chatJID);
            MCDBBindText(updMsg, 3, msgID);
            [db checkResult:sqlite3_step(updMsg)];
            MCDBResetStmt(updMsg);
        }

        sqlite3_stmt *updChat = [db stmtForSlot:WAStmtEditChatLastPreview
            sql:"UPDATE chats SET last_msg_preview = ?1 WHERE jid = ?2 AND last_msg_id = ?3;"];
        if (updChat) {
            MCDBBindText(updChat, 1, newText);
            MCDBBindText(updChat, 2, chatJID);
            MCDBBindText(updChat, 3, msgID);
            [db checkResult:sqlite3_step(updChat)];
            MCDBResetStmt(updChat);
        }
    }];
}

#pragma mark - Starred, Media, Community & Count Queries

- (NSArray<WAMessage *> *)_attachReactionsInDB:(MCDB *)db toMessages:(NSArray<WAMessage *> *)raw {
    if (!raw.count) return @[];
    NSMutableArray<WAMessage *> *out = [NSMutableArray arrayWithCapacity:raw.count];
    for (WAMessage *m in raw) {
        NSArray<WAReaction *> *rx = [self reactionsInDB:db forChat:m.chatJID targetMsgID:m.msgID];
        [out addObject:(rx.count ? [m messageByUpdatingReactions:rx] : m)];
    }
    return out;
}

- (NSArray<WAMessage *> *)loadStarredMessagesLimit:(NSUInteger)limit {
    int64_t lim = (int64_t)(limit > 0 ? limit : 100);
    __block NSArray<WAMessage *> *result = @[];
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtLoadStarredAll
            sql:"SELECT " WA_MSG_COLUMNS " FROM messages "
                "WHERE starred = 1 ORDER BY ts_ms DESC, msg_id DESC LIMIT ?1;"];
        if (!stmt) return;
        sqlite3_bind_int64(stmt, 1, lim);
        NSMutableArray<WAMessage *> *rows = [NSMutableArray arrayWithCapacity:MIN((NSUInteger)lim, (NSUInteger)64)];
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [rows addObject:[self messageFromStmt:stmt reactions:@[]]];
        }
        MCDBResetStmt(stmt);
        result = [self _attachReactionsInDB:db toMessages:rows];
    }];
    return result;
}

- (NSArray<WAMessage *> *)loadStarredMessagesForChat:(NSString *)chatJID limit:(NSUInteger)limit {
    if (!chatJID.length) return @[];
    int64_t lim = (int64_t)(limit > 0 ? limit : 100);
    __block NSArray<WAMessage *> *result = @[];
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtLoadStarredChat
            sql:"SELECT " WA_MSG_COLUMNS " FROM messages "
                "WHERE chat_jid = ?1 AND starred = 1 ORDER BY ts_ms DESC, msg_id DESC LIMIT ?2;"];
        if (!stmt) return;
        MCDBBindText(stmt, 1, chatJID);
        sqlite3_bind_int64(stmt, 2, lim);
        NSMutableArray<WAMessage *> *rows = [NSMutableArray arrayWithCapacity:MIN((NSUInteger)lim, (NSUInteger)64)];
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [rows addObject:[self messageFromStmt:stmt reactions:@[]]];
        }
        MCDBResetStmt(stmt);
        result = [self _attachReactionsInDB:db toMessages:rows];
    }];
    return result;
}

- (NSArray<WAMessage *> *)loadMediaMessagesForChat:(NSString *)chatJID limit:(NSUInteger)limit {
    int64_t lim = (int64_t)(limit > 0 ? limit : 200);
    __block NSArray<WAMessage *> *result = @[];
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = NULL;
        if (chatJID.length) {
            stmt = [db stmtForSlot:WAStmtLoadMediaChat
                sql:"SELECT " WA_MSG_COLUMNS " FROM messages "
                    "WHERE chat_jid = ?1 AND kind IN (1, 2, 3, 4, 6) "
                    "ORDER BY ts_ms DESC, msg_id DESC LIMIT ?2;"];
            if (!stmt) return;
            MCDBBindText(stmt, 1, chatJID);
            sqlite3_bind_int64(stmt, 2, lim);
        } else {
            stmt = [db stmtForSlot:WAStmtLoadMediaAll
                sql:"SELECT " WA_MSG_COLUMNS " FROM messages "
                    "WHERE kind IN (1, 2, 3, 4, 6) "
                    "ORDER BY ts_ms DESC, msg_id DESC LIMIT ?1;"];
            if (!stmt) return;
            sqlite3_bind_int64(stmt, 1, lim);
        }
        NSMutableArray<WAMessage *> *rows = [NSMutableArray arrayWithCapacity:MIN((NSUInteger)lim, (NSUInteger)64)];
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [rows addObject:[self messageFromStmt:stmt reactions:@[]]];
        }
        MCDBResetStmt(stmt);
        result = [self _attachReactionsInDB:db toMessages:rows];
    }];
    return result;
}

- (NSArray<WAChat *> *)loadCommunityGroups {
    NSMutableArray<WAChat *> *groups = [NSMutableArray new];
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtLoadCommunityGroups
            sql:"SELECT " WA_CHAT_COLUMNS " FROM chats "
                "WHERE is_community = 1 OR length(linked_parent_jid) > 0 "
                "ORDER BY is_community DESC, name COLLATE NOCASE ASC, last_msg_ts DESC;"];
        if (!stmt) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [groups addObject:[self chatFromStmt:stmt]];
        }
        MCDBResetStmt(stmt);
    }];
    return groups;
}

- (NSInteger)archivedChatCount {
    __block NSInteger count = 0;
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtArchivedChatCount
                                         sql:"SELECT COUNT(*) FROM chats WHERE archived = 1;"];
        if (!stmt) return;
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            count = (NSInteger)sqlite3_column_int64(stmt, 0);
        }
        MCDBResetStmt(stmt);
    }];
    return count;
}

- (NSInteger)archivedUnreadChatCount {
    __block NSInteger count = 0;
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtArchivedUnreadChatCount
                                         sql:"SELECT COUNT(*) FROM chats WHERE archived = 1 AND unread_count > 0;"];
        if (!stmt) return;
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            count = (NSInteger)sqlite3_column_int64(stmt, 0);
        }
        MCDBResetStmt(stmt);
    }];
    return count;
}

- (NSInteger)unreadChatCount {
    __block NSInteger count = 0;
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtUnreadChatCount
                                         sql:"SELECT COUNT(*) FROM chats WHERE archived = 0 AND unread_count > 0;"];
        if (!stmt) return;
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            count = (NSInteger)sqlite3_column_int64(stmt, 0);
        }
        MCDBResetStmt(stmt);
    }];
    return count;
}

- (NSString *)resolveContactAvatarPathForJID:(NSString *)jid {
    if (!jid.length) return nil;
    __block NSString *path = nil;
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtResolveAvatarPath
            sql:"SELECT avatar_path FROM chats "
                "WHERE jid = ?1 AND avatar_path IS NOT NULL AND avatar_path != '';"];
        if (!stmt) return;
        MCDBBindText(stmt, 1, jid);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            path = MCDBColString(stmt, 0);
        }
        MCDBResetStmt(stmt);
    }];
    return path;
}

#pragma mark - Global & In-Chat FTS5 Search

- (NSArray<WASearchHit *> *)_readSearchHitsFromStmt:(sqlite3_stmt *)stmt {
    NSMutableArray<WASearchHit *> *hits = [NSMutableArray arrayWithCapacity:16];
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        NSString *chatJID = MCDBColString(stmt, 0) ?: @"";
        NSString *chatName = MCDBColString(stmt, 1) ?: chatJID;
        NSString *msgID = MCDBColString(stmt, 2) ?: @"";
        NSString *snippet = MCDBColString(stmt, 3) ?: @"";
        int64_t tsMs = sqlite3_column_int64(stmt, 4);
        [hits addObject:[[WASearchHit alloc] initWithChatJID:chatJID
                                                    chatName:chatName
                                                       msgID:msgID
                                                     snippet:snippet
                                                 timestampMs:tsMs]];
    }
    return hits;
}

- (NSArray<WASearchHit *> *)searchFTS:(NSString *)query limit:(NSUInteger)limit {
    NSString *cleaned = WASanitizeSearchQuery(query);
    if (!cleaned.length) return @[];

    NSString *matchExpr = WABuildFTSMatchQuery(cleaned);
    int64_t lim = (int64_t)(limit > 0 ? limit : 30);
    __block NSArray<WASearchHit *> *hits = @[];

    [_db withLock:^(MCDB *db) {
        if (matchExpr.length) {
            sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSearchFTS
                sql:"SELECT m.chat_jid, "
                    "       COALESCE(NULLIF(c.name, ''), c.phone_number, m.chat_jid) AS chat_name, "
                    "       m.msg_id, "
                    "       snippet(messages_fts, -1, '', '', '...', 14) AS snip, "
                    "       COALESCE(m.ts_ms, 0) AS ts_ms "
                    "FROM messages_fts "
                    "INNER JOIN messages m ON m.rowid = messages_fts.rowid "
                    "LEFT JOIN chats c ON c.jid = m.chat_jid "
                    "WHERE messages_fts MATCH ?1 "
                    "ORDER BY m.ts_ms DESC "
                    "LIMIT ?2;"];
            if (stmt) {
                MCDBBindText(stmt, 1, matchExpr);
                sqlite3_bind_int64(stmt, 2, lim);
                hits = [self _readSearchHitsFromStmt:stmt];
                MCDBResetStmt(stmt);
            }
        } else {
            sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSearchLike
                sql:"SELECT m.chat_jid, "
                    "       COALESCE(NULLIF(c.name, ''), c.phone_number, m.chat_jid) AS chat_name, "
                    "       m.msg_id, "
                    "       COALESCE(NULLIF(m.text, ''), NULLIF(m.caption, ''), m.media_file_name, '') AS snip, "
                    "       m.ts_ms "
                    "FROM messages m "
                    "LEFT JOIN chats c ON c.jid = m.chat_jid "
                    "WHERE m.kind != ?3 AND "
                    "      (m.text LIKE ?1 ESCAPE '\\' OR m.caption LIKE ?1 ESCAPE '\\' OR m.media_file_name LIKE ?1 ESCAPE '\\') "
                    "ORDER BY m.ts_ms DESC "
                    "LIMIT ?2;"];
            if (stmt) {
                MCDBBindText(stmt, 1, WAEscapeLikePattern(cleaned));
                sqlite3_bind_int64(stmt, 2, lim);
                sqlite3_bind_int(stmt, 3, (int)WAMessageKindRevoked);
                hits = [self _readSearchHitsFromStmt:stmt];
                MCDBResetStmt(stmt);
            }
        }
    }];
    return hits;
}

- (NSArray<WASearchHit *> *)searchMessagesInChat:(NSString *)chatJID
                                           query:(NSString *)query
                                           limit:(NSUInteger)limit {
    if (!chatJID.length) return @[];
    NSString *cleaned = WASanitizeSearchQuery(query);
    if (!cleaned.length) return @[];

    NSString *matchExpr = WABuildFTSMatchQuery(cleaned);
    int64_t lim = (int64_t)(limit > 0 ? limit : 50);
    __block NSArray<WASearchHit *> *hits = @[];

    [_db withLock:^(MCDB *db) {
        if (matchExpr.length) {
            sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSearchFTSInChat
                sql:"SELECT m.chat_jid, "
                    "       COALESCE(NULLIF(c.name, ''), c.phone_number, m.chat_jid) AS chat_name, "
                    "       m.msg_id, "
                    "       snippet(messages_fts, -1, '', '', '...', 14) AS snip, "
                    "       COALESCE(m.ts_ms, 0) AS ts_ms "
                    "FROM messages_fts "
                    "INNER JOIN messages m ON m.rowid = messages_fts.rowid "
                    "LEFT JOIN chats c ON c.jid = m.chat_jid "
                    "WHERE messages_fts MATCH ?1 AND m.chat_jid = ?2 "
                    "ORDER BY m.ts_ms DESC "
                    "LIMIT ?3;"];
            if (stmt) {
                MCDBBindText(stmt, 1, matchExpr);
                MCDBBindText(stmt, 2, chatJID);
                sqlite3_bind_int64(stmt, 3, lim);
                hits = [self _readSearchHitsFromStmt:stmt];
                MCDBResetStmt(stmt);
            }
        } else {
            sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSearchLikeInChat
                sql:"SELECT m.chat_jid, "
                    "       COALESCE(NULLIF(c.name, ''), c.phone_number, m.chat_jid) AS chat_name, "
                    "       m.msg_id, "
                    "       COALESCE(NULLIF(m.text, ''), NULLIF(m.caption, ''), m.media_file_name, '') AS snip, "
                    "       m.ts_ms "
                    "FROM messages m "
                    "LEFT JOIN chats c ON c.jid = m.chat_jid "
                    "WHERE m.chat_jid = ?1 AND m.kind != ?4 AND "
                    "      (m.text LIKE ?2 ESCAPE '\\' OR m.caption LIKE ?2 ESCAPE '\\' OR m.media_file_name LIKE ?2 ESCAPE '\\') "
                    "ORDER BY m.ts_ms DESC "
                    "LIMIT ?3;"];
            if (stmt) {
                MCDBBindText(stmt, 1, chatJID);
                MCDBBindText(stmt, 2, WAEscapeLikePattern(cleaned));
                sqlite3_bind_int64(stmt, 3, lim);
                sqlite3_bind_int(stmt, 4, (int)WAMessageKindRevoked);
                hits = [self _readSearchHitsFromStmt:stmt];
                MCDBResetStmt(stmt);
            }
        }
    }];
    return hits;
}

#pragma mark - Calls & Status Updates

- (void)upsertCallRecord:(WACallRecord *)record {
    if (!record.callID.length || !record.callerJID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtUpsertCallRecord
            sql:"INSERT INTO calls (call_id, caller_jid, caller_name, is_video, is_group, ts_ms) "
                "VALUES (?1, ?2, ?3, ?4, ?5, ?6) "
                "ON CONFLICT(call_id) DO UPDATE SET "
                "  caller_jid = excluded.caller_jid, "
                "  caller_name = COALESCE(excluded.caller_name, calls.caller_name), "
                "  is_video = excluded.is_video, "
                "  is_group = excluded.is_group, "
                "  ts_ms = MAX(calls.ts_ms, excluded.ts_ms);"];
        if (!stmt) return;
        MCDBBindText(stmt, 1, record.callID);
        MCDBBindText(stmt, 2, record.callerJID);
        MCDBBindOptText(stmt, 3, record.callerName);
        sqlite3_bind_int(stmt, 4, record.isVideo ? 1 : 0);
        sqlite3_bind_int(stmt, 5, record.isGroup ? 1 : 0);
        sqlite3_bind_int64(stmt, 6, record.timestampMs);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (NSArray<WACallRecord *> *)loadCallRecordsLimit:(NSUInteger)limit {
    int64_t lim = (int64_t)(limit > 0 ? limit : 100);
    NSMutableArray<WACallRecord *> *records = [NSMutableArray arrayWithCapacity:MIN((NSUInteger)lim, (NSUInteger)32)];
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtLoadCallRecords
            sql:"SELECT call_id, caller_jid, caller_name, is_video, is_group, ts_ms "
                "FROM calls ORDER BY ts_ms DESC, call_id DESC LIMIT ?1;"];
        if (!stmt) return;
        sqlite3_bind_int64(stmt, 1, lim);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            NSString *callID = MCDBColString(stmt, 0) ?: @"";
            NSString *callerJID = MCDBColString(stmt, 1) ?: @"";
            NSString *callerName = MCDBColString(stmt, 2);
            BOOL isVideo = sqlite3_column_int(stmt, 3) != 0;
            BOOL isGroup = sqlite3_column_int(stmt, 4) != 0;
            int64_t tsMs = sqlite3_column_int64(stmt, 5);
            [records addObject:[[WACallRecord alloc] initWithCallID:callID
                                                          callerJID:callerJID
                                                         callerName:callerName
                                                            isVideo:isVideo
                                                            isGroup:isGroup
                                                        timestampMs:tsMs]];
        }
        MCDBResetStmt(stmt);
    }];
    return records;
}

- (void)upsertStatusUpdate:(WAStatusUpdate *)update {
    if (!update.statusID.length || !update.senderJID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtUpsertStatusUpdate
            sql:"INSERT INTO status_updates (status_id, sender_jid, sender_name, text, ts_ms, viewed) "
                "VALUES (?1, ?2, ?3, ?4, ?5, ?6) "
                "ON CONFLICT(status_id) DO UPDATE SET "
                "  sender_jid = excluded.sender_jid, "
                "  sender_name = COALESCE(excluded.sender_name, status_updates.sender_name), "
                "  text = COALESCE(excluded.text, status_updates.text), "
                "  ts_ms = MAX(status_updates.ts_ms, excluded.ts_ms), "
                "  viewed = MAX(status_updates.viewed, excluded.viewed);"];
        if (!stmt) return;
        MCDBBindText(stmt, 1, update.statusID);
        MCDBBindText(stmt, 2, update.senderJID);
        MCDBBindOptText(stmt, 3, update.senderName);
        MCDBBindOptText(stmt, 4, update.text);
        sqlite3_bind_int64(stmt, 5, update.timestampMs);
        sqlite3_bind_int(stmt, 6, update.viewed ? 1 : 0);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (NSArray<WAStatusUpdate *> *)loadStatusUpdatesLimit:(NSUInteger)limit {
    int64_t lim = (int64_t)(limit > 0 ? limit : 100);
    NSMutableArray<WAStatusUpdate *> *updates = [NSMutableArray arrayWithCapacity:MIN((NSUInteger)lim, (NSUInteger)32)];
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtLoadStatusUpdates
            sql:"SELECT status_id, sender_jid, sender_name, text, ts_ms, viewed "
                "FROM status_updates ORDER BY ts_ms DESC, status_id DESC LIMIT ?1;"];
        if (!stmt) return;
        sqlite3_bind_int64(stmt, 1, lim);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            NSString *statusID = MCDBColString(stmt, 0) ?: @"";
            NSString *senderJID = MCDBColString(stmt, 1) ?: @"";
            NSString *senderName = MCDBColString(stmt, 2);
            NSString *text = MCDBColString(stmt, 3);
            int64_t tsMs = sqlite3_column_int64(stmt, 4);
            BOOL viewed = sqlite3_column_int(stmt, 5) != 0;
            [updates addObject:[[WAStatusUpdate alloc] initWithStatusID:statusID
                                                              senderJID:senderJID
                                                             senderName:senderName
                                                                   text:text
                                                            timestampMs:tsMs
                                                                 viewed:viewed]];
        }
        MCDBResetStmt(stmt);
    }];
    return updates;
}

- (void)markStatusViewed:(NSString *)statusID {
    if (!statusID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtMarkStatusViewed
            sql:"UPDATE status_updates SET viewed = 1 WHERE status_id = ?1;"];
        if (!stmt) return;
        MCDBBindText(stmt, 1, statusID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

#pragma mark - Stickers

- (void)upsertStickers:(NSArray<WAStickerItem *> *)stickers {
    if (!stickers.count) return;
    [_db transaction:^(MCDB *db) {
        for (WAStickerItem *item in stickers) {
            [self upsertStickerInDB:db sticker:item preserveFavorite:NO];
        }
    }];
}

- (NSArray<WAStickerItem *> *)loadStickersLimit:(NSUInteger)limit {
    int64_t lim = (int64_t)(limit > 0 ? limit : 200);
    NSMutableArray<WAStickerItem *> *items = [NSMutableArray arrayWithCapacity:MIN((NSUInteger)lim, (NSUInteger)64)];
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtLoadStickers
            sql:"SELECT sticker_id, direct_path, media_key_b64, file_enc_sha256_b64, file_sha256_b64, "
                "       file_length, mime_type, width, height, is_animated, favorite, local_path, last_used_ms "
                "FROM stickers ORDER BY favorite DESC, last_used_ms DESC, sticker_id ASC LIMIT ?1;"];
        if (!stmt) return;
        sqlite3_bind_int64(stmt, 1, lim);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            NSString *stickerID = MCDBColString(stmt, 0) ?: @"";
            NSString *directPath = MCDBColString(stmt, 1);
            NSString *mediaKey = MCDBColString(stmt, 2);
            NSString *encSha = MCDBColString(stmt, 3);
            NSString *sha = MCDBColString(stmt, 4);
            uint64_t fileLen = (uint64_t)MAX((int64_t)0, sqlite3_column_int64(stmt, 5));
            NSString *mime = MCDBColString(stmt, 6);
            int32_t width = sqlite3_column_int(stmt, 7);
            int32_t height = sqlite3_column_int(stmt, 8);
            BOOL isAnimated = sqlite3_column_int(stmt, 9) != 0;
            BOOL favorite = sqlite3_column_int(stmt, 10) != 0;
            NSString *localPath = MCDBColString(stmt, 11);
            int64_t lastUsedMs = sqlite3_column_int64(stmt, 12);
            [items addObject:[[WAStickerItem alloc] initWithStickerID:stickerID
                                                           directPath:directPath
                                                          mediaKeyB64:mediaKey
                                                     fileEncSha256B64:encSha
                                                        fileSha256B64:sha
                                                           fileLength:fileLen
                                                             mimeType:mime
                                                                width:width
                                                               height:height
                                                           isAnimated:isAnimated
                                                             favorite:favorite
                                                            localPath:localPath
                                                           lastUsedMs:lastUsedMs]];
        }
        MCDBResetStmt(stmt);
    }];
    return items;
}

- (void)setStickerFavorite:(BOOL)favorite forStickerID:(NSString *)stickerID {
    if (!stickerID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetStickerFavorite
            sql:"UPDATE stickers SET favorite = ?1 WHERE sticker_id = ?2;"];
        if (!stmt) return;
        sqlite3_bind_int(stmt, 1, favorite ? 1 : 0);
        MCDBBindText(stmt, 2, stickerID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (void)setStickerLocalPath:(NSString *)localPath forStickerID:(NSString *)stickerID {
    if (!stickerID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetStickerLocalPath
            sql:"UPDATE stickers SET local_path = ?1 WHERE sticker_id = ?2;"];
        if (!stmt) return;
        MCDBBindOptText(stmt, 1, localPath);
        MCDBBindText(stmt, 2, stickerID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (void)touchStickerUsed:(NSString *)stickerID timestampMs:(int64_t)timestampMs {
    if (!stickerID.length || timestampMs <= 0) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtTouchStickerUsed
            sql:"UPDATE stickers SET last_used_ms = MAX(last_used_ms, ?1) WHERE sticker_id = ?2;"];
        if (!stmt) return;
        sqlite3_bind_int64(stmt, 1, timestampMs);
        MCDBBindText(stmt, 2, stickerID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (void)deleteStickersWithIDs:(NSArray<NSString *> *)stickerIDs {
    if (!stickerIDs.count) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtDeleteSticker
            sql:"DELETE FROM stickers WHERE sticker_id = ?1 OR file_sha256_b64 = ?1 OR file_enc_sha256_b64 = ?1;"];
        if (!stmt) return;
        for (NSString *sid in stickerIDs) {
            if (!sid.length) continue;
            MCDBBindText(stmt, 1, sid);
            [db checkResult:sqlite3_step(stmt)];
            MCDBResetStmt(stmt);
        }
    }];
}

@end
