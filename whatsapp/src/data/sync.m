// Async NDJSON subprocess bridge to wa-core (GOMAXPROCS=2, GOMEMLIMIT=24MiB, GOGC=35)
// handling reachability, reconnect backoff, process supervision, non-blocking pipe framing, and command senders.
#import "data/sync_internal.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static const void * const kWASyncIOQueueKey = &kWASyncIOQueueKey;
static const NSUInteger kWAMaxStdoutLineBytes = 32u * 1024u * 1024u;
static const NSUInteger kWAStdoutShrinkThreshold = 256u * 1024u;
static const NSUInteger kWAStdoutDefaultCapacity = 16u * 1024u;
static const NSUInteger kWAMaxPendingWrites = 512u;

static int64_t WANowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
}

@implementation WASyncBridge

@synthesize onAvatarFetchFailed = _onAvatarFetchFailed;
@synthesize onExternalLogout = _onExternalLogout;
@synthesize onStartChatResolved = _onStartChatResolved;

- (instancetype)initWithStore:(WAStore *)store {
    if (!(self = [super init])) return nil;
    _store = store;
    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,
                                                                        QOS_CLASS_UTILITY,
                                                                        0);
    _ioQueue = dispatch_queue_create("local.whatsapp-native.sync.io", attr);
    dispatch_queue_set_specific(_ioQueue, kWASyncIOQueueKey, (void *)kWASyncIOQueueKey, NULL);
    atomic_init(&_corePID, 0);
    _stdoutBuffer = [NSMutableData dataWithCapacity:kWAStdoutDefaultCapacity];
    _stdoutPeakCapacity = kWAStdoutDefaultCapacity;
    _pendingWrites = [NSMutableArray new];
    _pendingStartChatReqIDs = [NSMutableSet new];
    return self;
}

- (void)dealloc {
    _shouldRun = NO;
    _generation++;
    _connectRetryGen++;
    atomic_store(&_corePID, 0);

    nw_path_monitor_t mon = _pathMonitor;
    _pathMonitor = nil;
    if (mon) {
        nw_path_monitor_cancel(mon);
    }

    dispatch_source_t outSrc = _stdoutSource;
    _stdoutSource = nil;
    dispatch_source_t errSrc = _stderrSource;
    _stderrSource = nil;
    dispatch_source_t inSrc = _stdinWriteSource;
    _stdinWriteSource = nil;
    BOOL inResumed = _stdinWriteSourceResumed;
    _stdinWriteSourceResumed = NO;
    NSPipe *inPipe = _stdinPipe;
    _stdinPipe = nil;
    NSPipe *outPipe = _stdoutPipe;
    _stdoutPipe = nil;
    NSPipe *errPipe = _stderrPipe;
    _stderrPipe = nil;
    NSTask *task = _task;
    _task = nil;

    if (outSrc) {
        dispatch_source_cancel(outSrc);
    } else if (outPipe) {
        [outPipe.fileHandleForReading closeFile];
    }
    if (errSrc) {
        dispatch_source_cancel(errSrc);
    } else if (errPipe) {
        [errPipe.fileHandleForReading closeFile];
    }
    if (inSrc) {
        dispatch_source_cancel(inSrc);
        if (!inResumed) {
            dispatch_resume(inSrc);
        }
    } else if (inPipe) {
        [inPipe.fileHandleForWriting closeFile];
    }
    if (task) {
        task.terminationHandler = nil;
        if (task.isRunning) {
            [task terminate];
        }
    }
}

- (pid_t)corePID {
    return atomic_load(&_corePID);
}

- (BOOL)isRunning {
    if (dispatch_get_specific(kWASyncIOQueueKey) == kWASyncIOQueueKey) {
        return _running;
    }
    __block BOOL running = NO;
    dispatch_sync(_ioQueue, ^{
        running = self->_running;
    });
    return running;
}

- (void)runOnIOQueueSync:(dispatch_block_t)block {
    if (dispatch_get_specific(kWASyncIOQueueKey) == kWASyncIOQueueKey) {
        block();
    } else {
        dispatch_sync(_ioQueue, block);
    }
}

