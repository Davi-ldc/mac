// Streaming RFC 7845 Ogg/Opus voice-note writer with RFC 3533 Ogg CRC32 framing.
// Static libopus preferred (WA_HAS_STATIC_OPUS) with lazy dlopen fallback; ~28 KiB fixed RAM.
#import "media/ogg_opus_writer.h"

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

NSString * const WAOggOpusWriterErrorDomain = @"WAOggOpusWriterErrorDomain";

#if defined(WA_HAS_STATIC_OPUS) && __has_include(<opus/opus.h>)
#include <opus/opus.h>
#else
typedef struct OpusEncoder OpusEncoder;
#ifdef WA_HAS_STATIC_OPUS
extern OpusEncoder *opus_encoder_create(int32_t fs, int channels, int application, int *error);
extern int32_t opus_encode_float(OpusEncoder *st, const float *pcm, int frame_size,
                                 unsigned char *data, int32_t max_data_bytes);
extern int opus_encoder_ctl(OpusEncoder *st, int request, ...);
extern void opus_encoder_destroy(OpusEncoder *st);
#endif
#endif

// Verified libopus CTL & application constants from opus_defines.h.
enum {
    kWAOpusOK = 0,
    kWAOpusApplicationVoIP = 2048,
    kWAOpusSetBitrateRequest = 4002,
    kWAOpusSetVBRRequest = 4006,
    kWAOpusSetSignalRequest = 4024,
    kWAOpusGetLookaheadRequest = 4027,
    kWAOpusSignalVoice = 3001,
    kWAOpusTargetBitrate = 24000,
    kWAOpusDefaultPreSkip = 312,
};

enum {
    kWAOggHeaderFlagBOS = 0x02,
    kWAOggHeaderFlagEOS = 0x04,
    kWAOggPacketsPerPage = 10,          // ~200 ms per Ogg page
    kWAOggMaxPacketBytes = 4000,        // RFC 6716 recommended max frame buffer
    kWAOggPagePayloadCap = 16384,       // Fixed 16 KiB page buffer (zero reallocs)
    kWAWaveformMaxBuckets = 3000,       // Fixed <12 KiB peak ring (60 s @ 20 ms, compacts for longer)
};

#pragma mark - libopus Encoder Loader (Static Preferred, Dynamic Fallback)

typedef OpusEncoder *(*WAOpusEncoderCreateFn)(int32_t fs, int channels, int application, int *error);
typedef int32_t (*WAOpusEncodeFloatFn)(OpusEncoder *st, const float *pcm, int frame_size,
                                       unsigned char *data, int32_t max_data_bytes);
typedef int (*WAOpusEncoderCtlFn)(OpusEncoder *st, int request, ...);
typedef void (*WAOpusEncoderDestroyFn)(OpusEncoder *st);

typedef struct {
    void *handle;
    WAOpusEncoderCreateFn create;
    WAOpusEncodeFloatFn encodeFloat;
    WAOpusEncoderCtlFn ctl;
    WAOpusEncoderDestroyFn destroy;
} WAOpusEncoderAPI;

static const WAOpusEncoderAPI *WALoadOpusEncoderAPI(void) {
#ifdef WA_HAS_STATIC_OPUS
    static const WAOpusEncoderAPI kStaticAPI = {
        .handle = (void *)1,
        .create = opus_encoder_create,
        .encodeFloat = opus_encode_float,
        .ctl = opus_encoder_ctl,
        .destroy = opus_encoder_destroy,
    };
    return &kStaticAPI;
#else
    static WAOpusEncoderAPI api;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        static const char *kPaths[] = {
            "@executable_path/../Frameworks/libopus.0.dylib",
            "@executable_path/../Frameworks/libopus.dylib",
            "/opt/homebrew/opt/opus/lib/libopus.0.dylib",
            "/opt/homebrew/opt/opus/lib/libopus.dylib",
            "/usr/local/opt/opus/lib/libopus.0.dylib",
            "/usr/local/opt/opus/lib/libopus.dylib",
            "libopus.0.dylib",
            "libopus.dylib",
        };
        for (size_t i = 0; i < sizeof(kPaths) / sizeof(kPaths[0]); i++) {
            void *h = dlopen(kPaths[i], RTLD_LAZY | RTLD_LOCAL);
            if (!h) continue;
            WAOpusEncoderCreateFn c = (WAOpusEncoderCreateFn)dlsym(h, "opus_encoder_create");
            WAOpusEncodeFloatFn e = (WAOpusEncodeFloatFn)dlsym(h, "opus_encode_float");
            WAOpusEncoderCtlFn ctl = (WAOpusEncoderCtlFn)dlsym(h, "opus_encoder_ctl");
            WAOpusEncoderDestroyFn d = (WAOpusEncoderDestroyFn)dlsym(h, "opus_encoder_destroy");
            if (c && e && ctl && d) {
                api.handle = h;
                api.create = c;
                api.encodeFloat = e;
                api.ctl = ctl;
                api.destroy = d;
                break;
            }
            dlclose(h);
        }
    });
    return api.handle ? &api : NULL;
