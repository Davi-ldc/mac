// Pure C/CoreGraphics ISO/IEC 18004 QR Code encoder & renderer (Versions 1..18, ECC-L, Byte mode).
// Foundation + CoreGraphics ONLY (zero AppKit / CoreImage / Metal framework dependencies).
#import "ui/qr.h"

#include <math.h>
#include <objc/message.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define WA_QR_MIN_VERSION 1
#define WA_QR_MAX_VERSION 18
#define WA_QR_MAX_SIZE (4 * WA_QR_MAX_VERSION + 17) // 89
#define WA_QR_MAX_CODEWORDS 901

typedef struct {
    uint16_t totalCodewords;
    uint8_t ecPerBlock;
    uint8_t g1Blocks;
    uint8_t g1Data;
    uint8_t g2Blocks;
    uint8_t g2Data;
    uint8_t alignCount;
    uint8_t alignCoords[4];
} WAQRVersionSpec;

// ISO/IEC 18004 Table 9 (ECC Level L) + Annex E alignment pattern centers for Versions 1..18.
static const WAQRVersionSpec kQRSpecs[WA_QR_MAX_VERSION + 1] = {
    {0, 0, 0, 0, 0, 0, 0, {0, 0, 0, 0}}, // unused V0
    { 26,  7, 1,  19, 0,   0, 0, {0,  0,  0,  0}}, // V1  (21x21, 17 bytes)
    { 44, 10, 1,  34, 0,   0, 2, {6, 18,  0,  0}}, // V2  (25x25, 32 bytes)
    { 70, 15, 1,  55, 0,   0, 2, {6, 22,  0,  0}}, // V3  (29x29, 53 bytes)
    {100, 20, 1,  80, 0,   0, 2, {6, 26,  0,  0}}, // V4  (33x33, 78 bytes)
    {134, 26, 1, 108, 0,   0, 2, {6, 30,  0,  0}}, // V5  (37x37, 106 bytes)
    {172, 18, 2,  68, 0,   0, 2, {6, 34,  0,  0}}, // V6  (41x41, 134 bytes)
    {196, 20, 2,  78, 0,   0, 3, {6, 22, 38,  0}}, // V7  (45x45, 154 bytes)
    {242, 24, 2,  97, 0,   0, 3, {6, 24, 42,  0}}, // V8  (49x49, 192 bytes)
    {292, 30, 2, 116, 0,   0, 3, {6, 26, 46,  0}}, // V9  (53x53, 230 bytes)
    {346, 18, 2,  68, 2,  69, 3, {6, 28, 50,  0}}, // V10 (57x57, 271 bytes)
    {404, 20, 4,  81, 0,   0, 3, {6, 30, 54,  0}}, // V11 (61x61, 321 bytes)
    {466, 24, 2,  92, 2,  93, 3, {6, 32, 58,  0}}, // V12 (65x65, 367 bytes)
    {532, 26, 4, 107, 0,   0, 3, {6, 34, 62,  0}}, // V13 (69x69, 425 bytes)
    {581, 30, 3, 115, 1, 116, 4, {6, 26, 46, 66}}, // V14 (73x73, 458 bytes)
    {655, 22, 5,  87, 1,  88, 4, {6, 26, 48, 70}}, // V15 (77x77, 520 bytes)
    {733, 24, 5,  98, 1,  99, 4, {6, 26, 50, 74}}, // V16 (81x81, 586 bytes)
    {815, 28, 1, 107, 5, 108, 4, {6, 30, 54, 78}}, // V17 (85x85, 644 bytes)
    {901, 30, 5, 120, 1, 121, 4, {6, 30, 56, 82}}, // V18 (89x89, 718 bytes)
};

#pragma mark - GF(256) & Reed-Solomon

static uint8_t WAGFMul(uint8_t a, uint8_t b) {
    uint8_t res = 0;
    for (int i = 0; i < 8; i++) {
        if (b & 1) res ^= a;
        uint8_t hi = (uint8_t)(a & 0x80);
        a <<= 1;
        if (hi) a ^= 0x1D; // primitive polynomial 0x11D (x^8 + x^4 + x^3 + x^2 + 1)
        b >>= 1;
    }
    return res;
}

static void WARSBuildGenerator(int degree, uint8_t *gen) {
    memset(gen, 0, (size_t)(degree + 1));
    gen[0] = 1;
    uint8_t root = 1;
    for (int i = 0; i < degree; i++) {
        for (int j = i + 1; j >= 1; j--) {
            gen[j] = (uint8_t)(gen[j] ^ WAGFMul(gen[j - 1], root));
        }
        root = WAGFMul(root, 2);
    }
}

