// SQLite3 WAL wrapper with O(1) persistent prepared statements and safe corrupt-only recovery.
#import "mc_db.h"

#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>

MCDBConfig MCDBConfigDefault(int schemaVersion, NSUInteger stmtSlotCount) {
    MCDBConfig cfg;
    cfg.schemaVersion = schemaVersion;
    cfg.busyTimeoutMs = 2000;
    cfg.cacheSizeKB = 2048;
    cfg.mmapSizeBytes = 67108864; // 64 MiB clean file-backed mmap
    cfg.journalSizeLimit = 2097152; // 2 MiB WAL cap
    cfg.walAutoCheckpoint = 500;
    cfg.foreignKeys = YES;
    cfg.secureDelete = YES;
    cfg.wipeOnSchemaMismatch = NO;
    cfg.threadSafe = YES;
    cfg.stmtSlotCount = stmtSlotCount;
    return cfg;
}

static void MCRemoveSQLiteFiles(NSURL *url) {
    NSString *base = url.path;
    if (!base.length) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *suffix in @[ @"", @"-wal", @"-shm" ]) {
        [fm removeItemAtPath:[base stringByAppendingString:suffix] error:nil];
    }
}

static void MCChmodSQLiteFiles(NSURL *url) {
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

BOOL MCDBEnsurePrivateFolder(NSURL *folderURL) {
    if (!folderURL.path.length) return NO;
    NSError *err = nil;
    BOOL ok = [NSFileManager.defaultManager createDirectoryAtURL:folderURL
                                     withIntermediateDirectories:YES
                                                      attributes:@{ NSFilePosixPermissions: @(0700) }
                                                           error:&err];
    const char *fsPath = folderURL.fileSystemRepresentation;
    if (fsPath) {
        struct stat st;
        if (stat(fsPath, &st) == 0 && (st.st_mode & 0777) != 0700) {
            chmod(fsPath, 0700);
        }
    }
    // Check existing backup-exclusion xattr first so we do not rewrite metadata on every launch.
    id excluded = nil;
    BOOL got = [folderURL getResourceValue:&excluded forKey:NSURLIsExcludedFromBackupKey error:nil];
    if (!got || ![excluded isKindOfClass:NSNumber.class] || ![(NSNumber *)excluded boolValue]) {
        [folderURL setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    }
    return ok;
}

@implementation MCDB {
    sqlite3 *_db;
    NSURL *_url;
    NSRecursiveLock *_lock;
    sqlite3_stmt **_stmts;
    NSUInteger _stmtSlotCount;
    NSInteger _txDepth;
    BOOL _inTransaction;
    BOOL _txFailed;
}

- (instancetype)_initWithHandle:(sqlite3 *)handle
                            url:(NSURL *)url
                     threadSafe:(BOOL)threadSafe
                  stmtSlotCount:(NSUInteger)stmtSlotCount {
    if (!(self = [super init])) return nil;
    _db = handle;
    _url = [url copy];
    if (threadSafe) {
        _lock = [NSRecursiveLock new];
    }
    _stmtSlotCount = stmtSlotCount;
    if (stmtSlotCount > 0) {
        _stmts = (sqlite3_stmt **)calloc(stmtSlotCount, sizeof(sqlite3_stmt *));
        if (!_stmts) {
            _stmtSlotCount = 0;
        }
    }
    return self;
}

+ (nullable instancetype)_openOnceAtURL:(NSURL *)url
                                 config:(MCDBConfig)config
                                migrate:(nullable MCDBMigrateBlock)migrate
                           outErrorCode:(int *)outErrCode {
    if (outErrCode) *outErrCode = SQLITE_OK;
    const char *fsPath = url.fileSystemRepresentation;
    if (!fsPath) {
        if (outErrCode) *outErrCode = SQLITE_CANTOPEN;
        return nil;
    }

    sqlite3 *handle = NULL;
    int rc = sqlite3_open_v2(fsPath,
                             &handle,
                             SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX,
                             NULL);
    if (rc != SQLITE_OK) {
        if (outErrCode) *outErrCode = rc;
        if (handle) sqlite3_close(handle);
        return nil;
    }

    MCChmodSQLiteFiles(url);
    if (config.busyTimeoutMs > 0) {
        sqlite3_busy_timeout(handle, config.busyTimeoutMs);
    }

    MCDB *db = [[MCDB alloc] _initWithHandle:handle
                                         url:url
                                  threadSafe:config.threadSafe
                               stmtSlotCount:config.stmtSlotCount];
    if (!db) {
        sqlite3_close(handle);
        if (outErrCode) *outErrCode = SQLITE_NOMEM;
        return nil;
    }

    int schemaErr = SQLITE_OK;
    if (![db _configureAndMigrateWithConfig:config migrate:migrate outErrorCode:&schemaErr]) {
        if (outErrCode) *outErrCode = schemaErr;
        [db close];
        return nil;
    }

    MCChmodSQLiteFiles(url);
    return db;
}

+ (nullable instancetype)openAtURL:(NSURL *)url
                            config:(MCDBConfig)config
                           migrate:(nullable MCDBMigrateBlock)migrate {
    if (!url.path.length) return nil;
    NSURL *folder = url.URLByDeletingLastPathComponent;
    if (folder) {
        MCDBEnsurePrivateFolder(folder);
    }

    int errCode = SQLITE_OK;
    MCDB *db = [self _openOnceAtURL:url config:config migrate:migrate outErrorCode:&errCode];
    if (db) return db;

    // Auto-recover ONLY on corruption / non-database files, or explicit wipeOnSchemaMismatch.
    // Never wipe on SQLITE_BUSY, permission errors, or newer schema versions when wipeOnSchemaMismatch is NO.
    int baseErr = errCode & 0xFF;
    BOOL isCorrupt = (baseErr == SQLITE_CORRUPT || baseErr == SQLITE_NOTADB);
    BOOL shouldWipeSchema = (baseErr == SQLITE_SCHEMA && config.wipeOnSchemaMismatch);
    if (isCorrupt || shouldWipeSchema) {
        MCRemoveSQLiteFiles(url);
        int retryErr = SQLITE_OK;
        return [self _openOnceAtURL:url config:config migrate:migrate outErrorCode:&retryErr];
    }
    return nil;
}

- (void)dealloc {
    [self close];
    free(_stmts);
    _stmts = NULL;
}

- (sqlite3 *)handle {
    return _db;
}

- (NSURL *)url {
    return _url;
}

- (int)_readUserVersionWithErrorCode:(int *)outErrCode {
    if (outErrCode) *outErrCode = SQLITE_OK;
    if (!_db) return -1;
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(_db, "PRAGMA user_version;", -1, &stmt, NULL);
    int ver = -1;
    if (rc == SQLITE_OK) {
        rc = sqlite3_step(stmt);
        if (rc == SQLITE_ROW) {
            ver = sqlite3_column_int(stmt, 0);
        } else if (outErrCode) {
            *outErrCode = rc;
        }
    } else if (outErrCode) {
        *outErrCode = rc;
    }
    sqlite3_finalize(stmt);
    return ver;
}

- (BOOL)_configureAndMigrateWithConfig:(MCDBConfig)config
                               migrate:(nullable MCDBMigrateBlock)migrate
                          outErrorCode:(int *)outErrCode {
    if (outErrCode) *outErrCode = SQLITE_OK;

    char pragmas[512];
    int cacheKB = config.cacheSizeKB > 0 ? config.cacheSizeKB : 2048;
    int64_t mmapBytes = config.mmapSizeBytes >= 0 ? config.mmapSizeBytes : 0;
    int64_t journalLim = config.journalSizeLimit > 0 ? config.journalSizeLimit : 2097152;
    int walCkpt = config.walAutoCheckpoint > 0 ? config.walAutoCheckpoint : 500;

    snprintf(pragmas, sizeof(pragmas),
             "PRAGMA journal_mode=WAL;"
             "PRAGMA synchronous=NORMAL;"
             "PRAGMA temp_store=MEMORY;"
             "PRAGMA cache_size=-%d;"
             "PRAGMA mmap_size=%lld;"
             "PRAGMA journal_size_limit=%lld;"
             "PRAGMA wal_autocheckpoint=%d;"
             "PRAGMA foreign_keys=%s;"
             "PRAGMA secure_delete=%s;",
             cacheKB,
             (long long)mmapBytes,
             (long long)journalLim,
             walCkpt,
             config.foreignKeys ? "ON" : "OFF",
             config.secureDelete ? "FAST" : "OFF");

    int rc = sqlite3_exec(_db, pragmas, NULL, NULL, NULL);
    if (rc != SQLITE_OK) {
        if (outErrCode) *outErrCode = rc;
        return NO;
    }

    int verErr = SQLITE_OK;
    int currentVer = [self _readUserVersionWithErrorCode:&verErr];
    if (currentVer < 0) {
        if (outErrCode) *outErrCode = (verErr != SQLITE_OK) ? verErr : sqlite3_errcode(_db);
        return NO;
    }

    if (currentVer == config.schemaVersion) {
        return YES;
    }

    if (currentVer > config.schemaVersion) {
        if (outErrCode) *outErrCode = SQLITE_SCHEMA;
        return NO;
    }

    if (migrate) {
        __block BOOL migrateOK = NO;
        BOOL committed = [self transaction:^(MCDB *txDB) {
            migrateOK = migrate(txDB, currentVer, config.schemaVersion);
            if (!migrateOK) {
                [txDB markTransactionFailed];
                return;
            }
            if (!txDB->_txFailed) {
                char verSQL[64];
                snprintf(verSQL, sizeof(verSQL), "PRAGMA user_version = %d;", config.schemaVersion);
                int vrc = sqlite3_exec(txDB->_db, verSQL, NULL, NULL, NULL);
                if (vrc != SQLITE_OK) {
                    [txDB markTransactionFailed];
                    migrateOK = NO;
                }
            }
        }];
        if (!committed || !migrateOK) {
            int lastErr = _db ? sqlite3_errcode(_db) : SQLITE_SCHEMA;
            int baseLast = lastErr & 0xFF;
            if (outErrCode) {
                *outErrCode = (baseLast == SQLITE_CORRUPT || baseLast == SQLITE_NOTADB || baseLast == SQLITE_BUSY)
                    ? lastErr
                    : SQLITE_SCHEMA;
            }
            return NO;
        }
        return YES;
    }

    if (currentVer == 0 && config.schemaVersion > 0) {
        char verSQL[64];
        snprintf(verSQL, sizeof(verSQL), "PRAGMA user_version = %d;", config.schemaVersion);
        int vrc = sqlite3_exec(_db, verSQL, NULL, NULL, NULL);
        if (vrc != SQLITE_OK) {
            if (outErrCode) *outErrCode = vrc;
            return NO;
        }
        return YES;
    }

    if (outErrCode) *outErrCode = SQLITE_SCHEMA;
    return NO;
}

- (NSString *)journalMode {
    __block NSString *mode = @"";
    [self withLock:^(MCDB *db) {
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db->_db, "PRAGMA journal_mode;", -1, &stmt, NULL) == SQLITE_OK &&
            sqlite3_step(stmt) == SQLITE_ROW) {
            mode = MCDBColString(stmt, 0) ?: @"";
        }
        sqlite3_finalize(stmt);
    }];
    return mode;
}

