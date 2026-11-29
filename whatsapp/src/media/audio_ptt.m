// Streaming CoreAudio (lazy dlopen AudioToolbox) + Ogg/Opus & WAV voice-note (PTT) player.
// Fixed 128 KiB lock-free SPSC ring buffer; zero linked AudioToolbox/CoreAudio symbols; zero AVFoundation.
#import "media/audio_ptt.h"

#import "media/audio_decode.h"
#import "mc_mem.h"

#import <AudioToolbox/AUComponent.h>
#import <AudioToolbox/AudioComponent.h>
#import <AudioToolbox/AudioOutputUnit.h>
#import <AudioToolbox/AudioUnitParameters.h>
#import <AudioToolbox/AudioUnitProperties.h>
#import <CoreAudioTypes/CoreAudioTypes.h>

#include <dlfcn.h>
#include <math.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static const NSTimeInterval kWAIdlePauseTeardownSec = 15.0;

enum {
    kWARingCapacity = 32768u, // 32768 floats = 128 KiB (~1.365 s @ 24 kHz)
    kWARingMask = kWARingCapacity - 1u,
    kWAPrefillTargetFrames = 4096u,
};

#pragma mark - Lazy dlopen AudioToolbox API

typedef AudioComponent (*WAAudioComponentFindNextFn)(AudioComponent _Nullable inComponent,
                                                     const AudioComponentDescription *inDesc);
typedef OSStatus (*WAAudioComponentInstanceNewFn)(AudioComponent inComponent,
                                                  AudioComponentInstance _Nullable * _Nonnull outInstance);
typedef OSStatus (*WAAudioComponentInstanceDisposeFn)(AudioComponentInstance inInstance);
typedef OSStatus (*WAAudioUnitSetPropertyFn)(AudioUnit inUnit,
                                             AudioUnitPropertyID inID,
                                             AudioUnitScope inScope,
                                             AudioUnitElement inElement,
                                             const void * _Nullable inData,
                                             UInt32 inDataSize);
typedef OSStatus (*WAAudioUnitInitializeFn)(AudioUnit inUnit);
typedef OSStatus (*WAAudioUnitUninitializeFn)(AudioUnit inUnit);
typedef OSStatus (*WAAudioOutputUnitStartFn)(AudioUnit ci);
typedef OSStatus (*WAAudioOutputUnitStopFn)(AudioUnit ci);
typedef OSStatus (*WAAudioUnitSetParameterFn)(AudioUnit inUnit,
                                              AudioUnitParameterID inID,
                                              AudioUnitScope inScope,
                                              AudioUnitElement inElement,
                                              AudioUnitParameterValue inValue,
                                              UInt32 inBufferOffsetInFrames);
typedef OSStatus (*WAAudioUnitRenderFn)(AudioUnit inUnit,
                                        AudioUnitRenderActionFlags *ioActionFlags,
                                        const AudioTimeStamp *inTimeStamp,
                                        UInt32 inOutputBusNumber,
                                        UInt32 inNumberFrames,
                                        AudioBufferList *ioData);
typedef OSStatus (*WAAudioUnitResetFn)(AudioUnit inUnit,
                                       AudioUnitScope inScope,
                                       AudioUnitElement inElement);

typedef struct {
    void *handle;
    WAAudioComponentFindNextFn findNext;
    WAAudioComponentInstanceNewFn instanceNew;
    WAAudioComponentInstanceDisposeFn instanceDispose;
    WAAudioUnitSetPropertyFn setProperty;
    WAAudioUnitInitializeFn initialize;
    WAAudioUnitUninitializeFn uninitialize;
    WAAudioOutputUnitStartFn outputStart;
    WAAudioOutputUnitStopFn outputStop;
    WAAudioUnitSetParameterFn setParameter;
    WAAudioUnitRenderFn render;
    WAAudioUnitResetFn reset;
} WAAudioToolboxAPI;

static const WAAudioToolboxAPI *WALoadAudioToolboxAPI(void) {
    static WAAudioToolboxAPI api;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *h = dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox",
                         RTLD_LAZY | RTLD_LOCAL);
        if (!h) return;
        WAAudioComponentFindNextFn findNext = (WAAudioComponentFindNextFn)dlsym(h, "AudioComponentFindNext");
        WAAudioComponentInstanceNewFn instanceNew = (WAAudioComponentInstanceNewFn)dlsym(h, "AudioComponentInstanceNew");
        WAAudioComponentInstanceDisposeFn instanceDispose = (WAAudioComponentInstanceDisposeFn)dlsym(h, "AudioComponentInstanceDispose");
        WAAudioUnitSetPropertyFn setProperty = (WAAudioUnitSetPropertyFn)dlsym(h, "AudioUnitSetProperty");
        WAAudioUnitInitializeFn initialize = (WAAudioUnitInitializeFn)dlsym(h, "AudioUnitInitialize");
        WAAudioUnitUninitializeFn uninitialize = (WAAudioUnitUninitializeFn)dlsym(h, "AudioUnitUninitialize");
        WAAudioOutputUnitStartFn outputStart = (WAAudioOutputUnitStartFn)dlsym(h, "AudioOutputUnitStart");
        WAAudioOutputUnitStopFn outputStop = (WAAudioOutputUnitStopFn)dlsym(h, "AudioOutputUnitStop");
        WAAudioUnitSetParameterFn setParameter = (WAAudioUnitSetParameterFn)dlsym(h, "AudioUnitSetParameter");
        WAAudioUnitRenderFn render = (WAAudioUnitRenderFn)dlsym(h, "AudioUnitRender");
        WAAudioUnitResetFn reset = (WAAudioUnitResetFn)dlsym(h, "AudioUnitReset");
        if (findNext && instanceNew && instanceDispose && setProperty &&
            initialize && uninitialize && outputStart && outputStop) {
            api.handle = h;
            api.findNext = findNext;
            api.instanceNew = instanceNew;
            api.instanceDispose = instanceDispose;
            api.setProperty = setProperty;
            api.initialize = initialize;
            api.uninitialize = uninitialize;
            api.outputStart = outputStart;
            api.outputStop = outputStop;
            api.setParameter = setParameter;
            api.render = render;
            api.reset = reset;
        } else {
            dlclose(h);
        }
    });
    return api.handle ? &api : NULL;
}