- (NSString *)resolvedHelperPath {
    if (_helperPath.length) return _helperPath;
    NSString *bundled = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/wa-core"];
    if ([NSFileManager.defaultManager isExecutableFileAtPath:bundled]) return bundled;
    NSString *devLocal = @"build/wa-core";
    if ([NSFileManager.defaultManager isExecutableFileAtPath:devLocal]) return devLocal;
    return bundled;
}

#pragma mark - Network Reachability & Reconnect

- (void)startPathMonitorLocked {
    if (_pathMonitor) return;
    nw_path_monitor_t mon = nw_path_monitor_create();
    if (!mon) return;
    nw_path_monitor_set_queue(mon, _ioQueue);
    __weak typeof(self) weakSelf = self;
    nw_path_monitor_set_update_handler(mon, ^(nw_path_t path) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s->_shouldRun) return;
        nw_path_status_t status = nw_path_get_status(path);
        if (status == nw_path_status_satisfied) {
            BOOL recovered = s->_networkWasUnsatisfied;
            s->_networkWasUnsatisfied = NO;
            if (s->_streamReplaced) return;
            if ((s->_sessionRolledBack && !s->_awaitingManualRetry) ||
                (recovered && (!s->_running || !s->_awaitingManualRetry))) {
                [s triggerReconnectLocked:NO];
            }
        } else {
            s->_networkWasUnsatisfied = YES;
        }
    });
    nw_path_monitor_start(mon);
    _pathMonitor = mon;
}

- (void)stopPathMonitorLocked {
    if (_pathMonitor) {
        nw_path_monitor_cancel(_pathMonitor);
        _pathMonitor = nil;
    }
    _networkWasUnsatisfied = NO;
}

- (void)scheduleConnectRetryLocked {
    if (!_shouldRun || !_dataDir.length || _streamReplaced) return;
    static const int64_t kRetryDelaysSec[] = { 2, 4, 8, 15, 30 };
    NSUInteger idx = MIN(_connectRetryAttempt, (NSUInteger)(sizeof(kRetryDelaysSec) / sizeof(kRetryDelaysSec[0]) - 1));
    int64_t delaySec = kRetryDelaysSec[idx];
    _connectRetryAttempt++;
    uint64_t retryGen = ++_connectRetryGen;
    uint64_t procGen = _generation;

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delaySec * NSEC_PER_SEC), _ioQueue, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s->_shouldRun || s->_generation != procGen || s->_connectRetryGen != retryGen) return;
        if (!s->_sessionRolledBack || s->_awaitingManualRetry || s->_streamReplaced) return;
        [s triggerReconnectLocked:NO];
    });
}

- (void)triggerReconnectLocked:(BOOL)force {
    if (!_shouldRun || !_dataDir.length) return;
    if (!force && _streamReplaced) return;
    if (force) {
        _connectRetryAttempt = 0;
        _awaitingManualRetry = NO;
        _streamReplaced = NO;
    }
    _connectRetryGen++;

    if (!_running) {
        _restartAttempt = 0;
        [self spawnProcessLocked];
        return;
    }

    if (_sessionRolledBack) {
        _sessionRolledBack = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_store setConnectionState:WAConnectionConnecting
                                      qrCode:nil
                                    pairCode:nil
                                     selfJID:nil
                                    pushName:nil
                               statusMessage:@"Connecting to WhatsApp…"];
        });
        [self sendCommandLocked:@{ @"cmd": @"start", @"data_dir": _dataDir }];
    } else {
        [self sendCommandLocked:@{ @"cmd": @"reconnect", @"data_dir": _dataDir }];
    }
}

#pragma mark - Lifecycle

- (void)startWithDataDirectory:(NSString *)dataDir {
    NSString *dirCopy = [dataDir copy];
    dispatch_async(_ioQueue, ^{
        self->_dataDir = dirCopy;
        self->_shouldRun = YES;
        self->_restartAttempt = 0;
        self->_connectRetryAttempt = 0;
        self->_connectRetryGen++;
        self->_sessionRolledBack = NO;
        self->_awaitingManualRetry = NO;
        self->_streamReplaced = NO;
        [self startPathMonitorLocked];
        if (!self->_running) {
            [self spawnProcessLocked];
        } else {
            [self sendCommandLocked:@{ @"cmd": @"start", @"data_dir": dirCopy ?: @"" }];
        }
    });
}

