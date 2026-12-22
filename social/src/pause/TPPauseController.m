#import "TPPauseController.h"

#import <mach/mach_time.h>

const NSInteger kTPPauseFrictionSeconds = 15;
const NSInteger kTPPauseDurationSeconds = 300;

static uint64_t TPDefaultContinuousNsec(void) {
    static mach_timebase_info_data_t tb;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        mach_timebase_info(&tb);
    });
    uint64_t ticks = mach_continuous_time();
    if (tb.numer == tb.denom) {
        return ticks;
    }
    return (uint64_t)((__uint128_t)ticks * tb.numer / tb.denom);
}

@implementation TPPauseController {
    TPContinuousClockBlock _clock;
    TPPauseState _state;
    uint64_t _countdownDeadlineNsec;
    uint64_t _pauseDeadlineNsec;
}

- (instancetype)init {
    return [self initWithContinuousClock:nil];
}

- (instancetype)initWithContinuousClock:(nullable TPContinuousClockBlock)clock {
    self = [super init];
    if (!self) {
        return nil;
    }
    _clock = clock ? (TPContinuousClockBlock)[clock copy] : ^uint64_t { return TPDefaultContinuousNsec(); };
    _state = TPPauseStateFocused;
    return self;
}

- (TPPauseState)state {
    return _state;
}

- (BOOL)isPaused {
    return _state == TPPauseStatePaused;
}

- (void)notifyChange {
    [self.delegate pauseControllerDidChangeState:self];
}

- (void)startCountdown {
    if (_state != TPPauseStateFocused) {
        return;
    }
    uint64_t now = _clock();
    _countdownDeadlineNsec = now + (uint64_t)kTPPauseFrictionSeconds * 1000000000ULL;
    _state = TPPauseStateCountingDown;
    [self notifyChange];
}

- (void)cancelCountdown {
    if (_state != TPPauseStateCountingDown) {
        return;
    }
    _countdownDeadlineNsec = 0;
    _state = TPPauseStateFocused;
    [self notifyChange];
}

- (void)handleAppDidResignActive {
    // Switching away or locking during the 15s friction countdown cancels it so you can't bypass waiting.
    if (_state == TPPauseStateCountingDown) {
        [self cancelCountdown];
    }
}

- (BOOL)advanceCountdown {
    if (_state != TPPauseStateCountingDown) {
        return NO;
    }
    uint64_t now = _clock();
    if (now >= _countdownDeadlineNsec) {
        _countdownDeadlineNsec = 0;
        _pauseDeadlineNsec = now + (uint64_t)kTPPauseDurationSeconds * 1000000000ULL;
        _state = TPPauseStatePaused;
        [self notifyChange];
        return YES;
    }
    return NO;
}

- (BOOL)checkPauseExpiration {
    if (_state != TPPauseStatePaused) {
        return NO;
    }
    uint64_t now = _clock();
    if (now >= _pauseDeadlineNsec) {
        _pauseDeadlineNsec = 0;
        _state = TPPauseStateFocused;
        [self notifyChange];
        return YES;
    }
    return NO;
}

- (void)resumeFocusNow {
    if (_state == TPPauseStateFocused) {
        return;
    }
    _countdownDeadlineNsec = 0;
    _pauseDeadlineNsec = 0;
    _state = TPPauseStateFocused;
    [self notifyChange];
}

- (NSInteger)remainingCountdownSeconds {
    if (_state != TPPauseStateCountingDown) {
        return 0;
    }
    uint64_t now = _clock();
    if (now >= _countdownDeadlineNsec) {
        return 0;
    }
    uint64_t remNsec = _countdownDeadlineNsec - now;
    return (NSInteger)((remNsec + 999999999ULL) / 1000000000ULL);
}

- (NSInteger)remainingPauseSeconds {
    if (_state != TPPauseStatePaused) {
        return 0;
    }
    uint64_t now = _clock();
    if (now >= _pauseDeadlineNsec) {
        return 0;
    }
    uint64_t remNsec = _pauseDeadlineNsec - now;
    return (NSInteger)((remNsec + 999999999ULL) / 1000000000ULL);
}

@end