#pragma mark - Lock-Free SPSC Ring Buffer & Real-Time Render Callback

typedef struct {
    float ring[kWARingCapacity];

    // SPSC ring cursors: writePos written only by producer; readPos written only by consumer.
    _Atomic uint64_t writePos;
    _Atomic uint64_t readPos;

    // Seqlock-protected seek jump published by producer (odd while writing, even when ready).
    _Atomic uint32_t jumpGen;
    _Atomic uint64_t jumpRingPos;
    _Atomic uint64_t jumpStreamFrame;
    _Atomic uint32_t jumpSeekGen;

    // Main-thread -> producer seek & lifecycle controls.
    _Atomic uint64_t seekTargetFrame;
    _Atomic uint32_t seekRequestGen;
    _Atomic uint32_t rateBits;
    _Atomic bool playing;
    _Atomic bool eof;
    _Atomic bool finished;
    _Atomic bool cancelled;

    // Reported stream position (clamped to [0, totalFrames]).
    _Atomic uint64_t displayFrame;

    // Consumer-only state (touched exclusively on CoreAudio render thread once started).
    uint64_t consumerReadPos;
    uint64_t consumerBasePos;
    uint64_t consumerBaseFrame;
    uint32_t consumerJumpGen;
    uint32_t consumerAppliedSeekGen;
    uint32_t consumerOutputResetGen;
    uint32_t consumerEOFDrainFrames;
    float consumerAppliedRate;
    double consumerOutputSampleTime;

    // Pitch-preserving time-stretch unit pulled on the render thread (NULL if unavailable).
    const WAAudioToolboxAPI *at;
    AudioUnit timePitchUnit;

    // Immutable metadata set before starting AudioUnit.
    double sampleRate;
    uint64_t totalFrames;

    // Producer wakeup & lifetime ownership (never touched by CoreAudio render thread).
    dispatch_semaphore_t wakeSem;
    _Atomic int32_t refCount;
} WAPTTStreamSession;

static inline uint32_t WAFloatToBits(float v) {
    uint32_t bits = 0;
    memcpy(&bits, &v, sizeof(bits));
    return bits;
}

static inline float WABitsToFloat(uint32_t bits) {
    float v = 1.0f;
    memcpy(&v, &bits, sizeof(v));
    return v;
}

static WAPTTStreamSession * _Nullable WASessionCreate(double sampleRate,
                                                      uint64_t totalFrames,
                                                      uint64_t startFrame,
                                                      float playbackRate) {
    WAPTTStreamSession *s = (WAPTTStreamSession *)calloc(1, sizeof(WAPTTStreamSession));
    if (!s) return NULL;
    s->wakeSem = dispatch_semaphore_create(0);
    if (!s->wakeSem) {
        free(s);
        return NULL;
    }
    atomic_init(&s->writePos, 0);
    atomic_init(&s->readPos, 0);
    atomic_init(&s->jumpGen, 0);
    atomic_init(&s->jumpRingPos, 0);
    atomic_init(&s->jumpStreamFrame, startFrame);
    atomic_init(&s->jumpSeekGen, 0);
    atomic_init(&s->seekTargetFrame, startFrame);
    atomic_init(&s->seekRequestGen, 0);
    atomic_init(&s->rateBits, WAFloatToBits(playbackRate));
    atomic_init(&s->playing, false);
    atomic_init(&s->eof, false);
    atomic_init(&s->finished, false);
    atomic_init(&s->cancelled, false);
    atomic_init(&s->displayFrame, startFrame);
    s->consumerBaseFrame = startFrame;
    s->consumerAppliedRate = playbackRate;
    s->sampleRate = sampleRate;
    s->totalFrames = totalFrames;
    atomic_init(&s->refCount, 1);
    return s;
}

static inline void WASessionRetain(WAPTTStreamSession *s) {
    atomic_fetch_add_explicit(&s->refCount, 1, memory_order_relaxed);
}

static inline void WASessionRelease(WAPTTStreamSession * _Nullable s) {
    if (!s) return;
    if (atomic_fetch_sub_explicit(&s->refCount, 1, memory_order_acq_rel) == 1) {
        s->wakeSem = nil;
        free(s);
    }
}

static void WASessionPublishJump(WAPTTStreamSession *s,
                                 uint64_t ringPos,
                                 uint64_t streamFrame,
                                 uint32_t seekGen) {
    uint32_t g = atomic_load_explicit(&s->jumpGen, memory_order_relaxed);
    atomic_store_explicit(&s->jumpGen, g + 1u, memory_order_release);
    atomic_store_explicit(&s->jumpRingPos, ringPos, memory_order_relaxed);
    atomic_store_explicit(&s->jumpStreamFrame, streamFrame, memory_order_relaxed);
    atomic_store_explicit(&s->jumpSeekGen, seekGen, memory_order_relaxed);
    atomic_store_explicit(&s->jumpGen, g + 2u, memory_order_release);
}