static void WARSComputeRemainder(const uint8_t *data,
                                 int dataLen,
                                 const uint8_t *gen,
                                 int ecLen,
                                 uint8_t *outEC) {
    memset(outEC, 0, (size_t)ecLen);
    for (int i = 0; i < dataLen; i++) {
        uint8_t factor = (uint8_t)(data[i] ^ outEC[0]);
        memmove(outEC, outEC + 1, (size_t)(ecLen - 1));
        outEC[ecLen - 1] = 0;
        for (int j = 0; j < ecLen; j++) {
            outEC[j] = (uint8_t)(outEC[j] ^ WAGFMul(gen[j + 1], factor));
        }
    }
}

#pragma mark - Bit Stream Builder

typedef struct {
    uint8_t *buf;
    int bitPos;
    int maxBits;
} WAQRBitWriter;

static void WAQRWriteBits(WAQRBitWriter *w, uint32_t value, int count) {
    for (int i = count - 1; i >= 0; i--) {
        if (w->bitPos >= w->maxBits) return;
        if ((value >> i) & 1u) {
            w->buf[w->bitPos >> 3] |= (uint8_t)(1u << (7 - (w->bitPos & 7)));
        }
        w->bitPos++;
    }
}

#pragma mark - Format & Version BCH Codes

static uint32_t WAQRFormatBits(int mask) {
    // Error Correction Level L = 01 (binary) -> 1
    uint32_t data = (1u << 3) | ((uint32_t)mask & 7u);
    uint32_t rem = data << 10;
    for (int bit = 14; bit >= 10; bit--) {
        if ((rem >> bit) & 1u) {
            rem ^= (0x537u << (bit - 10));
        }
    }
    return ((data << 10) | rem) ^ 0x5412u;
}

static uint32_t WAQRVersionBits(int version) {
    uint32_t rem = (uint32_t)version << 12;
    for (int bit = 17; bit >= 12; bit--) {
        if ((rem >> bit) & 1u) {
            rem ^= (0x1F25u << (bit - 12));
        }
    }
    return ((uint32_t)version << 12) | rem;
}

#pragma mark - Matrix Construction & Mask Evaluation

static inline void WAQRSetFunc(uint8_t *modules, uint8_t *isFunc, int size, int x, int y, uint8_t dark) {
    if (x < 0 || y < 0 || x >= size || y >= size) return;
    int idx = y * size + x;
    modules[idx] = dark ? 1 : 0;
    isFunc[idx] = 1;
}

static void WAQRDrawFinder(uint8_t *modules, uint8_t *isFunc, int size, int cx, int cy) {
    for (int dy = -4; dy <= 4; dy++) {
        for (int dx = -4; dx <= 4; dx++) {
            int adx = abs(dx);
            int ady = abs(dy);
            int dist = adx > ady ? adx : ady;
            uint8_t dark = (dist != 2 && dist != 4) ? 1 : 0;
            WAQRSetFunc(modules, isFunc, size, cx + dx, cy + dy, dark);
        }
    }
}

static void WAQRDrawAlignment(uint8_t *modules, uint8_t *isFunc, int size, int cx, int cy) {
    for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
            int adx = abs(dx);
            int ady = abs(dy);
            int dist = adx > ady ? adx : ady;
            uint8_t dark = (dist != 1) ? 1 : 0;
            WAQRSetFunc(modules, isFunc, size, cx + dx, cy + dy, dark);
        }
    }
}

