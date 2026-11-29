// Streaming macOS voice-note recorder: lazy dlopen AudioQueue -> WAOggOpusWriter.
// Zero linked AudioToolbox/CoreAudio/AVFoundation symbols; fixed small audio buffers (<25 KiB).
#import "media/audio_record.h"

#import "media/ogg_opus_writer.h"

#include <dlfcn.h>
#include <math.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

NSString * const WAAudioRecorderErrorDomain = @"WAAudioRecorderErrorDomain";

static const double kWADefaultMaxRecordingSec = 600.0;            // 10 min safety cap
static const uint64_t kWAUpdateIntervalNs = 65ULL * 1000000ULL;   // ~15 Hz UI update throttle
static const uint64_t kWADryRunTickNs = 20ULL * 1000000ULL;       // 20 ms synthetic tick

enum {
    kWAAQBufferCount = 3,
    kWAAQBufferFrames = 2048, // ~42.7 ms @ 48 kHz; 3 * 8 KiB = 24 KiB total
    kWAMaxPendingPCMChunks = 16,
    kWALiveMeterBarCount = 32,
};

typedef void (^WARecorderUpdateBlock)(WAAudioRecorderState, double, float, NSArray<NSNumber *> *);
typedef void (^WARecorderFinishBlock)(WAAudioRecordingResult * _Nullable, NSError * _Nullable);

#pragma mark - Minimal ABI-Exact AudioToolbox AudioQueue Typedefs (Zero Framework Headers)

typedef int32_t WAOSStatus;
typedef uint8_t WABoolean;
typedef struct OpaqueAudioQueue *WAAudioQueueRef;

enum {
    kWAAudioFormatLinearPCM = 0x6C70636Du, // 'lpcm'
    kWAAudioFormatFlagIsFloat = (1u << 0),
    kWAAudioFormatFlagIsPacked = (1u << 3),
};

typedef struct WAAudioStreamBasicDescription {
    double mSampleRate;
    uint32_t mFormatID;
    uint32_t mFormatFlags;
    uint32_t mBytesPerPacket;
    uint32_t mFramesPerPacket;
    uint32_t mBytesPerFrame;
    uint32_t mChannelsPerFrame;
    uint32_t mBitsPerChannel;
    uint32_t mReserved;
} WAAudioStreamBasicDescription;

typedef struct WAAudioQueueBuffer {
    const uint32_t mAudioDataBytesCapacity;
    void * const mAudioData;
    uint32_t mAudioDataByteSize;
    void * _Nullable mUserData;
    const uint32_t mPacketDescriptionCapacity;
    void * const _Nullable mPacketDescriptions;
    uint32_t mPacketDescriptionCount;
} WAAudioQueueBuffer;

typedef WAAudioQueueBuffer *WAAudioQueueBufferRef;

_Static_assert(sizeof(WAAudioStreamBasicDescription) == 40, "ASBD ABI size mismatch");
_Static_assert(sizeof(WAAudioQueueBuffer) == 56, "AudioQueueBuffer ABI size mismatch");

typedef void (^WAAQInputBlock)(WAAudioQueueRef inAQ, WAAudioQueueBufferRef inBuffer,
                               const void *inStartTime, uint32_t inNumPacketDescs,
                               const void * _Nullable inPacketDescs);
typedef WAOSStatus (*WAAQNewInputDQFn)(WAAudioQueueRef _Nullable * _Nonnull, const WAAudioStreamBasicDescription *,
                                       uint32_t, dispatch_queue_t, WAAQInputBlock);
typedef WAOSStatus (*WAAQAllocBufFn)(WAAudioQueueRef, uint32_t, WAAudioQueueBufferRef _Nullable * _Nonnull);
typedef WAOSStatus (*WAAQEnqueueBufFn)(WAAudioQueueRef, WAAudioQueueBufferRef, uint32_t, const void * _Nullable);
typedef WAOSStatus (*WAAQStartFn)(WAAudioQueueRef, const void * _Nullable);
typedef WAOSStatus (*WAAQPauseFn)(WAAudioQueueRef);
typedef WAOSStatus (*WAAQStopFn)(WAAudioQueueRef, WABoolean);
typedef WAOSStatus (*WAAQDisposeFn)(WAAudioQueueRef, WABoolean);

typedef struct {
    void *handle;
    WAAQNewInputDQFn newInputWithDispatchQueue;
    WAAQAllocBufFn allocateBuffer;
    WAAQEnqueueBufFn enqueueBuffer;
    WAAQStartFn start;
    WAAQPauseFn pause;
    WAAQStopFn stop;
    WAAQDisposeFn dispose;
} WAAudioQueueAPI;

