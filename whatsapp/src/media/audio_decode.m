// Streaming WAV & Ogg/Opus voice-note decoder, page-table seeker, and waveform peak extractor.
// Zero full-file PCM allocation; static libopus preferred with dynamic fallback.
#import "media/audio_decode.h"

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static const uint64_t kWAMaxAudioFileBytes = 25ULL * 1024ULL * 1024ULL; // 25 MiB
static const size_t kWAMaxOggPacketBytes = 64u * 1024u;                 // 64 KiB
static const uint64_t kWAMaxDecodedPCMFrames = 21600000ULL;             // 15 min @ 24 kHz

enum {
    kWAOpusResetStateCtl = 4028, // OPUS_RESET_STATE
};

#pragma mark - libopus Loader (Static Link Preferred, Dynamic Fallback)

typedef OpusDecoder *(*WAOpusDecoderCreateFn)(int32_t fs, int channels, int *error);
typedef int (*WAOpusDecodeFloatFn)(OpusDecoder *st, const unsigned char *data, int32_t len,
                                   float *pcm, int frame_size, int decode_fec);
typedef int (*WAOpusDecoderCtlFn)(OpusDecoder *st, int request, ...);
typedef void (*WAOpusDecoderDestroyFn)(OpusDecoder *st);

#ifdef WA_HAS_STATIC_OPUS
extern OpusDecoder *opus_decoder_create(int32_t fs, int channels, int *error);
extern int opus_decode_float(OpusDecoder *st, const unsigned char *data, int32_t len,
                             float *pcm, int frame_size, int decode_fec);
extern int opus_decoder_ctl(OpusDecoder *st, int request, ...);
extern void opus_decoder_destroy(OpusDecoder *st);
#endif

typedef struct {
    void *handle;
    WAOpusDecoderCreateFn create;
    WAOpusDecodeFloatFn decodeFloat;
    WAOpusDecoderCtlFn ctl;
    WAOpusDecoderDestroyFn destroy;
} WAOpusAPI;

static const WAOpusAPI *WALoadOpusAPI(void) {
#ifdef WA_HAS_STATIC_OPUS
    static const WAOpusAPI kStaticAPI = {
        .handle = (void *)1,
        .create = opus_decoder_create,
        .decodeFloat = opus_decode_float,
        .ctl = opus_decoder_ctl,
        .destroy = opus_decoder_destroy,
    };
    return &kStaticAPI;
#else
    static WAOpusAPI api;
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
            WAOpusDecoderCreateFn c = (WAOpusDecoderCreateFn)dlsym(h, "opus_decoder_create");
            WAOpusDecodeFloatFn d = (WAOpusDecodeFloatFn)dlsym(h, "opus_decode_float");
            WAOpusDecoderCtlFn ctl = (WAOpusDecoderCtlFn)dlsym(h, "opus_decoder_ctl");
            WAOpusDecoderDestroyFn f = (WAOpusDecoderDestroyFn)dlsym(h, "opus_decoder_destroy");
            if (c && d && f) {
                api.handle = h;
                api.create = c;
                api.decodeFloat = d;
                api.ctl = ctl;
                api.destroy = f;
                break;
            }
            dlclose(h);
        }
    });
    return api.handle ? &api : NULL;
#endif
}

#pragma mark - Little-Endian & File I/O Helpers

