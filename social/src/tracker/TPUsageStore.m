#import "TPUsageStore.h"

#import <sqlite3.h>
#import <time.h>

static uint64_t TPDefaultUptimeNsec(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static int64_t TPDefaultWallSec(void) {
    return (int64_t)time(NULL);
}

static NSString *TPDayKeyForWallTime(int64_t wallSec) {
    time_t t = (time_t)wallSec;
    struct tm lt;
    localtime_r(&t, &lt);
    char buf[16];
    snprintf(buf, sizeof(buf), "%04d-%02d-%02d", lt.tm_year + 1900, lt.tm_mon + 1, lt.tm_mday);
    return [NSString stringWithUTF8String:buf];
}

static NSString *TPShortWeekdayForWallTime(int64_t wallSec) {
    static NSString *const labels[7] = { @"D", @"S", @"T", @"Q", @"Q", @"S", @"S" };
    time_t t = (time_t)wallSec;
    struct tm lt;
    localtime_r(&t, &lt);
    int wday = (lt.tm_wday >= 0 && lt.tm_wday < 7) ? lt.tm_wday : 0;
    return labels[wday];
}

static int64_t TPNextLocalMidnight(int64_t wallSec) {
    time_t t = (time_t)wallSec;
    struct tm lt;
    localtime_r(&t, &lt);
    lt.tm_hour = 0;
    lt.tm_min = 0;
    lt.tm_sec = 0;
    lt.tm_mday += 1;
    lt.tm_isdst = -1;
    return (int64_t)mktime(&lt);
}

typedef void (^TPSplitChunkBlock)(NSString *dayKey, int64_t chunkStart, int64_t chunkDuration, BOOL isFirstChunk, BOOL *stop);

// Shared local-midnight splitter used by both persistence and live reads so DST and 00:00 rollovers always agree.
static void TPEnumerateMidnightChunks(int64_t startWall, int64_t durationS, TPSplitChunkBlock block) {
    int64_t cursor = startWall;
    int64_t remaining = durationS;
    BOOL first = YES;
    BOOL stop = NO;
    while (remaining > 0 && !stop) {
        int64_t nextMidnight = TPNextLocalMidnight(cursor);
        int64_t chunk = (nextMidnight > cursor && remaining > (nextMidnight - cursor))
                            ? (nextMidnight - cursor)
                            : remaining;
        block(TPDayKeyForWallTime(cursor), cursor, chunk, first, &stop);
        first = NO;
        cursor += chunk;
        remaining -= chunk;
    }
}

typedef struct {
    int64_t totalSeconds;
    int64_t pausedSeconds;
    NSInteger sessionCount;
} TPDayDelta;

@interface TPDayUsage ()
@property (nonatomic, copy, readwrite) NSString *dayKey;
@property (nonatomic, copy, readwrite) NSString *shortWeekday;
@property (nonatomic, assign, readwrite) int64_t totalSeconds;
@property (nonatomic, assign, readwrite) int64_t pausedSeconds;
@property (nonatomic, assign, readwrite) NSInteger sessionCount;
@property (nonatomic, assign, readwrite, getter=isToday) BOOL today;
@end

@implementation TPDayUsage
@end

@implementation TPUsageStore {
    sqlite3 *_db;
    TPMonotonicClockBlock _uptimeClock;
    TPWallClockBlock _wallClock;

    BOOL _sessionActive;
    BOOL _segmentPaused;
    uint64_t _segmentStartNsec;
    BOOL _countedCurrentSession;

    NSString *_cachedDayKey;
    int64_t _cachedTodayTotal;
    int64_t _cachedTodayPaused;
    NSInteger _cachedTodaySessions;
}

+ (NSString *)defaultDatabasePath {
    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *base = dirs.firstObject ?: NSTemporaryDirectory();
    return [base stringByAppendingPathComponent:@"tempo.sqlite"];
}

- (nullable instancetype)initWithPath:(NSString *)dbPath {
    return [self initWithPath:dbPath uptimeClock:nil wallClock:nil];
}

- (nullable instancetype)initWithPath:(NSString *)dbPath
                         uptimeClock:(nullable TPMonotonicClockBlock)uptimeClock
                           wallClock:(nullable TPWallClockBlock)wallClock {
    self = [super init];
    if (!self) {
        return nil;
    }
    _uptimeClock = uptimeClock ? (TPMonotonicClockBlock)[uptimeClock copy] : ^uint64_t { return TPDefaultUptimeNsec(); };
    _wallClock = wallClock ? (TPWallClockBlock)[wallClock copy] : ^int64_t { return TPDefaultWallSec(); };

    NSString *parent = dbPath.stringByDeletingLastPathComponent;
    if (parent.length > 0 && ![dbPath isEqualToString:@":memory:"]) {
        [NSFileManager.defaultManager createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:nil];
    }

    int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
    if (sqlite3_open_v2(dbPath.UTF8String, &_db, flags, NULL) != SQLITE_OK) {
        if (_db) {
            sqlite3_close(_db);
            _db = NULL;
        }
        return nil;
    }

    sqlite3_busy_timeout(_db, 100);
    const char *schema =
        "PRAGMA journal_mode=WAL;"
        "PRAGMA synchronous=NORMAL;"
        "PRAGMA temp_store=MEMORY;"
        "CREATE TABLE IF NOT EXISTS sessions ("
        "  id INTEGER PRIMARY KEY,"
        "  day TEXT NOT NULL,"
        "  started_at INTEGER NOT NULL,"
        "  duration_s INTEGER NOT NULL,"
        "  was_paused INTEGER NOT NULL DEFAULT 0,"
        "  is_new_session INTEGER NOT NULL DEFAULT 1"
        ");"
        "CREATE INDEX IF NOT EXISTS idx_sessions_day ON sessions(day);";

    if (sqlite3_exec(_db, schema, NULL, NULL, NULL) != SQLITE_OK) {
        sqlite3_close(_db);
        _db = NULL;
        return nil;
    }

    [self reloadTodayCacheIfNeeded];
    return self;
}

- (void)dealloc {
    if (_sessionActive) {
        [self endSession];
    }
    if (_db) {
        sqlite3_close(_db);
        _db = NULL;
    }
}

- (BOOL)reloadTodayCacheIfNeeded {
    if (!_db) {
        return NO;
    }
    NSString *todayKey = TPDayKeyForWallTime(_wallClock());
    if ([todayKey isEqualToString:_cachedDayKey]) {
        return YES;
    }

    const char *sql =
        "SELECT COALESCE(SUM(duration_s), 0),"
        "       COALESCE(SUM(CASE WHEN was_paused != 0 THEN duration_s ELSE 0 END), 0),"
        "       COALESCE(SUM(is_new_session), 0)"
        " FROM sessions WHERE day = ?1;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(_db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return NO;
    }
    sqlite3_bind_text(stmt, 1, todayKey.UTF8String, -1, SQLITE_TRANSIENT);
    int rc = sqlite3_step(stmt);
    if (rc != SQLITE_ROW) {
        sqlite3_finalize(stmt);
        return NO;
    }
    _cachedTodayTotal = sqlite3_column_int64(stmt, 0);
    _cachedTodayPaused = sqlite3_column_int64(stmt, 1);
    _cachedTodaySessions = (NSInteger)sqlite3_column_int64(stmt, 2);
    _cachedDayKey = [todayKey copy];
    sqlite3_finalize(stmt);
    return YES;
}

