// SQLite3 WAL + external-content FTS5 storage engine built on common/mc_db with O(1) prepared statements.
#import "data/db_internal.h"

#include <sys/stat.h>
#include <unistd.h>

static const int kWASchemaVersion = 5;

_Static_assert(WAMessageKindImage == 1, "SQL media index assumes WAMessageKindImage == 1");
_Static_assert(WAMessageKindVideo == 2, "SQL media index assumes WAMessageKindVideo == 2");
_Static_assert(WAMessageKindAudio == 3, "SQL media index assumes WAMessageKindAudio == 3");
_Static_assert(WAMessageKindPTT == 4, "SQL media index assumes WAMessageKindPTT == 4");
_Static_assert(WAMessageKindSticker == 5, "SQL sticker backfill assumes WAMessageKindSticker == 5");
_Static_assert(WAMessageKindDocument == 6, "SQL media index assumes WAMessageKindDocument == 6");
_Static_assert(WAMessageKindRevoked == 8, "SQL migration assumes WAMessageKindRevoked == 8");

NSString *WASanitizeSearchQuery(NSString * _Nullable rawQuery) {
    if (!rawQuery.length) return @"";
    NSMutableCharacterSet *ctrl = [NSMutableCharacterSet controlCharacterSet];
    [ctrl removeCharactersInString:@"\t\n\r"];
    NSArray<NSString *> *parts = [rawQuery componentsSeparatedByCharactersInSet:ctrl];
    NSString *cleaned = [parts componentsJoinedByString:@""];
    cleaned = [cleaned stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (cleaned.length > 256) {
        NSRange safeRange = [cleaned rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 256)];
        cleaned = [cleaned substringWithRange:safeRange];
    }
    return cleaned;
}

NSString *WAEscapeLikePattern(NSString *raw) {
    NSMutableString *escaped = [NSMutableString stringWithCapacity:raw.length + 8];
    [escaped appendString:@"%"];
    for (NSUInteger i = 0; i < raw.length; i++) {
        unichar ch = [raw characterAtIndex:i];
        if (ch == '\\' || ch == '%' || ch == '_') {
            [escaped appendString:@"\\"];
        }
        [escaped appendFormat:@"%C", ch];
    }
    [escaped appendString:@"%"];
    return escaped;
}

NSString *WABuildFTSMatchQuery(NSString *cleanedQuery) {
    if (!cleanedQuery.length) return @"";

    NSMutableCharacterSet *sep = [NSMutableCharacterSet whitespaceAndNewlineCharacterSet];
    [sep formUnionWithCharacterSet:NSCharacterSet.punctuationCharacterSet];
    [sep formUnionWithCharacterSet:NSCharacterSet.symbolCharacterSet];
    [sep removeCharactersInString:@"_"];

    NSArray<NSString *> *tokens = [cleanedQuery componentsSeparatedByCharactersInSet:sep];
    NSMutableArray<NSString *> *clauses = [NSMutableArray arrayWithCapacity:MIN(tokens.count, (NSUInteger)16)];
    for (NSString *tok in tokens) {
        if (!tok.length) continue;
        NSString *escaped = [tok stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""];
        [clauses addObject:[NSString stringWithFormat:@"\"%@\"*", escaped]];
        if (clauses.count >= 16) break;
    }
    return [clauses componentsJoinedByString:@" "];
}

static void WAChmodSQLiteFilesAtURL(NSURL * _Nullable url) {
    NSString *base = url.path;
    if (!base.length) return;
    for (NSString *suffix in @[ @"", @"-wal", @"-shm" ]) {
        NSString *p = [base stringByAppendingString:suffix];
        const char *fsPath = p.fileSystemRepresentation;
        if (!fsPath) continue;
        struct stat st;
        if (stat(fsPath, &st) == 0 && (st.st_mode & 0777) != 0600) {
            chmod(fsPath, 0600);
        }
    }
}