static void WAQRDrawFormat(uint8_t *modules, uint8_t *isFunc, int size, int mask) {
    uint32_t bits = WAQRFormatBits(mask);

    // First copy around top-left finder (bit 14 at (0,8) .. bit 0 at (8,0))
    for (int i = 0; i <= 5; i++) {
        WAQRSetFunc(modules, isFunc, size, i, 8, (uint8_t)((bits >> (14 - i)) & 1u));
    }
    WAQRSetFunc(modules, isFunc, size, 7, 8, (uint8_t)((bits >> 8) & 1u));
    WAQRSetFunc(modules, isFunc, size, 8, 8, (uint8_t)((bits >> 7) & 1u));
    WAQRSetFunc(modules, isFunc, size, 8, 7, (uint8_t)((bits >> 6) & 1u));
    for (int i = 0; i <= 5; i++) {
        WAQRSetFunc(modules, isFunc, size, 8, 5 - i, (uint8_t)((bits >> (5 - i)) & 1u));
    }

    // Second copy: bottom-left vertical strip (bits 14..8) + top-right horizontal strip (bits 7..0)
    for (int i = 0; i < 7; i++) {
        WAQRSetFunc(modules, isFunc, size, 8, size - 1 - i, (uint8_t)((bits >> (14 - i)) & 1u));
    }
    for (int i = 0; i < 8; i++) {
        WAQRSetFunc(modules, isFunc, size, size - 8 + i, 8, (uint8_t)((bits >> (7 - i)) & 1u));
    }
    // Always-dark module at (x=8, y=4*V + 9 = size - 8)
    WAQRSetFunc(modules, isFunc, size, 8, size - 8, 1);
}

static void WAQRDrawVersion(uint8_t *modules, uint8_t *isFunc, int size, int version) {
    if (version < 7) return;
    uint32_t bits = WAQRVersionBits(version);
    for (int i = 0; i < 18; i++) {
        uint8_t dark = (uint8_t)((bits >> i) & 1u);
        int a = size - 11 + (i % 3);
        int b = i / 3;
        WAQRSetFunc(modules, isFunc, size, a, b, dark);
        WAQRSetFunc(modules, isFunc, size, b, a, dark);
    }
}

static void WAQRDrawFunctionPatterns(uint8_t *modules, uint8_t *isFunc, int size, int version) {
    // Timing patterns
    for (int i = 0; i < size; i++) {
        uint8_t dark = (i % 2 == 0) ? 1 : 0;
        WAQRSetFunc(modules, isFunc, size, 6, i, dark);
        WAQRSetFunc(modules, isFunc, size, i, 6, dark);
    }

    // Three finder patterns + white separators
    WAQRDrawFinder(modules, isFunc, size, 3, 3);
    WAQRDrawFinder(modules, isFunc, size, size - 4, 3);
    WAQRDrawFinder(modules, isFunc, size, 3, size - 4);

    // Alignment patterns (skipping the 3 finder corners)
    const WAQRVersionSpec *spec = &kQRSpecs[version];
    int n = spec->alignCount;
    for (int i = 0; i < n; i++) {
        for (int j = 0; j < n; j++) {
            if ((i == 0 && j == 0) || (i == 0 && j == n - 1) || (i == n - 1 && j == 0)) {
                continue;
            }
            WAQRDrawAlignment(modules, isFunc, size, spec->alignCoords[i], spec->alignCoords[j]);
        }
    }

    // Reserve format strips & dark module (dummy mask 0, overwritten per mask)
    WAQRDrawFormat(modules, isFunc, size, 0);
    // Version information blocks (V7+)
    WAQRDrawVersion(modules, isFunc, size, version);
}

static void WAQRPlaceCodewords(uint8_t *modules,
                               const uint8_t *isFunc,
                               int size,
                               const uint8_t *codewords,
                               int totalCodewords) {
    int bitIndex = 0;
    int totalBits = totalCodewords * 8;
    int upward = 1;

    for (int right = size - 1; right >= 1; right -= 2) {
        if (right == 6) right = 5;
        for (int vert = 0; vert < size; vert++) {
            int y = upward ? (size - 1 - vert) : vert;
            for (int j = 0; j < 2; j++) {
                int x = right - j;
                int idx = y * size + x;
                if (!isFunc[idx]) {
                    uint8_t dark = 0;
                    if (bitIndex < totalBits) {
                        dark = (uint8_t)((codewords[bitIndex >> 3] >> (7 - (bitIndex & 7))) & 1u);
                    }
                    modules[idx] = dark;
                    bitIndex++;
                }
            }
        }
        upward = !upward;
    }
}

static inline int WAQRMaskBit(int mask, int x, int y) {
    switch (mask) {
        case 0: return ((y + x) % 2) == 0;
        case 1: return (y % 2) == 0;
        case 2: return (x % 3) == 0;
        case 3: return ((y + x) % 3) == 0;
        case 4: return (((y / 2) + (x / 3)) % 2) == 0;
        case 5: return (((y * x) % 2) + ((y * x) % 3)) == 0;
        case 6: return ((((y * x) % 2) + ((y * x) % 3)) % 2) == 0;
        case 7: return ((((y + x) % 2) + ((y * x) % 3)) % 2) == 0;
        default: return 0;
    }
}