- (void)reconnect {
    dispatch_async(_ioQueue, ^{
        if (!self->_shouldRun || !self->_dataDir.length) return;
        [self triggerReconnectLocked:YES];
    });
}

- (void)stop {
    dispatch_async(_ioQueue, ^{
        self->_shouldRun = NO;
        self->_generation++;
        self->_connectRetryGen++;
        self->_sessionRolledBack = NO;
        self->_awaitingManualRetry = NO;
        self->_streamReplaced = NO;
        [self stopPathMonitorLocked];
        [self->_pendingWrites removeAllObjects];
        self->_currentWriteOffset = 0;
        (void)[self teardownProcessReturningTaskLocked:YES];
    });
}

- (void)stopAndWaitWithTimeout:(NSTimeInterval)timeout {
    __block NSTask *taskToWait = nil;
    void (^teardownBlock)(void) = ^{
        self->_shouldRun = NO;
        self->_generation++;
        self->_connectRetryGen++;
        self->_sessionRolledBack = NO;
        self->_awaitingManualRetry = NO;
        self->_streamReplaced = NO;
        [self stopPathMonitorLocked];
        [self->_pendingWrites removeAllObjects];
        self->_currentWriteOffset = 0;
        taskToWait = [self teardownProcessReturningTaskLocked:YES];
    };
    if (dispatch_get_specific(kWASyncIOQueueKey) == kWASyncIOQueueKey) {
        teardownBlock();
    } else {
        dispatch_sync(_ioQueue, teardownBlock);
    }

    if (!taskToWait) return;
    NSTimeInterval clamped = MAX(0.0, timeout);
    int64_t deadlineMs = WANowMs() + (int64_t)(clamped * 1000.0);
    while (taskToWait.isRunning && WANowMs() < deadlineMs) {
        usleep(20000);
    }
    if (taskToWait.isRunning) {
        pid_t pid = taskToWait.processIdentifier;
        if (pid > 0) {
            kill(pid, SIGKILL);
        }
    }
    [taskToWait waitUntilExit];
}

- (void)trimMemory {
    dispatch_async(_ioQueue, ^{
        if (!self->_running) return;
        [self sendCommandLocked:@{ @"cmd": @"trim" }];
    });
}

#pragma mark - Subprocess Management

- (void)appendStderrRingBytes:(const uint8_t *)bytes length:(NSUInteger)length {
    if (!bytes || length == 0) return;
    if (length >= kWAStderrRingCapacity) {
        memcpy(_stderrRing, bytes + (length - kWAStderrRingCapacity), kWAStderrRingCapacity);
        _stderrRingWritePos = 0;
        _stderrRingCount = kWAStderrRingCapacity;
        return;
    }
    NSUInteger firstChunk = MIN(length, kWAStderrRingCapacity - _stderrRingWritePos);
    memcpy(_stderrRing + _stderrRingWritePos, bytes, firstChunk);
    NSUInteger rem = length - firstChunk;
    if (rem > 0) {
        memcpy(_stderrRing, bytes + firstChunk, rem);
    }
    _stderrRingWritePos = (_stderrRingWritePos + length) % kWAStderrRingCapacity;
    _stderrRingCount = MIN(kWAStderrRingCapacity, _stderrRingCount + length);
}

- (void)resumeStdinWriteSourceLocked {
    if (_stdinWriteSource && !_stdinWriteSourceResumed) {
        _stdinWriteSourceResumed = YES;
        dispatch_resume(_stdinWriteSource);
    }
}

- (void)suspendStdinWriteSourceLocked {
    if (_stdinWriteSource && _stdinWriteSourceResumed) {
        _stdinWriteSourceResumed = NO;
        dispatch_suspend(_stdinWriteSource);
    }
}