static const WAAudioQueueAPI *WALoadAudioQueueAPI(void) {
    static WAAudioQueueAPI api;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *h = dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox",
                         RTLD_LAZY | RTLD_LOCAL);
        if (!h) return;
        WAAudioQueueAPI loaded = {
            .handle = h,
            .newInputWithDispatchQueue = (WAAQNewInputDQFn)dlsym(h, "AudioQueueNewInputWithDispatchQueue"),
            .allocateBuffer = (WAAQAllocBufFn)dlsym(h, "AudioQueueAllocateBuffer"),
            .enqueueBuffer = (WAAQEnqueueBufFn)dlsym(h, "AudioQueueEnqueueBuffer"),
            .start = (WAAQStartFn)dlsym(h, "AudioQueueStart"),
            .pause = (WAAQPauseFn)dlsym(h, "AudioQueuePause"),
            .stop = (WAAQStopFn)dlsym(h, "AudioQueueStop"),
            .dispose = (WAAQDisposeFn)dlsym(h, "AudioQueueDispose"),
        };
        if (loaded.newInputWithDispatchQueue && loaded.allocateBuffer && loaded.enqueueBuffer &&
            loaded.start && loaded.pause && loaded.stop && loaded.dispose) {
            api = loaded;
        } else {
            dlclose(h);
        }
    });
    return api.handle ? &api : NULL;
}

static inline uint64_t WAMonotonicNowNs(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static NSError *WARecorderError(WAAudioRecorderErrorCode code, NSString *message) {
    return [NSError errorWithDomain:WAAudioRecorderErrorDomain
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: message ?: @"Audio recorder error" }];
}

static NSError *WARecorderOSStatusError(WAAudioRecorderErrorCode code, NSString *prefix, WAOSStatus st) {
    return WARecorderError(code, [NSString stringWithFormat:@"%@ (OSStatus %d).", prefix, st]);
}

static void WAUnlinkPath(NSString * _Nullable path) {
    if (!path.length) return;
    const char *cpath = path.fileSystemRepresentation;
    if (cpath) (void)unlink(cpath);
}

static dispatch_queue_t WACreateSerialQueue(const char *label, qos_class_t qos, void *key) {
    dispatch_queue_attr_t attr = qos ? dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, qos, 0) : DISPATCH_QUEUE_SERIAL;
    dispatch_queue_t q = dispatch_queue_create(label, attr);
    dispatch_queue_set_specific(q, key, key, NULL);
    return q;
}

#pragma mark - WAAudioRecordingResult & Capture Session Token

@implementation WAAudioRecordingResult

- (instancetype)initWithFilePath:(NSString *)filePath
                     durationSec:(double)durationSec
                        waveform:(NSData *)waveform {
    if (!(self = [super init])) return nil;
    _filePath = [filePath copy];
    _durationSec = durationSec;
    _waveform = [waveform copy];
    return self;
}

@end

@interface _WAAQCaptureSession : NSObject {
@public
    _Atomic bool _stopping;
    _Atomic bool _cancelled;
    _Atomic int32_t _pendingChunks;
    WAAQEnqueueBufFn _enqueueBuffer;
}
@property (nonatomic, weak) WAAudioRecorder *recorder;
@end

@implementation _WAAQCaptureSession
@end

#pragma mark - WAAudioRecorder

@implementation WAAudioRecorder {
    os_unfair_lock _lock;
    WAAudioRecorderState _state;
    double _currentDurationSec;
    float _currentLevel;
    NSArray<NSNumber *> *_liveMeterBars;
    BOOL _dryRunMode;
    double _maxRecordingSeconds;
    WARecorderUpdateBlock _onUpdate;
    BOOL _finishing;
    BOOL _cancelRequested;
    BOOL _capReached;
    WAAudioRecordingResult *_cappedResult;
    NSError *_cappedError;

    // Strict queue DAG: _lifecycleQueue -> AudioQueueStop/Dispose -> _aqCallbackQueue -> _encodeQueue -> _lock.
    dispatch_queue_t _lifecycleQueue;
    dispatch_queue_t _aqCallbackQueue;
    dispatch_queue_t _encodeQueue;

    // Hardware AudioQueue state (exclusively owned by _lifecycleQueue).
    WAAudioQueueRef _audioQueue;
    _WAAQCaptureSession *_activeSession;
    BOOL _sessionIsDryRun;

    // Encoding, metering & dry-run state (exclusively owned by _encodeQueue).
    WAOggOpusWriter *_writer;
    _WAAQCaptureSession *_encodeSession;
    NSError *_encodeError;
    double _encodeMaxSec;
    float _smoothedLevel;
    float _meterRing[kWALiveMeterBarCount];
    size_t _meterWriteIdx;
    size_t _meterCount;
    uint64_t _lastUpdateEmitNs;

    dispatch_source_t _dryTimer;
    BOOL _dryRunning;
    uint64_t _dryLastTickNs;
    uint64_t _dryFracRemNs;
    uint64_t _drySampleIndex;
}

static char kWALifecycleQueueKey;
static char kWAAQQueueKey;
static char kWAEncodeQueueKey;