#endif
}

#pragma mark - Little-Endian, RFC 3533 CRC32 & File I/O Helpers

static inline void WAWriteU16LE(uint8_t *dst, uint16_t v) {
    dst[0] = (uint8_t)(v & 0xFFu);
    dst[1] = (uint8_t)((v >> 8) & 0xFFu);
}

static inline void WAWriteU32LE(uint8_t *dst, uint32_t v) {
    dst[0] = (uint8_t)(v & 0xFFu);
    dst[1] = (uint8_t)((v >> 8) & 0xFFu);
    dst[2] = (uint8_t)((v >> 16) & 0xFFu);
    dst[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static inline void WAWriteI64LE(uint8_t *dst, int64_t v) {
    uint64_t u = (uint64_t)v;
    WAWriteU32LE(dst, (uint32_t)(u & 0xFFFFFFFFULL));
    WAWriteU32LE(dst + 4, (uint32_t)(u >> 32));
}

static const uint32_t *WAOggCRC32Table(void) {
    static uint32_t table[256];
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        for (uint32_t i = 0; i < 256u; i++) {
            uint32_t r = i << 24;
            for (int bit = 0; bit < 8; bit++) {
                r = (r & 0x80000000u) ? ((r << 1) ^ 0x04C11DB7u) : (r << 1);
            }
            table[i] = r;
        }
    });
    return table;
}

static uint32_t WAOggCRC32Update(uint32_t crc, const uint8_t *data, size_t len) {
    const uint32_t *table = WAOggCRC32Table();
    for (size_t i = 0; i < len; i++) {
        crc = (crc << 8) ^ table[((crc >> 24) ^ (uint32_t)data[i]) & 0xFFu];
    }
    return crc;
}

static BOOL WAWriteAll(int fd, const void *buf, size_t len) {
    const uint8_t *src = (const uint8_t *)buf;
    size_t done = 0;
    while (done < len) {
        ssize_t n = write(fd, src + done, len - done);
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (n == 0) {
            errno = EIO;
            return NO;
        }
        done += (size_t)n;
    }
    return YES;
}

static NSError *WAWriterError(WAOggOpusWriterErrorCode code, NSString *message) {
    return [NSError errorWithDomain:WAOggOpusWriterErrorDomain
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: message ?: @"Ogg/Opus writer error" }];
}

#pragma mark - WAOggOpusWriter

@implementation WAOggOpusWriter {
    NSString *_filePath;
    int _fd;
    const WAOpusEncoderAPI *_opus;
    OpusEncoder *_encoder;

    uint32_t _serialNumber;
    uint32_t _pageSequence;
    uint16_t _preSkip;
    uint64_t _totalSamplesFed;
    uint64_t _encodedSamples48k;

    // 20 ms mono 48 kHz staging buffer.
    float _pcmBuf[kWAOggOpusFrameSamples];
    size_t _pcmCount;

    // Fixed Ogg page staging buffer (flushed right before overflow or on finish).
    uint8_t _pageLacing[255];
    uint8_t _pageSegCount;
    uint16_t _pagePacketCount;
    uint8_t _pagePayload[kWAOggPagePayloadCap];
    size_t _pagePayloadLen;

    // Fixed compact peak accumulator (<12 KiB) with hierarchical compaction for >60 s recordings.
    float _framePeaks[kWAWaveformMaxBuckets];
    size_t _peakCount;
    uint32_t _framesPerBucket;
    uint32_t _bucketFrameCount;
    float _bucketCurrentPeak;

    BOOL _isOpen;
    BOOL _finished;
}