static void WAQRApplyMask(uint8_t *dst, const uint8_t *src, const uint8_t *isFunc, int size, int mask) {
    for (int y = 0; y < size; y++) {
        for (int x = 0; x < size; x++) {
            int idx = y * size + x;
            dst[idx] = (!isFunc[idx] && WAQRMaskBit(mask, x, y)) ? (uint8_t)(src[idx] ^ 1u) : src[idx];
        }
    }
}

static int WAQRFinderPatternMatch(const uint8_t *line, int len) {
    // Counts occurrences of 10111010000 or 00001011101 (11 modules).
    static const uint8_t patA[11] = {1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0};
    static const uint8_t patB[11] = {0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1};
    int hits = 0;
    for (int i = 0; i <= len - 11; i++) {
        if (memcmp(line + i, patA, 11) == 0) hits++;
        if (memcmp(line + i, patB, 11) == 0) hits++;
    }
    return hits;
}

static int WAQRPenaltyScore(const uint8_t *modules, int size) {
    int penalty = 0;
    uint8_t lineBuf[WA_QR_MAX_SIZE];

    // Rule 1 (runs >= 5) & Rule 3 (finder-like pattern) on rows
    for (int y = 0; y < size; y++) {
        const uint8_t *row = modules + y * size;
        int runColor = row[0];
        int runLen = 1;
        for (int x = 1; x < size; x++) {
            if (row[x] == runColor) {
                runLen++;
            } else {
                if (runLen >= 5) penalty += 3 + (runLen - 5);
                runColor = row[x];
                runLen = 1;
            }
        }
        if (runLen >= 5) penalty += 3 + (runLen - 5);
        penalty += 40 * WAQRFinderPatternMatch(row, size);
    }

    // Rule 1 & Rule 3 on columns
    for (int x = 0; x < size; x++) {
        for (int y = 0; y < size; y++) {
            lineBuf[y] = modules[y * size + x];
        }
        int runColor = lineBuf[0];
        int runLen = 1;
        for (int y = 1; y < size; y++) {
            if (lineBuf[y] == runColor) {
                runLen++;
            } else {
                if (runLen >= 5) penalty += 3 + (runLen - 5);
                runColor = lineBuf[y];
                runLen = 1;
            }
        }
        if (runLen >= 5) penalty += 3 + (runLen - 5);
        penalty += 40 * WAQRFinderPatternMatch(lineBuf, size);
    }

    // Rule 2: 2x2 uniform color blocks
    for (int y = 0; y < size - 1; y++) {
        for (int x = 0; x < size - 1; x++) {
            uint8_t c = modules[y * size + x];
            if (c == modules[y * size + x + 1] &&
                c == modules[(y + 1) * size + x] &&
                c == modules[(y + 1) * size + x + 1]) {
                penalty += 3;
            }
        }
    }

    // Rule 4: Balance of dark and light modules (floor(|percent - 50| / 5) * 10)
    int darkCount = 0;
    int total = size * size;
    for (int i = 0; i < total; i++) {
        darkCount += modules[i];
    }
    int k = abs(darkCount * 20 - total * 10) / total;
    penalty += k * 10;

    return penalty;
}

#pragma mark - WAQRMatrix

@implementation WAQRMatrix {
    NSInteger _size;
    uint8_t *_modules;
}

- (NSInteger)size {
    return _size;
}

- (void)dealloc {
    free(_modules);
    _modules = NULL;
}

- (BOOL)moduleAtX:(NSInteger)x y:(NSInteger)y {
    if (!_modules || x < 0 || y < 0 || x >= _size || y >= _size) {
        return NO;
    }
    return _modules[y * _size + x] != 0;
}