static inline uint16_t WAReadU16LE(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static inline uint32_t WAReadU32LE(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static inline int16_t WAReadI16LE(const uint8_t *p) {
    return (int16_t)WAReadU16LE(p);
}

static inline int32_t WAReadI32LE(const uint8_t *p) {
    return (int32_t)WAReadU32LE(p);
}

static inline int64_t WAReadI64LE(const uint8_t *p) {
    uint64_t lo = (uint64_t)WAReadU32LE(p);
    uint64_t hi = (uint64_t)WAReadU32LE(p + 4);
    return (int64_t)(lo | (hi << 32));
}

static BOOL WAPReadExact(int fd, void *buf, size_t len, uint64_t offset) {
    uint8_t *dst = (uint8_t *)buf;
    size_t done = 0;
    while (done < len) {
        ssize_t n = pread(fd, dst + done, len - done, (off_t)(offset + done));
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (n == 0) return NO;
        done += (size_t)n;
    }
    return YES;
}

BOOL WAValidateAudioFileHeader(NSString *filePath) {
    if (!filePath.length || !filePath.fileSystemRepresentation) return NO;
    const char *cpath = filePath.fileSystemRepresentation;
    struct stat st;
    if (stat(cpath, &st) != 0) return NO;
    if (!S_ISREG(st.st_mode)) return NO;
    if (st.st_size < 12 || (uint64_t)st.st_size > kWAMaxAudioFileBytes) return NO;

    int fd = open(cpath, O_RDONLY);
    if (fd < 0) return NO;
    uint8_t header[12];
    BOOL ok = WAPReadExact(fd, header, sizeof(header), 0);
    close(fd);
    if (!ok) return NO;

    if (memcmp(header, "RIFF", 4) == 0 && memcmp(header + 8, "WAVE", 4) == 0) {
        return YES;
    }
    if (memcmp(header, "OggS", 4) == 0) {
        return WALoadOpusAPI() != NULL;
    }
    return NO;
}

#pragma mark - Streaming WAV & Ogg/Opus Reader (Zero Full-File PCM Allocation)

void WAStreamClose(WAPTTStreamReader *r) {
    if (!r) return;
    if (r->opusDecoder) {
        const WAOpusAPI *opus = WALoadOpusAPI();
        if (opus) opus->destroy(r->opusDecoder);
        r->opusDecoder = NULL;
    }
    if (r->fd >= 0) {
        close(r->fd);
        r->fd = -1;
    }
    free(r->oggPages);
    r->oggPages = NULL;
    r->oggPageCount = 0;
    r->oggPageCap = 0;
    free(r->oggPacketBuf);
    r->oggPacketBuf = NULL;
    r->oggPacketLen = 0;
    r->oggPacketCap = 0;
    r->format = WAPTTFormatNone;
}

static BOOL WAStreamEnsurePacketCap(WAPTTStreamReader *r, size_t needed) {
    if (needed > kWAMaxOggPacketBytes) return NO;
    if (needed <= r->oggPacketCap) return YES;
    size_t nextCap = r->oggPacketCap ? r->oggPacketCap * 2u : 1024u;
    if (nextCap < needed) nextCap = needed + 256u;
    if (nextCap > kWAMaxOggPacketBytes) nextCap = kWAMaxOggPacketBytes;
    uint8_t *grown = (uint8_t *)realloc(r->oggPacketBuf, nextCap);
    if (!grown) return NO;
    r->oggPacketBuf = grown;
    r->oggPacketCap = nextCap;
    return YES;
}

static BOOL WAStreamAppendOggPage(WAPTTStreamReader *r,
                                  uint64_t fileOffset,
                                  int64_t granule48k,
                                  uint8_t headerFlags,
                                  uint8_t firstAudioSeg) {
    if (r->oggPageCount >= r->oggPageCap) {
        size_t nextCap = r->oggPageCap ? r->oggPageCap * 2u : 64u;
        WAOggPageEntry *grown = (WAOggPageEntry *)realloc(r->oggPages, nextCap * sizeof(WAOggPageEntry));
        if (!grown) return NO;
        r->oggPages = grown;
        r->oggPageCap = nextCap;
    }
    r->oggPages[r->oggPageCount++] = (WAOggPageEntry){
        .fileOffset = fileOffset,
        .granule48k = granule48k,
        .headerFlags = headerFlags,
        .firstAudioSeg = firstAudioSeg,
    };
    return YES;
}

static BOOL WAStreamParseWAVHeader(WAPTTStreamReader *r) {
    if (r->fileSize < 44) return NO;

    uint16_t audioFormat = 0;
    uint16_t channels = 0;
    uint32_t sampleRate = 0;
    uint16_t bitsPerSample = 0;
    uint64_t dataOffset = 0;
    uint64_t dataBytes = 0;

    uint64_t pos = 12;
    while (pos + 8 <= r->fileSize) {
        uint8_t chunkHdr[8];
        if (!WAPReadExact(r->fd, chunkHdr, 8, pos)) break;
        uint32_t chunkSize = WAReadU32LE(chunkHdr + 4);
        pos += 8;
        if ((uint64_t)chunkSize > r->fileSize - pos) {
            chunkSize = (uint32_t)(r->fileSize - pos);
        }

        if (memcmp(chunkHdr, "fmt ", 4) == 0 && chunkSize >= 16) {
            uint8_t fmtBuf[16];
            if (!WAPReadExact(r->fd, fmtBuf, sizeof(fmtBuf), pos)) return NO;
            audioFormat = WAReadU16LE(fmtBuf);
            channels = WAReadU16LE(fmtBuf + 2);
            sampleRate = WAReadU32LE(fmtBuf + 4);
            bitsPerSample = WAReadU16LE(fmtBuf + 14);
        } else if (memcmp(chunkHdr, "data", 4) == 0) {
            dataOffset = pos;
            dataBytes = chunkSize;
        }

        uint64_t advance = (uint64_t)chunkSize + (uint64_t)(chunkSize & 1u);
        if (advance > r->fileSize - pos) break;
        pos += advance;
    }

    if (dataOffset == 0 || dataBytes == 0 || channels == 0 || channels > 8 ||
        sampleRate < 1000 || sampleRate > 384000) {
        return NO;
    }
    BOOL validFormat = (audioFormat == 1 && (bitsPerSample == 8 || bitsPerSample == 16 ||
                                             bitsPerSample == 24 || bitsPerSample == 32)) ||
                       (audioFormat == 3 && bitsPerSample == 32);
    if (!validFormat) return NO;

    size_t frameStride = (size_t)(bitsPerSample / 8u) * (size_t)channels;
    if (frameStride == 0) return NO;
    uint64_t totalFrames = dataBytes / (uint64_t)frameStride;
    if (totalFrames == 0 || totalFrames > kWAMaxDecodedPCMFrames) return NO;

    r->format = WAPTTFormatWAV;
    r->sampleRate = (double)sampleRate;
    r->totalFrames = totalFrames;
    r->wavAudioFormat = audioFormat;
    r->wavChannels = channels;
    r->wavBitsPerSample = bitsPerSample;
    r->wavFrameStride = frameStride;
    r->wavDataOffset = dataOffset;
    r->wavCurrentFrame = 0;
    return YES;
}

static BOOL WAStreamScanOggPageTable(WAPTTStreamReader *r, BOOL needDecoder) {
    if (r->fileSize < 36) return NO;
    const WAOpusAPI *opus = WALoadOpusAPI();
    if (!opus) return NO;

    BOOL sawHead = NO;
    BOOL sawTags = NO;
    r->opusChannels = 1;
    r->opusPreSkip48k = 0;
    r->opusOutputGain = 1.0f;

    uint8_t *hdrPkt = NULL;
    size_t hdrPktLen = 0;
    size_t hdrPktCap = 0;
    size_t runningPktLen = 0;
    int64_t lastValidGranule48k = -1;

    uint64_t pos = 0;
    uint8_t pageHdr[27];
    uint8_t lacing[255];

    while (pos + 27 <= r->fileSize) {
        if (!WAPReadExact(r->fd, pageHdr, 27, pos)) break;
        if (memcmp(pageHdr, "OggS", 4) != 0) {
            // Resync across trailing/garbage bytes using a small stack buffer.
            uint8_t scan[1024];
            size_t avail = (size_t)MIN((uint64_t)sizeof(scan), r->fileSize - pos);
            if (avail < 4 || !WAPReadExact(r->fd, scan, avail, pos)) break;
            size_t found = avail;
            for (size_t i = 1; i + 4 <= avail; i++) {
                if (memcmp(scan + i, "OggS", 4) == 0) {
                    found = i;
                    break;
                }
            }
            if (found < avail) {
                pos += found;
            } else {
                pos += (avail > 3) ? (avail - 3) : avail;
            }
            continue;
        }

        uint8_t headerFlags = pageHdr[5];
        int64_t granule48k = WAReadI64LE(pageHdr + 6);
        uint8_t segCount = pageHdr[26];
        uint64_t bodyOffset = pos + 27ULL + (uint64_t)segCount;
        if (bodyOffset > r->fileSize) break;
        if (segCount > 0 && !WAPReadExact(r->fd, lacing, segCount, pos + 27ULL)) break;

        uint64_t pageDataLen = 0;
        for (uint8_t s = 0; s < segCount; s++) pageDataLen += lacing[s];
        if (bodyOffset + pageDataLen > r->fileSize) break;

        BOOL headersCompleteBeforePage = (sawHead && sawTags);
        uint8_t firstAudioSeg = 0;
        BOOL hasAudioOnPage = headersCompleteBeforePage;
        uint64_t bodyCursor = bodyOffset;

        for (uint8_t s = 0; s < segCount; s++) {
            uint8_t segLen = lacing[s];
            if (runningPktLen + (size_t)segLen > kWAMaxOggPacketBytes) {
                free(hdrPkt);
                return NO;
            }
            runningPktLen += segLen;

            if (!sawHead || !sawTags) {
                if (segLen > 0) {
                    if (hdrPktLen + (size_t)segLen > hdrPktCap) {
                        size_t nextCap = MAX(hdrPktCap * 2u, hdrPktLen + (size_t)segLen + 256u);
                        if (nextCap > kWAMaxOggPacketBytes) nextCap = kWAMaxOggPacketBytes;
                        uint8_t *grown = (uint8_t *)realloc(hdrPkt, nextCap);
                        if (!grown) {
                            free(hdrPkt);
                            return NO;
                        }
                        hdrPkt = grown;
                        hdrPktCap = nextCap;
                    }
                    if (!WAPReadExact(r->fd, hdrPkt + hdrPktLen, segLen, bodyCursor)) {
                        free(hdrPkt);
                        return NO;
                    }
                    hdrPktLen += segLen;
                }
                if (segLen < 255) {
                    if (hdrPktLen > 0) {
                        if (!sawHead) {
                            if (hdrPktLen >= 19 &&
                                memcmp(hdrPkt, "OpusHead", 8) == 0 &&
                                (hdrPkt[8] & 0xF0u) == 0) {
                                sawHead = YES;
                                int ch = hdrPkt[9];
                                r->opusChannels = (ch >= 1 && ch <= 2) ? ch : 1;
                                r->opusPreSkip48k = WAReadU16LE(hdrPkt + 10);
                                int16_t gainQ78 = WAReadI16LE(hdrPkt + 16);
                                if (gainQ78 != 0) {
                                    float g = powf(10.0f, (float)gainQ78 / (20.0f * 256.0f));
                                    r->opusOutputGain = (isfinite(g) && g > 0.0f && g <= 16.0f) ? g : 1.0f;
                                }
                            }
                        } else if (!sawTags) {
                            if (hdrPktLen >= 8 && memcmp(hdrPkt, "OpusTags", 8) == 0) {
                                sawTags = YES;
                                if ((uint32_t)s + 1u < (uint32_t)segCount) {
                                    hasAudioOnPage = YES;
                                    firstAudioSeg = (uint8_t)(s + 1u);
                                }
                            }
                        }
                    }
                    hdrPktLen = 0;
                    runningPktLen = 0;
                }
            } else if (segLen < 255) {
                runningPktLen = 0;
            }
            bodyCursor += segLen;
        }

        if (hasAudioOnPage) {
            if (!WAStreamAppendOggPage(r, pos, granule48k, headerFlags, firstAudioSeg)) {
                free(hdrPkt);
                return NO;
            }
            if (granule48k >= 0) {
                lastValidGranule48k = granule48k;
            }
        }

        pos = bodyOffset + pageDataLen;
    }

    free(hdrPkt);

    if (!sawHead || !sawTags || r->oggPageCount == 0) return NO;
    if (lastValidGranule48k <= (int64_t)r->opusPreSkip48k) return NO;

    uint64_t totalFrames = (uint64_t)(lastValidGranule48k - (int64_t)r->opusPreSkip48k) / 2ULL;
    if (totalFrames == 0 || totalFrames > kWAMaxDecodedPCMFrames) return NO;

    r->format = WAPTTFormatOggOpus;
    r->sampleRate = (double)kWAOpusDecodeRate;
    r->totalFrames = totalFrames;
    r->oggNextPageIdx = 0;
    r->oggSegCount = 0;
    r->oggSegIndex = 0;
    r->oggPacketLen = 0;
    r->opusSkipFramesRemaining = (uint64_t)(r->opusPreSkip48k / 2u);
    r->opusEmittedFrames = 0;
    r->opusPendingPos = 0;
    r->opusPendingLen = 0;

    if (needDecoder) {
        int err = 0;
        r->opusDecoder = opus->create(kWAOpusDecodeRate, r->opusChannels, &err);
        if (!r->opusDecoder || err != 0) {
            r->opusDecoder = NULL;
            return NO;
        }
    }
    return YES;
}

BOOL WAStreamOpen(WAPTTStreamReader *r, NSString *filePath, BOOL needDecoder) {
    memset(r, 0, sizeof(*r));
    r->fd = -1;
    if (!filePath.length || !filePath.fileSystemRepresentation) return NO;

    int fd = open(filePath.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NO;

    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) ||
        st.st_size < 12 || (uint64_t)st.st_size > kWAMaxAudioFileBytes) {
        close(fd);
        return NO;
    }

    uint8_t magic[12];
    if (!WAPReadExact(fd, magic, sizeof(magic), 0)) {
        close(fd);
        return NO;
    }

    r->fd = fd;
    r->fileSize = (uint64_t)st.st_size;

    BOOL ok = NO;
    if (memcmp(magic, "RIFF", 4) == 0 && memcmp(magic + 8, "WAVE", 4) == 0) {
        ok = WAStreamParseWAVHeader(r);
    } else if (memcmp(magic, "OggS", 4) == 0) {
        ok = WAStreamScanOggPageTable(r, needDecoder);
    }
    if (!ok) {
        WAStreamClose(r);
    }
    return ok;
}

void WAStreamSeek(WAPTTStreamReader *r, uint64_t targetFrame) {
    if (!r || r->format == WAPTTFormatNone) return;
    if (targetFrame > r->totalFrames) targetFrame = r->totalFrames;

    if (r->format == WAPTTFormatWAV) {
        r->wavCurrentFrame = targetFrame;
        return;
    }

    // Ogg/Opus binary search over page table + 1-2 page Opus pre-roll + OPUS_RESET_STATE.
    r->oggPacketLen = 0;
    r->oggSegCount = 0;
    r->oggSegIndex = 0;
    r->opusPendingPos = 0;
    r->opusPendingLen = 0;
    r->opusEmittedFrames = targetFrame;

    const WAOpusAPI *opus = WALoadOpusAPI();
    if (opus && r->opusDecoder) {
        if (opus->ctl) {
            opus->ctl(r->opusDecoder, kWAOpusResetStateCtl);
        } else {
            opus->destroy(r->opusDecoder);
            int err = 0;
            r->opusDecoder = opus->create(kWAOpusDecodeRate, r->opusChannels, &err);
        }
    }

    if (r->oggPageCount == 0 || targetFrame >= r->totalFrames) {
        r->oggNextPageIdx = r->oggPageCount;
        r->opusSkipFramesRemaining = 0;
        return;
    }

    int64_t targetGranule48k = (int64_t)r->opusPreSkip48k + (int64_t)(targetFrame * 2ULL);

    size_t lo = 0;
    size_t hi = r->oggPageCount;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2u;
        size_t probe = mid;
        while (probe < hi && r->oggPages[probe].granule48k < 0) {
            probe++;
        }
        if (probe >= hi) {
            hi = mid;
        } else if (r->oggPages[probe].granule48k < targetGranule48k) {
            lo = probe + 1u;
        } else {
            hi = mid;
        }
    }

    size_t pageIdx = (lo < r->oggPageCount) ? lo : (r->oggPageCount - 1u);
    // Back up 2 pages (~80+ ms) for Opus decoder pre-roll convergence.
    size_t startIdx = (pageIdx >= 2u) ? (pageIdx - 2u) : 0u;
    // Never start mid-packet (Ogg continuation flag 0x01).
    while (startIdx > 0u && (r->oggPages[startIdx].headerFlags & 0x01u) != 0) {
        startIdx--;
    }

    int64_t prevGranule48k = 0;
    if (startIdx > 0u) {
        size_t p = startIdx;
        while (p > 0u) {
            p--;
            if (r->oggPages[p].granule48k >= 0) {
                prevGranule48k = r->oggPages[p].granule48k;
                break;
            }
        }
    }

    r->oggNextPageIdx = startIdx;
    r->opusSkipFramesRemaining = (targetGranule48k > prevGranule48k)
        ? (uint64_t)(targetGranule48k - prevGranule48k) / 2ULL
        : 0ULL;
}