+ (BOOL)isOpusEncoderAvailable {
    return WALoadOpusEncoderAPI() != NULL;
}

- (nullable instancetype)initWithFilePath:(NSString *)filePath
                                    error:(NSError * _Nullable * _Nullable)error {
    self = [super init];
    if (!self) return nil;

    _fd = -1;
    _framesPerBucket = 1;

    if (!filePath.length || !filePath.fileSystemRepresentation) {
        if (error) *error = WAWriterError(WAOggOpusWriterErrorInvalidArgument, @"Output file path is empty.");
        return nil;
    }

    _opus = WALoadOpusEncoderAPI();
    if (!_opus) {
        if (error) *error = WAWriterError(WAOggOpusWriterErrorOpusUnavailable, @"libopus encoder is unavailable.");
        return nil;
    }

    int opusErr = kWAOpusOK;
    _encoder = _opus->create(kWAOggOpusSampleRate, kWAOggOpusChannels, kWAOpusApplicationVoIP, &opusErr);
    if (!_encoder || opusErr != kWAOpusOK) {
        _encoder = NULL;
        if (error) {
            *error = WAWriterError(WAOggOpusWriterErrorEncoderInitFailed,
                                   [NSString stringWithFormat:@"opus_encoder_create failed (%d).", opusErr]);
        }
        return nil;
    }

    // Configure VoIP voice profile: 24 kbps VBR voice signal.
    (void)_opus->ctl(_encoder, kWAOpusSetBitrateRequest, (int32_t)kWAOpusTargetBitrate);
    (void)_opus->ctl(_encoder, kWAOpusSetVBRRequest, (int32_t)1);
    (void)_opus->ctl(_encoder, kWAOpusSetSignalRequest, (int32_t)kWAOpusSignalVoice);

    int32_t lookahead = kWAOpusDefaultPreSkip;
    if (_opus->ctl(_encoder, kWAOpusGetLookaheadRequest, &lookahead) != kWAOpusOK ||
        lookahead < 0 || lookahead > UINT16_MAX) {
        lookahead = kWAOpusDefaultPreSkip;
    }
    _preSkip = (uint16_t)lookahead;

    // Create new file atomically with 0600 permissions, refusing symlinks or pre-existing files.
    const char *cpath = filePath.fileSystemRepresentation;
    _fd = open(cpath, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, (mode_t)0600);
    if (_fd < 0) {
        int savedErrno = errno;
        _opus->destroy(_encoder);
        _encoder = NULL;
        if (error) {
            *error = WAWriterError(WAOggOpusWriterErrorFileOpenFailed,
                                   [NSString stringWithFormat:@"Failed to create output file (%s).",
                                    strerror(savedErrno)]);
        }
        return nil;
    }
    (void)fchmod(_fd, (mode_t)0600);

    _filePath = [filePath copy];
    _serialNumber = arc4random();
    if (_serialNumber == 0) _serialNumber = 1u;
    _isOpen = YES;

    if (![self writeRFC7845HeadersWithError:error]) {
        [self cancel];
        return nil;
    }

    return self;
}

- (void)dealloc {
    if (_isOpen) {
        [self cancel];
    } else if (_encoder && _opus) {
        _opus->destroy(_encoder);
        _encoder = NULL;
    }
    if (_fd >= 0) {
        close(_fd);
        _fd = -1;
    }
}

- (NSString *)filePath {
    return _filePath ?: @"";
}

- (double)durationSec {
    return (double)_totalSamplesFed / (double)kWAOggOpusSampleRate;
}

- (uint64_t)totalSamplesFed {
    return _totalSamplesFed;
}

- (BOOL)isOpen {
    return _isOpen;
}

#pragma mark - RFC 3533 Ogg Page Emission & RFC 7845 Headers