+ (instancetype)sharedRecorder {
    static WAAudioRecorder *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[WAAudioRecorder alloc] init]; });
    return shared;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _lock = OS_UNFAIR_LOCK_INIT;
    _state = WAAudioRecorderStateIdle;
    _liveMeterBars = @[];
    _maxRecordingSeconds = kWADefaultMaxRecordingSec;
    _lifecycleQueue = WACreateSerialQueue("local.wa.audio.record.lifecycle", 0, &kWALifecycleQueueKey);
    _aqCallbackQueue = WACreateSerialQueue("local.wa.audio.record.aq", QOS_CLASS_USER_INTERACTIVE, &kWAAQQueueKey);
    _encodeQueue = WACreateSerialQueue("local.wa.audio.record.encode", QOS_CLASS_UTILITY, &kWAEncodeQueueKey);
    return self;
}

- (void)dealloc {
    [self teardownHardwareQueueImmediate:YES];
    if (_dryTimer) { dispatch_source_cancel(_dryTimer); _dryTimer = nil; }
    if (_writer) { [_writer cancel]; _writer = nil; }
}

- (void)runSyncOnLifecycleQueue:(dispatch_block_t)block {
    if (dispatch_get_specific(&kWALifecycleQueueKey) == &kWALifecycleQueueKey) block();
    else dispatch_sync(_lifecycleQueue, block);
}

- (void)runSyncOnEncodeQueue:(dispatch_block_t)block {
    if (dispatch_get_specific(&kWAEncodeQueueKey) == &kWAEncodeQueueKey) block();
    else dispatch_sync(_encodeQueue, block);
}

- (void)drainAQCallbackQueue {
    if (dispatch_get_specific(&kWAAQQueueKey) != &kWAAQQueueKey) dispatch_sync(_aqCallbackQueue, ^{});
}

#pragma mark - Thread-Safe Public Properties

- (WAAudioRecorderState)state { os_unfair_lock_lock(&_lock); WAAudioRecorderState v = _state; os_unfair_lock_unlock(&_lock); return v; }
- (double)currentDurationSec { os_unfair_lock_lock(&_lock); double v = _currentDurationSec; os_unfair_lock_unlock(&_lock); return v; }
- (float)currentLevel { os_unfair_lock_lock(&_lock); float v = _currentLevel; os_unfair_lock_unlock(&_lock); return v; }
- (NSArray<NSNumber *> *)liveMeterBars { os_unfair_lock_lock(&_lock); NSArray<NSNumber *> *v = _liveMeterBars; os_unfair_lock_unlock(&_lock); return v; }
- (BOOL)dryRunMode { os_unfair_lock_lock(&_lock); BOOL v = _dryRunMode; os_unfair_lock_unlock(&_lock); return v; }
- (void)setDryRunMode:(BOOL)dryRunMode { os_unfair_lock_lock(&_lock); _dryRunMode = dryRunMode; os_unfair_lock_unlock(&_lock); }
- (double)maxRecordingSeconds { os_unfair_lock_lock(&_lock); double v = _maxRecordingSeconds; os_unfair_lock_unlock(&_lock); return v; }
- (void)setMaxRecordingSeconds:(double)maxRecordingSeconds {
    double clamped = (isfinite(maxRecordingSeconds) && maxRecordingSeconds > 0.0) ? maxRecordingSeconds : kWADefaultMaxRecordingSec;
    os_unfair_lock_lock(&_lock); _maxRecordingSeconds = clamped; os_unfair_lock_unlock(&_lock);
}
- (WARecorderUpdateBlock)onUpdate { os_unfair_lock_lock(&_lock); WARecorderUpdateBlock cb = _onUpdate; os_unfair_lock_unlock(&_lock); return cb; }
- (void)setOnUpdate:(WARecorderUpdateBlock)onUpdate { os_unfair_lock_lock(&_lock); _onUpdate = [onUpdate copy]; os_unfair_lock_unlock(&_lock); }

#pragma mark - AudioQueue Input Handoff (Lock-Free on Callback Queue)

static void WAHandleAudioQueueInputBuffer(_WAAQCaptureSession * _Nullable session,
                                          WAAudioQueueRef inAQ,
                                          WAAudioQueueBufferRef _Nullable inBuffer) {
    if (!session || !inBuffer) return;

    bool cancelled = atomic_load_explicit(&session->_cancelled, memory_order_acquire);
    bool stopping = atomic_load_explicit(&session->_stopping, memory_order_acquire);

    if (!cancelled && inBuffer->mAudioData && inBuffer->mAudioDataByteSize >= sizeof(float)) {
        uint32_t byteSize = inBuffer->mAudioDataByteSize;
        if (byteSize > inBuffer->mAudioDataBytesCapacity) byteSize = inBuffer->mAudioDataBytesCapacity;
        size_t sampleCount = (size_t)(byteSize / sizeof(float));
        if (sampleCount > 0) {
            int32_t inflight = atomic_fetch_add_explicit(&session->_pendingChunks, 1, memory_order_acq_rel);
            BOOL dispatched = NO;
            if (inflight < kWAMaxPendingPCMChunks) {
                NSData *pcmData = [NSData dataWithBytes:inBuffer->mAudioData length:sampleCount * sizeof(float)];
                WAAudioRecorder *rec = session.recorder;
                if (rec && pcmData) {
                    dispatched = YES;
                    dispatch_async(rec->_encodeQueue, ^{
                        [rec encodeCapturedPCMData:pcmData session:session];
                        atomic_fetch_sub_explicit(&session->_pendingChunks, 1, memory_order_acq_rel);
                    });
                }
            }
            if (!dispatched) {
                atomic_fetch_sub_explicit(&session->_pendingChunks, 1, memory_order_acq_rel);
            }
        }
    }

    if (!stopping && !cancelled && session->_enqueueBuffer) {
        (void)session->_enqueueBuffer(inAQ, inBuffer, 0, NULL);
    }
}