static BOOL WAMigrateSchema(MCDB *db, int currentVersion, int targetVersion) {
    (void)targetVersion;
    sqlite3 *handle = db.handle;
    if (!handle) return NO;

    if (currentVersion == 0) {
        static const char *kFreshV4DDL =
            "CREATE TABLE IF NOT EXISTS chats ("
            "  jid TEXT PRIMARY KEY,"
            "  name TEXT NOT NULL DEFAULT '',"
            "  phone_number TEXT,"
            "  is_group INTEGER NOT NULL DEFAULT 0,"
            "  avatar_path TEXT,"
            "  last_msg_id TEXT,"
            "  last_msg_preview TEXT,"
            "  last_msg_ts INTEGER NOT NULL DEFAULT 0,"
            "  last_msg_from_me INTEGER NOT NULL DEFAULT 0,"
            "  last_msg_status INTEGER NOT NULL DEFAULT 0,"
            "  unread_count INTEGER NOT NULL DEFAULT 0,"
            "  pinned INTEGER NOT NULL DEFAULT 0,"
            "  muted INTEGER NOT NULL DEFAULT 0,"
            "  archived INTEGER NOT NULL DEFAULT 0,"
            "  draft_text TEXT,"
            "  last_msg_sender_name TEXT,"
            "  last_msg_kind INTEGER NOT NULL DEFAULT 0,"
            "  topic TEXT,"
            "  participants_json TEXT,"
            "  favorite INTEGER NOT NULL DEFAULT 0,"
            "  linked_parent_jid TEXT,"
            "  is_community INTEGER NOT NULL DEFAULT 0"
            ");"
            "CREATE INDEX IF NOT EXISTS idx_chats_sort"
            "  ON chats (archived, pinned DESC, last_msg_ts DESC);"
            "CREATE INDEX IF NOT EXISTS idx_chats_unread"
            "  ON chats (muted, unread_count, pinned DESC, last_msg_ts DESC)"
            "  WHERE archived = 0 AND unread_count > 0;"
            "CREATE INDEX IF NOT EXISTS idx_chats_favorite"
            "  ON chats (pinned DESC, last_msg_ts DESC)"
            "  WHERE archived = 0 AND favorite = 1;"
            "CREATE TABLE IF NOT EXISTS messages ("
            "  chat_jid TEXT NOT NULL,"
            "  msg_id TEXT NOT NULL,"
            "  sender_jid TEXT,"
            "  sender_name TEXT,"
            "  from_me INTEGER NOT NULL DEFAULT 0,"
            "  ts_ms INTEGER NOT NULL DEFAULT 0,"
            "  kind INTEGER NOT NULL DEFAULT 0,"
            "  status INTEGER NOT NULL DEFAULT 0,"
            "  text TEXT,"
            "  caption TEXT,"
            "  reply_to_id TEXT,"
            "  reply_sender_name TEXT,"
            "  reply_preview TEXT,"
            "  media_type TEXT,"
            "  media_mime TEXT,"
            "  media_direct_path TEXT,"
            "  media_key_b64 TEXT,"
            "  media_file_enc_sha256_b64 TEXT,"
            "  media_file_sha256_b64 TEXT,"
            "  media_file_length INTEGER NOT NULL DEFAULT 0,"
            "  media_width INTEGER NOT NULL DEFAULT 0,"
            "  media_height INTEGER NOT NULL DEFAULT 0,"
            "  media_duration_sec INTEGER NOT NULL DEFAULT 0,"
            "  media_file_name TEXT,"
            "  media_local_path TEXT,"
            "  media_waveform BLOB,"
            "  edited INTEGER NOT NULL DEFAULT 0,"
            "  local_req_id TEXT,"
            "  starred INTEGER NOT NULL DEFAULT 0,"
            "  forwarded INTEGER NOT NULL DEFAULT 0,"
            "  pinned_in_chat INTEGER NOT NULL DEFAULT 0,"
            "  extra_json TEXT,"
            "  media_thumb_path TEXT,"
            "  media_is_animated INTEGER NOT NULL DEFAULT 0,"
            "  PRIMARY KEY (chat_jid, msg_id)"
            ");"
            "CREATE INDEX IF NOT EXISTS idx_messages_chat_ts"
            "  ON messages (chat_jid, ts_ms DESC, msg_id DESC);"
            "CREATE INDEX IF NOT EXISTS idx_messages_local_req"
            "  ON messages (local_req_id) WHERE local_req_id IS NOT NULL;"
            "CREATE INDEX IF NOT EXISTS idx_messages_starred"
            "  ON messages (ts_ms DESC) WHERE starred = 1;"
            "CREATE INDEX IF NOT EXISTS idx_messages_media"
            "  ON messages (chat_jid, ts_ms DESC) WHERE kind IN (1, 2, 3, 4, 6);"
            "CREATE TABLE IF NOT EXISTS stickers ("
            "  sticker_id TEXT PRIMARY KEY,"
            "  direct_path TEXT,"
            "  media_key_b64 TEXT,"
            "  file_enc_sha256_b64 TEXT,"
            "  file_sha256_b64 TEXT,"
            "  file_length INTEGER NOT NULL DEFAULT 0,"
            "  mime_type TEXT,"
            "  width INTEGER NOT NULL DEFAULT 0,"
            "  height INTEGER NOT NULL DEFAULT 0,"
            "  is_animated INTEGER NOT NULL DEFAULT 0,"
            "  favorite INTEGER NOT NULL DEFAULT 0,"
            "  local_path TEXT,"
            "  last_used_ms INTEGER NOT NULL DEFAULT 0"
            ");"
            "CREATE INDEX IF NOT EXISTS idx_stickers_fav_used"
            "  ON stickers (favorite DESC, last_used_ms DESC);"
            "CREATE TABLE IF NOT EXISTS reactions ("
            "  chat_jid TEXT NOT NULL,"
            "  target_msg_id TEXT NOT NULL,"
            "  sender_jid TEXT NOT NULL,"
            "  emoji TEXT NOT NULL,"
            "  ts_ms INTEGER NOT NULL DEFAULT 0,"
            "  PRIMARY KEY (chat_jid, target_msg_id, sender_jid)"
            ");"
            "CREATE TABLE IF NOT EXISTS calls ("
            "  call_id TEXT PRIMARY KEY,"
            "  caller_jid TEXT NOT NULL,"
            "  caller_name TEXT,"
            "  is_video INTEGER NOT NULL DEFAULT 0,"
            "  is_group INTEGER NOT NULL DEFAULT 0,"
            "  ts_ms INTEGER NOT NULL DEFAULT 0"
            ");"
            "CREATE INDEX IF NOT EXISTS idx_calls_ts"
            "  ON calls (ts_ms DESC);"
            "CREATE TABLE IF NOT EXISTS status_updates ("
            "  status_id TEXT PRIMARY KEY,"
            "  sender_jid TEXT NOT NULL,"
            "  sender_name TEXT,"
            "  text TEXT,"
            "  ts_ms INTEGER NOT NULL DEFAULT 0,"
            "  viewed INTEGER NOT NULL DEFAULT 0"
            ");"
            "CREATE INDEX IF NOT EXISTS idx_status_updates_ts"
            "  ON status_updates (ts_ms DESC);"
            "CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5("
            "  text,"
            "  caption,"
            "  media_file_name,"
            "  content='messages',"
            "  content_rowid='rowid',"
            "  tokenize='unicode61 remove_diacritics 2'"
            ");"
            "CREATE TRIGGER IF NOT EXISTS messages_ai AFTER INSERT ON messages BEGIN"
            "  INSERT INTO messages_fts(rowid, text, caption, media_file_name)"
            "  VALUES (new.rowid, new.text, new.caption, new.media_file_name);"
            "END;"
            "CREATE TRIGGER IF NOT EXISTS messages_ad AFTER DELETE ON messages BEGIN"
            "  INSERT INTO messages_fts(messages_fts, rowid, text, caption, media_file_name)"
            "  VALUES ('delete', old.rowid, old.text, old.caption, old.media_file_name);"
            "END;"
            "CREATE TRIGGER IF NOT EXISTS messages_au AFTER UPDATE OF text, caption, media_file_name ON messages"
            "  WHEN (old.text IS NOT new.text OR old.caption IS NOT new.caption OR old.media_file_name IS NOT new.media_file_name)"
            "BEGIN"
            "  INSERT INTO messages_fts(messages_fts, rowid, text, caption, media_file_name)"
            "  VALUES ('delete', old.rowid, old.text, old.caption, old.media_file_name);"
            "  INSERT INTO messages_fts(rowid, text, caption, media_file_name)"
            "  VALUES (new.rowid, new.text, new.caption, new.media_file_name);"
            "END;"
            "CREATE TABLE IF NOT EXISTS kv ("
            "  k TEXT PRIMARY KEY,"
            "  v TEXT NOT NULL"
            ");";
        return sqlite3_exec(handle, kFreshV4DDL, NULL, NULL, NULL) == SQLITE_OK;
    }

    if (currentVersion < 1 || currentVersion >= kWASchemaVersion) {
        return NO;
    }

    if (currentVersion == 1) {
        static const char *kMigrateV1ToV2 =
            "DROP INDEX IF EXISTS idx_reactions_target;"
            "DROP INDEX IF EXISTS idx_messages_chat_ts;"
            "CREATE INDEX IF NOT EXISTS idx_messages_chat_ts"
            "  ON messages (chat_jid, ts_ms DESC, msg_id DESC);";
        if (sqlite3_exec(handle, kMigrateV1ToV2, NULL, NULL, NULL) != SQLITE_OK) {
            return NO;
        }
        currentVersion = 2;
    }

    if (currentVersion == 2) {
        // v2 -> v3: switch messages_fts to external-content table with triggers, null revoked searchable text,
        // rebuild FTS index, and add partial covering index for unread count & Unread filter.
        static const char *kMigrateV2ToV3 =
            "DROP TRIGGER IF EXISTS messages_ai;"
            "DROP TRIGGER IF EXISTS messages_ad;"
            "DROP TRIGGER IF EXISTS messages_au;"
            "DROP TABLE IF EXISTS messages_fts;"
            "UPDATE messages SET text = NULL, caption = NULL, media_file_name = NULL WHERE kind = 8;"
            "CREATE VIRTUAL TABLE messages_fts USING fts5("
            "  text,"
            "  caption,"
            "  media_file_name,"
            "  content='messages',"
            "  content_rowid='rowid',"
            "  tokenize='unicode61 remove_diacritics 2'"
            ");"
            "CREATE TRIGGER messages_ai AFTER INSERT ON messages BEGIN"
            "  INSERT INTO messages_fts(rowid, text, caption, media_file_name)"
            "  VALUES (new.rowid, new.text, new.caption, new.media_file_name);"
            "END;"
            "CREATE TRIGGER messages_ad AFTER DELETE ON messages BEGIN"
            "  INSERT INTO messages_fts(messages_fts, rowid, text, caption, media_file_name)"
            "  VALUES ('delete', old.rowid, old.text, old.caption, old.media_file_name);"
            "END;"
            "CREATE TRIGGER messages_au AFTER UPDATE OF text, caption, media_file_name ON messages"
            "  WHEN (old.text IS NOT new.text OR old.caption IS NOT new.caption OR old.media_file_name IS NOT new.media_file_name)"
            "BEGIN"
            "  INSERT INTO messages_fts(messages_fts, rowid, text, caption, media_file_name)"
            "  VALUES ('delete', old.rowid, old.text, old.caption, old.media_file_name);"
            "  INSERT INTO messages_fts(rowid, text, caption, media_file_name)"
            "  VALUES (new.rowid, new.text, new.caption, new.media_file_name);"
            "END;"
            "INSERT INTO messages_fts(messages_fts) VALUES('rebuild');"
            "CREATE INDEX IF NOT EXISTS idx_chats_unread"
            "  ON chats (muted, unread_count, pinned DESC, last_msg_ts DESC)"
            "  WHERE archived = 0 AND unread_count > 0;";
        if (sqlite3_exec(handle, kMigrateV2ToV3, NULL, NULL, NULL) != SQLITE_OK) {
            return NO;
        }
        currentVersion = 3;
    }

    if (currentVersion == 3) {
        // Additive v3 -> v4 migration preserving 100% of existing chats, messages, reactions, FTS5, and KV data.
        static const char *kMigrateV3ToV4 =
            "ALTER TABLE chats ADD COLUMN last_msg_sender_name TEXT;"
            "ALTER TABLE chats ADD COLUMN last_msg_kind INTEGER NOT NULL DEFAULT 0;"
            "ALTER TABLE chats ADD COLUMN topic TEXT;"
            "ALTER TABLE chats ADD COLUMN participants_json TEXT;"
            "ALTER TABLE chats ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0;"
            "ALTER TABLE chats ADD COLUMN linked_parent_jid TEXT;"
            "ALTER TABLE chats ADD COLUMN is_community INTEGER NOT NULL DEFAULT 0;"
            "ALTER TABLE messages ADD COLUMN starred INTEGER NOT NULL DEFAULT 0;"
            "ALTER TABLE messages ADD COLUMN forwarded INTEGER NOT NULL DEFAULT 0;"
            "ALTER TABLE messages ADD COLUMN pinned_in_chat INTEGER NOT NULL DEFAULT 0;"
            "CREATE TABLE IF NOT EXISTS calls ("
            "  call_id TEXT PRIMARY KEY,"
            "  caller_jid TEXT NOT NULL,"
            "  caller_name TEXT,"
            "  is_video INTEGER NOT NULL DEFAULT 0,"
            "  is_group INTEGER NOT NULL DEFAULT 0,"
            "  ts_ms INTEGER NOT NULL DEFAULT 0"
            ");"
            "CREATE INDEX IF NOT EXISTS idx_calls_ts"
            "  ON calls (ts_ms DESC);"
            "CREATE TABLE IF NOT EXISTS status_updates ("
            "  status_id TEXT PRIMARY KEY,"
            "  sender_jid TEXT NOT NULL,"
            "  sender_name TEXT,"
            "  text TEXT,"
            "  ts_ms INTEGER NOT NULL DEFAULT 0,"
            "  viewed INTEGER NOT NULL DEFAULT 0"
            ");"
            "CREATE INDEX IF NOT EXISTS idx_status_updates_ts"
            "  ON status_updates (ts_ms DESC);"
            "CREATE INDEX IF NOT EXISTS idx_messages_starred"
            "  ON messages (ts_ms DESC) WHERE starred = 1;"
            "CREATE INDEX IF NOT EXISTS idx_messages_media"
            "  ON messages (chat_jid, ts_ms DESC) WHERE kind IN (1, 2, 3, 4, 6);"
            "CREATE INDEX IF NOT EXISTS idx_chats_favorite"
            "  ON chats (pinned DESC, last_msg_ts DESC) WHERE archived = 0 AND favorite = 1;";
        if (sqlite3_exec(handle, kMigrateV3ToV4, NULL, NULL, NULL) != SQLITE_OK) {
            return NO;
        }
        currentVersion = 4;
    }

    if (currentVersion == 4) {
        // Additive v4 -> v5 migration: rich message payloads/thumbnails + stickers library & history backfill.
        static const char *kMigrateV4ToV5 =
            "ALTER TABLE messages ADD COLUMN extra_json TEXT;"
            "ALTER TABLE messages ADD COLUMN media_thumb_path TEXT;"
            "ALTER TABLE messages ADD COLUMN media_is_animated INTEGER NOT NULL DEFAULT 0;"
            "CREATE TABLE IF NOT EXISTS stickers ("
            "  sticker_id TEXT PRIMARY KEY,"
            "  direct_path TEXT,"
            "  media_key_b64 TEXT,"
            "  file_enc_sha256_b64 TEXT,"
            "  file_sha256_b64 TEXT,"
            "  file_length INTEGER NOT NULL DEFAULT 0,"
            "  mime_type TEXT,"
            "  width INTEGER NOT NULL DEFAULT 0,"
            "  height INTEGER NOT NULL DEFAULT 0,"
            "  is_animated INTEGER NOT NULL DEFAULT 0,"
            "  favorite INTEGER NOT NULL DEFAULT 0,"
            "  local_path TEXT,"
            "  last_used_ms INTEGER NOT NULL DEFAULT 0"
            ");"
            "CREATE INDEX IF NOT EXISTS idx_stickers_fav_used"
            "  ON stickers (favorite DESC, last_used_ms DESC);"
            "INSERT OR IGNORE INTO stickers ("
            "  sticker_id, direct_path, media_key_b64, file_enc_sha256_b64, file_sha256_b64,"
            "  file_length, mime_type, width, height, is_animated, favorite, local_path, last_used_ms"
            ") "
            "SELECT "
            "  COALESCE(NULLIF(media_file_enc_sha256_b64, ''), NULLIF(media_file_sha256_b64, ''), msg_id),"
            "  media_direct_path, media_key_b64, media_file_enc_sha256_b64, media_file_sha256_b64,"
            "  media_file_length, COALESCE(NULLIF(media_mime, ''), 'image/webp'),"
            "  media_width, media_height, media_is_animated, 0, media_local_path, MAX(ts_ms) "
            "FROM messages "
            "WHERE kind = 5 AND (media_direct_path IS NOT NULL OR media_local_path IS NOT NULL) "
            "GROUP BY COALESCE(NULLIF(media_file_enc_sha256_b64, ''), NULLIF(media_file_sha256_b64, ''), msg_id);";
        if (sqlite3_exec(handle, kMigrateV4ToV5, NULL, NULL, NULL) != SQLITE_OK) {
            return NO;
        }
    }

    return YES;
}