- (BOOL)writeOggPageWithFlags:(uint8_t)headerFlags
                      granule:(int64_t)granulePosition
                       lacing:(const uint8_t *)lacing
                     segCount:(uint8_t)segCount
                      payload:(const uint8_t *)payload
                   payloadLen:(size_t)payloadLen
                        error:(NSError * _Nullable * _Nullable)error {
    uint8_t hdr[27];
    memcpy(hdr, "OggS", 4);
    hdr[4] = 0; // Ogg stream structure version
    hdr[5] = headerFlags;
    WAWriteI64LE(hdr + 6, granulePosition);
    WAWriteU32LE(hdr + 14, _serialNumber);
    WAWriteU32LE(hdr + 18, _pageSequence);
    WAWriteU32LE(hdr + 22, 0u); // Zeroed during CRC32 calculation
    hdr[26] = segCount;

    uint32_t crc = 0u;
    crc = WAOggCRC32Update(crc, hdr, sizeof(hdr));
    if (segCount > 0) {
        crc = WAOggCRC32Update(crc, lacing, segCount);
    }
    if (payloadLen > 0) {
        crc = WAOggCRC32Update(crc, payload, payloadLen);
    }
    WAWriteU32LE(hdr + 22, crc);

    if (!WAWriteAll(_fd, hdr, sizeof(hdr)) ||
        (segCount > 0 && !WAWriteAll(_fd, lacing, segCount)) ||
        (payloadLen > 0 && !WAWriteAll(_fd, payload, payloadLen))) {
        if (error) {
            *error = WAWriterError(WAOggOpusWriterErrorWriteFailed,
                                   [NSString stringWithFormat:@"Failed writing Ogg page (%s).", strerror(errno)]);
        }
        return NO;
    }

    _pageSequence++;
    return YES;
}

- (BOOL)writeRFC7845HeadersWithError:(NSError * _Nullable * _Nullable)error {
    // Page 0: OpusHead (19 bytes, BOS=0x02, granule=0, seq=0).
    uint8_t head[19];
    memcpy(head, "OpusHead", 8);
    head[8] = 1; // Version 1
    head[9] = (uint8_t)kWAOggOpusChannels;
    WAWriteU16LE(head + 10, _preSkip);
    WAWriteU32LE(head + 12, (uint32_t)kWAOggOpusSampleRate);
    WAWriteU16LE(head + 16, 0u); // Output gain = 0 dB
    head[18] = 0;                // Channel mapping family 0 (mono/stereo)

    uint8_t headSeg = (uint8_t)sizeof(head);
    if (![self writeOggPageWithFlags:kWAOggHeaderFlagBOS
                             granule:0
                              lacing:&headSeg
                            segCount:1
                             payload:head
                          payloadLen:sizeof(head)
                               error:error]) {
        return NO;
    }

    // Page 1: OpusTags (vendor="WhatsApp Native", 0 user comments, granule=0, seq=1).
    static const char kVendor[] = "WhatsApp Native";
    const uint32_t vendorLen = (uint32_t)(sizeof(kVendor) - 1u);
    uint8_t tags[8 + 4 + sizeof(kVendor) - 1 + 4];
    memcpy(tags, "OpusTags", 8);
    WAWriteU32LE(tags + 8, vendorLen);
    memcpy(tags + 12, kVendor, vendorLen);
    WAWriteU32LE(tags + 12 + vendorLen, 0u); // 0 user comments

    uint8_t tagsSeg = (uint8_t)sizeof(tags);
    return [self writeOggPageWithFlags:0
                               granule:0
                                lacing:&tagsSeg
                              segCount:1
                               payload:tags
                            payloadLen:sizeof(tags)
                                 error:error];
}

- (BOOL)flushAudioPageWithFlags:(uint8_t)flags
                        granule:(int64_t)granule
                          error:(NSError * _Nullable * _Nullable)error {
    if (_pageSegCount == 0 && flags == 0) return YES;
    BOOL ok = [self writeOggPageWithFlags:flags
                                  granule:granule
                                   lacing:_pageLacing
                                 segCount:_pageSegCount
                                  payload:_pagePayload
                               payloadLen:_pagePayloadLen
                                    error:error];
    _pageSegCount = 0;
    _pagePacketCount = 0;
    _pagePayloadLen = 0;
    return ok;
}