static size_t WAStreamReadWAVChunk(WAPTTStreamReader *r, float *outMono, size_t maxFrames) {
    if (r->wavCurrentFrame >= r->totalFrames || maxFrames == 0) return 0;
    uint64_t rem = r->totalFrames - r->wavCurrentFrame;
    size_t count = (size_t)MIN((uint64_t)maxFrames, MIN(rem, 512ULL));
    if (count == 0) return 0;

    uint8_t rawBuf[512u * 32u]; // max frameStride = 8 ch * 4 bytes = 32 bytes
    size_t byteLen = count * r->wavFrameStride;
    uint64_t fileOff = r->wavDataOffset + r->wavCurrentFrame * (uint64_t)r->wavFrameStride;
    if (!WAPReadExact(r->fd, rawBuf, byteLen, fileOff)) return 0;

    size_t bytesPerSample = r->wavBitsPerSample / 8u;
    uint16_t channels = r->wavChannels;
    float invCh = 1.0f / (float)channels;

    for (size_t i = 0; i < count; i++) {
        const uint8_t *frame = rawBuf + i * r->wavFrameStride;
        float sum = 0.0f;
        for (uint16_t c = 0; c < channels; c++) {
            const uint8_t *s = frame + (size_t)c * bytesPerSample;
            float v = 0.0f;
            if (r->wavAudioFormat == 3 && r->wavBitsPerSample == 32) {
                memcpy(&v, s, sizeof(float));
                if (!isfinite(v)) v = 0.0f;
            } else if (r->wavAudioFormat == 1 && r->wavBitsPerSample == 16) {
                v = (float)WAReadI16LE(s) / 32768.0f;
            } else if (r->wavAudioFormat == 1 && r->wavBitsPerSample == 8) {
                v = ((float)s[0] - 128.0f) / 128.0f;
            } else if (r->wavAudioFormat == 1 && r->wavBitsPerSample == 24) {
                int32_t raw24 = ((int32_t)s[0]) | ((int32_t)s[1] << 8) | ((int32_t)(int8_t)s[2] << 16);
                v = (float)raw24 / 8388608.0f;
            } else if (r->wavAudioFormat == 1 && r->wavBitsPerSample == 32) {
                v = (float)((double)WAReadI32LE(s) / 2147483648.0);
            }
            sum += v;
        }
        outMono[i] = sum * invCh;
    }

    r->wavCurrentFrame += count;
    return count;
}

