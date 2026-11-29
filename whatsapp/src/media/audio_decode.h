// Streaming WAV & Ogg/Opus voice-note decoder, page-table seeker, and waveform peak extractor.
// Pure Foundation/C layer: zero AppKit, AudioToolbox, or CoreAudio imports.
#import <Foundation/Foundation.h>

#include <stddef.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

enum {
    kWAOpusDecodeRate = 24000,
    kWAOpusMaxFrameSamples = 2880, // 120 ms @ 24 kHz
};

typedef struct OpusDecoder OpusDecoder;

typedef enum {
    WAPTTFormatNone = 0,
    WAPTTFormatWAV,
    WAPTTFormatOggOpus,
} WAPTTFormat;

typedef struct {
    uint64_t fileOffset;
    int64_t granule48k;
    uint8_t headerFlags;
    uint8_t firstAudioSeg;
} WAOggPageEntry;

typedef struct {
    WAPTTFormat format;
    int fd;
    uint64_t fileSize;
    double sampleRate;
    uint64_t totalFrames;

    // WAV streaming state
    uint16_t wavAudioFormat;
    uint16_t wavChannels;
    uint16_t wavBitsPerSample;
    size_t wavFrameStride;
    uint64_t wavDataOffset;
    uint64_t wavCurrentFrame;

    // Ogg/Opus streaming state
    int opusChannels;
    uint16_t opusPreSkip48k;
    float opusOutputGain;
    WAOggPageEntry * _Nullable oggPages;
    size_t oggPageCount;
    size_t oggPageCap;
    size_t oggNextPageIdx;
    uint8_t oggSegLacing[255];
    uint8_t oggSegCount;
    uint8_t oggSegIndex;
    uint64_t oggPageBodyCursor;
    uint8_t * _Nullable oggPacketBuf;
    size_t oggPacketLen;
    size_t oggPacketCap;
    OpusDecoder * _Nullable opusDecoder;
    uint64_t opusSkipFramesRemaining;
    uint64_t opusEmittedFrames;
    float opusPendingBuf[kWAOpusMaxFrameSamples];
    size_t opusPendingPos;
    size_t opusPendingLen;
} WAPTTStreamReader;

BOOL WAValidateAudioFileHeader(NSString *filePath);
BOOL WAStreamOpen(WAPTTStreamReader *r, NSString *filePath, BOOL needDecoder);
void WAStreamClose(WAPTTStreamReader * _Nullable r);
void WAStreamSeek(WAPTTStreamReader * _Nullable r, uint64_t targetFrame);
size_t WAStreamReadChunk(WAPTTStreamReader *r, float *outMono, size_t maxFrames);
NSArray<NSNumber *> *WAExtractWaveformPeaksFromFile(NSString *filePath, NSUInteger barCount);

NS_ASSUME_NONNULL_END
