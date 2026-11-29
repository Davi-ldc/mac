// Chat queries, batched upserts, partial chat merge, and chat metadata mutations for WADatabase.
#import "data/db_internal.h"

@implementation WADatabase (Chats)

#pragma mark - Boot, Filter & Lookup Queries

- (NSArray<WAChat *> *)loadTopChatsLimit:(NSUInteger)limit {
    return [self loadTopChatsLimit:limit includeArchived:NO];
}

- (NSArray<WAChat *> *)loadTopChatsLimit:(NSUInteger)limit includeArchived:(BOOL)includeArchived {
    NSMutableArray<WAChat *> *chats = [NSMutableArray arrayWithCapacity:MIN(limit > 0 ? limit : 50, (NSUInteger)64)];
    [_db withLock:^(MCDB *db) {
        WAStmtSlot slot = includeArchived ? WAStmtLoadTopChatsIncArchived : WAStmtLoadTopChats;
        const char *sql = includeArchived
            ? "SELECT " WA_CHAT_COLUMNS " FROM chats ORDER BY archived ASC, pinned DESC, last_msg_ts DESC LIMIT ?1;"
            : "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 0 ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?1;";
        sqlite3_stmt *stmt = [db stmtForSlot:slot sql:sql];
        if (!stmt) return;
        sqlite3_bind_int64(stmt, 1, (int64_t)(limit > 0 ? limit : 50));
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [chats addObject:[self chatFromStmt:stmt]];
        }
        MCDBResetStmt(stmt);
    }];
    return chats;
}

- (NSArray<WAChat *> *)filteredChatsForFilter:(WAChatFilter)filter query:(NSString *)query {
    return [self filteredChatsForFilter:filter query:query limit:200];
}

- (NSArray<WAChat *> *)filteredChatsForFilter:(WAChatFilter)filter
                                        query:(NSString *)query
                                        limit:(NSUInteger)limit {
    NSString *cleaned = WASanitizeSearchQuery(query);
    BOOL hasQuery = cleaned.length > 0;
    int64_t lim = (int64_t)(limit > 0 ? limit : 200);
    NSMutableArray<WAChat *> *chats = [NSMutableArray arrayWithCapacity:MIN((NSUInteger)lim, (NSUInteger)64)];

    [_db withLock:^(MCDB *db) {
        WAStmtSlot slot = WAStmtLoadTopChats;
        const char *sql = NULL;
        switch (filter) {
            case WAChatFilterArchived:
                if (hasQuery) {
                    slot = WAStmtFilterArchivedQuery;
                    sql = "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 1 AND "
                          "(name LIKE ?1 ESCAPE '\\' OR phone_number LIKE ?1 ESCAPE '\\' OR "
                          " jid LIKE ?1 ESCAPE '\\' OR last_msg_preview LIKE ?1 ESCAPE '\\') "
                          "ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?2;";
                } else {
                    slot = WAStmtFilterArchived;
                    sql = "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 1 "
                          "ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?1;";
                }
                break;
            case WAChatFilterUnread:
                if (hasQuery) {
                    slot = WAStmtFilterUnreadQuery;
                    sql = "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 0 AND unread_count > 0 AND "
                          "(name LIKE ?1 ESCAPE '\\' OR phone_number LIKE ?1 ESCAPE '\\' OR "
                          " jid LIKE ?1 ESCAPE '\\' OR last_msg_preview LIKE ?1 ESCAPE '\\') "
                          "ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?2;";
                } else {
                    slot = WAStmtFilterUnread;
                    sql = "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 0 AND unread_count > 0 "
                          "ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?1;";
                }
                break;
            case WAChatFilterFavorites:
                if (hasQuery) {
                    slot = WAStmtFilterFavoritesQuery;
                    sql = "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 0 AND favorite = 1 AND "
                          "(name LIKE ?1 ESCAPE '\\' OR phone_number LIKE ?1 ESCAPE '\\' OR "
                          " jid LIKE ?1 ESCAPE '\\' OR last_msg_preview LIKE ?1 ESCAPE '\\') "
                          "ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?2;";
                } else {
                    slot = WAStmtFilterFavorites;
                    sql = "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 0 AND favorite = 1 "
                          "ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?1;";
                }
                break;
            case WAChatFilterGroups:
                if (hasQuery) {
                    slot = WAStmtFilterGroupsQuery;
                    sql = "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 0 AND is_group = 1 AND "
                          "(name LIKE ?1 ESCAPE '\\' OR phone_number LIKE ?1 ESCAPE '\\' OR "
                          " jid LIKE ?1 ESCAPE '\\' OR last_msg_preview LIKE ?1 ESCAPE '\\') "
                          "ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?2;";
                } else {
                    slot = WAStmtFilterGroups;
                    sql = "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 0 AND is_group = 1 "
                          "ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?1;";
                }
                break;
            case WAChatFilterAll:
            default:
                if (hasQuery) {
                    slot = WAStmtFilterAllQuery;
                    sql = "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 0 AND "
                          "(name LIKE ?1 ESCAPE '\\' OR phone_number LIKE ?1 ESCAPE '\\' OR "
                          " jid LIKE ?1 ESCAPE '\\' OR last_msg_preview LIKE ?1 ESCAPE '\\') "
                          "ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?2;";
                } else {
                    slot = WAStmtLoadTopChats;
                    sql = "SELECT " WA_CHAT_COLUMNS " FROM chats WHERE archived = 0 "
                          "ORDER BY pinned DESC, last_msg_ts DESC LIMIT ?1;";
                }
                break;
        }

        sqlite3_stmt *stmt = [db stmtForSlot:slot sql:sql];
        if (!stmt) return;
        if (hasQuery) {
            MCDBBindText(stmt, 1, WAEscapeLikePattern(cleaned));
            sqlite3_bind_int64(stmt, 2, lim);
        } else {
            sqlite3_bind_int64(stmt, 1, lim);
        }
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [chats addObject:[self chatFromStmt:stmt]];
        }
        MCDBResetStmt(stmt);
    }];
    return chats;
}

