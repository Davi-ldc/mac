// Inline voice-note recording bar with live waveform meter, pulsing timer, pause/resume, cancel, and send.
#import <AppKit/AppKit.h>

#import "mc_view.h"
#import "media/audio_record.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAComposerRecordBar : MCDrawnView
@property (nonatomic, readonly) BOOL recording;
@property (nonatomic, readonly) WAAudioRecorder *recorder;
@property (nonatomic, copy, nullable) void (^onFinished)(NSString *filePath, uint32_t durationSec, NSData *waveform);
@property (nonatomic, copy, nullable) void (^onCancelled)(void);
@property (nonatomic, copy, nullable) void (^onError)(NSString *errorMessage);

- (BOOL)startRecordingToDirectory:(NSString *)dir error:(NSError * _Nullable * _Nullable)error;
- (void)cancelRecording;
- (void)finishAndSend;
@end

NS_ASSUME_NONNULL_END