static BOOL WAStreamLoadNextOggPage(WAPTTStreamReader *r) {
    if (r->oggNextPageIdx >= r->oggPageCount) return NO;
    WAOggPageEntry entry = r->oggPages[r->oggNextPageIdx++];
    uint8_t pageHdr[27];
    if (!WAPReadExact(r->fd, pageHdr, 27, entry.fileOffset)) return NO;
    if (memcmp(pageHdr, "OggS", 4) != 0) return NO;

    uint8_t segCount = pageHdr[26];
    if (segCount > 0 && !WAPReadExact(r->fd, r->oggSegLacing, segCount, entry.fileOffset + 27ULL)) {
        return NO;
    }
    uint64_t bodyOffset = entry.fileOffset + 27ULL + (uint64_t)segCount;
    for (uint8_t s = 0; s < entry.firstAudioSeg && s < segCount; s++) {
        bodyOffset += r->oggSegLacing[s];
    }
    r->oggSegCount = segCount;
    r->oggSegIndex = entry.firstAudioSeg;
    r->oggPageBodyCursor = bodyOffset;
    return YES;
}

static BOOL WAStreamReadNextOggPacket(WAPTTStreamReader *r, size_t *outLen) {
    r->oggPacketLen = 0;
    while (YES) {
        if (r->oggSegIndex >= r->oggSegCount) {
            if (!WAStreamLoadNextOggPage(r)) {
                return NO;
            }
            continue;
        }

        uint8_t segLen = r->oggSegLacing[r->oggSegIndex++];
        if (segLen > 0) {
            if (!WAStreamEnsurePacketCap(r, r->oggPacketLen + (size_t)segLen)) {
                return NO;
            }
            if (!WAPReadExact(r->fd, r->oggPacketBuf + r->oggPacketLen, segLen, r->oggPageBodyCursor)) {
                return NO;
            }
            r->oggPacketLen += segLen;
            r->oggPageBodyCursor += segLen;
        }

        if (segLen < 255) {
            if (r->oggPacketLen > 0) {
                *outLen = r->oggPacketLen;
                return YES;
            }
        }
    }
}