#pragma mark - Hardware AudioQueue Setup & Immediate Disposal

- (void)teardownHardwareQueueImmediate:(BOOL)cancelled {
    _WAAQCaptureSession *session = _activeSession;
    WAAudioQueueRef aq = _audioQueue;
    if (session) {
        if (cancelled) atomic_store_explicit(&session->_cancelled, true, memory_order_release);
        atomic_store_explicit(&session->_stopping, true, memory_order_release);
    }
    if (aq) {
        const WAAudioQueueAPI *api = WALoadAudioQueueAPI();
        if (api) {
            // Immediate stop flushes any partial audio buffer synchronously; dispose drops mic indicator immediately.
            (void)api->stop(aq, 1);
            (void)api->dispose(aq, 1);
        }
        _audioQueue = NULL;
        [self drainAQCallbackQueue];
    }
    _activeSession = nil;
}

- (BOOL)setupAndStartHardwareQueueForSession:(_WAAQCaptureSession *)session
                                       error:(NSError * _Nullable * _Nullable)error {
    const WAAudioQueueAPI *api = WALoadAudioQueueAPI();
    if (!api) {
        if (error) *error = WARecorderError(WAAudioRecorderErrorAudioToolboxUnavailable,
                                            @"AudioToolbox AudioQueue API is unavailable.");
        return NO;
    }

    session->_enqueueBuffer = api->enqueueBuffer;

    WAAudioStreamBasicDescription fmt = {
        .mSampleRate = (double)kWAOggOpusSampleRate,
        .mFormatID = kWAAudioFormatLinearPCM,
        .mFormatFlags = kWAAudioFormatFlagIsFloat | kWAAudioFormatFlagIsPacked,
        .mBytesPerPacket = (uint32_t)sizeof(float),
        .mFramesPerPacket = 1,
        .mBytesPerFrame = (uint32_t)sizeof(float),
        .mChannelsPerFrame = kWAOggOpusChannels,
        .mBitsPerChannel = 32,
    };

    WAAudioQueueRef aq = NULL;
    WAOSStatus st = api->newInputWithDispatchQueue(&aq, &fmt, 0u, _aqCallbackQueue,
                                                   ^(WAAudioQueueRef cbAQ, WAAudioQueueBufferRef cbBuf,
                                                     const void *inStartTime, uint32_t inNumPacketDescs,
                                                     const void * _Nullable inPacketDescs) {
        WAHandleAudioQueueInputBuffer(session, cbAQ, cbBuf);
    });
    if (st != 0 || !aq) {
        if (error) *error = WARecorderOSStatusError(WAAudioRecorderErrorQueueInitFailed, @"AudioQueue input init failed", st);
        return NO;
    }

    const uint32_t bufferBytes = (uint32_t)(kWAAQBufferFrames * sizeof(float));
    for (int i = 0; i < kWAAQBufferCount; i++) {
        WAAudioQueueBufferRef buf = NULL;
        st = api->allocateBuffer(aq, bufferBytes, &buf);
        if (st == 0 && buf) st = api->enqueueBuffer(aq, buf, 0u, NULL);
        if (st != 0 || !buf) {
            (void)api->dispose(aq, 1);
            if (error) *error = WARecorderOSStatusError(WAAudioRecorderErrorQueueInitFailed, @"AudioQueue buffer setup failed", st);
            return NO;
        }
    }

    _audioQueue = aq;
    _activeSession = session;

    st = api->start(aq, NULL);
    if (st != 0) {
        [self teardownHardwareQueueImmediate:YES];
        if (error) *error = WARecorderOSStatusError(WAAudioRecorderErrorQueueStartFailed, @"AudioQueueStart failed", st);
        return NO;
    }
    return YES;
}

#pragma mark - Encoding, Live Metering & Dry-Run Synthesis (on _encodeQueue)

- (void)resetEncodeStateOnEncodeQueue {
    [self stopDryRunTimerOnEncodeQueue];
    _writer = nil;
    _encodeSession = nil;
    _encodeError = nil;
    _smoothedLevel = 0.0f;
    memset(_meterRing, 0, sizeof(_meterRing));
    _meterWriteIdx = 0;
    _meterCount = 0;
    _lastUpdateEmitNs = 0;
    _drySampleIndex = 0;
    _dryFracRemNs = 0;
}