- (void)spawnProcessLocked {
    if (!_shouldRun || _running) return;

    NSString *execPath = [self resolvedHelperPath];
    if (!execPath.length || ![NSFileManager.defaultManager isExecutableFileAtPath:execPath]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_store setConnectionState:WAConnectionDisconnected
                                      qrCode:nil
                                    pairCode:nil
                                     selfJID:nil
                                    pushName:nil
                               statusMessage:@"wa-core helper binary not found"];
        });
        return;
    }

    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:execPath];

    NSMutableDictionary<NSString *, NSString *> *env = [NSProcessInfo.processInfo.environment mutableCopy];
    env[@"GOMAXPROCS"] = @"2";
    env[@"GOMEMLIMIT"] = @"24MiB";
    env[@"GOGC"] = @"35";
    task.environment = env;

    NSPipe *inPipe = [NSPipe pipe];
    NSPipe *outPipe = [NSPipe pipe];
    NSPipe *errPipe = [NSPipe pipe];
    task.standardInput = inPipe;
    task.standardOutput = outPipe;
    task.standardError = errPipe;

    uint64_t gen = ++_generation;
    __weak typeof(self) weakSelf = self;
    task.terminationHandler = ^(NSTask *ended) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        dispatch_async(strongSelf->_ioQueue, ^{
            if (strongSelf->_generation != gen) return;
            [strongSelf handleUnexpectedExitLocked:ended.terminationStatus];
        });
    };

    NSError *launchErr = nil;
    if (![task launchAndReturnError:&launchErr]) {
        NSString *errMsg = launchErr.localizedDescription ?: @"Failed to launch wa-core";
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_store setConnectionState:WAConnectionDisconnected
                                      qrCode:nil
                                    pairCode:nil
                                     selfJID:nil
                                    pushName:nil
                               statusMessage:errMsg];
        });
        [self scheduleRestartLocked];
        return;
    }

    _task = task;
    atomic_store(&_corePID, task.processIdentifier);
    _stdinPipe = inPipe;
    _stdoutPipe = outPipe;
    _stderrPipe = errPipe;
    _running = YES;
    _lastLaunchMs = WANowMs();
    [_stdoutBuffer setLength:0];
    _stdoutScanOffset = 0;
    _stdoutDiscardOversizedLine = NO;
    _currentWriteOffset = 0;
    _stderrRingWritePos = 0;
    _stderrRingCount = 0;

    int inFD = inPipe.fileHandleForWriting.fileDescriptor;
    fcntl(inFD, F_SETNOSIGPIPE, 1);
    fcntl(inFD, F_SETFL, fcntl(inFD, F_GETFL, 0) | O_NONBLOCK);
    _stdinWriteSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, (uintptr_t)inFD, 0, _ioQueue);
    _stdinWriteSourceResumed = NO;
    dispatch_source_set_event_handler(_stdinWriteSource, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s->_generation != gen) return;
        [s flushPendingWritesLocked];
    });
    dispatch_source_set_cancel_handler(_stdinWriteSource, ^{
        [inPipe.fileHandleForWriting closeFile];
    });

    int outFD = outPipe.fileHandleForReading.fileDescriptor;
    fcntl(outFD, F_SETFL, fcntl(outFD, F_GETFL, 0) | O_NONBLOCK);
    _stdoutSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)outFD, 0, _ioQueue);
    dispatch_source_set_event_handler(_stdoutSource, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s->_generation != gen) return;
        [s drainStdoutFDLocked:outFD];
    });
    dispatch_source_set_cancel_handler(_stdoutSource, ^{
        [outPipe.fileHandleForReading closeFile];
    });
    dispatch_resume(_stdoutSource);

    int errFD = errPipe.fileHandleForReading.fileDescriptor;
    fcntl(errFD, F_SETFL, fcntl(errFD, F_GETFL, 0) | O_NONBLOCK);
    _stderrSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)errFD, 0, _ioQueue);
    dispatch_source_set_event_handler(_stderrSource, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s->_generation != gen) return;
        uint8_t sink[4096];
        for (;;) {
            ssize_t n = read(errFD, sink, sizeof(sink));
            if (n > 0) {
                [s appendStderrRingBytes:sink length:(NSUInteger)n];
            } else if (n == 0) {
                if (s->_stderrSource) {
                    dispatch_source_cancel(s->_stderrSource);
                    s->_stderrSource = nil;
                }
                break;
            } else {
                if (errno == EINTR) continue;
                break;
            }
        }
    });
    dispatch_source_set_cancel_handler(_stderrSource, ^{
        [errPipe.fileHandleForReading closeFile];
    });
    dispatch_resume(_stderrSource);

    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_store setConnectionState:WAConnectionConnecting
                                  qrCode:nil
                                pairCode:nil
                                 selfJID:nil
                                pushName:nil
                           statusMessage:@"Connecting..."];
    });

    NSData *startLine = [self encodeCommandLine:@{ @"cmd": @"start", @"data_dir": _dataDir ?: @"" }];
    if (startLine) {
        [_pendingWrites insertObject:startLine atIndex:0];
        _currentWriteOffset = 0;
    }
    [self flushPendingWritesLocked];
}