- (BOOL)appendEncodedPacket:(const uint8_t *)pkt
                     length:(size_t)len
                      error:(NSError * _Nullable * _Nullable)error {
    size_t segsNeeded = (len / 255u) + 1u;
    if (segsNeeded > 255u || len > kWAOggPagePayloadCap) {
        if (error) *error = WAWriterError(WAOggOpusWriterErrorEncodeFailed, @"Encoded Opus packet exceeds page capacity.");
        return NO;
    }

    // Delay flushing a full page until the next packet arrives so finish always has packets for EOS.
    if (_pagePacketCount > 0 &&
        (_pagePacketCount >= kWAOggPacketsPerPage ||
         (size_t)_pageSegCount + segsNeeded > 255u ||
         _pagePayloadLen + len > kWAOggPagePayloadCap)) {
        if (![self flushAudioPageWithFlags:0
                                   granule:(int64_t)_encodedSamples48k
                                     error:error]) {
            return NO;
        }
    }

    size_t rem = len;
    while (rem >= 255u) {
        _pageLacing[_pageSegCount++] = 255u;
        rem -= 255u;
    }
    _pageLacing[_pageSegCount++] = (uint8_t)rem;

    if (len > 0) {
        memcpy(_pagePayload + _pagePayloadLen, pkt, len);
        _pagePayloadLen += len;
    }
    _pagePacketCount++;
    _encodedSamples48k += kWAOggOpusFrameSamples;
    return YES;
}

#pragma mark - Peak Accumulator & 64-Byte Waveform

- (void)recordAmplitudeForSamples:(const float *)samples count:(size_t)count {
    if (count == 0) return;
    double sumSq = 0.0;
    float peak = 0.0f;
    for (size_t i = 0; i < count; i++) {
        float a = fabsf(samples[i]);
        if (a > peak) peak = a;
        sumSq += (double)a * (double)a;
    }
    float rms = sqrtf((float)(sumSq / (double)count));
    float energy = 0.65f * rms + 0.35f * peak;

    if (energy > _bucketCurrentPeak) {
        _bucketCurrentPeak = energy;
    }
    _bucketFrameCount++;

    if (_bucketFrameCount >= _framesPerBucket) {
        _framePeaks[_peakCount++] = _bucketCurrentPeak;
        _bucketCurrentPeak = 0.0f;
        _bucketFrameCount = 0;

        if (_peakCount >= kWAWaveformMaxBuckets) {
            // Pairwise compaction keeps full-recording coverage in fixed <12 KiB RAM.
            size_t half = kWAWaveformMaxBuckets / 2u;
            for (size_t i = 0; i < half; i++) {
                float a = _framePeaks[i * 2u];
                float b = _framePeaks[i * 2u + 1u];
                _framePeaks[i] = (a > b) ? a : b;
            }
            _peakCount = half;
            _framesPerBucket *= 2u;
        }
    }
}