- (int)schemaVersion {
    __block int ver = -1;
    [self withLock:^(MCDB *db) {
        ver = [db _readUserVersionWithErrorCode:NULL];
    }];
    return ver;
}

- (void)withLock:(void (^)(MCDB *db))block {
    if (!block) return;
    [_lock lock];
    @try {
        if (_db) {
            block(self);
        }
    } @finally {
        [_lock unlock];
    }
}

- (BOOL)transaction:(void (^)(MCDB *db))block {
    if (!block) return NO;
    [_lock lock];
    if (!_db) {
        [_lock unlock];
        return NO;
    }

    BOOL isOuter = (_txDepth == 0);
    if (isOuter) {
        _txFailed = NO;
        if (sqlite3_exec(_db, "BEGIN IMMEDIATE;", NULL, NULL, NULL) != SQLITE_OK) {
            [_lock unlock];
            return NO;
        }
        _inTransaction = YES;
    }

    _txDepth++;
    BOOL committed = YES;
    @try {
        block(self);
    } @catch (NSException *ex) {
        _txFailed = YES;
        @throw ex;
    } @finally {
        _txDepth--;
        if (isOuter && _inTransaction) {
            if (_txFailed) {
                sqlite3_exec(_db, "ROLLBACK;", NULL, NULL, NULL);
                committed = NO;
            } else {
                int rc = sqlite3_exec(_db, "COMMIT;", NULL, NULL, NULL);
                if (rc != SQLITE_OK) {
                    sqlite3_exec(_db, "ROLLBACK;", NULL, NULL, NULL);
                    committed = NO;
                }
            }
            _inTransaction = NO;
        } else {
            committed = !_txFailed;
        }
        [_lock unlock];
    }
    return committed;
}

