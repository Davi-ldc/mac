// Memory footprint measurement, malloc pressure relief, coalesced timers, and reclaim coordination.
// Imports ONLY Foundation so non-UI modules can depend on it without pulling in AppKit.
#import <Foundation/Foundation.h>

@class NSView;
@class NSWindow;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSUInteger, MCReclaimLevel) {
    MCReclaimLevelSoft = 0,
    MCReclaimLevelCritical = 1,
};

/// Current process physical footprint (`phys_footprint`) in bytes.
uint64_t MCPhysicalFootprintBytes(void);

/// Physical footprint in bytes for another process (e.g. a child helper), or 0 on failure.
uint64_t MCChildFootprintBytes(pid_t pid);

static inline double MCPhysicalFootprintMB(void) {
    return (double)MCPhysicalFootprintBytes() / (1024.0 * 1024.0);
}

static inline double MCChildFootprintMB(pid_t pid) {
    return (double)MCChildFootprintBytes(pid) / (1024.0 * 1024.0);
}

/// Shared serial utility queue for low-priority maintenance (malloc relief, background checkpoints).
dispatch_queue_t MCUtilityQueue(void);

/// Schedules a single coalesced `malloc_zone_pressure_relief` after the current Core Animation commit.
void MCRelieveMallocPressureAfterCommit(void);

/// Synchronously returns free allocator pages to the OS (`malloc_zone_pressure_relief(NULL, 0)`).
void MCRelieveMallocPressureNow(void);

/// Returns YES if `view` is a system glass or backdrop surface whose layer contents must stay intact.
BOOL MCViewIsGlassSurface(NSView * _Nullable view);

/// Recursively drops `layer.contents` on non-glass layer-backed views to release backing stores while hidden.
void MCClearLayerContentsRecursively(NSView * _Nullable view);

/// Recursively marks views as needing display so cleared backing stores repaint on re-show.
void MCMarkNeedsDisplayRecursively(NSView * _Nullable view);

/// Reusable dispatch timer that stays resumed with DISPATCH_TIME_FOREVER (never dispatch_suspended).
@interface MCCoalescedTimer : NSObject
@property (nonatomic, readonly, getter=isScheduled) BOOL scheduled;

- (instancetype)initWithQueue:(dispatch_queue_t)queue
                       leeway:(NSTimeInterval)leeway
                      handler:(dispatch_block_t)handler NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithQueue:(dispatch_queue_t)queue
                      handler:(dispatch_block_t)handler;
- (instancetype)init NS_UNAVAILABLE;

/// Arms or resets the deadline to `delay` seconds from now.
- (void)scheduleAfter:(NSTimeInterval)delay;
/// Arms the deadline to `delay` seconds from now only if no fire is already pending.
- (void)scheduleIfIdleAfter:(NSTimeInterval)delay;
/// Disarms any pending fire without invalidating the reusable timer.
- (void)cancel;
/// Permanently cancels the underlying dispatch source and releases the handler.
- (void)invalidate;
@end

/// Coordinates OS memory pressure, app hide/unhide, and window occlusion/miniaturization reclaim.
@interface MCMemoryReclaimCoordinator : NSObject
@property (nonatomic) NSTimeInterval debounceSeconds;
@property (nonatomic, copy, nullable) void (^onReclaim)(MCReclaimLevel level);
@property (nonatomic, copy, nullable) void (^onRestore)(void);
@property (nonatomic, readonly, getter=isReclaimed) BOOL reclaimed;

- (instancetype)initWithOnReclaim:(nullable void (^)(MCReclaimLevel level))onReclaim NS_DESIGNATED_INITIALIZER;
- (instancetype)init;

/// Observes occlusion and miniaturization state on `window` (pass nil to detach).
- (void)attachWindow:(nullable NSWindow *)window;
- (void)detachWindow;

/// Immediately invokes reclaim at `level` and schedules malloc pressure relief.
- (void)triggerReclaim:(MCReclaimLevel)level;

/// Removes all observers, cancels timers and pressure sources, and releases callbacks.
- (void)invalidate;
@end

NS_ASSUME_NONNULL_END