@implementation WADatabase

+ (NSURL *)defaultDataDirectoryURL {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    return [support URLByAppendingPathComponent:@"WhatsApp Native" isDirectory:YES];
}

+ (NSURL *)defaultDatabaseURL {
    return [self.defaultDataDirectoryURL URLByAppendingPathComponent:@"whatsapp.sqlite"];
}

+ (nullable instancetype)databaseAtURL:(NSURL *)url {
    if (!url.path.length) return nil;

    MCDBConfig cfg = MCDBConfigDefault(kWASchemaVersion, WAStmtSlotCount);
    cfg.threadSafe = YES;
    cfg.schemaVersion = kWASchemaVersion;
    cfg.busyTimeoutMs = 2000;
    cfg.cacheSizeKB = 1024;
    cfg.mmapSizeBytes = 16 * 1024 * 1024;
    cfg.journalSizeLimit = 1048576;
    cfg.walAutoCheckpoint = 250;
    cfg.foreignKeys = YES;
    cfg.secureDelete = YES;
    cfg.wipeOnSchemaMismatch = NO;

    MCDB *mcdb = [MCDB openAtURL:url
                          config:cfg
                         migrate:^BOOL(MCDB *db, int currentVersion, int targetVersion) {
                             return WAMigrateSchema(db, currentVersion, targetVersion);
                         }];
    if (!mcdb) return nil;
    return [[WADatabase alloc] _initWithMCDB:mcdb];
}

