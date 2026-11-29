// SQLite3 WAL wrapper with O(1) persistent prepared statement slots and corrupt-only recovery.
#import <Foundation/Foundation.h>
#import <sqlite3.h>

NS_ASSUME_NONNULL_BEGIN

@class MCDB;

typedef struct {
    int schemaVersion;
    int busyTimeoutMs;
    int cacheSizeKB;
    int64_t mmapSizeBytes;
    int64_t journalSizeLimit;
    int walAutoCheckpoint;
    BOOL foreignKeys;
    BOOL secureDelete;
    BOOL wipeOnSchemaMismatch;
    BOOL threadSafe;
    NSUInteger stmtSlotCount;
} MCDBConfig;

MCDBConfig MCDBConfigDefault(int schemaVersion, NSUInteger stmtSlotCount);

/// Ensures `folderURL` exists with 0700 permissions and backup exclusion without rewriting xattrs needlessly.
BOOL MCDBEnsurePrivateFolder(NSURL *folderURL);

typedef BOOL (^MCDBMigrateBlock)(MCDB *db, int currentVersion, int targetVersion);

@interface MCDB : NSObject
@property (nonatomic, readonly, nullable) sqlite3 *handle;
@property (nonatomic, readonly) NSURL *url;
@property (nonatomic, readonly, copy) NSString *journalMode;
@property (nonatomic, readonly) int schemaVersion;

/// Opens a WAL database at `url`, applying pragmas and running `migrate` inside a transaction when needed.
/// Auto-recovers only on SQLITE_CORRUPT/SQLITE_NOTADB (never on SQLITE_BUSY or newer user_version
/// unless `config.wipeOnSchemaMismatch` is YES).
+ (nullable instancetype)openAtURL:(NSURL *)url
                            config:(MCDBConfig)config
                           migrate:(nullable MCDBMigrateBlock)migrate;

- (instancetype)init NS_UNAVAILABLE;

/// Executes `block` while holding the internal lock (when `threadSafe` is enabled). No-op if closed.
- (void)withLock:(void (^)(MCDB *db))block;

/// Runs `block` inside a re-entrant BEGIN IMMEDIATE transaction. Returns YES if committed, NO if rolled back.
- (BOOL)transaction:(void (^)(MCDB *db))block;

/// Marks the active transaction for rollback on outer exit.
- (void)markTransactionFailed;

/// Returns YES for SQLITE_OK/SQLITE_ROW/SQLITE_DONE; otherwise marks any active transaction failed and returns NO.
- (BOOL)checkResult:(int)rc;

/// O(1) persistent prepared statement cache indexed by integer slot (zero NSString allocation per query).
/// Caller must hold the DB lock (via -withLock: or -transaction:). Resets & clears bindings before returning.
- (nullable sqlite3_stmt *)stmtForSlot:(NSUInteger)slot sql:(const char *)sql;

- (void)setBusyTimeoutMs:(int)ms;
- (void)shrinkMemory;
- (void)checkpointPassive;
- (void)checkpointTruncate;
- (void)close;
- (void)deleteFiles;
@end

static inline void MCDBResetStmt(sqlite3_stmt * _Nullable stmt) {
    if (stmt) {
        sqlite3_reset(stmt);
        sqlite3_clear_bindings(stmt);
    }
}

static inline NSString * _Nullable MCDBColString(sqlite3_stmt *stmt, int col) {
    const unsigned char *text = sqlite3_column_text(stmt, col);
    if (!text) return nil;
    int bytes = sqlite3_column_bytes(stmt, col);
    return [[NSString alloc] initWithBytes:text length:(NSUInteger)bytes encoding:NSUTF8StringEncoding];
}

static inline NSData * _Nullable MCDBColBlob(sqlite3_stmt *stmt, int col) {
    const void *blob = sqlite3_column_blob(stmt, col);
    if (!blob) return nil;
    int bytes = sqlite3_column_bytes(stmt, col);
    if (bytes <= 0) return nil;
    return [NSData dataWithBytes:blob length:(NSUInteger)bytes];
}

static inline void MCDBBindText(sqlite3_stmt *stmt, int idx, NSString * _Nullable val) {
    const char *utf8 = (val ?: @"").UTF8String;
    sqlite3_bind_text(stmt, idx, utf8 ? utf8 : "", -1, SQLITE_TRANSIENT);
}

static inline void MCDBBindOptText(sqlite3_stmt *stmt, int idx, NSString * _Nullable val) {
    if (val.length) {
        const char *utf8 = val.UTF8String;
        sqlite3_bind_text(stmt, idx, utf8 ? utf8 : "", -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, idx);
    }
}

static inline void MCDBBindOptBlob(sqlite3_stmt *stmt, int idx, NSData * _Nullable data) {
    if (data.length) {
        sqlite3_bind_blob(stmt, idx, data.bytes, (int)data.length, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, idx);
    }
}

NS_ASSUME_NONNULL_END
