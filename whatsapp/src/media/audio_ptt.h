// Lightweight native CoreAudio (AudioUnit) + Ogg/Opus & WAV voice-note (PTT) playback engine.
// Zero AVFoundation / CoreMedia bloat.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^WAAudioPTTStateBlock)(NSString * _Nullable messageID,
                                     BOOL isPlaying,
                                     double currentTimeSec,
                                     double durationSec);

@interface WAAudioPTTPlayer : NSObject
@property (nonatomic, readonly, copy, nullable) NSString *playingMessageID;
@property (nonatomic, readonly) BOOL isPlaying;
@property (nonatomic, readonly) double currentTimeSec;
@property (nonatomic, readonly) double durationSec;
/// Playback speed multiplier: 1.0, 1.5, or 2.0 (clamped to [0.5, 2.0]).
@property (nonatomic, assign) float playbackRate;
/// When YES, skips creating/starting hardware AudioUnit while maintaining full decode/seek/time state (for headless tests).
@property (nonatomic, assign) BOOL dryRunMode;
/// Invoked on the main queue when play/pause/stop/seek/progress changes.
@property (nonatomic, copy, nullable) WAAudioPTTStateBlock onStateChange;

+ (instancetype)sharedPlayer;

- (BOOL)playFileAtPath:(NSString *)filePath messageID:(NSString *)messageID;
- (void)pause;
- (void)resume;
- (void)stop;
- (void)seekToFraction:(double)fraction;

/// Decodes a WAV or Ogg/Opus file and returns `barCount` normalized [0.0..1.0] waveform peak heights.
+ (NSArray<NSNumber *> *)extractWaveformPeaksFromFile:(NSString *)filePath
                                             barCount:(NSUInteger)barCount;
@end

NS_ASSUME_NONNULL_END
