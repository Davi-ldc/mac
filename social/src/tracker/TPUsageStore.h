#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef uint64_t (^TPMonotonicClockBlock)(void);
typedef int64_t (^TPWallClockBlock)(void);

@interface TPDayUsage : NSObject
@property (nonatomic, copy, readonly) NSString *dayKey;       // YYYY-MM-DD
@property (nonatomic, copy, readonly) NSString *shortWeekday; // Portuguese single-letter label
@property (nonatomic, assign, readonly) int64_t totalSeconds;
@property (nonatomic, assign, readonly) int64_t pausedSeconds;
@property (nonatomic, assign, readonly) NSInteger sessionCount;
@property (nonatomic, assign, readonly, getter=isToday) BOOL today;
@end

@interface TPUsageStore : NSObject

+ (NSString *)defaultDatabasePath;

- (nullable instancetype)initWithPath:(NSString *)dbPath;
- (nullable instancetype)initWithPath:(NSString *)dbPath
                         uptimeClock:(nullable TPMonotonicClockBlock)uptimeClock
                           wallClock:(nullable TPWallClockBlock)wallClock NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)beginSessionPaused:(BOOL)paused;
- (void)setPaused:(BOOL)paused;
- (BOOL)flushActiveSegment;
- (void)endSession;
- (void)checkpoint;

- (int64_t)todayTotalSeconds;
- (int64_t)todayPausedSeconds;
- (NSInteger)todaySessionCount;
- (NSArray<TPDayUsage *> *)recentDays:(NSInteger)count;

@end

NS_ASSUME_NONNULL_END