- (void)markTransactionFailed {
    if (_inTransaction) {
        _txFailed = YES;
    }
}

- (BOOL)checkResult:(int)rc {
    if (rc == SQLITE_OK || rc == SQLITE_ROW || rc == SQLITE_DONE) {
        return YES;
    }
    if (_inTransaction) {
        _txFailed = YES;
    }
    return NO;
}

- (nullable sqlite3_stmt *)stmtForSlot:(NSUInteger)slot sql:(const char *)sql {
    if (!_db || !sql || !_stmts || slot >= _stmtSlotCount) return NULL;
    sqlite3_stmt *stmt = _stmts[slot];
    if (stmt) {
        sqlite3_reset(stmt);
        sqlite3_clear_bindings(stmt);
        return stmt;
    }
    if (sqlite3_prepare_v3(_db, sql, -1, SQLITE_PREPARE_PERSISTENT, &stmt, NULL) != SQLITE_OK) {
        if (_inTransaction) _txFailed = YES;
        return NULL;
    }
    _stmts[slot] = stmt;
    return stmt;
}

- (void)setBusyTimeoutMs:(int)ms {
    [self withLock:^(MCDB *db) {
        sqlite3_busy_timeout(db->_db, ms);
    }];
}

- (void)shrinkMemory {
    [self withLock:^(MCDB *db) {
        sqlite3_db_release_memory(db->_db);
        sqlite3_exec(db->_db, "PRAGMA shrink_memory;", NULL, NULL, NULL);
    }];
}