- (WAChat *)chatWithJID:(NSString *)chatJID {
    if (!chatJID.length) return nil;
    __block WAChat *chat = nil;
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtChatByJID
                                         sql:"SELECT " WA_CHAT_COLUMNS " FROM chats WHERE jid = ?1;"];
        if (!stmt) return;
        MCDBBindText(stmt, 1, chatJID);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            chat = [self chatFromStmt:stmt];
        }
        MCDBResetStmt(stmt);
    }];
    return chat;
}

- (NSInteger)totalUnreadCount {
    __block NSInteger total = 0;
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtTotalUnread
                                         sql:"SELECT COALESCE(SUM(unread_count), 0) FROM chats "
                                             "WHERE archived = 0 AND muted = 0 AND unread_count > 0;"];
        if (!stmt) return;
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            total = (NSInteger)sqlite3_column_int64(stmt, 0);
        }
        MCDBResetStmt(stmt);
    }];
    return total;
}

#pragma mark - Batched WAL Chat Upserts

- (NSArray<WAChat *> *)upsertChats:(NSArray<WAChat *> *)chats {
    if (!chats.count) return @[];
    NSMutableArray<WAPartialChat *> *partials = [NSMutableArray arrayWithCapacity:chats.count];
    for (WAChat *c in chats) {
        if (!c.jid.length) continue;
        WAChatFieldMask mask = WAChatFieldIsGroup | WAChatFieldUnreadCount | WAChatFieldPinned |
                               WAChatFieldMuted | WAChatFieldArchived | WAChatFieldLastFromMe |
                               WAChatFieldLastStatus;
        if (c.name.length) mask |= WAChatFieldName;
        if (c.phoneNumber.length) mask |= WAChatFieldPhoneNumber;
        if (c.avatarPath.length) mask |= WAChatFieldAvatarPath;
        if (c.lastMessageID.length) mask |= WAChatFieldLastMsgID;
        if (c.lastMessagePreview.length) mask |= WAChatFieldLastPreview;
        if (c.lastMessageTimestampMs > 0) mask |= WAChatFieldLastMsgTs;
        if (c.draftText.length) mask |= WAChatFieldDraftText;
        if (c.lastMessageSenderName.length) mask |= WAChatFieldLastSenderName;
        if (c.lastMessageKind != WAMessageKindText || c.lastMessageID.length) mask |= WAChatFieldLastMsgKind;
        if (c.topic.length) mask |= WAChatFieldTopic;
        if (c.participants.count) mask |= WAChatFieldParticipants;
        if (c.favorite) mask |= WAChatFieldFavorite;
        if (c.linkedParentJID.length) mask |= WAChatFieldLinkedParentJID;
        if (c.isCommunity) mask |= WAChatFieldIsCommunity;
        [partials addObject:[[WAPartialChat alloc] initWithChat:c presentFields:mask]];
    }
    return [self upsertPartialChats:partials];
}

