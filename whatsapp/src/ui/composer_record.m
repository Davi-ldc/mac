// Inline voice-note recording bar backed by WAAudioRecorder with live 32-bar meter and pause/resume controls.
#import "ui/composer_record.h"

#import "ui/controls.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

static const CGFloat kWARecordButtonSize = 32.0;
static const NSUInteger kWARecordMeterBarCount = 32;

@implementation WAComposerRecordBar {
    WAAudioRecorder *_recorder;
    WAButton *_trashButton;
    WAButton *_pauseButton;
    WAButton *_sendButton;

    BOOL _recording;
    BOOL _paused;
    BOOL _finishing;
    double _durationSec;
    NSArray<NSNumber *> *_bars;
}

@synthesize recording = _recording;
@synthesize recorder = _recorder;

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _recorder = [WAAudioRecorder sharedRecorder];
    _bars = @[];

    __weak typeof(self) weakSelf = self;

    _trashButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWARecordButtonSize, kWARecordButtonSize)
                                             title:nil
                                              icon:WAIconTrash
                                           hasIcon:YES
                                             style:WAButtonStyleIcon];
    _trashButton.accessibilityTitle = @"Delete voice note";
    _trashButton.onPress = ^{
        [weakSelf cancelRecording];
    };
    [self addSubview:_trashButton];

    _pauseButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWARecordButtonSize, kWARecordButtonSize)
                                             title:nil
                                              icon:WAIconPause
                                           hasIcon:YES
                                             style:WAButtonStyleIcon];
    _pauseButton.accessibilityTitle = @"Pause or resume recording";
    _pauseButton.onPress = ^{
        [weakSelf _togglePauseResume];
    };
    [self addSubview:_pauseButton];

    _sendButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWARecordButtonSize, kWARecordButtonSize)
                                            title:nil
                                             icon:WAIconSend
                                          hasIcon:YES
                                            style:WAButtonStyleAccent];
    _sendButton.accessibilityTitle = @"Send voice note";
    _sendButton.onPress = ^{
        [weakSelf finishAndSend];
    };
    [self addSubview:_sendButton];

    [self _layoutButtons];
    return self;
}

- (void)dealloc {
    if (_recording) {
        _recorder.onUpdate = nil;
        [_recorder cancelRecording];
    }
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}

- (void)_layoutButtons {
    CGRect b = self.bounds;
    CGFloat w = b.size.width;
    CGFloat h = b.size.height;
    CGFloat btnY = floor((h - kWARecordButtonSize) * 0.5);

    _trashButton.frame = CGRectMake(8.0, btnY, kWARecordButtonSize, kWARecordButtonSize);

    CGFloat sendX = MAX(8.0, w - kWARecordButtonSize - 8.0);
    CGFloat pauseX = MAX(CGRectGetMaxX(_trashButton.frame) + 8.0, sendX - kWARecordButtonSize - 6.0);
    _sendButton.frame = CGRectMake(sendX, btnY, kWARecordButtonSize, kWARecordButtonSize);
    _pauseButton.frame = CGRectMake(pauseX, btnY, kWARecordButtonSize, kWARecordButtonSize);
}

- (void)layout {
    [super layout];
    [self _layoutButtons];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self _layoutButtons];
}

- (void)_syncPauseButtonIcon {
    _pauseButton.icon = _paused ? WAIconMic : WAIconPause;
    _pauseButton.accessibilityTitle = _paused ? @"Resume recording" : @"Pause recording";
}