// Supplies sequential 1.0x source PCM from the SPSC ring buffer into NewTimePitch (or directly to DefaultOutput).
static OSStatus WAPTTSourceRenderCallback(void *inRefCon,
                                          AudioUnitRenderActionFlags *ioActionFlags,
                                          const AudioTimeStamp *inTimeStamp,
                                          UInt32 inBusNumber,
                                          UInt32 inNumberFrames,
                                          AudioBufferList *ioData) {
    WAPTTStreamSession *st = (WAPTTStreamSession *)inRefCon;
    if (!ioData || ioData->mNumberBuffers == 0) return noErr;
    float *out = (float *)ioData->mBuffers[0].mData;
    if (!out) return noErr;
    UInt32 bufFrames = ioData->mBuffers[0].mDataByteSize / (UInt32)sizeof(float);
    UInt32 frames = MIN(inNumberFrames, bufFrames);

    if (!st || !atomic_load_explicit(&st->playing, memory_order_acquire)) {
        memset(out, 0, frames * sizeof(float));
        return noErr;
    }

    // Apply any published seek jump (lock-free seqlock read).
    uint32_t jg1 = atomic_load_explicit(&st->jumpGen, memory_order_acquire);
    if ((jg1 & 1u) != 0u) {
        memset(out, 0, frames * sizeof(float));
        return noErr;
    }
    if (jg1 != st->consumerJumpGen) {
        uint64_t jpos = atomic_load_explicit(&st->jumpRingPos, memory_order_relaxed);
        uint64_t jframe = atomic_load_explicit(&st->jumpStreamFrame, memory_order_relaxed);
        uint32_t jseek = atomic_load_explicit(&st->jumpSeekGen, memory_order_relaxed);
        atomic_thread_fence(memory_order_acquire);
        uint32_t jg2 = atomic_load_explicit(&st->jumpGen, memory_order_acquire);
        if (jg1 != jg2) {
            memset(out, 0, frames * sizeof(float));
            return noErr;
        }
        st->consumerJumpGen = jg1;
        st->consumerReadPos = jpos;
        st->consumerBasePos = jpos;
        st->consumerBaseFrame = jframe;
        st->consumerAppliedSeekGen = jseek;
        st->consumerEOFDrainFrames = 0;
        atomic_store_explicit(&st->readPos, jpos, memory_order_release);
    }

    // If a newer seek has been requested on main thread, output silence until producer publishes it.
    uint32_t reqSeekGen = atomic_load_explicit(&st->seekRequestGen, memory_order_acquire);
    if (st->consumerAppliedSeekGen != reqSeekGen) {
        memset(out, 0, frames * sizeof(float));
        return noErr;
    }

    uint64_t wpos = atomic_load_explicit(&st->writePos, memory_order_acquire);
    bool isEOF = atomic_load_explicit(&st->eof, memory_order_acquire);
    uint64_t rpos = st->consumerReadPos;
    uint64_t avail = (wpos > rpos) ? (wpos - rpos) : 0ULL;

    UInt32 toCopy = (UInt32)MIN((uint64_t)frames, avail);
    if (toCopy > 0) {
        size_t startIdx = (size_t)(rpos & kWARingMask);
        size_t firstPart = MIN((size_t)toCopy, (size_t)kWARingCapacity - startIdx);
        memcpy(out, st->ring + startIdx, firstPart * sizeof(float));
        if ((size_t)toCopy > firstPart) {
            memcpy(out + firstPart, st->ring, ((size_t)toCopy - firstPart) * sizeof(float));
        }
        rpos += toCopy;
        st->consumerEOFDrainFrames = 0;
    }

    bool hitEnd = false;
    if (toCopy < frames) {
        UInt32 zeroFrames = frames - toCopy;
        memset(out + toCopy, 0, zeroFrames * sizeof(float));
        if (isEOF) {
            // Drain NewTimePitch's ~30 ms lookahead window with trailing silence so final syllables aren't clipped.
            uint32_t drainTarget = st->timePitchUnit ? 2048u : 0u;
            st->consumerEOFDrainFrames += zeroFrames;
            if (st->consumerEOFDrainFrames >= drainTarget) {
                hitEnd = true;
            }
        }
    }

    st->consumerReadPos = rpos;
    atomic_store_explicit(&st->readPos, rpos, memory_order_release);

    if (st->consumerAppliedSeekGen == atomic_load_explicit(&st->seekRequestGen, memory_order_relaxed)) {
        uint64_t curFrame = st->consumerBaseFrame + (rpos - st->consumerBasePos);
        if (curFrame > st->totalFrames) curFrame = st->totalFrames;
        atomic_store_explicit(&st->displayFrame, curFrame, memory_order_relaxed);

        if (hitEnd && atomic_load_explicit(&st->jumpGen, memory_order_acquire) == st->consumerJumpGen) {
            atomic_store_explicit(&st->playing, false, memory_order_release);
            atomic_store_explicit(&st->finished, true, memory_order_release);
        }
    }
    return noErr;
}

// Output callback attached to DefaultOutput: pulls pitch-preserved time-stretched audio from NewTimePitch
// on the CoreAudio render thread so rate updates and seek resets remain completely race-free.
static OSStatus WAPTTOutputRenderCallback(void *inRefCon,
                                          AudioUnitRenderActionFlags *ioActionFlags,
                                          const AudioTimeStamp *inTimeStamp,
                                          UInt32 inBusNumber,
                                          UInt32 inNumberFrames,
                                          AudioBufferList *ioData) {
    WAPTTStreamSession *st = (WAPTTStreamSession *)inRefCon;
    if (!ioData || ioData->mNumberBuffers == 0) return noErr;
    float *out = (float *)ioData->mBuffers[0].mData;
    if (!out) return noErr;
    UInt32 bufFrames = ioData->mBuffers[0].mDataByteSize / (UInt32)sizeof(float);
    UInt32 frames = MIN(inNumberFrames, bufFrames);

    if (!st || !atomic_load_explicit(&st->playing, memory_order_acquire)) {
        memset(out, 0, frames * sizeof(float));
        return noErr;
    }

    if (!st->timePitchUnit || !st->at || !st->at->render) {
        return WAPTTSourceRenderCallback(inRefCon, ioActionFlags, inTimeStamp, inBusNumber, frames, ioData);
    }

    uint32_t reqSeek = atomic_load_explicit(&st->seekRequestGen, memory_order_acquire);
    if (reqSeek != st->consumerOutputResetGen) {
        if (st->at->reset) {
            st->at->reset(st->timePitchUnit, kAudioUnitScope_Global, 0);
        }
        st->consumerOutputSampleTime = 0.0;
        st->consumerOutputResetGen = reqSeek;
    }

    float rate = WABitsToFloat(atomic_load_explicit(&st->rateBits, memory_order_relaxed));
    if (rate < 0.5f) rate = 0.5f;
    if (rate > 2.0f) rate = 2.0f;
    if (fabsf(rate - st->consumerAppliedRate) > 0.001f && st->at->setParameter) {
        st->at->setParameter(st->timePitchUnit, kNewTimePitchParam_Rate, kAudioUnitScope_Global, 0, rate, 0);
        st->consumerAppliedRate = rate;
    }

    // Drive NewTimePitch with our own monotonic stream-rate sample clock so hardware clock rate or pauses never glitch it.
    AudioTimeStamp ts = {0};
    ts.mFlags = kAudioTimeStampSampleTimeValid;
    ts.mSampleTime = st->consumerOutputSampleTime;
    st->consumerOutputSampleTime += (double)frames;

    AudioUnitRenderActionFlags tpFlags = 0;
    ioData->mBuffers[0].mDataByteSize = frames * (UInt32)sizeof(float);
    OSStatus err = st->at->render(st->timePitchUnit, &tpFlags, &ts, 0, frames, ioData);
    if (err != noErr) {
        memset(out, 0, frames * sizeof(float));
    }
    return noErr;
}