- (instancetype)_initWithMCDB:(MCDB *)db {
    if (!(self = [super init])) return nil;
    _db = db;
    return self;
}

- (void)dealloc {
    [_db close];
}

- (NSURL *)url {
    return _db.url;
}

- (NSString *)journalMode {
    return _db.journalMode;
}

- (int)schemaVersion {
    return _db.schemaVersion;
}

#pragma mark - Managed Media Cleanup

- (void)unlinkManagedMediaPathIfSafe:(NSString * _Nullable)mediaLocalPath {
    NSURL *dbURL = _db.url;
    if (!mediaLocalPath.length || !dbURL) return;
    NSString *basePath = dbURL.URLByDeletingLastPathComponent.path;
    NSString *resolvedTarget = [[mediaLocalPath stringByStandardizingPath] stringByResolvingSymlinksInPath];
    if (!resolvedTarget.fileSystemRepresentation) return;
    for (NSString *subDir in @[ @"media/files", @"media/sent", @"media/thumbs" ]) {
        NSString *managedDir = [[basePath stringByAppendingPathComponent:subDir] stringByStandardizingPath];
        NSString *resolvedPrefix = [managedDir stringByResolvingSymlinksInPath];
        if (![resolvedPrefix hasSuffix:@"/"]) {
            resolvedPrefix = [resolvedPrefix stringByAppendingString:@"/"];
        }
        if ([resolvedTarget hasPrefix:resolvedPrefix]) {
            unlink(resolvedTarget.fileSystemRepresentation);
            return;
        }
    }
}