- (NSTask * _Nullable)teardownProcessReturningTaskLocked:(BOOL)terminateTask {
    _running = NO;
    atomic_store(&_corePID, 0);
    BOOL closedOutViaSource = NO;
    BOOL closedErrViaSource = NO;
    BOOL closedInViaSource = NO;

    if (_stdinWriteSource) {
        dispatch_source_t ws = _stdinWriteSource;
        _stdinWriteSource = nil;
        dispatch_source_cancel(ws);
        if (!_stdinWriteSourceResumed) {
            _stdinWriteSourceResumed = YES;
            dispatch_resume(ws);
        }
        _stdinWriteSourceResumed = NO;
        closedInViaSource = YES;
    }
    if (_stdoutSource) {
        dispatch_source_cancel(_stdoutSource);
        _stdoutSource = nil;
        closedOutViaSource = YES;
    }
    if (_stderrSource) {
        dispatch_source_cancel(_stderrSource);
        _stderrSource = nil;
        closedErrViaSource = YES;
    }
    if (_stdinPipe) {
        if (!closedInViaSource) {
            [_stdinPipe.fileHandleForWriting closeFile];
        }
        _stdinPipe = nil;
    }

    NSTask *taskRef = _task;
    if (_task) {
        _task.terminationHandler = nil;
        if (terminateTask && _task.isRunning) {
            [_task terminate];
        }
        _task = nil;
    }
    if (_stdoutPipe) {
        if (!closedOutViaSource) {
            [_stdoutPipe.fileHandleForReading closeFile];
        }
        _stdoutPipe = nil;
    }
    if (_stderrPipe) {
        if (!closedErrViaSource) {
            [_stderrPipe.fileHandleForReading closeFile];
        }
        _stderrPipe = nil;
    }

    [_stdoutBuffer setLength:0];
    _stdoutScanOffset = 0;
    _stdoutDiscardOversizedLine = NO;
    _currentWriteOffset = 0;
    return taskRef;
}

- (void)handleUnexpectedExitLocked:(int)status {
    int64_t aliveMs = WANowMs() - _lastLaunchMs;
    (void)[self teardownProcessReturningTaskLocked:YES];
    [_pendingWrites removeAllObjects];
    _currentWriteOffset = 0;
    if (!_shouldRun || _streamReplaced) return;

    if (aliveMs >= 15000) {
        _restartAttempt = 0;
    }
    NSString *msg = [NSString stringWithFormat:@"Core helper exited (%d), reconnecting...", status];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_store setConnectionState:WAConnectionDisconnected
                                  qrCode:nil
                                pairCode:nil
                                 selfJID:nil
                                pushName:nil
                           statusMessage:msg];
    });
    [self scheduleRestartLocked];
}

- (void)scheduleRestartLocked {
    if (!_shouldRun || _streamReplaced) return;
    static const int64_t kDelaysSec[] = { 1, 2, 4, 8, 15 };
    NSUInteger idx = MIN(_restartAttempt, (NSUInteger)(sizeof(kDelaysSec) / sizeof(kDelaysSec[0]) - 1));
    int64_t delaySec = kDelaysSec[idx];
    _restartAttempt++;

    uint64_t gen = _generation;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delaySec * NSEC_PER_SEC), _ioQueue, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s->_shouldRun || s->_streamReplaced || s->_generation != gen) return;
        [s spawnProcessLocked];
    });
}

#pragma mark - Async Non-Blocking Stdin Writing & O(n) Stdout Line Framing

