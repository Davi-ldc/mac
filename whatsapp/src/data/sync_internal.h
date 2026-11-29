// Internal shared declarations for WASyncBridge translation units.
#import "data/sync.h"

#import <Network/Network.h>
#include <stdatomic.h>

NS_ASSUME_NONNULL_BEGIN

enum { kWAStderrRingCapacity = 8192 };

@interface WASyncBridge () {
  @package
    WAStore *_store;
    dispatch_queue_t _ioQueue;
    NSTask *_task;
    _Atomic(pid_t) _corePID;
    NSPipe *_stdinPipe;
    NSPipe *_stdoutPipe;
    NSPipe *_stderrPipe;
    dispatch_source_t _stdinWriteSource;
    BOOL _stdinWriteSourceResumed;
    dispatch_source_t _stdoutSource;
    dispatch_source_t _stderrSource;

    NSMutableData *_stdoutBuffer;
    NSUInteger _stdoutScanOffset;
    NSUInteger _stdoutPeakCapacity;
    BOOL _stdoutDiscardOversizedLine;

    NSMutableArray<NSData *> *_pendingWrites;
    NSUInteger _currentWriteOffset;

    uint8_t _stderrRing[kWAStderrRingCapacity];
    NSUInteger _stderrRingWritePos;
    NSUInteger _stderrRingCount;

    NSString *_dataDir;
    BOOL _shouldRun;
    BOOL _running;
    NSUInteger _restartAttempt;
    int64_t _lastLaunchMs;
    uint64_t _generation;

    nw_path_monitor_t _pathMonitor;
    BOOL _networkWasUnsatisfied;
    BOOL _sessionRolledBack;
    BOOL _awaitingManualRetry;
    BOOL _streamReplaced;
    NSUInteger _connectRetryAttempt;
    uint64_t _connectRetryGen;
    NSMutableSet<NSString *> *_pendingStartChatReqIDs;
}
- (void)runOnIOQueueSync:(dispatch_block_t)block;
- (void)scheduleConnectRetryLocked;
- (void)spawnProcessLocked;
- (void)sendCommand:(NSDictionary<NSString *, id> *)cmd;
- (void)sendCommandLocked:(NSDictionary<NSString *, id> *)cmd;
@end

NS_ASSUME_NONNULL_END