#pragma mark - Row Decoders

- (WAChat *)chatFromStmt:(sqlite3_stmt *)stmt {
    NSString *jid = MCDBColString(stmt, 0) ?: @"";
    NSString *name = MCDBColString(stmt, 1) ?: @"";
    NSString *phone = MCDBColString(stmt, 2);
    BOOL isGroup = sqlite3_column_int(stmt, 3) != 0;
    NSString *avatarPath = MCDBColString(stmt, 4);
    NSString *lastMsgID = MCDBColString(stmt, 5);
    NSString *lastPreview = MCDBColString(stmt, 6);
    int64_t lastTs = sqlite3_column_int64(stmt, 7);
    BOOL lastFromMe = sqlite3_column_int(stmt, 8) != 0;
    WAMessageStatus lastStatus = (WAMessageStatus)sqlite3_column_int(stmt, 9);
    NSInteger unread = (NSInteger)sqlite3_column_int(stmt, 10);
    BOOL pinned = sqlite3_column_int(stmt, 11) != 0;
    BOOL muted = sqlite3_column_int(stmt, 12) != 0;
    BOOL archived = sqlite3_column_int(stmt, 13) != 0;
    NSString *draft = MCDBColString(stmt, 14);
    NSString *lastSenderName = MCDBColString(stmt, 15);
    WAMessageKind lastKind = (WAMessageKind)sqlite3_column_int(stmt, 16);
    NSString *topic = MCDBColString(stmt, 17);
    NSString *participantsJSON = MCDBColString(stmt, 18);
    NSArray<WAGroupParticipant *> *participants = WADeserializeGroupParticipantsJSON(participantsJSON);
    BOOL favorite = sqlite3_column_int(stmt, 19) != 0;
    NSString *linkedParentJID = MCDBColString(stmt, 20);
    BOOL isCommunity = sqlite3_column_int(stmt, 21) != 0;
    return [[WAChat alloc] initWithJID:jid
                                  name:name
                           phoneNumber:phone
                               isGroup:isGroup
                            avatarPath:avatarPath
                         lastMessageID:lastMsgID
                    lastMessagePreview:lastPreview
                lastMessageTimestampMs:lastTs
                     lastMessageFromMe:lastFromMe
                     lastMessageStatus:lastStatus
                 lastMessageSenderName:lastSenderName
                       lastMessageKind:lastKind
                           unreadCount:unread
                                pinned:pinned
                                 muted:muted
                              archived:archived
                              favorite:favorite
                             draftText:draft
                          presenceText:nil
                                 topic:topic
                          participants:participants
                       linkedParentJID:linkedParentJID
                           isCommunity:isCommunity];
}