- (NSArray<NSNumber *> *)snapshotMeterBarsOnEncodeQueue {
    if (_meterCount == 0) return @[];
    NSMutableArray<NSNumber *> *bars = [NSMutableArray arrayWithCapacity:_meterCount];
    size_t start = (_meterCount < kWALiveMeterBarCount) ? 0u : (_meterWriteIdx % kWALiveMeterBarCount);
    for (size_t i = 0; i < _meterCount; i++) {
        [bars addObject:@(_meterRing[(start + i) % kWALiveMeterBarCount])];
    }
    return [bars copy];
}

- (void)emitUpdateState:(WAAudioRecorderState)state
            durationSec:(double)durationSec
                  level:(float)level
                   bars:(NSArray<NSNumber *> *)bars {
    os_unfair_lock_lock(&_lock);
    _currentDurationSec = durationSec;
    _currentLevel = level;
    _liveMeterBars = bars;
    WARecorderUpdateBlock cb = _onUpdate;
    os_unfair_lock_unlock(&_lock);

    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{ cb(state, durationSec, level, bars); });
    }
}

- (void)encodeCapturedPCMData:(NSData *)pcmData session:(_WAAQCaptureSession *)session {
    if (session != _encodeSession || !_writer || !_writer.isOpen) return;
    if (atomic_load_explicit(&session->_cancelled, memory_order_acquire)) return;
    size_t sampleCount = pcmData.length / sizeof(float);
    if (sampleCount > 0) [self processSamplesOnEncodeQueue:(const float *)pcmData.bytes count:sampleCount];
}

- (void)processSamplesOnEncodeQueue:(const float *)samples count:(size_t)count {
    if (!_writer || !_writer.isOpen || _encodeError || count == 0) return;

    uint64_t maxSamples = (uint64_t)llround(_encodeMaxSec * (double)kWAOggOpusSampleRate);
    uint64_t fed = _writer.totalSamplesFed;
    if (fed >= maxSamples) return;

    size_t usable = count;
    BOOL hitCap = NO;
    if (fed + (uint64_t)usable >= maxSamples) {
        usable = (size_t)(maxSamples - fed);
        hitCap = YES;
    }

    if (usable > 0) {
        NSError *writeErr = nil;
        if (![_writer appendFloatSamples:samples count:usable error:&writeErr]) {
            _encodeError = writeErr;
            return;
        }
        double sumSq = 0.0;
        for (size_t i = 0; i < usable; i++) {
            float s = isfinite(samples[i]) ? samples[i] : 0.0f;
            sumSq += (double)s * (double)s;
        }
        float rms = sqrtf((float)(sumSq / (double)usable));
        float perceptual = (rms >= 1e-4f) ? fminf(1.0f, powf(fminf(1.0f, rms * 2.5f), 0.65f)) : 0.0f;
        float alpha = (perceptual > _smoothedLevel) ? 0.65f : 0.30f;
        _smoothedLevel = alpha * perceptual + (1.0f - alpha) * _smoothedLevel;
    }

    double durationSec = _writer.durationSec;
    if (hitCap) {
        [self finalizeForSafetyCapOnEncodeQueue];
        return;
    }

    uint64_t nowNs = WAMonotonicNowNs();
    if (_lastUpdateEmitNs == 0 || (nowNs - _lastUpdateEmitNs) >= kWAUpdateIntervalNs) {
        _lastUpdateEmitNs = nowNs;
        _meterRing[_meterWriteIdx % kWALiveMeterBarCount] = _smoothedLevel;
        _meterWriteIdx++;
        if (_meterCount < kWALiveMeterBarCount) _meterCount++;
        [self emitUpdateState:self.state
                  durationSec:durationSec
                        level:_smoothedLevel
                         bars:[self snapshotMeterBarsOnEncodeQueue]];
    } else {
        os_unfair_lock_lock(&_lock);
        _currentDurationSec = durationSec;
        _currentLevel = _smoothedLevel;
        os_unfair_lock_unlock(&_lock);
    }
}

- (void)finalizeForSafetyCapOnEncodeQueue {
    if (!_writer || !_writer.isOpen) return;

    [self stopDryRunTimerOnEncodeQueue];
    _WAAQCaptureSession *cappedSession = _encodeSession;
    NSString *path = _writer.filePath;
    double finalDur = 0.0;
    NSData *waveform = nil;
    NSError *finishErr = nil;
    BOOL ok = [_writer finishWithDuration:&finalDur waveform:&waveform error:&finishErr];
    _writer = nil;
    _encodeSession = nil;

    WAAudioRecordingResult *res = (ok && waveform)
        ? [[WAAudioRecordingResult alloc] initWithFilePath:path durationSec:finalDur waveform:waveform] : nil;
    NSArray<NSNumber *> *bars = [self snapshotMeterBarsOnEncodeQueue];

    os_unfair_lock_lock(&_lock);
    _capReached = YES;
    _cappedResult = res;
    _cappedError = ok ? nil : (finishErr ?: _encodeError);
    _state = WAAudioRecorderStatePaused;
    os_unfair_lock_unlock(&_lock);

    [self emitUpdateState:WAAudioRecorderStatePaused durationSec:finalDur level:0.0f bars:bars];

    // Teardown hardware queue asynchronously off _encodeQueue so mic drops immediately without deadlock.
    __weak typeof(self) weakSelf = self;
    dispatch_async(_lifecycleQueue, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s && s->_activeSession == cappedSession) [s teardownHardwareQueueImmediate:NO];
    });
}