- (NSArray<WAChat *> *)upsertPartialChats:(NSArray<WAPartialChat *> *)partials {
    if (!partials.count) return @[];
    NSMutableArray<WAChat *> *merged = [NSMutableArray arrayWithCapacity:partials.count];
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtUpsertPartialChat
            sql:"INSERT INTO chats ("
                "  jid, name, phone_number, is_group, avatar_path, last_msg_id, last_msg_preview,"
                "  last_msg_ts, last_msg_from_me, last_msg_status, unread_count, pinned, muted, archived, draft_text,"
                "  last_msg_sender_name, last_msg_kind, topic, participants_json, favorite, linked_parent_jid, is_community"
                ") VALUES ("
                "  ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15,"
                "  ?16, ?17, ?18, ?19, ?20, ?21, ?22"
                ") "
                "ON CONFLICT(jid) DO UPDATE SET "
                "  name = CASE WHEN excluded.name != '' THEN excluded.name ELSE chats.name END,"
                "  phone_number = CASE WHEN ?31 != 0 AND excluded.phone_number IS NOT NULL THEN excluded.phone_number "
                "                      ELSE COALESCE(chats.phone_number, excluded.phone_number) END,"
                "  is_group = CASE WHEN ?23 != 0 THEN excluded.is_group ELSE chats.is_group END,"
                "  avatar_path = COALESCE(excluded.avatar_path, chats.avatar_path),"
                "  last_msg_id = CASE WHEN excluded.last_msg_id IS NOT NULL AND excluded.last_msg_ts >= chats.last_msg_ts "
                "                     THEN excluded.last_msg_id ELSE chats.last_msg_id END,"
                "  last_msg_preview = CASE WHEN excluded.last_msg_preview IS NOT NULL AND excluded.last_msg_ts >= chats.last_msg_ts "
                "                          THEN excluded.last_msg_preview ELSE chats.last_msg_preview END,"
                "  last_msg_ts = MAX(chats.last_msg_ts, excluded.last_msg_ts),"
                "  last_msg_from_me = CASE "
                "    WHEN (excluded.last_msg_ts > chats.last_msg_ts AND "
                "          (excluded.last_msg_id IS NOT NULL OR excluded.last_msg_preview IS NOT NULL OR ?24 != 0)) "
                "      OR (excluded.last_msg_ts = chats.last_msg_ts AND "
                "          (?24 != 0 OR (excluded.last_msg_id IS NOT NULL AND excluded.last_msg_id != COALESCE(chats.last_msg_id, '')))) "
                "    THEN excluded.last_msg_from_me ELSE chats.last_msg_from_me END,"
                "  last_msg_status = CASE "
                "    WHEN ?25 = 0 THEN chats.last_msg_status "
                "    WHEN excluded.last_msg_ts > chats.last_msg_ts THEN excluded.last_msg_status "
                "    WHEN excluded.last_msg_ts = chats.last_msg_ts AND excluded.last_msg_id IS NOT NULL "
                "         AND excluded.last_msg_id != COALESCE(chats.last_msg_id, '') THEN excluded.last_msg_status "
                "    WHEN excluded.last_msg_ts = chats.last_msg_ts AND "
                       WA_SQL_STATUS_RANK("excluded.last_msg_status") " > " WA_SQL_STATUS_RANK("chats.last_msg_status")
                "    THEN excluded.last_msg_status "
                "    ELSE chats.last_msg_status END,"
                "  unread_count = CASE WHEN ?26 != 0 THEN excluded.unread_count ELSE chats.unread_count END,"
                "  pinned = CASE WHEN ?27 != 0 THEN excluded.pinned ELSE chats.pinned END,"
                "  muted = CASE WHEN ?28 != 0 THEN excluded.muted ELSE chats.muted END,"
                "  archived = CASE WHEN ?29 != 0 THEN excluded.archived ELSE chats.archived END,"
                "  draft_text = CASE WHEN ?30 != 0 THEN excluded.draft_text ELSE chats.draft_text END,"
                "  last_msg_sender_name = CASE "
                "    WHEN ?32 != 0 AND excluded.last_msg_ts >= chats.last_msg_ts THEN excluded.last_msg_sender_name "
                "    WHEN excluded.last_msg_ts > chats.last_msg_ts AND (excluded.last_msg_id IS NOT NULL OR excluded.last_msg_preview IS NOT NULL) "
                "         THEN excluded.last_msg_sender_name "
                "    ELSE chats.last_msg_sender_name END,"
                "  last_msg_kind = CASE "
                "    WHEN ?33 != 0 AND excluded.last_msg_ts >= chats.last_msg_ts THEN excluded.last_msg_kind "
                "    WHEN excluded.last_msg_ts > chats.last_msg_ts AND (excluded.last_msg_id IS NOT NULL OR excluded.last_msg_preview IS NOT NULL) "
                "         THEN excluded.last_msg_kind "
                "    ELSE chats.last_msg_kind END,"
                "  topic = CASE WHEN ?34 != 0 THEN excluded.topic ELSE chats.topic END,"
                "  participants_json = CASE WHEN ?35 != 0 THEN excluded.participants_json ELSE chats.participants_json END,"
                "  favorite = CASE WHEN ?36 != 0 THEN excluded.favorite ELSE chats.favorite END,"
                "  linked_parent_jid = CASE WHEN ?37 != 0 THEN excluded.linked_parent_jid ELSE chats.linked_parent_jid END,"
                "  is_community = CASE WHEN ?38 != 0 THEN excluded.is_community ELSE chats.is_community END "
                "RETURNING " WA_CHAT_COLUMNS ";"];
        if (!stmt) return;

        for (WAPartialChat *p in partials) {
            WAChat *c = p.chat;
            if (!c.jid.length) continue;
            WAChatFieldMask m = p.presentFields;

            MCDBResetStmt(stmt);
            MCDBBindText(stmt, 1, c.jid);
            MCDBBindText(stmt, 2, c.name);
            MCDBBindOptText(stmt, 3, c.phoneNumber);
            sqlite3_bind_int(stmt, 4, c.isGroup ? 1 : 0);
            MCDBBindOptText(stmt, 5, c.avatarPath);
            MCDBBindOptText(stmt, 6, c.lastMessageID);
            MCDBBindOptText(stmt, 7, c.lastMessagePreview);
            sqlite3_bind_int64(stmt, 8, c.lastMessageTimestampMs);
            sqlite3_bind_int(stmt, 9, c.lastMessageFromMe ? 1 : 0);
            sqlite3_bind_int(stmt, 10, (int)c.lastMessageStatus);
            sqlite3_bind_int(stmt, 11, (int)c.unreadCount);
            sqlite3_bind_int(stmt, 12, c.pinned ? 1 : 0);
            sqlite3_bind_int(stmt, 13, c.muted ? 1 : 0);
            sqlite3_bind_int(stmt, 14, c.archived ? 1 : 0);
            MCDBBindOptText(stmt, 15, c.draftText);
            MCDBBindOptText(stmt, 16, c.lastMessageSenderName);
            sqlite3_bind_int(stmt, 17, (int)c.lastMessageKind);
            MCDBBindOptText(stmt, 18, c.topic);
            MCDBBindOptText(stmt, 19, WASerializeGroupParticipantsJSON(c.participants));
            sqlite3_bind_int(stmt, 20, c.favorite ? 1 : 0);
            MCDBBindOptText(stmt, 21, c.linkedParentJID);
            sqlite3_bind_int(stmt, 22, c.isCommunity ? 1 : 0);

            sqlite3_bind_int(stmt, 23, (m & WAChatFieldIsGroup) ? 1 : 0);
            sqlite3_bind_int(stmt, 24, (m & WAChatFieldLastFromMe) ? 1 : 0);
            sqlite3_bind_int(stmt, 25, (m & WAChatFieldLastStatus) ? 1 : 0);
            sqlite3_bind_int(stmt, 26, (m & WAChatFieldUnreadCount) ? 1 : 0);
            sqlite3_bind_int(stmt, 27, (m & WAChatFieldPinned) ? 1 : 0);
            sqlite3_bind_int(stmt, 28, (m & WAChatFieldMuted) ? 1 : 0);
            sqlite3_bind_int(stmt, 29, (m & WAChatFieldArchived) ? 1 : 0);
            sqlite3_bind_int(stmt, 30, (m & WAChatFieldDraftText) ? 1 : 0);
            sqlite3_bind_int(stmt, 31, (m & WAChatFieldPhoneNumber) ? 1 : 0);
            sqlite3_bind_int(stmt, 32, (m & WAChatFieldLastSenderName) ? 1 : 0);
            sqlite3_bind_int(stmt, 33, (m & WAChatFieldLastMsgKind) ? 1 : 0);
            sqlite3_bind_int(stmt, 34, (m & WAChatFieldTopic) ? 1 : 0);
            sqlite3_bind_int(stmt, 35, (m & WAChatFieldParticipants) ? 1 : 0);
            sqlite3_bind_int(stmt, 36, (m & WAChatFieldFavorite) ? 1 : 0);
            sqlite3_bind_int(stmt, 37, (m & WAChatFieldLinkedParentJID) ? 1 : 0);
            sqlite3_bind_int(stmt, 38, (m & WAChatFieldIsCommunity) ? 1 : 0);

            int rc = SQLITE_OK;
            while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
                [merged addObject:[self chatFromStmt:stmt]];
            }
            [db checkResult:rc];
        }
        MCDBResetStmt(stmt);
    }];
    return merged;
}