- (BOOL)insertChunkWithStatement:(sqlite3_stmt *)stmt
                             day:(NSString *)dayKey
                       startedAt:(int64_t)startedAt
                       durationS:(int64_t)durationS
                       wasPaused:(BOOL)wasPaused
                    isNewSession:(BOOL)isNewSession {
    sqlite3_reset(stmt);
    sqlite3_clear_bindings(stmt);
    if (sqlite3_bind_text(stmt, 1, dayKey.UTF8String, -1, SQLITE_TRANSIENT) != SQLITE_OK ||
        sqlite3_bind_int64(stmt, 2, startedAt) != SQLITE_OK ||
        sqlite3_bind_int64(stmt, 3, durationS) != SQLITE_OK ||
        sqlite3_bind_int(stmt, 4, wasPaused ? 1 : 0) != SQLITE_OK ||
        sqlite3_bind_int(stmt, 5, isNewSession ? 1 : 0) != SQLITE_OK) {
        return NO;
    }
    return sqlite3_step(stmt) == SQLITE_DONE;
}

- (BOOL)flushActiveSegment {
    if (!_sessionActive || !_db) {
        return YES;
    }
    uint64_t nowNsec = _uptimeClock();
    int64_t nowWall = _wallClock();
    int64_t elapsedS = (nowNsec > _segmentStartNsec) ? (int64_t)((nowNsec - _segmentStartNsec) / 1000000000ULL) : 0;

    // Retain sub-second remainder in _segmentStartNsec so short sessions never lose fractional time.
    if (elapsedS <= 0) {
        return YES;
    }

    [self reloadTodayCacheIfNeeded];

    if (sqlite3_exec(_db, "BEGIN IMMEDIATE;", NULL, NULL, NULL) != SQLITE_OK) {
        return NO;
    }

    const char *sql =
        "INSERT INTO sessions (day, started_at, duration_s, was_paused, is_new_session)"
        " VALUES (?1, ?2, ?3, ?4, ?5);";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(_db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        sqlite3_exec(_db, "ROLLBACK;", NULL, NULL, NULL);
        return NO;
    }

    __block BOOL ok = YES;
    __block int64_t deltaTodayTotal = 0;
    __block int64_t deltaTodayPaused = 0;
    __block NSInteger deltaTodaySessions = 0;
    BOOL needNewSessionFlag = !_countedCurrentSession;
    NSString *cachedKey = _cachedDayKey;

    TPEnumerateMidnightChunks(nowWall - elapsedS, elapsedS, ^(NSString *dayKey, int64_t chunkStart, int64_t chunkDuration, BOOL isFirstChunk, BOOL *stop) {
        BOOL markNew = needNewSessionFlag && isFirstChunk;
        if (![self insertChunkWithStatement:stmt
                                        day:dayKey
                                  startedAt:chunkStart
                                  durationS:chunkDuration
                                  wasPaused:self->_segmentPaused
                               isNewSession:markNew]) {
            ok = NO;
            *stop = YES;
            return;
        }
        if (cachedKey != nil && [dayKey isEqualToString:cachedKey]) {
            deltaTodayTotal += chunkDuration;
            if (self->_segmentPaused) {
                deltaTodayPaused += chunkDuration;
            }
            if (markNew) {
                deltaTodaySessions += 1;
            }
        }
    });

    sqlite3_finalize(stmt);

    if (!ok || sqlite3_exec(_db, "COMMIT;", NULL, NULL, NULL) != SQLITE_OK) {
        sqlite3_exec(_db, "ROLLBACK;", NULL, NULL, NULL);
        return NO;
    }

    // Advance by whole persisted seconds only, preserving fractional nanosecond remainder.
    _segmentStartNsec += (uint64_t)elapsedS * 1000000000ULL;
    _countedCurrentSession = YES;
    if (cachedKey != nil && [cachedKey isEqualToString:_cachedDayKey]) {
        _cachedTodayTotal += deltaTodayTotal;
        _cachedTodayPaused += deltaTodayPaused;
        _cachedTodaySessions += deltaTodaySessions;
    }
    return YES;
}