- (void)checkpointPassive {
    [self withLock:^(MCDB *db) {
        sqlite3_wal_checkpoint_v2(db->_db, NULL, SQLITE_CHECKPOINT_PASSIVE, NULL, NULL);
        sqlite3_db_release_memory(db->_db);
        sqlite3_exec(db->_db, "PRAGMA shrink_memory;", NULL, NULL, NULL);
    }];
}

- (void)checkpointTruncate {
    [self withLock:^(MCDB *db) {
        sqlite3_wal_checkpoint_v2(db->_db, NULL, SQLITE_CHECKPOINT_TRUNCATE, NULL, NULL);
        sqlite3_db_release_memory(db->_db);
        sqlite3_exec(db->_db, "PRAGMA shrink_memory;", NULL, NULL, NULL);
    }];
}

- (void)close {
    [_lock lock];
    if (_db) {
        if (_stmts) {
            for (NSUInteger i = 0; i < _stmtSlotCount; i++) {
                if (_stmts[i]) {
                    sqlite3_finalize(_stmts[i]);
                    _stmts[i] = NULL;
                }
            }
        }
        sqlite3_close(_db);
        _db = NULL;
    }
    [_lock unlock];
}

- (void)deleteFiles {
    [self close];
    MCRemoveSQLiteFiles(_url);
}

@end