- (void)_togglePauseResume {
    if (!_recording || _finishing) return;
    if (_paused) {
        NSError *err = nil;
        if ([_recorder resumeRecording:&err]) {
            _paused = NO;
            [self _syncPauseButtonIcon];
            [self setNeedsDisplay:YES];
        } else if (self.onError) {
            self.onError(err.localizedDescription ?: @"Unable to resume voice recording");
        }
    } else {
        [_recorder pauseRecording];
        _paused = YES;
        [self _syncPauseButtonIcon];
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)startRecordingToDirectory:(NSString *)dir error:(NSError * _Nullable * _Nullable)error {
    if (_recording || _finishing) {
        if (error) {
            *error = [NSError errorWithDomain:WAAudioRecorderErrorDomain
                                         code:WAAudioRecorderErrorBusy
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Recording already in progress." }];
        }
        return NO;
    }

    NSString *targetDir = dir.length ? dir : [NSTemporaryDirectory() stringByAppendingPathComponent:@"wa-ptt"];
    NSError *dirErr = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:targetDir
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirErr]) {
        if (error) *error = dirErr;
        if (self.onError) {
            self.onError(dirErr.localizedDescription ?: @"Unable to prepare voice note directory");
        }
        return NO;
    }

    NSString *fileName = [NSString stringWithFormat:@"ptt-%@.ogg", NSUUID.UUID.UUIDString];
    NSString *outputPath = [targetDir stringByAppendingPathComponent:fileName];

    __weak typeof(self) weakSelf = self;
    _recorder.onUpdate = ^(WAAudioRecorderState state, double durationSec, float level, NSArray<NSNumber *> *bars) {
        WAComposerRecordBar *s = weakSelf;
        if (!s || !s->_recording) return;
        s->_durationSec = durationSec;
        s->_paused = (state == WAAudioRecorderStatePaused);
        s->_bars = [bars copy] ?: @[];
        [s _syncPauseButtonIcon];
        [s setNeedsDisplay:YES];
    };

    NSError *startErr = nil;
    if (![_recorder startRecordingToPath:outputPath error:&startErr]) {
        _recorder.onUpdate = nil;
        if (error) *error = startErr;
        if (self.onError) {
            self.onError(startErr.localizedDescription ?: @"Unable to start voice recording");
        }
        return NO;
    }

    _recording = YES;
    _paused = NO;
    _finishing = NO;
    _durationSec = 0.0;
    _bars = _recorder.liveMeterBars ?: @[];
    _sendButton.enabled = YES;
    _pauseButton.enabled = YES;
    [self _syncPauseButtonIcon];
    [self setNeedsDisplay:YES];
    return YES;
}

- (void)cancelRecording {
    if (!_recording && _recorder.state == WAAudioRecorderStateIdle) return;
    _recorder.onUpdate = nil;
    [_recorder cancelRecording];
    _recording = NO;
    _paused = NO;
    _finishing = NO;
    _durationSec = 0.0;
    _bars = @[];
    _sendButton.enabled = YES;
    _pauseButton.enabled = YES;
    [self setNeedsDisplay:YES];

    if (self.onCancelled) {
        self.onCancelled();
    }
}