static size_t WAStreamReadOggChunk(WAPTTStreamReader *r, float *outMono, size_t maxFrames) {
    if (!r->opusDecoder || maxFrames == 0 || r->opusEmittedFrames >= r->totalFrames) return 0;
    const WAOpusAPI *opus = WALoadOpusAPI();
    if (!opus) return 0;

    size_t produced = 0;
    float decodeBuf[kWAOpusMaxFrameSamples * 2];

    while (produced < maxFrames && r->opusEmittedFrames < r->totalFrames) {
        if (r->opusPendingPos < r->opusPendingLen) {
            size_t avail = r->opusPendingLen - r->opusPendingPos;
            size_t take = MIN(avail, maxFrames - produced);
            uint64_t streamRem = r->totalFrames - r->opusEmittedFrames;
            if ((uint64_t)take > streamRem) take = (size_t)streamRem;
            memcpy(outMono + produced, r->opusPendingBuf + r->opusPendingPos, take * sizeof(float));
            r->opusPendingPos += take;
            produced += take;
            r->opusEmittedFrames += take;
            continue;
        }

        size_t pktLen = 0;
        if (!WAStreamReadNextOggPacket(r, &pktLen)) {
            break;
        }

        int decoded = opus->decodeFloat(r->opusDecoder,
                                        r->oggPacketBuf,
                                        (int32_t)pktLen,
                                        decodeBuf,
                                        kWAOpusMaxFrameSamples,
                                        0);
        if (decoded <= 0) continue;

        size_t skip = 0;
        if (r->opusSkipFramesRemaining > 0) {
            skip = (size_t)MIN((uint64_t)decoded, r->opusSkipFramesRemaining);
            r->opusSkipFramesRemaining -= skip;
        }
        size_t usable = (size_t)decoded - skip;
        if (usable == 0) continue;

        uint64_t streamRem = r->totalFrames - r->opusEmittedFrames;
        if ((uint64_t)usable > streamRem) usable = (size_t)streamRem;
        if (usable == 0) break;

        float gain = r->opusOutputGain;
        size_t direct = MIN(usable, maxFrames - produced);
        if (r->opusChannels == 1) {
            for (size_t i = 0; i < direct; i++) {
                outMono[produced + i] = decodeBuf[skip + i] * gain;
            }
            for (size_t i = direct; i < usable; i++) {
                r->opusPendingBuf[i - direct] = decodeBuf[skip + i] * gain;
            }
        } else {
            for (size_t i = 0; i < direct; i++) {
                size_t idx = (skip + i) * 2u;
                outMono[produced + i] = 0.5f * (decodeBuf[idx] + decodeBuf[idx + 1u]) * gain;
            }
            for (size_t i = direct; i < usable; i++) {
                size_t idx = (skip + i) * 2u;
                r->opusPendingBuf[i - direct] = 0.5f * (decodeBuf[idx] + decodeBuf[idx + 1u]) * gain;
            }
        }

        produced += direct;
        r->opusEmittedFrames += direct;
        r->opusPendingPos = 0;
        r->opusPendingLen = usable - direct;
    }

    return produced;
}