- (WAMessage *)messageFromStmt:(sqlite3_stmt *)stmt reactions:(NSArray<WAReaction *> *)reactions {
    NSString *chatJID = MCDBColString(stmt, 0) ?: @"";
    NSString *msgID = MCDBColString(stmt, 1) ?: @"";
    NSString *senderJID = MCDBColString(stmt, 2);
    NSString *senderName = MCDBColString(stmt, 3);
    BOOL fromMe = sqlite3_column_int(stmt, 4) != 0;
    int64_t tsMs = sqlite3_column_int64(stmt, 5);
    WAMessageKind kind = (WAMessageKind)sqlite3_column_int(stmt, 6);
    WAMessageStatus status = (WAMessageStatus)sqlite3_column_int(stmt, 7);
    NSString *text = MCDBColString(stmt, 8);
    NSString *caption = MCDBColString(stmt, 9);
    NSString *replyToID = MCDBColString(stmt, 10);
    NSString *replySender = MCDBColString(stmt, 11);
    NSString *replyPreview = MCDBColString(stmt, 12);

    NSString *mediaType = MCDBColString(stmt, 13);
    NSString *mediaMime = MCDBColString(stmt, 14);
    NSString *mediaDirectPath = MCDBColString(stmt, 15);
    NSString *mediaKey = MCDBColString(stmt, 16);
    NSString *mediaEncSha = MCDBColString(stmt, 17);
    NSString *mediaSha = MCDBColString(stmt, 18);
    uint64_t mediaLen = (uint64_t)MAX((int64_t)0, sqlite3_column_int64(stmt, 19));
    int32_t mediaW = sqlite3_column_int(stmt, 20);
    int32_t mediaH = sqlite3_column_int(stmt, 21);
    int32_t mediaDur = sqlite3_column_int(stmt, 22);
    NSString *mediaFileName = MCDBColString(stmt, 23);
    NSString *mediaLocalPath = MCDBColString(stmt, 24);
    NSData *mediaWaveform = MCDBColBlob(stmt, 25);
    BOOL edited = sqlite3_column_int(stmt, 26) != 0;
    NSString *localReqID = MCDBColString(stmt, 27);
    BOOL starred = sqlite3_column_int(stmt, 28) != 0;
    BOOL forwarded = sqlite3_column_int(stmt, 29) != 0;
    BOOL pinnedInChat = sqlite3_column_int(stmt, 30) != 0;
    NSString *extraJSON = MCDBColString(stmt, 31);
    NSString *mediaThumbPath = MCDBColString(stmt, 32);
    BOOL mediaIsAnimated = sqlite3_column_int(stmt, 33) != 0;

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

    return [[WAMessage alloc] initWithMsgID:msgID
                                    chatJID:chatJID
                                  senderJID:senderJID
                                 senderName:senderName
                                     fromMe:fromMe
                                timestampMs:tsMs
                                       kind:kind
                                     status:status
                                       text:text
                                    caption:caption
                                  replyToID:replyToID
                            replySenderName:replySender
                               replyPreview:replyPreview
                                      media:media
                                  reactions:reactions
                                     edited:edited
                                    starred:starred
                                  forwarded:forwarded
                               pinnedInChat:pinnedInChat
                                 localReqID:localReqID
                                  extraJSON:extraJSON
                                  thumbPath:mediaThumbPath];
}

#pragma mark - Internal Locked Helpers

- (int64_t)rowIDInDB:(MCDB *)db
             forChat:(NSString *)chatJID
               msgID:(NSString *)msgID
             outTsMs:(int64_t * _Nullable)outTsMs {
    if (outTsMs) *outTsMs = 0;
    sqlite3_stmt *stmt = [db stmtForSlot:WAStmtMsgRowIDAndTs
                                     sql:"SELECT rowid, ts_ms FROM messages WHERE chat_jid = ?1 AND msg_id = ?2;"];
    if (!stmt) return 0;
    MCDBBindText(stmt, 1, chatJID);
    MCDBBindText(stmt, 2, msgID);
    int64_t rowID = 0;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        rowID = sqlite3_column_int64(stmt, 0);
        if (outTsMs) *outTsMs = sqlite3_column_int64(stmt, 1);
    }
    MCDBResetStmt(stmt);
    return rowID;
}