- (void)flushDryRunSamplesOnEncodeQueue {
    if (!_dryRunning || !_writer || !_writer.isOpen) return;
    uint64_t nowNs = WAMonotonicNowNs();
    if (nowNs <= _dryLastTickNs) return;

    uint64_t deltaNs = nowNs - _dryLastTickNs;
    _dryLastTickNs = nowNs;
    if (deltaNs > 1000000000ULL) deltaNs = 1000000000ULL;

    uint64_t scaled = deltaNs * (uint64_t)kWAOggOpusSampleRate + _dryFracRemNs;
    size_t sampleCount = (size_t)(scaled / 1000000000ULL);
    _dryFracRemNs = scaled % 1000000000ULL;
    if (sampleCount == 0) return;

    float synth[kWAOggOpusFrameSamples];
    size_t remaining = sampleCount;
    while (remaining > 0 && _writer && _writer.isOpen && !_encodeError) {
        size_t chunk = (remaining > kWAOggOpusFrameSamples) ? kWAOggOpusFrameSamples : remaining;
        for (size_t i = 0; i < chunk; i++) {
            double t = (double)_drySampleIndex / (double)kWAOggOpusSampleRate;
            // 440 Hz tone with gentle speech-like amplitude modulation so meter & waveform are realistic.
            double env = 0.35 + 0.20 * sin(2.0 * M_PI * 2.5 * t);
            synth[i] = (float)(env * sin(2.0 * M_PI * 440.0 * t));
            _drySampleIndex++;
        }
        [self processSamplesOnEncodeQueue:synth count:chunk];
        remaining -= chunk;
    }
}

- (void)startDryRunTimerOnEncodeQueue {
    [self stopDryRunTimerOnEncodeQueue];
    _dryRunning = YES;
    _dryLastTickNs = WAMonotonicNowNs();
    _dryFracRemNs = 0;

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _encodeQueue);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)kWADryRunTickNs),
                              kWADryRunTickNs, 2ULL * 1000000ULL);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s flushDryRunSamplesOnEncodeQueue];
    });
    _dryTimer = timer;
    dispatch_resume(timer);
}

- (void)stopDryRunTimerOnEncodeQueue {
    _dryRunning = NO;
    if (_dryTimer) { dispatch_source_cancel(_dryTimer); _dryTimer = nil; }
}

#pragma mark - Public Recording Lifecycle

- (BOOL)startRecordingToPath:(NSString *)outputPath error:(NSError * _Nullable * _Nullable)error {
    if (!outputPath.length) {
        if (error) *error = WARecorderError(WAAudioRecorderErrorInvalidPath, @"Recording output path is empty.");
        return NO;
    }

    __block BOOL started = NO;
    __block NSError *startError = nil;

    [self runSyncOnLifecycleQueue:^{
        os_unfair_lock_lock(&self->_lock);
        BOOL busy = (self->_state != WAAudioRecorderStateIdle || self->_finishing);
        BOOL dryRun = self->_dryRunMode;
        double maxSec = self->_maxRecordingSeconds;
        os_unfair_lock_unlock(&self->_lock);

        if (busy) {
            startError = WARecorderError(WAAudioRecorderErrorBusy, @"Recorder is already active.");
            return;
        }

        NSError *writerErr = nil;
        WAOggOpusWriter *writer = [[WAOggOpusWriter alloc] initWithFilePath:outputPath error:&writerErr];
        if (!writer) {
            startError = writerErr ?: WARecorderError(WAAudioRecorderErrorWriterFailed,
                                                      @"Failed to initialize Ogg/Opus writer.");
            return;
        }

        _WAAQCaptureSession *session = [[_WAAQCaptureSession alloc] init];
        session.recorder = self;
        atomic_init(&session->_stopping, false);
        atomic_init(&session->_cancelled, false);
        atomic_init(&session->_pendingChunks, 0);

        [self runSyncOnEncodeQueue:^{
            [self resetEncodeStateOnEncodeQueue];
            self->_writer = writer;
            self->_encodeSession = session;
            self->_encodeMaxSec = maxSec;
        }];

        os_unfair_lock_lock(&self->_lock);
        self->_capReached = NO;
        self->_cappedResult = nil;
        self->_cappedError = nil;
        self->_cancelRequested = NO;
        self->_currentDurationSec = 0.0;
        self->_currentLevel = 0.0f;
        self->_liveMeterBars = @[];
        self->_state = WAAudioRecorderStateRecording;
        os_unfair_lock_unlock(&self->_lock);

        self->_sessionIsDryRun = dryRun;

        if (dryRun) {
            self->_activeSession = session;
            [self emitUpdateState:WAAudioRecorderStateRecording durationSec:0.0 level:0.0f bars:@[]];
            [self runSyncOnEncodeQueue:^{ [self startDryRunTimerOnEncodeQueue]; }];
            started = YES;
            return;
        }

        NSError *aqErr = nil;
        if (![self setupAndStartHardwareQueueForSession:session error:&aqErr]) {
            [self runSyncOnEncodeQueue:^{
                [self->_writer cancel];
                [self resetEncodeStateOnEncodeQueue];
            }];
            os_unfair_lock_lock(&self->_lock);
            self->_state = WAAudioRecorderStateIdle;
            os_unfair_lock_unlock(&self->_lock);
            startError = aqErr;
            return;
        }

        started = YES;
        os_unfair_lock_lock(&self->_lock);
        double dur = self->_currentDurationSec;
        float lv = self->_currentLevel;
        NSArray<NSNumber *> *bars = self->_liveMeterBars;
        WARecorderUpdateBlock cb = self->_onUpdate;
        os_unfair_lock_unlock(&self->_lock);
        if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(WAAudioRecorderStateRecording, dur, lv, bars); });
    }];

    if (!started && error) *error = startError;
    return started;
}