- (NSData *)buildWaveform64 {
    if (_bucketFrameCount > 0 && _peakCount < kWAWaveformMaxBuckets) {
        _framePeaks[_peakCount++] = _bucketCurrentPeak;
        _bucketCurrentPeak = 0.0f;
        _bucketFrameCount = 0;
    }

    uint8_t out[kWAOggOpusWaveformBytes];
    memset(out, 0, sizeof(out));
    if (_peakCount == 0) {
        return [NSData dataWithBytes:out length:sizeof(out)];
    }

    float bars[kWAOggOpusWaveformBytes];
    float maxVal = 0.0f;

    if (_peakCount >= kWAOggOpusWaveformBytes) {
        for (size_t b = 0; b < kWAOggOpusWaveformBytes; b++) {
            size_t start = (b * _peakCount) / kWAOggOpusWaveformBytes;
            size_t end = ((b + 1u) * _peakCount) / kWAOggOpusWaveformBytes;
            if (end <= start) end = start + 1u;
            if (end > _peakCount) end = _peakCount;

            float localPeak = 0.0f;
            float sum = 0.0f;
            for (size_t i = start; i < end; i++) {
                float v = _framePeaks[i];
                if (v > localPeak) localPeak = v;
                sum += v;
            }
            float avg = sum / (float)(end - start);
            float blended = 0.60f * localPeak + 0.40f * avg;
            bars[b] = blended;
            if (blended > maxVal) maxVal = blended;
        }
    } else {
        for (size_t b = 0; b < kWAOggOpusWaveformBytes; b++) {
            float pos = (_peakCount == 1u)
                ? 0.0f
                : ((float)b * (float)(_peakCount - 1u)) / (float)(kWAOggOpusWaveformBytes - 1u);
            size_t lo = (size_t)pos;
            size_t hi = (lo + 1u < _peakCount) ? (lo + 1u) : lo;
            float frac = pos - (float)lo;
            float v = _framePeaks[lo] * (1.0f - frac) + _framePeaks[hi] * frac;
            bars[b] = v;
            if (v > maxVal) maxVal = v;
        }
    }

    if (maxVal < 1e-6f) {
        return [NSData dataWithBytes:out length:sizeof(out)];
    }

    // Mild compression + pleasant baseline floor (8..100) so quiet speech remains clearly visible.
    for (size_t b = 0; b < kWAOggOpusWaveformBytes; b++) {
        float norm = bars[b] / maxVal;
        if (norm < 0.0f) norm = 0.0f;
        if (norm > 1.0f) norm = 1.0f;
        float curved = powf(norm, 0.72f);
        float scaled = (bars[b] > 1e-5f) ? (8.0f + 92.0f * curved) : 0.0f;
        int val = (int)lrintf(scaled);
        if (val < 0) val = 0;
        if (val > 100) val = 100;
        out[b] = (uint8_t)val;
    }

    return [NSData dataWithBytes:out length:sizeof(out)];
}

#pragma mark - Encoding & Lifecycle

- (BOOL)encodeCurrentFrameWithError:(NSError * _Nullable * _Nullable)error {
    uint8_t packetBuf[kWAOggMaxPacketBytes];
    int32_t encodedLen = _opus->encodeFloat(_encoder,
                                            _pcmBuf,
                                            kWAOggOpusFrameSamples,
                                            packetBuf,
                                            (int32_t)sizeof(packetBuf));
    if (encodedLen <= 0) {
        if (error) {
            *error = WAWriterError(WAOggOpusWriterErrorEncodeFailed,
                                   [NSString stringWithFormat:@"opus_encode_float failed (%d).", encodedLen]);
        }
        return NO;
    }
    return [self appendEncodedPacket:packetBuf length:(size_t)encodedLen error:error];
}

- (BOOL)appendFloatSamples:(const float *)samples
                     count:(size_t)count
                     error:(NSError * _Nullable * _Nullable)error {
    if (!_isOpen || !_encoder || _fd < 0) {
        if (error) *error = WAWriterError(WAOggOpusWriterErrorNotOpen, @"Ogg/Opus writer is not open.");
        return NO;
    }
    if (count == 0) return YES;
    if (!samples) {
        if (error) *error = WAWriterError(WAOggOpusWriterErrorInvalidArgument, @"NULL PCM buffer.");
        return NO;
    }

    size_t offset = 0;
    while (offset < count) {
        size_t space = (size_t)kWAOggOpusFrameSamples - _pcmCount;
        size_t take = (count - offset < space) ? (count - offset) : space;

        for (size_t i = 0; i < take; i++) {
            float s = samples[offset + i];
            if (!isfinite(s)) s = 0.0f;
            if (s > 1.0f) s = 1.0f;
            if (s < -1.0f) s = -1.0f;
            _pcmBuf[_pcmCount + i] = s;
        }
        _pcmCount += take;
        _totalSamplesFed += take;
        offset += take;

        if (_pcmCount == kWAOggOpusFrameSamples) {
            [self recordAmplitudeForSamples:_pcmBuf count:kWAOggOpusFrameSamples];
            if (![self encodeCurrentFrameWithError:error]) {
                return NO;
            }
            _pcmCount = 0;
        }
    }
    return YES;
}