- (NSArray<WAReaction *> *)reactionsInDB:(MCDB *)db
                                 forChat:(NSString *)chatJID
                             targetMsgID:(NSString *)targetMsgID {
    sqlite3_stmt *stmt = [db stmtForSlot:WAStmtReactionsForMsg
                                     sql:"SELECT emoji, sender_jid, ts_ms FROM reactions "
                                         "WHERE chat_jid = ?1 AND target_msg_id = ?2 "
                                         "ORDER BY ts_ms ASC, sender_jid ASC;"];
    if (!stmt) return @[];
    MCDBBindText(stmt, 1, chatJID);
    MCDBBindText(stmt, 2, targetMsgID);
    NSMutableArray<WAReaction *> *reactions = nil;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        if (!reactions) reactions = [NSMutableArray arrayWithCapacity:4];
        NSString *emoji = MCDBColString(stmt, 0) ?: @"";
        NSString *sender = MCDBColString(stmt, 1) ?: @"";
        int64_t ts = sqlite3_column_int64(stmt, 2);
        [reactions addObject:[[WAReaction alloc] initWithEmoji:emoji senderJID:sender timestampMs:ts]];
    }
    MCDBResetStmt(stmt);
    return reactions ?: @[];
}

- (void)ensureChatRowInDB:(MCDB *)db
                  chatJID:(NSString *)chatJID
             fallbackName:(NSString * _Nullable)fallbackName {
    sqlite3_stmt *stmt = [db stmtForSlot:WAStmtEnsureChatRow
                                     sql:"INSERT OR IGNORE INTO chats (jid, name, phone_number, is_group) "
                                         "VALUES (?1, ?2, ?3, ?4);"];
    if (!stmt) return;
    BOOL isGroup = WAIsGroupJID(chatJID);
    NSString *phone = isGroup ? nil : WAFormatPhoneFromJID(chatJID);
    MCDBBindText(stmt, 1, chatJID);
    MCDBBindText(stmt, 2, (!isGroup && fallbackName.length) ? fallbackName : @"");
    MCDBBindOptText(stmt, 3, phone);
    sqlite3_bind_int(stmt, 4, isGroup ? 1 : 0);
    [db checkResult:sqlite3_step(stmt)];
    MCDBResetStmt(stmt);
}

- (void)upsertStickerInDB:(MCDB *)db sticker:(WAStickerItem *)sticker preserveFavorite:(BOOL)preserveFavorite {
    if (!sticker.stickerID.length) return;

    // App State favoriteSticker indexes by file_sha256_b64 while chat backfills may key by
    // file_enc_sha256_b64; match existing rows by any hash so favorites merge in-place without duplicates.
    NSString *targetID = sticker.stickerID;
    sqlite3_stmt *findStmt = [db stmtForSlot:WAStmtFindStickerByHash
        sql:"SELECT sticker_id FROM stickers "
            "WHERE sticker_id = ?1 "
            "   OR (length(?2) > 0 AND (file_sha256_b64 = ?2 OR sticker_id = ?2)) "
            "   OR (length(?3) > 0 AND (file_enc_sha256_b64 = ?3 OR sticker_id = ?3)) "
            "LIMIT 1;"];
    if (findStmt) {
        MCDBBindText(findStmt, 1, sticker.stickerID);
        MCDBBindText(findStmt, 2, sticker.fileSha256B64 ?: @"");
        MCDBBindText(findStmt, 3, sticker.fileEncSha256B64 ?: @"");
        if (sqlite3_step(findStmt) == SQLITE_ROW) {
            NSString *existing = MCDBColString(findStmt, 0);
            if (existing.length) targetID = existing;
        }
        MCDBResetStmt(findStmt);
    }

    sqlite3_stmt *stmt = [db stmtForSlot:WAStmtUpsertSticker
        sql:"INSERT INTO stickers ("
            "  sticker_id, direct_path, media_key_b64, file_enc_sha256_b64, file_sha256_b64,"
            "  file_length, mime_type, width, height, is_animated, favorite, local_path, last_used_ms"
            ") VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, MAX(0, ?11), ?12, ?13) "
            "ON CONFLICT(sticker_id) DO UPDATE SET "
            "  direct_path = COALESCE(NULLIF(excluded.direct_path, ''), stickers.direct_path),"
            "  media_key_b64 = COALESCE(NULLIF(excluded.media_key_b64, ''), stickers.media_key_b64),"
            "  file_enc_sha256_b64 = COALESCE(NULLIF(excluded.file_enc_sha256_b64, ''), stickers.file_enc_sha256_b64),"
            "  file_sha256_b64 = COALESCE(NULLIF(excluded.file_sha256_b64, ''), stickers.file_sha256_b64),"
            "  file_length = CASE WHEN excluded.file_length > 0 THEN excluded.file_length ELSE stickers.file_length END,"
            "  mime_type = COALESCE(NULLIF(excluded.mime_type, ''), stickers.mime_type),"
            "  width = CASE WHEN excluded.width > 0 THEN excluded.width ELSE stickers.width END,"
            "  height = CASE WHEN excluded.height > 0 THEN excluded.height ELSE stickers.height END,"
            "  is_animated = MAX(stickers.is_animated, excluded.is_animated),"
            "  favorite = CASE WHEN ?11 < 0 THEN stickers.favorite ELSE ?11 END,"
            "  local_path = COALESCE(NULLIF(excluded.local_path, ''), stickers.local_path),"
            "  last_used_ms = MAX(stickers.last_used_ms, excluded.last_used_ms);"];
    if (!stmt) return;
    MCDBBindText(stmt, 1, targetID);
    MCDBBindOptText(stmt, 2, sticker.directPath);
    MCDBBindOptText(stmt, 3, sticker.mediaKeyB64);
    MCDBBindOptText(stmt, 4, sticker.fileEncSha256B64);
    MCDBBindOptText(stmt, 5, sticker.fileSha256B64);
    sqlite3_bind_int64(stmt, 6, (int64_t)sticker.fileLength);
    MCDBBindOptText(stmt, 7, sticker.mimeType);
    sqlite3_bind_int(stmt, 8, sticker.width);
    sqlite3_bind_int(stmt, 9, sticker.height);
    sqlite3_bind_int(stmt, 10, sticker.isAnimated ? 1 : 0);
    sqlite3_bind_int(stmt, 11, preserveFavorite ? -1 : (sticker.favorite ? 1 : 0));
    MCDBBindOptText(stmt, 12, sticker.localPath);
    sqlite3_bind_int64(stmt, 13, sticker.lastUsedMs);
    [db checkResult:sqlite3_step(stmt)];
    MCDBResetStmt(stmt);
}