+ (nullable instancetype)encodeString:(NSString *)text {
    if (!text) return nil;
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) return nil;

    const uint8_t *payload = (const uint8_t *)utf8.bytes;
    size_t payloadLen = utf8.length;

    // Select smallest version 1..18 (ECC-L, Byte mode) that holds payloadLen bytes.
    int version = 0;
    for (int v = WA_QR_MIN_VERSION; v <= WA_QR_MAX_VERSION; v++) {
        const WAQRVersionSpec *spec = &kQRSpecs[v];
        int dataCodewords = spec->g1Blocks * spec->g1Data + spec->g2Blocks * spec->g2Data;
        int ccBits = (v <= 9) ? 8 : 16;
        int availDataBits = dataCodewords * 8 - 4 - ccBits;
        if ((int)payloadLen * 8 <= availDataBits) {
            version = v;
            break;
        }
    }
    if (version == 0) {
        return nil;
    }

    const WAQRVersionSpec *spec = &kQRSpecs[version];
    int totalDataCodewords = spec->g1Blocks * spec->g1Data + spec->g2Blocks * spec->g2Data;
    int ccBits = (version <= 9) ? 8 : 16;

    // 1. Build data codeword stream (Byte mode 0100 + count + payload + terminator + pad bytes)
    uint8_t dataCodewords[WA_QR_MAX_CODEWORDS];
    memset(dataCodewords, 0, sizeof(dataCodewords));
    WAQRBitWriter bw = {dataCodewords, 0, totalDataCodewords * 8};
    WAQRWriteBits(&bw, 0x4u, 4); // Byte mode
    WAQRWriteBits(&bw, (uint32_t)payloadLen, ccBits);
    for (size_t i = 0; i < payloadLen; i++) {
        WAQRWriteBits(&bw, payload[i], 8);
    }
    // Up to 4-bit terminator
    int termBits = bw.maxBits - bw.bitPos;
    if (termBits > 4) termBits = 4;
    if (termBits > 0) {
        WAQRWriteBits(&bw, 0u, termBits);
    }
    // Pad to byte boundary
    if ((bw.bitPos & 7) != 0) {
        WAQRWriteBits(&bw, 0u, 8 - (bw.bitPos & 7));
    }
    // Alternating pad bytes 0xEC, 0x11
    int padToggle = 0;
    while (bw.bitPos < bw.maxBits) {
        WAQRWriteBits(&bw, padToggle ? 0x11u : 0xECu, 8);
        padToggle ^= 1;
    }

    // 2. Split into RS blocks, compute EC codewords, and interleave
    int totalBlocks = spec->g1Blocks + spec->g2Blocks;
    int ecLen = spec->ecPerBlock;
    uint8_t rsGen[32];
    WARSBuildGenerator(ecLen, rsGen);

    const uint8_t *blockData[8];
    int blockDataLen[8];
    uint8_t blockEC[8][32];

    int offset = 0;
    int maxBlockDataLen = 0;
    for (int b = 0; b < totalBlocks; b++) {
        int len = (b < spec->g1Blocks) ? spec->g1Data : spec->g2Data;
        blockData[b] = dataCodewords + offset;
        blockDataLen[b] = len;
        if (len > maxBlockDataLen) maxBlockDataLen = len;
        WARSComputeRemainder(blockData[b], len, rsGen, ecLen, blockEC[b]);
        offset += len;
    }

    uint8_t finalCodewords[WA_QR_MAX_CODEWORDS];
    int outPos = 0;
    for (int i = 0; i < maxBlockDataLen; i++) {
        for (int b = 0; b < totalBlocks; b++) {
            if (i < blockDataLen[b]) {
                finalCodewords[outPos++] = blockData[b][i];
            }
        }
    }
    for (int i = 0; i < ecLen; i++) {
        for (int b = 0; b < totalBlocks; b++) {
            finalCodewords[outPos++] = blockEC[b][i];
        }
    }

    // 3. Draw function patterns & zigzag data placement
    int size = 4 * version + 17;
    size_t cellCount = (size_t)(size * size);
    uint8_t *baseModules = (uint8_t *)calloc(cellCount, 1);
    uint8_t *isFunc = (uint8_t *)calloc(cellCount, 1);
    uint8_t *candModules = (uint8_t *)calloc(cellCount, 1);
    uint8_t *bestModules = (uint8_t *)calloc(cellCount, 1);

    if (!baseModules || !isFunc || !candModules || !bestModules) {
        free(baseModules);
        free(isFunc);
        free(candModules);
        free(bestModules);
        return nil;
    }

    WAQRDrawFunctionPatterns(baseModules, isFunc, size, version);
    WAQRPlaceCodewords(baseModules, isFunc, size, finalCodewords, spec->totalCodewords);

    // 4. Evaluate all 8 standard masks and select minimum penalty score
    int bestPenalty = INT32_MAX;
    for (int mask = 0; mask < 8; mask++) {
        WAQRApplyMask(candModules, baseModules, isFunc, size, mask);
        WAQRDrawFormat(candModules, isFunc, size, mask);
        int score = WAQRPenaltyScore(candModules, size);
        if (score < bestPenalty) {
            bestPenalty = score;
            memcpy(bestModules, candModules, cellCount);
        }
    }

    free(baseModules);
    free(isFunc);
    free(candModules);

    WAQRMatrix *matrix = [[WAQRMatrix alloc] init];
    if (!matrix) {
        free(bestModules);
        return nil;
    }
    matrix->_size = size;
    matrix->_modules = bestModules;
    return matrix;
}