static size_t WAPushChunkToRing(WAPTTStreamSession *session,
                                const float *samples,
                                size_t count,
                                uint64_t *ioWritePos) {
    uint64_t wpos = *ioWritePos;
    size_t pushed = 0;
    while (pushed < count) {
        if (atomic_load_explicit(&session->cancelled, memory_order_acquire)) {
            break;
        }
        uint64_t rpos = atomic_load_explicit(&session->readPos, memory_order_acquire);
        uint64_t used = (wpos >= rpos) ? (wpos - rpos) : 0ULL;
        if (used >= kWARingCapacity) {
            // Wait briefly for consumer to drain; wake instantly on seek/cancel/resume.
            bool playing = atomic_load_explicit(&session->playing, memory_order_acquire);
            int64_t waitMs = playing ? 10 : 50;
            dispatch_semaphore_wait(session->wakeSem,
                                    dispatch_time(DISPATCH_TIME_NOW, waitMs * NSEC_PER_MSEC));
            break;
        }
        size_t freeSlots = (size_t)(kWARingCapacity - used);
        size_t n = MIN(count - pushed, freeSlots);
        size_t startIdx = (size_t)(wpos & kWARingMask);
        size_t firstPart = MIN(n, kWARingCapacity - startIdx);
        memcpy(session->ring + startIdx, samples + pushed, firstPart * sizeof(float));
        if (n > firstPart) {
            memcpy(session->ring, samples + pushed + firstPart, (n - firstPart) * sizeof(float));
        }
        wpos += n;
        pushed += n;
        atomic_store_explicit(&session->writePos, wpos, memory_order_release);
    }
    *ioWritePos = wpos;
    return pushed;
}

#pragma mark - WAAudioPTTPlayer

@implementation WAAudioPTTPlayer {
    WAPTTStreamSession *_session;
    AudioUnit _audioUnit;
    AudioUnit _timePitchUnit;
    NSTimer *_progressTimer;
    MCCoalescedTimer *_idlePauseTimer;
    dispatch_queue_t _decodeQueue;

    uint64_t _playGeneration;
    BOOL _pausedWhileLoading;
    BOOL _pendingPlay;
    BOOL _idleResourcesReleased;
    double _pendingSeekFraction;

    NSString *_playingMessageID;
    NSString *_activeFilePath;
    double _activeSampleRate;
    uint64_t _activeTotalFrames;
    uint64_t _savedResumeFrame;

    // Dry-run state (zero AudioUnit / zero background threads).
    BOOL _dryRunPlaying;
    uint64_t _dryRunCurrentFrame;

    float _playbackRate;
}

+ (instancetype)sharedPlayer {
    static WAAudioPTTPlayer *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [WAAudioPTTPlayer new];
    });
    return instance;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _playbackRate = 1.0f;
    _pendingSeekFraction = -1.0;

    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
    _decodeQueue = dispatch_queue_create("local.whatsapp-native.audio.decode", attr);

    __weak typeof(self) weakSelf = self;
    _idlePauseTimer = [[MCCoalescedTimer alloc] initWithQueue:dispatch_get_main_queue()
                                                       leeway:1.0
                                                      handler:^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s handleIdlePauseTimeout];
    }];
    return self;
}

- (void)dealloc {
    _onStateChange = nil;
    [_idlePauseTimer invalidate];
    [self stop];
}

- (BOOL)isPlaying {
    if (_dryRunMode) return _dryRunPlaying;
    if (_session) {
        return atomic_load_explicit(&_session->playing, memory_order_acquire) ? YES : NO;
    }
    return _pendingPlay;
}

- (double)durationSec {
    if (_activeSampleRate <= 0.0 || _activeTotalFrames == 0) return 0.0;
    return (double)_activeTotalFrames / _activeSampleRate;
}

- (uint64_t)currentFramePosition {
    if (_dryRunMode) return MIN(_dryRunCurrentFrame, _activeTotalFrames);
    if (_session) {
        uint64_t f = atomic_load_explicit(&_session->displayFrame, memory_order_relaxed);
        return MIN(f, _activeTotalFrames);
    }
    return MIN(_savedResumeFrame, _activeTotalFrames);
}

- (double)currentTimeSec {
    if (_activeSampleRate <= 0.0 || _activeTotalFrames == 0) return 0.0;
    double sec = (double)[self currentFramePosition] / _activeSampleRate;
    double dur = self.durationSec;
    return sec > dur ? dur : (sec < 0.0 ? 0.0 : sec);
}

