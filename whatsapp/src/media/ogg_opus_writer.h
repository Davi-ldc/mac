// Pure Foundation/C streaming RFC 7845 Ogg/Opus voice-note writer and waveform accumulator.
// Zero AudioToolbox, CoreAudio, AVFoundation, or AppKit dependencies.
#import <Foundation/Foundation.h>

#include <stddef.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const WAOggOpusWriterErrorDomain;

typedef NS_ENUM(NSInteger, WAOggOpusWriterErrorCode) {
    WAOggOpusWriterErrorInvalidArgument = 1,
    WAOggOpusWriterErrorOpusUnavailable = 2,
    WAOggOpusWriterErrorEncoderInitFailed = 3,
    WAOggOpusWriterErrorFileOpenFailed = 4,
    WAOggOpusWriterErrorWriteFailed = 5,
    WAOggOpusWriterErrorEncodeFailed = 6,
    WAOggOpusWriterErrorNotOpen = 7,
};

enum {
    kWAOggOpusSampleRate = 48000,
    kWAOggOpusChannels = 1,
    kWAOggOpusFrameSamples = 960,   // 20 ms @ 48 kHz
    kWAOggOpusWaveformBytes = 64,   // WhatsApp PTT waveform length
};

@interface WAOggOpusWriter : NSObject
@property (nonatomic, readonly, copy) NSString *filePath;
@property (nonatomic, readonly) double durationSec;
@property (nonatomic, readonly) uint64_t totalSamplesFed;
@property (nonatomic, readonly) BOOL isOpen;

+ (BOOL)isOpusEncoderAvailable;

- (nullable instancetype)initWithFilePath:(NSString *)filePath
                                    error:(NSError * _Nullable * _Nullable)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Appends mono 48 kHz float32 PCM samples in nominal range [-1.0, 1.0].
- (BOOL)appendFloatSamples:(const float *)samples
                     count:(size_t)count
                     error:(NSError * _Nullable * _Nullable)error;

/// Appends mono 48 kHz signed 16-bit PCM samples.
- (BOOL)appendInt16Samples:(const int16_t *)samples
                     count:(size_t)count
                     error:(NSError * _Nullable * _Nullable)error;

/// Flushes lookahead samples, writes the final EOS page, closes the file, and returns
/// the exact recorded duration and 64-byte waveform (values 0..100).
- (BOOL)finishWithDuration:(double * _Nullable)outDurationSec
                  waveform:(NSData * _Nullable * _Nullable)outWaveform
                     error:(NSError * _Nullable * _Nullable)error;

/// Closes and unlinks the output file and frees the Opus encoder.
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