- (void)beginSessionPaused:(BOOL)paused {
    if (_sessionActive) {
        [self setPaused:paused];
        return;
    }
    [self reloadTodayCacheIfNeeded];
    _sessionActive = YES;
    _segmentPaused = paused;
    _countedCurrentSession = NO;
    _segmentStartNsec = _uptimeClock();
}

- (void)setPaused:(BOOL)paused {
    if (!_sessionActive || _segmentPaused == paused) {
        _segmentPaused = paused;
        return;
    }
    [self flushActiveSegment];
    _segmentPaused = paused;
}

- (void)endSession {
    if (!_sessionActive) {
        return;
    }
    [self flushActiveSegment];
    _sessionActive = NO;
    _countedCurrentSession = NO;
}

- (void)checkpoint {
    if (_sessionActive) {
        [self flushActiveSegment];
    }
    if (_db) {
        sqlite3_wal_checkpoint_v2(_db, NULL, SQLITE_CHECKPOINT_PASSIVE, NULL, NULL);
    }
}

- (TPDayDelta)liveDeltaForDayKey:(NSString *)targetDayKey nowWall:(int64_t)nowWall {
    TPDayDelta delta = { 0, 0, 0 };
    if (!_sessionActive) {
        return delta;
    }
    uint64_t nowNsec = _uptimeClock();
    int64_t elapsedS = (nowNsec > _segmentStartNsec) ? (int64_t)((nowNsec - _segmentStartNsec) / 1000000000ULL) : 0;
    if (elapsedS <= 0) {
        if (!_countedCurrentSession && [TPDayKeyForWallTime(nowWall) isEqualToString:targetDayKey]) {
            delta.sessionCount = 1;
        }
        return delta;
    }

    __block TPDayDelta acc = { 0, 0, 0 };
    BOOL uncounted = !_countedCurrentSession;
    TPEnumerateMidnightChunks(nowWall - elapsedS, elapsedS, ^(NSString *dayKey, __unused int64_t chunkStart, int64_t chunkDuration, BOOL isFirstChunk, __unused BOOL *stop) {
        if ([dayKey isEqualToString:targetDayKey]) {
            acc.totalSeconds += chunkDuration;
            if (self->_segmentPaused) {
                acc.pausedSeconds += chunkDuration;
            }
            if (uncounted && isFirstChunk) {
                acc.sessionCount += 1;
            }
        }
    });
    return acc;
}