- (float)playbackRate {
    return _playbackRate;
}

- (void)setPlaybackRate:(float)playbackRate {
    if (playbackRate < 0.5f) playbackRate = 0.5f;
    if (playbackRate > 2.0f) playbackRate = 2.0f;
    _playbackRate = playbackRate;
    if (_session) {
        atomic_store_explicit(&_session->rateBits, WAFloatToBits(playbackRate), memory_order_relaxed);
    }
}

- (void)notifyStateChange {
    WAAudioPTTStateBlock cb = _onStateChange;
    if (!cb) return;
    NSString *msgID = _playingMessageID;
    BOOL playing = self.isPlaying;
    double cur = self.currentTimeSec;
    double dur = self.durationSec;
    if (NSThread.isMainThread) {
        cb(msgID, playing, cur, dur);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(msgID, playing, cur, dur);
        });
    }
}

#pragma mark - AudioUnit & Timers

- (void)stopProgressTimer {
    if (_progressTimer) {
        [_progressTimer invalidate];
        _progressTimer = nil;
    }
}

- (void)startProgressTimer {
    if (_progressTimer) return;
    __weak typeof(self) weakSelf = self;
    _progressTimer = [NSTimer timerWithTimeInterval:0.10
                                            repeats:YES
                                              block:^(NSTimer * _Nonnull timer) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) {
            [timer invalidate];
            return;
        }
        if (s->_session && atomic_load_explicit(&s->_session->finished, memory_order_acquire)) {
            [s stop];
            return;
        }
        [s notifyStateChange];
    }];
    _progressTimer.tolerance = 0.02;
    [[NSRunLoop mainRunLoop] addTimer:_progressTimer forMode:NSRunLoopCommonModes];
}

- (void)teardownAudioUnit {
    [self stopProgressTimer];
    const WAAudioToolboxAPI *at = WALoadAudioToolboxAPI();
    if (_audioUnit) {
        if (at) {
            at->outputStop(_audioUnit);
            at->uninitialize(_audioUnit);
            at->instanceDispose(_audioUnit);
        }
        _audioUnit = NULL;
    }
    if (_session) {
        _session->timePitchUnit = NULL;
        _session->at = NULL;
    }
    if (_timePitchUnit) {
        if (at) {
            at->uninitialize(_timePitchUnit);
            at->instanceDispose(_timePitchUnit);
        }
        _timePitchUnit = NULL;
    }
}

- (void)cancelAndReleaseSession {
    if (!_session) return;
    atomic_store_explicit(&_session->playing, false, memory_order_release);
    atomic_store_explicit(&_session->cancelled, true, memory_order_release);
    dispatch_semaphore_signal(_session->wakeSem);
    // AudioUnit MUST be torn down before releasing our reference to _session.
    [self teardownAudioUnit];
    WASessionRelease(_session);
    _session = NULL;
}

static AudioUnit _Nullable WACreateTimePitchUnit(const WAAudioToolboxAPI *at,
                                                 const AudioStreamBasicDescription *fmt,
                                                 AURenderCallback inputProc,
                                                 void *inputRefCon,
                                                 float initialRate) {
    if (!at || !at->render || !at->setParameter) return NULL;

    AudioComponentDescription tpDesc = {0};
    tpDesc.componentType = kAudioUnitType_FormatConverter;
    tpDesc.componentSubType = kAudioUnitSubType_NewTimePitch;
    tpDesc.componentManufacturer = kAudioUnitManufacturer_Apple;

    AudioComponent tpComp = at->findNext(NULL, &tpDesc);
    if (!tpComp) return NULL;

    AudioUnit tp = NULL;
    if (at->instanceNew(tpComp, &tp) != noErr || !tp) return NULL;

    UInt32 maxFrames = 4096;
    (void)at->setProperty(tp, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, sizeof(maxFrames));

    AURenderCallbackStruct srcCB = { .inputProc = inputProc, .inputProcRefCon = inputRefCon };
    if (at->setProperty(tp, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, fmt, sizeof(*fmt)) != noErr ||
        at->setProperty(tp, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, fmt, sizeof(*fmt)) != noErr ||
        at->setProperty(tp, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &srcCB, sizeof(srcCB)) != noErr ||
        at->initialize(tp) != noErr) {
        at->instanceDispose(tp);
        return NULL;
    }

    float rate = MIN(2.0f, MAX(0.5f, initialRate));
    (void)at->setParameter(tp, kNewTimePitchParam_Rate, kAudioUnitScope_Global, 0, rate, 0);
    (void)at->setParameter(tp, kNewTimePitchParam_Pitch, kAudioUnitScope_Global, 0, 0.0f, 0);
    return tp;
}