- (NSData * _Nullable)encodeCommandLine:(NSDictionary<NSString *, id> *)cmd {
    NSError *err = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:cmd options:0 error:&err];
    if (!json || err) return nil;
    NSMutableData *line = [NSMutableData dataWithCapacity:json.length + 1];
    [line appendData:json];
    const uint8_t nl = '\n';
    [line appendBytes:&nl length:1];
    return line;
}

- (void)sendCommand:(NSDictionary<NSString *, id> *)cmd {
    dispatch_async(_ioQueue, ^{
        [self sendCommandLocked:cmd];
    });
}

- (void)sendCommandLocked:(NSDictionary<NSString *, id> *)cmd {
    NSData *line = [self encodeCommandLine:cmd];
    if (!line) return;

    if (!_shouldRun && !_running) return;
    if (_pendingWrites.count < kWAMaxPendingWrites) {
        [_pendingWrites addObject:line];
    }
    if (_running && _stdinWriteSource) {
        [self flushPendingWritesLocked];
    }
}

- (void)flushPendingWritesLocked {
    if (!_running || !_stdinPipe) {
        [self suspendStdinWriteSourceLocked];
        return;
    }
    int fd = _stdinPipe.fileHandleForWriting.fileDescriptor;
    if (fd < 0) {
        [self suspendStdinWriteSourceLocked];
        return;
    }

    while (_pendingWrites.count > 0) {
        NSData *front = _pendingWrites.firstObject;
        const uint8_t *bytes = (const uint8_t *)front.bytes;
        NSUInteger totalLen = front.length;
        if (_currentWriteOffset >= totalLen) {
            [_pendingWrites removeObjectAtIndex:0];
            _currentWriteOffset = 0;
            continue;
        }
        ssize_t written = write(fd, bytes + _currentWriteOffset, totalLen - _currentWriteOffset);
        if (written > 0) {
            _currentWriteOffset += (NSUInteger)written;
            if (_currentWriteOffset >= totalLen) {
                [_pendingWrites removeObjectAtIndex:0];
                _currentWriteOffset = 0;
            }
        } else if (written < 0 && errno == EINTR) {
            continue;
        } else if (written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            [self resumeStdinWriteSourceLocked];
            return;
        } else {
            int errStatus = (errno == EPIPE) ? SIGPIPE : errno;
            [_pendingWrites removeAllObjects];
            _currentWriteOffset = 0;
            _generation++;
            [self handleUnexpectedExitLocked:errStatus];
            return;
        }
    }

    [self suspendStdinWriteSourceLocked];
}