@end

#pragma mark - CoreGraphics QR Renderer

/// Layer-backed flipped NSViews may present a positive CTM.d while NSGraphicsContext.isFlipped is YES.
/// Query NSGraphicsContext dynamically so qr.m stays Foundation + CoreGraphics only (no AppKit link).
static BOOL WAQRContextIsFlipped(CGContextRef ctx) {
    Class gcClass = NSClassFromString(@"NSGraphicsContext");
    if (gcClass) {
        SEL curSel = NSSelectorFromString(@"currentContext");
        if ([gcClass respondsToSelector:curSel]) {
            id nsCtx = ((id (*)(id, SEL))objc_msgSend)(gcClass, curSel);
            if (nsCtx) {
                SEL cgSel = NSSelectorFromString(@"CGContext");
                SEL flipSel = NSSelectorFromString(@"isFlipped");
                if ([nsCtx respondsToSelector:cgSel] && [nsCtx respondsToSelector:flipSel]) {
                    CGContextRef curCG = ((CGContextRef (*)(id, SEL))objc_msgSend)(nsCtx, cgSel);
                    if (curCG == ctx) {
                        return ((BOOL (*)(id, SEL))objc_msgSend)(nsCtx, flipSel);
                    }
                }
            }
        }
    }
    return CGContextGetCTM(ctx).d < 0.0;
}

void WADrawQRMatrix(CGContextRef ctx,
                    WAQRMatrix *matrix,
                    CGRect rect,
                    CGColorRef darkColor,
                    CGColorRef lightColor) {
    if (!ctx || !matrix || matrix.size <= 0 || rect.size.width <= 0.0 || rect.size.height <= 0.0) {
        return;
    }

    BOOL flipped = WAQRContextIsFlipped(ctx);

    CGContextSaveGState(ctx);
    CGContextSetShouldAntialias(ctx, false);

    if (lightColor) {
        CGContextSetFillColorWithColor(ctx, lightColor);
        CGContextFillRect(ctx, rect);
    }

    CGSize devPt = CGContextConvertSizeToDeviceSpace(ctx, CGSizeMake(1.0, 1.0));
    CGFloat scale = MAX(1.0, fabs(devPt.width));
    if (!isfinite(scale) || scale < 1.0) {
        scale = 1.0;
    }

    NSInteger size = matrix.size;
    NSInteger totalWithQuiet = size + 8; // 4-module quiet zone on each side
    CGFloat minSide = MIN(rect.size.width, rect.size.height);
    CGFloat moduleSize = floor((minSide * scale) / (CGFloat)totalWithQuiet) / scale;
    if (moduleSize < (1.0 / scale)) {
        moduleSize = minSide / (CGFloat)totalWithQuiet;
    }

    CGFloat totalPx = moduleSize * (CGFloat)totalWithQuiet;
    CGFloat originX = floor((rect.origin.x + (rect.size.width - totalPx) * 0.5) * scale) / scale + 4.0 * moduleSize;
    CGFloat originY = floor((rect.origin.y + (rect.size.height - totalPx) * 0.5) * scale) / scale + 4.0 * moduleSize;

    CGContextSetFillColorWithColor(ctx, darkColor);

    for (NSInteger y = 0; y < size; y++) {
        CGFloat drawY = flipped
            ? (originY + (CGFloat)y * moduleSize)
            : (originY + (CGFloat)(size - 1 - y) * moduleSize);
        NSInteger x = 0;
        while (x < size) {
            if (![matrix moduleAtX:x y:y]) {
                x++;
                continue;
            }
            NSInteger runStart = x;
            while (x < size && [matrix moduleAtX:x y:y]) {
                x++;
            }
            CGRect runRect = CGRectMake(originX + (CGFloat)runStart * moduleSize,
                                        drawY,
                                        (CGFloat)(x - runStart) * moduleSize,
                                        moduleSize);
            CGContextFillRect(ctx, runRect);
        }
    }

    CGContextRestoreGState(ctx);
}