- (BOOL)setupAndStartAudioUnit {
    if (!_session) return NO;
    const WAAudioToolboxAPI *at = WALoadAudioToolboxAPI();
    if (!at) return NO;

    AudioComponentDescription desc = {0};
    desc.componentType = kAudioUnitType_Output;
    desc.componentSubType = kAudioUnitSubType_DefaultOutput;
    desc.componentManufacturer = kAudioUnitManufacturer_Apple;

    AudioComponent comp = at->findNext(NULL, &desc);
    if (!comp) return NO;

    AudioUnit unit = NULL;
    if (at->instanceNew(comp, &unit) != noErr || !unit) return NO;

    AudioStreamBasicDescription fmt = {0};
    fmt.mSampleRate = _session->sampleRate;
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    fmt.mFramesPerPacket = 1;
    fmt.mChannelsPerFrame = 1;
    fmt.mBitsPerChannel = 32;
    fmt.mBytesPerFrame = sizeof(float);
    fmt.mBytesPerPacket = sizeof(float);

    OSStatus err = at->setProperty(unit,
                                   kAudioUnitProperty_StreamFormat,
                                   kAudioUnitScope_Input,
                                   0,
                                   &fmt,
                                   sizeof(fmt));
    if (err != noErr) {
        at->instanceDispose(unit);
        return NO;
    }

    AudioUnit tp = WACreateTimePitchUnit(at, &fmt, WAPTTSourceRenderCallback, _session, _playbackRate);
    _session->at = at;
    _session->timePitchUnit = tp;
    _session->consumerAppliedRate = _playbackRate;
    _session->consumerOutputSampleTime = 0.0;
    _session->consumerOutputResetGen = atomic_load_explicit(&_session->seekRequestGen, memory_order_acquire);

    AURenderCallbackStruct cb = {
        .inputProc = WAPTTOutputRenderCallback,
        .inputProcRefCon = _session,
    };
    err = at->setProperty(unit,
                          kAudioUnitProperty_SetRenderCallback,
                          kAudioUnitScope_Input,
                          0,
                          &cb,
                          sizeof(cb));
    if (err != noErr) {
        _session->timePitchUnit = NULL;
        _session->at = NULL;
        if (tp) {
            at->uninitialize(tp);
            at->instanceDispose(tp);
        }
        at->instanceDispose(unit);
        return NO;
    }

    if (at->initialize(unit) != noErr) {
        _session->timePitchUnit = NULL;
        _session->at = NULL;
        if (tp) {
            at->uninitialize(tp);
            at->instanceDispose(tp);
        }
        at->instanceDispose(unit);
        return NO;
    }

    if (at->outputStart(unit) != noErr) {
        at->uninitialize(unit);
        at->instanceDispose(unit);
        _session->timePitchUnit = NULL;
        _session->at = NULL;
        if (tp) {
            at->uninitialize(tp);
            at->instanceDispose(tp);
        }
        return NO;
    }

    _timePitchUnit = tp;
    _audioUnit = unit;
    [self startProgressTimer];
    return YES;
}

- (void)handleIdlePauseTimeout {
    if (!_playingMessageID || self.isPlaying || _dryRunMode) return;
    _savedResumeFrame = [self currentFramePosition];
    [self cancelAndReleaseSession];
    _idleResourcesReleased = YES;
    MCRelieveMallocPressureAfterCommit();
}

#pragma mark - Background Streaming Producer

- (void)launchStreamingForFile:(NSString *)filePath
                     messageID:(NSString *)messageID
                    startFrame:(uint64_t)startFrame
                    generation:(uint64_t)gen {
    NSString *pathCopy = [filePath copy];
    NSString *msgCopy = [messageID copy];
    float initialRate = _playbackRate;
    __weak typeof(self) weakSelf = self;

    dispatch_async(_decodeQueue, ^{
        WAPTTStreamReader reader;
        if (!WAStreamOpen(&reader, pathCopy, YES)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (!s || s->_playGeneration != gen) return;
                s->_pendingPlay = NO;
                s->_pausedWhileLoading = NO;
                s->_playingMessageID = nil;
                s->_activeFilePath = nil;
                s->_activeSampleRate = 0.0;
                s->_activeTotalFrames = 0;
                [s notifyStateChange];
            });
            return;
        }

        uint64_t clampedStart = MIN(startFrame, reader.totalFrames);
        if (clampedStart > 0) {
            WAStreamSeek(&reader, clampedStart);
        }

        WAPTTStreamSession *session = WASessionCreate(reader.sampleRate,
                                                      reader.totalFrames,
                                                      clampedStart,
                                                      initialRate);
        if (!session) {
            WAStreamClose(&reader);
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (!s || s->_playGeneration != gen) return;
                s->_pendingPlay = NO;
                s->_playingMessageID = nil;
                [s notifyStateChange];
            });
            return;
        }

        // Prefill initial samples before handing session to main thread so AudioUnit starts glitch-free.
        float chunk[1024];
        uint64_t wpos = 0;
        BOOL hitEOF = NO;
        while (wpos < kWAPrefillTargetFrames) {
            size_t got = WAStreamReadChunk(&reader, chunk, 1024);
            if (got == 0) {
                hitEOF = YES;
                break;
            }
            size_t pushed = WAPushChunkToRing(session, chunk, got, &wpos);
            if (pushed < got) break;
        }
        if (hitEOF) {
            atomic_store_explicit(&session->eof, true, memory_order_release);
        }

        // Hand one reference to the main thread; producer keeps its own reference.
        WASessionRetain(session);
        double sr = reader.sampleRate;
        uint64_t total = reader.totalFrames;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || s->_playGeneration != gen) {
                atomic_store_explicit(&session->cancelled, true, memory_order_release);
                dispatch_semaphore_signal(session->wakeSem);
                WASessionRelease(session);
                return;
            }
            [s installStreamingSession:session
                             messageID:msgCopy
                            sampleRate:sr
                           totalFrames:total];
        });

        // Producer loop: keep ring fed until cancelled, honoring live seeks.
        uint32_t localSeekGen = 0;
        float carry[1024];
        size_t carryPos = 0;
        size_t carryLen = 0;

        while (!atomic_load_explicit(&session->cancelled, memory_order_acquire)) {
            uint32_t reqSeek = atomic_load_explicit(&session->seekRequestGen, memory_order_acquire);
            if (reqSeek != localSeekGen) {
                localSeekGen = reqSeek;
                uint64_t target = atomic_load_explicit(&session->seekTargetFrame, memory_order_acquire);
                WAStreamSeek(&reader, target);
                carryPos = 0;
                carryLen = 0;
                hitEOF = NO;
                atomic_store_explicit(&session->eof, false, memory_order_release);
                atomic_store_explicit(&session->finished, false, memory_order_release);
                WASessionPublishJump(session, wpos, target, localSeekGen);
                continue;
            }

            if (carryPos < carryLen) {
                size_t pushed = WAPushChunkToRing(session, carry + carryPos, carryLen - carryPos, &wpos);
                carryPos += pushed;
                continue;
            }

            if (hitEOF) {
                dispatch_semaphore_wait(session->wakeSem,
                                        dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC));
                continue;
            }

            uint64_t rpos = atomic_load_explicit(&session->readPos, memory_order_acquire);
            uint64_t used = (wpos >= rpos) ? (wpos - rpos) : 0ULL;
            if (kWARingCapacity - used < 1024u) {
                bool playing = atomic_load_explicit(&session->playing, memory_order_acquire);
                int64_t waitMs = playing ? 15 : 50;
                dispatch_semaphore_wait(session->wakeSem,
                                        dispatch_time(DISPATCH_TIME_NOW, waitMs * NSEC_PER_MSEC));
                continue;
            }

            size_t got = WAStreamReadChunk(&reader, carry, 1024);
            if (got == 0) {
                hitEOF = YES;
                if (atomic_load_explicit(&session->seekRequestGen, memory_order_acquire) == localSeekGen) {
                    atomic_store_explicit(&session->eof, true, memory_order_release);
                }
            } else {
                carryPos = 0;
                carryLen = got;
            }
        }

        WAStreamClose(&reader);
        WASessionRelease(session);
    });
}