- (void)finishAndSend {
    if (!_recording || _finishing) return;
    _finishing = YES;
    _sendButton.enabled = NO;
    _pauseButton.enabled = NO;
    _recorder.onUpdate = nil;

    __weak typeof(self) weakSelf = self;
    [_recorder finishRecordingWithCompletion:^(WAAudioRecordingResult * _Nullable result, NSError * _Nullable error) {
        void (^deliver)(void) = ^{
            WAComposerRecordBar *s = weakSelf;
            if (!s) return;
            s->_recording = NO;
            s->_paused = NO;
            s->_finishing = NO;
            s->_durationSec = 0.0;
            s->_bars = @[];
            s->_sendButton.enabled = YES;
            s->_pauseButton.enabled = YES;
            [s setNeedsDisplay:YES];

            if (result && result.filePath.length > 0 && !error) {
                uint32_t sec = (uint32_t)MAX(1L, llround(result.durationSec));
                NSData *wf = result.waveform ?: [NSData data];
                if (s.onFinished) {
                    s.onFinished(result.filePath, sec, wf);
                }
            } else {
                if (s.onError) {
                    s.onError(error.localizedDescription ?: @"Voice recording failed");
                }
            }
        };
        if (NSThread.isMainThread) {
            deliver();
        } else {
            dispatch_async(dispatch_get_main_queue(), deliver);
        }
    }];
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    CGRect b = self.bounds;
    CGFloat midY = floor(b.size.height * 0.5);

    // Pulsing recording dot
    CGFloat dotX = CGRectGetMaxX(_trashButton.frame) + 10.0;
    CGFloat dotSize = 8.0;
    CGFloat dotAlpha = _paused ? 0.35 : (0.45 + 0.55 * (0.5 + 0.5 * sin(_durationSec * 4.5)));
    WAColorToken dotToken = _paused ? pal->textMuted : pal->bgDestructive;
    dotToken.a = dotAlpha;
    CGColorRef dotCG = WAColorCreateCG(dotToken);
    CGContextSetFillColorWithColor(ctx, dotCG);
    CGContextFillEllipseInRect(ctx, CGRectMake(dotX, midY - dotSize * 0.5, dotSize, dotSize));
    CGColorRelease(dotCG);

    // Monospaced duration counter (0:00)
    int totalSec = (int)MAX(0.0, floor(_durationSec));
    NSString *timeStr = [NSString stringWithFormat:@"%d:%02d", totalSec / 60, totalSec % 60];
    WATextStyle timeStyle = typo->messageBody;
    timeStyle.size = 13.0;
    timeStyle.weight = 0.23;
    timeStyle.monospacedDigits = YES;

    CGFloat timeX = dotX + dotSize + 8.0;
    CGFloat timeW = 44.0;
    CGColorRef textCG = WAColorCreateCG(pal->textPrimary);
    [[WATextMeasureEngine sharedEngine] drawSingleLineText:timeStr
                                                 inContext:ctx
                                                      rect:CGRectMake(timeX, midY - 9.0, timeW, 18.0)
                                                     style:timeStyle
                                                     color:textCG
                                                 alignment:NSTextAlignmentLeft];
    CGColorRelease(textCG);

    // 32 live waveform meter bars
    CGFloat waveLeft = timeX + timeW + 10.0;
    CGFloat waveRight = CGRectGetMinX(_pauseButton.frame) - 12.0;
    CGFloat waveW = waveRight - waveLeft;
    if (waveW < 24.0) return;

    CGFloat maxBarH = MIN(24.0, MAX(12.0, b.size.height - 16.0));
    CGFloat minBarH = 3.0;
    CGFloat slotW = waveW / (CGFloat)kWARecordMeterBarCount;
    CGFloat barW = MIN(3.0, MAX(1.5, slotW * 0.52));

    WAColorToken barTok = _paused ? pal->textMuted : pal->accent;
    CGColorRef activeBarCG = WAColorCreateCG(barTok);
    WAColorToken idleTok = pal->textMuted;
    idleTok.a = 0.35;
    CGColorRef idleBarCG = WAColorCreateCG(idleTok);

    NSUInteger count = _bars.count;
    for (NSUInteger i = 0; i < kWARecordMeterBarCount; i++) {
        float val = 0.0f;
        BOOL hasSample = NO;
        if (count > 0) {
            NSInteger offset = (NSInteger)kWARecordMeterBarCount - (NSInteger)count;
            NSInteger sampleIdx = (NSInteger)i - offset;
            if (sampleIdx >= 0 && (NSUInteger)sampleIdx < count) {
                val = _bars[(NSUInteger)sampleIdx].floatValue;
                if (val < 0.0f) val = 0.0f;
                if (val > 1.0f) val = 1.0f;
                hasSample = YES;
            }
        }
        CGFloat barH = minBarH + (maxBarH - minBarH) * (CGFloat)val;
        CGFloat barX = waveLeft + (CGFloat)i * slotW + (slotW - barW) * 0.5;
        CGRect barRect = CGRectMake(floor(barX), floor(midY - barH * 0.5), barW, MAX(minBarH, floor(barH)));
        MCFillRoundedRect(ctx, barRect, barW * 0.5, hasSample ? activeBarCG : idleBarCG);
    }

    CGColorRelease(idleBarCG);
    CGColorRelease(activeBarCG);
}

@end