#pragma mark - Chat Flags & Metadata

- (BOOL)markChatRead:(NSString *)chatJID {
    if (!chatJID.length) return NO;
    __block BOOL modified = NO;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtMarkChatRead
                                         sql:"UPDATE chats SET unread_count = 0 WHERE jid = ?1 AND unread_count > 0;"];
        if (!stmt) return;
        MCDBBindText(stmt, 1, chatJID);
        if ([db checkResult:sqlite3_step(stmt)]) {
            modified = (sqlite3_changes(db.handle) > 0);
        }
        MCDBResetStmt(stmt);
    }];
    return modified;
}

- (void)setChat:(NSString *)chatJID pinned:(BOOL)pinned {
    if (!chatJID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetChatPinned
                                         sql:"UPDATE chats SET pinned = ?1 WHERE jid = ?2;"];
        if (!stmt) return;
        sqlite3_bind_int(stmt, 1, pinned ? 1 : 0);
        MCDBBindText(stmt, 2, chatJID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (void)setChat:(NSString *)chatJID muted:(BOOL)muted {
    if (!chatJID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetChatMuted
                                         sql:"UPDATE chats SET muted = ?1 WHERE jid = ?2;"];
        if (!stmt) return;
        sqlite3_bind_int(stmt, 1, muted ? 1 : 0);
        MCDBBindText(stmt, 2, chatJID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (void)setChat:(NSString *)chatJID archived:(BOOL)archived {
    if (!chatJID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetChatArchived
                                         sql:"UPDATE chats SET archived = ?1 WHERE jid = ?2;"];
        if (!stmt) return;
        sqlite3_bind_int(stmt, 1, archived ? 1 : 0);
        MCDBBindText(stmt, 2, chatJID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (void)setChat:(NSString *)chatJID draftText:(NSString *)draftText {
    if (!chatJID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetChatDraft
                                         sql:"UPDATE chats SET draft_text = ?1 WHERE jid = ?2;"];
        if (!stmt) return;
        MCDBBindOptText(stmt, 1, draftText);
        MCDBBindText(stmt, 2, chatJID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

- (void)setChat:(NSString *)chatJID avatarPath:(NSString *)avatarPath {
    if (!chatJID.length) return;
    [_db transaction:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtSetChatAvatar
                                         sql:"UPDATE chats SET avatar_path = ?1 WHERE jid = ?2;"];
        if (!stmt) return;
        MCDBBindOptText(stmt, 1, avatarPath);
        MCDBBindText(stmt, 2, chatJID);
        [db checkResult:sqlite3_step(stmt)];
        MCDBResetStmt(stmt);
    }];
}

@end