- (void)installStreamingSession:(WAPTTStreamSession *)session
                      messageID:(NSString *)messageID
                     sampleRate:(double)sampleRate
                    totalFrames:(uint64_t)totalFrames {
    _session = session;
    _playingMessageID = [messageID copy];
    _activeSampleRate = sampleRate;
    _activeTotalFrames = totalFrames;
    _pendingPlay = NO;

    BOOL startPaused = _pausedWhileLoading;
    _pausedWhileLoading = NO;

    atomic_store_explicit(&_session->rateBits, WAFloatToBits(_playbackRate), memory_order_relaxed);

    if (_pendingSeekFraction >= 0.0) {
        double frac = _pendingSeekFraction;
        _pendingSeekFraction = -1.0;
        [self seekToFraction:frac];
    }

    if (startPaused) {
        atomic_store_explicit(&_session->playing, false, memory_order_release);
        [_idlePauseTimer scheduleAfter:kWAIdlePauseTeardownSec];
    } else {
        atomic_store_explicit(&_session->playing, true, memory_order_release);
        if (![self setupAndStartAudioUnit]) {
            [self stop];
            return;
        }
    }
    [self notifyStateChange];
}

#pragma mark - Public Playback Controls

- (BOOL)playFileAtPath:(NSString *)filePath messageID:(NSString *)messageID {
    [self stop];

    if (!WAValidateAudioFileHeader(filePath)) {
        return NO;
    }

    if (_dryRunMode) {
        WAPTTStreamReader reader;
        if (!WAStreamOpen(&reader, filePath, NO)) {
            return NO;
        }
        _activeSampleRate = reader.sampleRate;
        _activeTotalFrames = reader.totalFrames;
        WAStreamClose(&reader);

        _activeFilePath = [filePath copy];
        _playingMessageID = [messageID copy];
        _dryRunCurrentFrame = 0;
        _dryRunPlaying = YES;
        [self notifyStateChange];
        return YES;
    }

    uint64_t gen = ++_playGeneration;
    _pausedWhileLoading = NO;
    _pendingPlay = YES;
    _idleResourcesReleased = NO;
    _pendingSeekFraction = -1.0;
    _playingMessageID = [messageID copy];
    _activeFilePath = [filePath copy];
    _savedResumeFrame = 0;

    [self launchStreamingForFile:filePath messageID:messageID startFrame:0 generation:gen];
    return YES;
}

- (void)pause {
    if (!_playingMessageID) return;

    if (_dryRunMode) {
        _dryRunPlaying = NO;
        [self notifyStateChange];
        return;
    }

    if (!_session) {
        _pausedWhileLoading = YES;
        _pendingPlay = NO;
        [self notifyStateChange];
        return;
    }

    _savedResumeFrame = [self currentFramePosition];
    atomic_store_explicit(&_session->playing, false, memory_order_release);
    [self stopProgressTimer];
    if (_audioUnit) {
        const WAAudioToolboxAPI *at = WALoadAudioToolboxAPI();
        if (at) at->outputStop(_audioUnit);
    }
    [_idlePauseTimer scheduleAfter:kWAIdlePauseTeardownSec];
    [self notifyStateChange];
}

- (void)resume {
    if (!_playingMessageID) return;
    [_idlePauseTimer cancel];

    if (_dryRunMode) {
        if (_activeTotalFrames == 0) return;
        if (_dryRunCurrentFrame >= _activeTotalFrames) {
            _dryRunCurrentFrame = 0;
        }
        _dryRunPlaying = YES;
        [self notifyStateChange];
        return;
    }

    if (_idleResourcesReleased && _activeFilePath.length) {
        _idleResourcesReleased = NO;
        uint64_t resumeFrame = (_savedResumeFrame >= _activeTotalFrames) ? 0ULL : _savedResumeFrame;
        uint64_t gen = ++_playGeneration;
        _pausedWhileLoading = NO;
        _pendingPlay = YES;
        [self launchStreamingForFile:_activeFilePath
                           messageID:_playingMessageID
                          startFrame:resumeFrame
                          generation:gen];
        [self notifyStateChange];
        return;
    }

    if (!_session) {
        _pausedWhileLoading = NO;
        _pendingPlay = YES;
        return;
    }
    if (_activeTotalFrames == 0) return;

    if (atomic_load_explicit(&_session->finished, memory_order_acquire)) {
        [self seekToFraction:0.0];
    }
    atomic_store_explicit(&_session->playing, true, memory_order_release);
    dispatch_semaphore_signal(_session->wakeSem);

    if (_audioUnit) {
        const WAAudioToolboxAPI *at = WALoadAudioToolboxAPI();
        if (at) at->outputStart(_audioUnit);
        [self startProgressTimer];
    } else {
        [self setupAndStartAudioUnit];
    }
    [self notifyStateChange];
}