- (BOOL)appendInt16Samples:(const int16_t *)samples
                     count:(size_t)count
                     error:(NSError * _Nullable * _Nullable)error {
    if (!_isOpen || !_encoder || _fd < 0) {
        if (error) *error = WAWriterError(WAOggOpusWriterErrorNotOpen, @"Ogg/Opus writer is not open.");
        return NO;
    }
    if (count == 0) return YES;
    if (!samples) {
        if (error) *error = WAWriterError(WAOggOpusWriterErrorInvalidArgument, @"NULL int16 PCM buffer.");
        return NO;
    }

    float tmp[kWAOggOpusFrameSamples];
    size_t offset = 0;
    while (offset < count) {
        size_t take = count - offset;
        if (take > kWAOggOpusFrameSamples) take = kWAOggOpusFrameSamples;
        for (size_t i = 0; i < take; i++) {
            tmp[i] = (float)samples[offset + i] / 32768.0f;
        }
        if (![self appendFloatSamples:tmp count:take error:error]) {
            return NO;
        }
        offset += take;
    }
    return YES;
}

- (BOOL)finishWithDuration:(double * _Nullable)outDurationSec
                  waveform:(NSData * _Nullable * _Nullable)outWaveform
                     error:(NSError * _Nullable * _Nullable)error {
    if (!_isOpen || !_encoder || _fd < 0) {
        if (error) *error = WAWriterError(WAOggOpusWriterErrorNotOpen, @"Ogg/Opus writer is not open.");
        return NO;
    }

    // Capture amplitude of any trailing partial real frame before zero-padding.
    if (_pcmCount > 0) {
        [self recordAmplitudeForSamples:_pcmBuf count:_pcmCount];
    }

    // Flush remaining real samples plus encoder pre_skip lookahead so end-trimming is sample-accurate.
    size_t trailingNeeded = _pcmCount + (size_t)_preSkip;
    if (_totalSamplesFed == 0 && _pagePacketCount == 0 && trailingNeeded == 0) {
        trailingNeeded = kWAOggOpusFrameSamples;
    }

    while (trailingNeeded > 0) {
        if (_pcmCount < kWAOggOpusFrameSamples) {
            memset(_pcmBuf + _pcmCount, 0, (kWAOggOpusFrameSamples - _pcmCount) * sizeof(float));
        }
        if (![self encodeCurrentFrameWithError:error]) {
            [self cancel];
            return NO;
        }
        _pcmCount = 0;
        trailingNeeded = (trailingNeeded > kWAOggOpusFrameSamples)
            ? (trailingNeeded - kWAOggOpusFrameSamples)
            : 0;
    }

    int64_t finalGranule = (int64_t)_preSkip + (int64_t)_totalSamplesFed;
    if (![self flushAudioPageWithFlags:kWAOggHeaderFlagEOS granule:finalGranule error:error]) {
        [self cancel];
        return NO;
    }

    int closeRc = close(_fd);
    int closeErr = (closeRc != 0) ? errno : 0;
    _fd = -1;
    if (_encoder && _opus) {
        _opus->destroy(_encoder);
        _encoder = NULL;
    }
    _isOpen = NO;

    if (closeRc != 0) {
        if (_filePath.length) {
            const char *cpath = _filePath.fileSystemRepresentation;
            if (cpath) (void)unlink(cpath);
        }
        if (error) {
            *error = WAWriterError(WAOggOpusWriterErrorWriteFailed,
                                   [NSString stringWithFormat:@"Failed closing output file (%s).", strerror(closeErr)]);
        }
        return NO;
    }

    _finished = YES;

    if (outDurationSec) *outDurationSec = self.durationSec;
    if (outWaveform) *outWaveform = [self buildWaveform64];
    return YES;
}

- (void)cancel {
    if (_encoder && _opus) {
        _opus->destroy(_encoder);
        _encoder = NULL;
    }
    if (_fd >= 0) {
        close(_fd);
        _fd = -1;
    }
    if (_filePath.length && !_finished) {
        const char *cpath = _filePath.fileSystemRepresentation;
        if (cpath) (void)unlink(cpath);
    }
    _isOpen = NO;
    _pcmCount = 0;
    _pageSegCount = 0;
    _pagePacketCount = 0;
    _pagePayloadLen = 0;
}

@end