- (void)pauseRecording {
    [self runSyncOnLifecycleQueue:^{
        os_unfair_lock_lock(&self->_lock);
        BOOL canPause = (self->_state == WAAudioRecorderStateRecording && !self->_finishing);
        os_unfair_lock_unlock(&self->_lock);
        if (!canPause) return;

        if (!self->_sessionIsDryRun && self->_audioQueue) {
            const WAAudioQueueAPI *api = WALoadAudioQueueAPI();
            if (api) (void)api->pause(self->_audioQueue);
            [self drainAQCallbackQueue];
        }

        __block double dur = 0.0;
        __block NSArray<NSNumber *> *bars = @[];
        [self runSyncOnEncodeQueue:^{
            if (self->_sessionIsDryRun) {
                [self flushDryRunSamplesOnEncodeQueue];
                [self stopDryRunTimerOnEncodeQueue];
            }
            self->_smoothedLevel = 0.0f;
            dur = self->_writer ? self->_writer.durationSec : self.currentDurationSec;
            bars = [self snapshotMeterBarsOnEncodeQueue];
        }];

        os_unfair_lock_lock(&self->_lock);
        if (self->_state == WAAudioRecorderStateRecording) self->_state = WAAudioRecorderStatePaused;
        WAAudioRecorderState st = self->_state;
        os_unfair_lock_unlock(&self->_lock);

        [self emitUpdateState:st durationSec:dur level:0.0f bars:bars];
    }];
}

- (BOOL)resumeRecording:(NSError * _Nullable * _Nullable)error {
    __block BOOL resumed = NO;
    __block NSError *resumeError = nil;

    [self runSyncOnLifecycleQueue:^{
        os_unfair_lock_lock(&self->_lock);
        WAAudioRecorderState st = self->_state;
        BOOL capped = self->_capReached;
        BOOL finishing = self->_finishing;
        os_unfair_lock_unlock(&self->_lock);

        if (st != WAAudioRecorderStatePaused || finishing) {
            resumeError = WARecorderError(WAAudioRecorderErrorInvalidState, @"Recorder is not paused.");
            return;
        }
        if (capped) {
            resumeError = WARecorderError(WAAudioRecorderErrorCapReached, @"Maximum recording duration reached.");
            return;
        }
        if (!self->_sessionIsDryRun && !self->_audioQueue) {
            resumeError = WARecorderError(WAAudioRecorderErrorInvalidState, @"AudioQueue is no longer active.");
            return;
        }

        os_unfair_lock_lock(&self->_lock);
        self->_state = WAAudioRecorderStateRecording;
        os_unfair_lock_unlock(&self->_lock);

        if (!self->_sessionIsDryRun) {
            const WAAudioQueueAPI *api = WALoadAudioQueueAPI();
            WAOSStatus osSt = api ? api->start(self->_audioQueue, NULL) : -1;
            if (osSt != 0) {
                os_unfair_lock_lock(&self->_lock);
                if (self->_state == WAAudioRecorderStateRecording) self->_state = WAAudioRecorderStatePaused;
                os_unfair_lock_unlock(&self->_lock);
                resumeError = WARecorderOSStatusError(WAAudioRecorderErrorQueueStartFailed,
                                                      @"AudioQueueStart resume failed", osSt);
                return;
            }
        }

        [self runSyncOnEncodeQueue:^{
            double dur = self->_writer ? self->_writer.durationSec : 0.0;
            NSArray<NSNumber *> *bars = [self snapshotMeterBarsOnEncodeQueue];
            [self emitUpdateState:WAAudioRecorderStateRecording durationSec:dur level:0.0f bars:bars];
            if (self->_sessionIsDryRun) [self startDryRunTimerOnEncodeQueue];
        }];
        resumed = YES;
    }];

    if (!resumed && error) *error = resumeError;
    return resumed;
}

