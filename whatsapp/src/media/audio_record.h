// Lightweight native macOS voice-note (PTT) recorder using lazy-dlopen AudioToolbox AudioQueue.
// Zero linked AudioToolbox/CoreAudio symbols; zero AVFoundation or AppKit dependencies.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const WAAudioRecorderErrorDomain;

typedef NS_ENUM(NSInteger, WAAudioRecorderErrorCode) {
    WAAudioRecorderErrorBusy = 1,
    WAAudioRecorderErrorInvalidState = 2,
    WAAudioRecorderErrorInvalidPath = 3,
    WAAudioRecorderErrorAudioToolboxUnavailable = 4,
    WAAudioRecorderErrorQueueInitFailed = 5,
    WAAudioRecorderErrorQueueStartFailed = 6,
    WAAudioRecorderErrorWriterFailed = 7,
    WAAudioRecorderErrorCapReached = 8,
};

typedef NS_ENUM(NSInteger, WAAudioRecorderState) {
    WAAudioRecorderStateIdle = 0,
    WAAudioRecorderStateRecording,
    WAAudioRecorderStatePaused,
};

@interface WAAudioRecordingResult : NSObject
@property (nonatomic, readonly, copy) NSString *filePath;
@property (nonatomic, readonly) double durationSec;
@property (nonatomic, readonly) NSData *waveform; // 64 bytes, 0..100
@end

@interface WAAudioRecorder : NSObject
+ (instancetype)sharedRecorder;
@property (nonatomic, readonly) WAAudioRecorderState state;
@property (nonatomic, readonly) double currentDurationSec;
@property (nonatomic, readonly) float currentLevel; // 0.0..1.0 smoothed RMS
@property (nonatomic, readonly, copy) NSArray<NSNumber *> *liveMeterBars; // latest ~32 bars (0..1)
@property (nonatomic, assign) BOOL dryRunMode; // headless test mode: synthesizes 440Hz tone without mic hardware
@property (nonatomic, assign) double maxRecordingSeconds; // default 600.0 (10 min safety cap)
@property (nonatomic, copy, nullable) void (^onUpdate)(WAAudioRecorderState state, double durationSec, float level, NSArray<NSNumber *> *bars);

- (BOOL)startRecordingToPath:(NSString *)outputPath error:(NSError * _Nullable * _Nullable)error;
- (void)pauseRecording;
- (BOOL)resumeRecording:(NSError * _Nullable * _Nullable)error;
- (void)cancelRecording;
- (void)finishRecordingWithCompletion:(void (^)(WAAudioRecordingResult * _Nullable result, NSError * _Nullable error))completion;
@end

NS_ASSUME_NONNULL_END