- (void)drainStdoutFDLocked:(int)fd {
    uint8_t chunk[16384];
    BOOL hitEOF = NO;
    for (;;) {
        ssize_t n = read(fd, chunk, sizeof(chunk));
        if (n > 0) {
            if (_stdoutDiscardOversizedLine) {
                const uint8_t *nl = (const uint8_t *)memchr(chunk, '\n', (size_t)n);
                if (nl) {
                    _stdoutDiscardOversizedLine = NO;
                    NSUInteger afterNL = (NSUInteger)(nl - chunk) + 1;
                    if (afterNL < (NSUInteger)n) {
                        [_stdoutBuffer appendBytes:(chunk + afterNL) length:((NSUInteger)n - afterNL)];
                        _stdoutPeakCapacity = MAX(_stdoutPeakCapacity, _stdoutBuffer.length);
                    }
                }
            } else {
                [_stdoutBuffer appendBytes:chunk length:(NSUInteger)n];
                _stdoutPeakCapacity = MAX(_stdoutPeakCapacity, _stdoutBuffer.length);
            }
        } else if (n == 0) {
            hitEOF = YES;
            break;
        } else {
            if (errno == EINTR) continue;
            break;
        }
    }

    const uint8_t *bytes = (const uint8_t *)_stdoutBuffer.bytes;
    NSUInteger len = _stdoutBuffer.length;
    NSUInteger lineStart = 0;
    NSUInteger scanPos = MIN(_stdoutScanOffset, len);
    while (scanPos < len) {
        const uint8_t *nl = (const uint8_t *)memchr(bytes + scanPos, '\n', len - scanPos);
        if (!nl) {
            scanPos = len;
            break;
        }
        NSUInteger i = (NSUInteger)(nl - bytes);
        NSUInteger lineLen = i - lineStart;
        if (lineLen > 0 && lineLen <= kWAMaxStdoutLineBytes) {
            @autoreleasepool {
                NSData *lineData = [NSData dataWithBytes:(bytes + lineStart) length:lineLen];
                [self handleEventLineData:lineData];
            }
        }
        lineStart = i + 1;
        scanPos = lineStart;
    }

    if (lineStart > 0) {
        if (lineStart < len) {
            NSUInteger remaining = len - lineStart;
            memmove(_stdoutBuffer.mutableBytes, (const uint8_t *)_stdoutBuffer.bytes + lineStart, remaining);
            [_stdoutBuffer setLength:remaining];
            _stdoutScanOffset = remaining;
        } else {
            [_stdoutBuffer setLength:0];
            _stdoutScanOffset = 0;
            if (_stdoutPeakCapacity > kWAStdoutShrinkThreshold) {
                _stdoutBuffer = [NSMutableData dataWithCapacity:kWAStdoutDefaultCapacity];
                _stdoutPeakCapacity = kWAStdoutDefaultCapacity;
            }
        }
    } else if (len > kWAMaxStdoutLineBytes) {
        _stdoutDiscardOversizedLine = YES;
        _stdoutBuffer = [NSMutableData dataWithCapacity:kWAStdoutDefaultCapacity];
        _stdoutPeakCapacity = kWAStdoutDefaultCapacity;
        _stdoutScanOffset = 0;
    } else {
        _stdoutScanOffset = len;
    }

    if (hitEOF) {
        if (_stdoutSource) {
            dispatch_source_cancel(_stdoutSource);
            _stdoutSource = nil;
        }
        if (_running) {
            int exitStatus = (_task && !_task.isRunning) ? _task.terminationStatus : -1;
            _generation++;
            [self handleUnexpectedExitLocked:exitStatus];
        }
    }
}

#pragma mark - WAProtocolClient Required Commands

- (void)requestPairPhone:(NSString *)phone {
    if (!phone.length) return;
    [self sendCommand:@{ @"cmd": @"pair_phone", @"phone": phone }];
}

- (void)sendText:(NSString *)text
          toChat:(NSString *)chatJID
         replyTo:(WAMessage *)replyTo
           reqID:(NSString *)reqID {
    if (!chatJID.length || !text.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"send_text", @"req_id": reqID ?: @"", @"chat_jid": chatJID, @"text": text,
    }];
    if (replyTo) {
        if (replyTo.msgID.length) cmd[@"reply_to_id"] = replyTo.msgID;
        if (replyTo.senderJID.length && ![replyTo.senderJID isEqualToString:kWASelfPlaceholderJID]) {
            cmd[@"reply_sender_jid"] = replyTo.senderJID;
        }
        NSString *preview = replyTo.displayPreviewText;
        if (preview.length) cmd[@"reply_text"] = preview;
    }
    [self sendCommand:cmd];
}

- (void)sendReaction:(NSString *)emoji
           toMessage:(WAMessage *)message
               reqID:(NSString *)reqID {
    if (!message.chatJID.length || !message.msgID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"send_reaction", @"req_id": reqID ?: @"",
        @"chat_jid": message.chatJID, @"target_id": message.msgID, @"emoji": emoji ?: @"",
    }];
    if (!message.fromMe && message.senderJID.length && ![message.senderJID isEqualToString:kWASelfPlaceholderJID]) {
        cmd[@"sender_jid"] = message.senderJID;
    }
    [self sendCommand:cmd];
}

- (void)sendMediaAtPath:(NSString *)filePath
               mimeType:(NSString *)mime
                caption:(NSString *)caption
                 toChat:(NSString *)chatJID
                  reqID:(NSString *)reqID {
    if (!chatJID.length || !filePath.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"send_media", @"req_id": reqID ?: @"", @"chat_jid": chatJID,
        @"file_path": filePath, @"file_name": filePath.lastPathComponent ?: @"",
        @"mime": mime ?: @"application/octet-stream",
    }];
    if (caption.length) cmd[@"caption"] = caption;
    if ([mime.lowercaseString containsString:@"ogg"] || [mime.lowercaseString containsString:@"opus"]) {
        cmd[@"ptt"] = @YES;
    }
    [self sendCommand:cmd];
}