- (void)cancelRecording {
    [self runSyncOnLifecycleQueue:^{
        os_unfair_lock_lock(&self->_lock);
        BOOL wasIdle = (self->_state == WAAudioRecorderStateIdle && !self->_finishing && !self->_capReached);
        if (self->_finishing) self->_cancelRequested = YES;
        WAAudioRecordingResult *cappedRes = self->_cappedResult;
        self->_cappedResult = nil;
        self->_cappedError = nil;
        self->_capReached = NO;
        self->_state = WAAudioRecorderStateIdle;
        os_unfair_lock_unlock(&self->_lock);

        // Immediately dispose hardware AudioQueue so macOS drops the mic indicator.
        [self teardownHardwareQueueImmediate:YES];
        if (wasIdle && !cappedRes) return;

        [self runSyncOnEncodeQueue:^{
            if (self->_writer) [self->_writer cancel];
            [self resetEncodeStateOnEncodeQueue];
        }];

        os_unfair_lock_lock(&self->_lock);
        self->_cancelRequested = NO;
        os_unfair_lock_unlock(&self->_lock);

        WAUnlinkPath(cappedRes.filePath);
        [self emitUpdateState:WAAudioRecorderStateIdle durationSec:0.0 level:0.0f bars:@[]];
    }];
}

- (void)completeFinishOnEncodeQueueWithResult:(WAAudioRecordingResult * _Nullable)result
                                        error:(NSError * _Nullable)error
                                   completion:(WARecorderFinishBlock _Nullable)cb {
    [self resetEncodeStateOnEncodeQueue];

    os_unfair_lock_lock(&_lock);
    BOOL cancelled = _cancelRequested;
    _state = WAAudioRecorderStateIdle;
    _finishing = NO;
    _cancelRequested = NO;
    os_unfair_lock_unlock(&_lock);

    if (cancelled) {
        WAUnlinkPath(result.filePath);
        result = nil;
        error = WARecorderError(WAAudioRecorderErrorInvalidState, @"Recording was cancelled.");
    }

    [self emitUpdateState:WAAudioRecorderStateIdle durationSec:0.0 level:0.0f bars:@[]];
    if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(result, result ? nil : error); });
}

- (void)finishRecordingWithCompletion:(void (^)(WAAudioRecordingResult * _Nullable result, NSError * _Nullable error))completion {
    WARecorderFinishBlock cb = [completion copy];

    [self runSyncOnLifecycleQueue:^{
        os_unfair_lock_lock(&self->_lock);
        WAAudioRecorderState st = self->_state;
        BOOL finishing = self->_finishing;
        BOOL capped = self->_capReached;
        WAAudioRecordingResult *cappedRes = self->_cappedResult;
        NSError *cappedErr = self->_cappedError;
        if (st == WAAudioRecorderStateIdle || finishing) {
            os_unfair_lock_unlock(&self->_lock);
            if (cb) {
                NSError *err = WARecorderError(WAAudioRecorderErrorInvalidState,
                                               @"Recorder is not currently recording.");
                dispatch_async(dispatch_get_main_queue(), ^{ cb(nil, err); });
            }
            return;
        }
        self->_finishing = YES;
        self->_cancelRequested = NO;
        if (capped) {
            self->_cappedResult = nil;
            self->_cappedError = nil;
            self->_capReached = NO;
        }
        os_unfair_lock_unlock(&self->_lock);

        // Dispose hardware AudioQueue immediately so mic indicator drops right away.
        [self teardownHardwareQueueImmediate:NO];

        BOOL wasDryRun = self->_sessionIsDryRun;
        dispatch_async(self->_encodeQueue, ^{
            if (capped) {
                [self completeFinishOnEncodeQueueWithResult:cappedRes error:cappedErr completion:cb];
                return;
            }
            os_unfair_lock_lock(&self->_lock);
            BOOL cancelled = self->_cancelRequested;
            os_unfair_lock_unlock(&self->_lock);
            if (cancelled) {
                if (self->_writer) [self->_writer cancel];
                [self completeFinishOnEncodeQueueWithResult:nil error:nil completion:cb];
                return;
            }
            if (wasDryRun) {
                [self flushDryRunSamplesOnEncodeQueue];
                [self stopDryRunTimerOnEncodeQueue];
            }

            WAAudioRecordingResult *result = nil;
            NSError *finalErr = self->_encodeError;
            if (self->_writer && self->_writer.isOpen) {
                NSString *path = self->_writer.filePath;
                double dur = 0.0;
                NSData *waveform = nil;
                NSError *finishErr = nil;
                if (!finalErr && [self->_writer finishWithDuration:&dur waveform:&waveform error:&finishErr]) {
                    result = [[WAAudioRecordingResult alloc] initWithFilePath:path durationSec:dur waveform:waveform];
                } else {
                    if (!finalErr) finalErr = finishErr;
                    [self->_writer cancel];
                }
            } else if (!finalErr) {
                finalErr = WARecorderError(WAAudioRecorderErrorWriterFailed, @"Ogg/Opus writer closed unexpectedly.");
            }
            [self completeFinishOnEncodeQueueWithResult:result error:finalErr completion:cb];
        });
    }];
}

@end