- (int64_t)todayTotalSeconds {
    [self reloadTodayCacheIfNeeded];
    int64_t nowWall = _wallClock();
    TPDayDelta live = [self liveDeltaForDayKey:TPDayKeyForWallTime(nowWall) nowWall:nowWall];
    return _cachedTodayTotal + live.totalSeconds;
}

- (int64_t)todayPausedSeconds {
    [self reloadTodayCacheIfNeeded];
    int64_t nowWall = _wallClock();
    TPDayDelta live = [self liveDeltaForDayKey:TPDayKeyForWallTime(nowWall) nowWall:nowWall];
    return _cachedTodayPaused + live.pausedSeconds;
}

- (NSInteger)todaySessionCount {
    [self reloadTodayCacheIfNeeded];
    int64_t nowWall = _wallClock();
    TPDayDelta live = [self liveDeltaForDayKey:TPDayKeyForWallTime(nowWall) nowWall:nowWall];
    return _cachedTodaySessions + live.sessionCount;
}

- (NSArray<TPDayUsage *> *)recentDays:(NSInteger)count {
    if (count <= 0) {
        return @[];
    }
    [self reloadTodayCacheIfNeeded];

    int64_t nowWall = _wallClock();
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    NSMutableArray<NSString *> *weekdays = [NSMutableArray arrayWithCapacity:(NSUInteger)count];

    // Anchor at local noon to stay immune to DST 23h/25h days when stepping back by calendar days.
    time_t nowT = (time_t)nowWall;
    struct tm baseTm;
    localtime_r(&nowT, &baseTm);
    baseTm.tm_hour = 12;
    baseTm.tm_min = 0;
    baseTm.tm_sec = 0;

    for (NSInteger offset = count - 1; offset >= 0; offset--) {
        struct tm dayTm = baseTm;
        dayTm.tm_mday -= (int)offset;
        dayTm.tm_isdst = -1;
        int64_t dayWall = (int64_t)mktime(&dayTm);
        [keys addObject:TPDayKeyForWallTime(dayWall)];
        [weekdays addObject:TPShortWeekdayForWallTime(dayWall)];
    }

    NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *totalsByDay = [NSMutableDictionary dictionary];
    const char *sql =
        "SELECT day,"
        "       COALESCE(SUM(duration_s), 0),"
        "       COALESCE(SUM(CASE WHEN was_paused != 0 THEN duration_s ELSE 0 END), 0),"
        "       COALESCE(SUM(is_new_session), 0)"
        " FROM sessions WHERE day >= ?1 AND day <= ?2 GROUP BY day;";
    sqlite3_stmt *stmt = NULL;
    if (_db && sqlite3_prepare_v2(_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_text(stmt, 1, keys.firstObject.UTF8String, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(stmt, 2, keys.lastObject.UTF8String, -1, SQLITE_TRANSIENT);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            const unsigned char *cDay = sqlite3_column_text(stmt, 0);
            if (!cDay) {
                continue;
            }
            NSString *dayKey = [NSString stringWithUTF8String:(const char *)cDay];
            totalsByDay[dayKey] = @[
                @(sqlite3_column_int64(stmt, 1)),
                @(sqlite3_column_int64(stmt, 2)),
                @(sqlite3_column_int64(stmt, 3)),
            ];
        }
        sqlite3_finalize(stmt);
    }

    NSMutableArray<TPDayUsage *> *result = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    NSString *todayKey = keys.lastObject;
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSString *key = keys[i];
        BOOL isToday = [key isEqualToString:todayKey];
        TPDayDelta live = [self liveDeltaForDayKey:key nowWall:nowWall];
        NSArray<NSNumber *> *row = totalsByDay[key];

        TPDayUsage *day = [[TPDayUsage alloc] init];
        day.dayKey = key;
        day.shortWeekday = weekdays[i];
        day.today = isToday;
        day.totalSeconds = (row ? row[0].longLongValue : 0) + live.totalSeconds;
        day.pausedSeconds = (row ? row[1].longLongValue : 0) + live.pausedSeconds;
        day.sessionCount = (row ? row[2].integerValue : 0) + live.sessionCount;
        [result addObject:day];
    }
    return result;
}

@end