- (void)markChatRead:(NSString *)chatJID
          messageIDs:(NSArray<NSString *> *)msgIDs
           senderJID:(NSString *)senderJID {
    // Allow empty msgIDs so manual Mark-as-Read reaches Go appstate.BuildMarkChatAsRead.
    if (!chatJID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"mark_read", @"chat_jid": chatJID,
    }];
    if (msgIDs.count) cmd[@"msg_ids"] = msgIDs;
    if (senderJID.length && ![senderJID isEqualToString:kWASelfPlaceholderJID]) {
        cmd[@"sender_jid"] = senderJID;
    }
    [self sendCommand:cmd];
}

- (void)sendPresence:(NSString *)state forChat:(NSString *)chatJID {
    if (!state.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"set_presence", @"state": state,
    }];
    if (chatJID.length) cmd[@"chat_jid"] = chatJID;
    [self sendCommand:cmd];
}

- (void)fetchAvatarForJID:(NSString *)jid {
    if (!jid.length) return;
    [self sendCommand:@{ @"cmd": @"fetch_avatar", @"jid": jid }];
}

- (void)downloadMediaForMessage:(WAMessage *)message {
    WAMediaDescriptor *med = message.media;
    if (!message.chatJID.length || !message.msgID.length || !med) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"download_media", @"msg_id": message.msgID, @"chat_jid": message.chatJID,
        @"media_type": med.mediaType.length ? med.mediaType : WAMessageKindToString(message.kind),
    }];
    if (med.directPath.length) cmd[@"direct_path"] = med.directPath;
    if (med.mediaKeyB64.length) cmd[@"media_key_b64"] = med.mediaKeyB64;
    if (med.fileEncSha256B64.length) cmd[@"file_enc_sha256_b64"] = med.fileEncSha256B64;
    if (med.fileSha256B64.length) cmd[@"file_sha256_b64"] = med.fileSha256B64;
    if (med.fileLength > 0) cmd[@"file_len"] = @(med.fileLength);
    if (med.mimeType.length) cmd[@"mime"] = med.mimeType;
    if (med.fileName.length) cmd[@"file_name"] = med.fileName;
    [self sendCommand:cmd];
}

- (void)deleteMessage:(WAMessage *)message
          forEveryone:(BOOL)forEveryone
                reqID:(NSString *)reqID {
    if (!message.chatJID.length || !message.msgID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"delete_message", @"req_id": reqID ?: @"", @"chat_jid": message.chatJID,
        @"target_id": message.msgID, @"for_everyone": @(forEveryone),
        @"from_me": @(message.fromMe), @"ts_ms": @(message.timestampMs),
    }];
    if (!message.fromMe && message.senderJID.length && ![message.senderJID isEqualToString:kWASelfPlaceholderJID]) {
        cmd[@"sender_jid"] = message.senderJID;
    }
    [self sendCommand:cmd];
}

- (void)pinChat:(NSString *)chatJID pinned:(BOOL)pinned {
    if (!chatJID.length) return;
    [self sendCommand:@{ @"cmd": @"pin_chat", @"chat_jid": chatJID, @"pinned": @(pinned) }];
}

- (void)muteChat:(NSString *)chatJID muted:(BOOL)muted {
    if (!chatJID.length) return;
    [self sendCommand:@{ @"cmd": @"mute_chat", @"chat_jid": chatJID, @"muted": @(muted) }];
}

- (void)archiveChat:(NSString *)chatJID archived:(BOOL)archived {
    if (!chatJID.length) return;
    [self sendCommand:@{ @"cmd": @"archive_chat", @"chat_jid": chatJID, @"archived": @(archived) }];
}

- (void)subscribePresenceForJID:(NSString *)jid {
    if (!jid.length) return;
    [self sendCommand:@{ @"cmd": @"subscribe_presence", @"chat_jid": jid }];
}

- (void)logout {
    [self sendCommand:@{ @"cmd": @"logout" }];
}

@end