size_t WAStreamReadChunk(WAPTTStreamReader *r, float *outMono, size_t maxFrames) {
    if (r->format == WAPTTFormatWAV) return WAStreamReadWAVChunk(r, outMono, maxFrames);
    if (r->format == WAPTTFormatOggOpus) return WAStreamReadOggChunk(r, outMono, maxFrames);
    return 0;
}

#pragma mark - Streaming Waveform Peak Extraction

NSArray<NSNumber *> *WAExtractWaveformPeaksFromFile(NSString *filePath, NSUInteger barCount) {
    if (!filePath.length || barCount == 0) return @[];

    WAPTTStreamReader reader;
    if (!WAStreamOpen(&reader, filePath, YES) || reader.totalFrames == 0) {
        WAStreamClose(&reader);
        return @[];
    }

    double *sqSums = (double *)calloc(barCount, sizeof(double));
    float *peaks = (float *)calloc(barCount, sizeof(float));
    uint64_t *counts = (uint64_t *)calloc(barCount, sizeof(uint64_t));
    if (!sqSums || !peaks || !counts) {
        free(sqSums);
        free(peaks);
        free(counts);
        WAStreamClose(&reader);
        return @[];
    }

    float chunk[1024];
    uint64_t frameIdx = 0;
    uint64_t totalFrames = reader.totalFrames;

    while (frameIdx < totalFrames) {
        size_t got = WAStreamReadChunk(&reader, chunk, 1024);
        if (got == 0) break;
        for (size_t i = 0; i < got; i++) {
            NSUInteger b = (NSUInteger)((frameIdx * (uint64_t)barCount) / totalFrames);
            if (b >= barCount) b = barCount - 1;
            float a = fabsf(chunk[i]);
            if (a > peaks[b]) peaks[b] = a;
            sqSums[b] += (double)a * (double)a;
            counts[b]++;
            frameIdx++;
        }
    }

    WAStreamClose(&reader);

    if (frameIdx == 0) {
        free(sqSums);
        free(peaks);
        free(counts);
        return @[];
    }

    float *raw = (float *)calloc(barCount, sizeof(float));
    if (!raw) {
        free(sqSums);
        free(peaks);
        free(counts);
        return @[];
    }

    float maxVal = 0.0f;
    for (NSUInteger b = 0; b < barCount; b++) {
        if (counts[b] == 0) continue;
        float rms = sqrtf((float)(sqSums[b] / (double)counts[b]));
        float energy = 0.65f * rms + 0.35f * peaks[b];
        raw[b] = energy;
        if (energy > maxVal) maxVal = energy;
    }

    NSMutableArray<NSNumber *> *bars = [NSMutableArray arrayWithCapacity:barCount];
    float norm = maxVal > 1e-5f ? (1.0f / maxVal) : 0.0f;
    for (NSUInteger b = 0; b < barCount; b++) {
        float h = raw[b] * norm;
        if (h < 0.0f) h = 0.0f;
        if (h > 1.0f) h = 1.0f;
        [bars addObject:@(h)];
    }

    free(raw);
    free(sqSums);
    free(peaks);
    free(counts);
    return bars;
}