#pragma mark - KV Store

- (NSDictionary<NSString *, NSString *> *)allKV {
    NSMutableDictionary<NSString *, NSString *> *kv = [NSMutableDictionary dictionaryWithCapacity:8];
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtKVGetAll sql:"SELECT k, v FROM kv;"];
        if (!stmt) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            NSString *k = MCDBColString(stmt, 0);
            NSString *v = MCDBColString(stmt, 1);
            if (k.length && v != nil) {
                kv[k] = v;
            }
        }
        MCDBResetStmt(stmt);
    }];
    return kv;
}

- (NSString *)kvForKey:(NSString *)key {
    if (!key.length) return nil;
    __block NSString *value = nil;
    [_db withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = [db stmtForSlot:WAStmtKVGet sql:"SELECT v FROM kv WHERE k = ?1;"];
        if (!stmt) return;
        MCDBBindText(stmt, 1, key);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            value = MCDBColString(stmt, 0);
        }
        MCDBResetStmt(stmt);
    }];
    return value;
}

- (void)setKV:(NSString *)value forKey:(NSString *)key {
    if (!key.length) return;
    [_db transaction:^(MCDB *db) {
        if (!value) {
            sqlite3_stmt *stmt = [db stmtForSlot:WAStmtKVDelete sql:"DELETE FROM kv WHERE k = ?1;"];
            if (!stmt) return;
            MCDBBindText(stmt, 1, key);
            [db checkResult:sqlite3_step(stmt)];
            MCDBResetStmt(stmt);
        } else {
            sqlite3_stmt *stmt = [db stmtForSlot:WAStmtKVSet
                sql:"INSERT INTO kv (k, v) VALUES (?1, ?2) "
                    "ON CONFLICT(k) DO UPDATE SET v = excluded.v;"];
            if (!stmt) return;
            MCDBBindText(stmt, 1, key);
            MCDBBindText(stmt, 2, value);
            [db checkResult:sqlite3_step(stmt)];
            MCDBResetStmt(stmt);
        }
    }];
}

#pragma mark - Memory Reclaim, Logout Wipe & Lifecycle

- (void)trimMemory {
    [_db shrinkMemory];
}

- (void)checkpointPassive {
    [_db checkpointPassive];
}

- (void)checkpointTruncate {
    [_db checkpointTruncate];
}

- (void)clearAllData {
    // Delete all rows and purge FTS5 index BEFORE VACUUM so external-content rowids stay 100% consistent.
    [_db transaction:^(MCDB *db) {
        static const char *kWipeSQL =
            "DELETE FROM reactions;"
            "DELETE FROM messages;"
            "INSERT INTO messages_fts(messages_fts) VALUES('delete-all');"
            "DELETE FROM calls;"
            "DELETE FROM status_updates;"
            "DELETE FROM stickers;"
            "DELETE FROM chats;"
            "DELETE FROM kv;";
        if (sqlite3_exec(db.handle, kWipeSQL, NULL, NULL, NULL) != SQLITE_OK) {
            [db markTransactionFailed];
        }
    }];

    [_db withLock:^(MCDB *db) {
        sqlite3_exec(db.handle, "VACUUM;", NULL, NULL, NULL);
    }];

    [_db checkpointTruncate];
    WAChmodSQLiteFilesAtURL(_db.url);

    NSURL *url = _db.url;
    if (url) {
        NSURL *parentDir = url.URLByDeletingLastPathComponent;
        NSFileManager *fm = NSFileManager.defaultManager;
        for (NSString *sub in @[ @"media/files", @"media/avatars", @"media/thumbs" ]) {
            NSURL *target = [parentDir URLByAppendingPathComponent:sub isDirectory:YES];
            if ([fm fileExistsAtPath:target.path]) {
                [fm removeItemAtURL:target error:nil];
            }
        }
    }
}

- (void)close {
    [_db close];
}

@end