- (void)stop {
    _playGeneration++;
    [_idlePauseTimer cancel];
    _pausedWhileLoading = NO;
    _pendingPlay = NO;
    _idleResourcesReleased = NO;
    _pendingSeekFraction = -1.0;
    _dryRunPlaying = NO;
    _dryRunCurrentFrame = 0;

    [self cancelAndReleaseSession];

    _activeFilePath = nil;
    _activeSampleRate = 0.0;
    _activeTotalFrames = 0;
    _savedResumeFrame = 0;

    BOOL hadActive = (_playingMessageID != nil);
    _playingMessageID = nil;
    if (hadActive) {
        [self notifyStateChange];
    }
}

- (void)seekToFraction:(double)fraction {
    if (!_playingMessageID) return;
    if (fraction < 0.0) fraction = 0.0;
    if (fraction > 1.0) fraction = 1.0;

    if (_dryRunMode) {
        if (_activeTotalFrames == 0) return;
        _dryRunCurrentFrame = (uint64_t)llround(fraction * (double)_activeTotalFrames);
        if (_dryRunCurrentFrame > _activeTotalFrames) _dryRunCurrentFrame = _activeTotalFrames;
        [self notifyStateChange];
        return;
    }

    if (_idleResourcesReleased) {
        if (_activeTotalFrames == 0) return;
        _savedResumeFrame = (uint64_t)llround(fraction * (double)_activeTotalFrames);
        if (_savedResumeFrame > _activeTotalFrames) _savedResumeFrame = _activeTotalFrames;
        [self notifyStateChange];
        return;
    }

    if (!_session) {
        _pendingSeekFraction = fraction;
        return;
    }
    if (_activeTotalFrames == 0) return;

    uint64_t targetFrame = (uint64_t)llround(fraction * (double)_activeTotalFrames);
    if (targetFrame > _activeTotalFrames) targetFrame = _activeTotalFrames;

    _savedResumeFrame = targetFrame;
    atomic_store_explicit(&_session->seekTargetFrame, targetFrame, memory_order_release);
    atomic_store_explicit(&_session->displayFrame, targetFrame, memory_order_relaxed);
    atomic_store_explicit(&_session->finished, false, memory_order_release);
    atomic_fetch_add_explicit(&_session->seekRequestGen, 1u, memory_order_release);
    dispatch_semaphore_signal(_session->wakeSem);
    [self notifyStateChange];
}

#pragma mark - Streaming Waveform Peak Extraction

+ (NSArray<NSNumber *> *)extractWaveformPeaksFromFile:(NSString *)filePath
                                             barCount:(NSUInteger)barCount {
    return WAExtractWaveformPeaksFromFile(filePath, barCount);
}

@end

#ifndef MC_RELEASE
typedef struct {
    uint64_t pos;
    double sampleRate;
    double freqHz;
} WASineTestContext;

static OSStatus WASineTestInputCallback(void *inRefCon,
                                        AudioUnitRenderActionFlags *ioActionFlags,
                                        const AudioTimeStamp *inTimeStamp,
                                        UInt32 inBusNumber,
                                        UInt32 inNumberFrames,
                                        AudioBufferList *ioData) {
    (void)ioActionFlags; (void)inTimeStamp; (void)inBusNumber;
    WASineTestContext *ctx = (WASineTestContext *)inRefCon;
    float *out = (float *)ioData->mBuffers[0].mData;
    for (UInt32 i = 0; i < inNumberFrames; i++) {
        out[i] = sinf((float)(2.0 * M_PI * ctx->freqHz * (double)(ctx->pos++) / ctx->sampleRate));
    }
    return noErr;
}

BOOL WAAudioPTTMeasureTimePitchRate(double sampleRate,
                                    float rate,
                                    double freqHz,
                                    double *outMeasuredHz,
                                    double *outInputRatio) {
    const WAAudioToolboxAPI *at = WALoadAudioToolboxAPI();
    if (!at || !at->render || !at->setParameter) return NO;

    AudioStreamBasicDescription fmt = {0};
    fmt.mSampleRate = sampleRate;
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    fmt.mFramesPerPacket = 1;
    fmt.mChannelsPerFrame = 1;
    fmt.mBitsPerChannel = 32;
    fmt.mBytesPerFrame = sizeof(float);
    fmt.mBytesPerPacket = sizeof(float);

    WASineTestContext ctx = { .pos = 0, .sampleRate = sampleRate, .freqHz = freqHz };
    AudioUnit tp = WACreateTimePitchUnit(at, &fmt, WASineTestInputCallback, &ctx, rate);
    if (!tp) return NO;

    float buf[512];
    AudioBufferList abl = { .mNumberBuffers = 1, .mBuffers = { { .mNumberChannels = 1, .mDataByteSize = sizeof(buf), .mData = buf } } };
    AudioTimeStamp ts = { .mFlags = kAudioTimeStampSampleTimeValid, .mSampleTime = 0.0 };
    AudioUnitRenderActionFlags flags = 0;

    int crossings = 0;
    float prev = 0.0f;
    int measured = 0;
    const int totalBlocks = 40;
    for (int block = 0; block < totalBlocks; block++) {
        abl.mBuffers[0].mDataByteSize = sizeof(buf);
        if (at->render(tp, &flags, &ts, 0, 512, &abl) != noErr) {
            at->uninitialize(tp);
            at->instanceDispose(tp);
            return NO;
        }
        ts.mSampleTime += 512.0;
        if (block >= 10) {
            for (int i = 0; i < 512; i++) {
                if (prev <= 0.0f && buf[i] > 0.0f) crossings++;
                prev = buf[i];
                measured++;
            }
        }
    }

    at->uninitialize(tp);
    at->instanceDispose(tp);

    if (outMeasuredHz) *outMeasuredHz = (double)crossings * sampleRate / (double)measured;
    if (outInputRatio) *outInputRatio = (double)ctx.pos / (double)(totalBlocks * 512);
    return YES;
}
#endif
