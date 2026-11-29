// Pure CoreText message layout engine with single-pass measurement and bounded LRU cache.
#import "ui/text.h"

#import <CoreText/CoreText.h>
#import "mc_view.h"

#include <math.h>
#include <os/lock.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define WA_MAX_LAYOUT_CACHE_ENTRIES 512
#define WA_MAX_FONT_CACHE_ENTRIES 64

static const CGFloat kWAMeasureMaxHeight = 100000.0;

typedef struct {
    uint64_t key;
    CTFontRef font;
} WAFontSlot;

NSString *WASanitizeSingleLine(NSString *text) {
    if (!text.length) return @"";
    if ([text rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location == NSNotFound) {
        return text;
    }
    NSMutableString *clean = [text mutableCopy];
    [clean replaceOccurrencesOfString:@"\r\n" withString:@" " options:0 range:NSMakeRange(0, clean.length)];
    [clean replaceOccurrencesOfString:@"\n" withString:@" " options:0 range:NSMakeRange(0, clean.length)];
    [clean replaceOccurrencesOfString:@"\r" withString:@" " options:0 range:NSMakeRange(0, clean.length)];
    return clean;
}

@implementation WADetectedLink
- (instancetype)initWithRange:(NSRange)range urlString:(NSString *)urlString {
    if (!(self = [super init])) return nil;
    _range = range;
    _urlString = [urlString copy];
    return self;
}
@end

static BOOL WAIsLinkBoundaryChar(unichar c) {
    if (c <= 0x20) return YES;
    return !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '/' || c == '.');
}

static BOOL WAHasASCIIPrefixCI(NSString *s, NSUInteger pos, const char *p, NSUInteger plen) {
    if (pos + plen > s.length) return NO;
    for (NSUInteger i = 0; i < plen; i++) {
        unichar ch = [s characterAtIndex:pos + i];
        if (ch >= 'A' && ch <= 'Z') ch = (unichar)(ch - 'A' + 'a');
        if (ch != (unichar)p[i]) return NO;
    }
    return YES;
}

NSArray<WADetectedLink *> *WADetectLinksInText(NSString * _Nullable text) {
    NSUInteger len = text.length;
    if (len < 7) return @[];
    NSMutableArray<WADetectedLink *> *out = nil;
    for (NSUInteger i = 0; i < len; ) {
        unichar ch = [text characterAtIndex:i];
        if ((ch == 'h' || ch == 'H' || ch == 'w' || ch == 'W') && (i == 0 || WAIsLinkBoundaryChar([text characterAtIndex:i - 1]))) {
            BOOL isWWW = NO;
            NSUInteger plen = 0;
            if (WAHasASCIIPrefixCI(text, i, "https://", 8)) plen = 8;
            else if (WAHasASCIIPrefixCI(text, i, "http://", 7)) plen = 7;
            else if (WAHasASCIIPrefixCI(text, i, "www.", 4)) { plen = 4; isWWW = YES; }
            if (plen > 0) {
                NSUInteger end = i + plen;
                while (end < len) {
                    unichar ec = [text characterAtIndex:end];
                    if (ec <= 0x20 || ec == '<' || ec == '>' || ec == '"' || ec == '`' || ec == 0x00A0) break;
                    end++;
                }
                while (end > i + plen) {
                    unichar tail = [text characterAtIndex:end - 1];
                    if (tail == '.' || tail == ',' || tail == ';' || tail == ':' || tail == '!' || tail == '?' || tail == '\'') { end--; continue; }
                    if (tail == ')' || tail == ']' || tail == '}') {
                        unichar open = (tail == ')') ? '(' : ((tail == ']') ? '[' : '{');
                        NSInteger opens = 0, closes = 0;
                        for (NSUInteger k = i; k < end; k++) { unichar kc = [text characterAtIndex:k]; if (kc == open) opens++; else if (kc == tail) closes++; }
                        if (closes > opens) { end--; continue; }
                    }
                    break;
                }
                if (end > i + plen) {
                    NSRange r = NSMakeRange(i, end - i);
                    NSString *raw = [text substringWithRange:r];
                    NSString *full = isWWW ? [@"https://" stringByAppendingString:raw] : raw;
                    NSString *host = [NSURL URLWithString:full].host;
                    BOOL ok = host.length > 0 && (!isWWW || (host.length > 5 && [host rangeOfString:@"." options:0 range:NSMakeRange(4, host.length - 4)].location != NSNotFound));
                    if (ok) {
                        if (!out) out = [NSMutableArray arrayWithCapacity:2];
                        [out addObject:[[WADetectedLink alloc] initWithRange:r urlString:full]];
                        i = end;
                        continue;
                    }
                }
            }
        }
        i++;
    }
    return out ?: @[];
}

static uint64_t WAFNV1aMixBytes(uint64_t h, const void *data, size_t len) {
    const uint8_t *p = (const uint8_t *)data;
    for (size_t i = 0; i < len; i++) { h ^= (uint64_t)p[i]; h *= 1099511628211ULL; }
    return h;
}

static uint64_t WAFNV1aMixString(uint64_t h, NSString * _Nullable s) {
    if (!s.length) { uint8_t zero = 0; return WAFNV1aMixBytes(h, &zero, 1); }
    const char *utf8 = s.UTF8String;
    if (utf8) h = WAFNV1aMixBytes(h, utf8, strlen(utf8));
    uint8_t sep = 0xFF;
    return WAFNV1aMixBytes(h, &sep, 1);
}

@interface WALayoutCacheNode : NSObject {
@public
    __unsafe_unretained WALayoutCacheNode *_prev;
    __unsafe_unretained WALayoutCacheNode *_next;
    WABubbleLayout _layout;
}
@property (nonatomic, readonly, copy) NSString *cacheKey;
- (instancetype)initWithKey:(NSString *)key layout:(WABubbleLayout)layout;
@end

@implementation WALayoutCacheNode
- (instancetype)initWithKey:(NSString *)key layout:(WABubbleLayout)layout {
    if (!(self = [super init])) return nil;
    _cacheKey = [key copy]; _layout = layout;
    return self;
}
@end

@implementation WATextMeasureEngine {
    os_unfair_lock _fontLock;
    WAFontSlot _fonts[WA_MAX_FONT_CACHE_ENTRIES];
    NSUInteger _fontCount;

    os_unfair_lock _cacheLock;
    NSMutableDictionary<NSString *, WALayoutCacheNode *> *_cacheMap;
    __unsafe_unretained WALayoutCacheNode *_lruHead;
    __unsafe_unretained WALayoutCacheNode *_lruTail;
}

+ (instancetype)sharedEngine {
    static WATextMeasureEngine *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[WATextMeasureEngine alloc] init]; });
    return shared;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _fontLock = OS_UNFAIR_LOCK_INIT; _cacheLock = OS_UNFAIR_LOCK_INIT;
    _cacheMap = [NSMutableDictionary dictionaryWithCapacity:WA_MAX_LAYOUT_CACHE_ENTRIES];
    return self;
}

- (void)dealloc {
    for (NSUInteger i = 0; i < _fontCount; i++) {
        if (_fonts[i].font) { CFRelease(_fonts[i].font); _fonts[i].font = NULL; }
    }
}

- (NSUInteger)cacheEntryCount {
    os_unfair_lock_lock(&_cacheLock);
    NSUInteger count = _cacheMap.count;
    os_unfair_lock_unlock(&_cacheLock);
    return count;
}

#pragma mark - Cached CoreText Fonts

- (CTFontRef)_fontForStyle:(WATextStyle)style italic:(BOOL)italic CF_RETURNS_NOT_RETAINED {
    uint32_t size10 = (uint32_t)llround(MAX(6.0, style.size) * 10.0);
    int32_t weight100 = (int32_t)llround(style.weight * 100.0);
    uint64_t key = ((uint64_t)size10 << 32) |
                   ((uint64_t)(uint32_t)(weight100 + 1000) << 8) |
                   (style.monospacedDigits ? 1ULL : 0ULL) |
                   (italic ? 2ULL : 0ULL);

    os_unfair_lock_lock(&_fontLock);
    for (NSUInteger i = 0; i < _fontCount; i++) {
        if (_fonts[i].key == key) {
            CTFontRef f = _fonts[i].font;
            os_unfair_lock_unlock(&_fontLock);
            return f;
        }
    }
    os_unfair_lock_unlock(&_fontLock);

    CGFloat pt = (CGFloat)size10 / 10.0;
    CTFontRef base = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, pt, NULL);
    CTFontRef result = base;
    if (base) {
        NSMutableDictionary *descAttrs = [NSMutableDictionary dictionaryWithCapacity:2];
        NSMutableDictionary *traits = [NSMutableDictionary dictionaryWithCapacity:2];
        traits[(__bridge NSString *)kCTFontWeightTrait] = @(style.weight);
        if (italic) traits[(__bridge NSString *)kCTFontSymbolicTrait] = @(kCTFontTraitItalic);
        descAttrs[(__bridge NSString *)kCTFontTraitsAttribute] = traits;
        if (style.monospacedDigits) {
            descAttrs[(__bridge NSString *)kCTFontFeatureSettingsAttribute] = @[ @{
                (__bridge NSString *)kCTFontFeatureTypeIdentifierKey : @(kNumberSpacingType),
                (__bridge NSString *)kCTFontFeatureSelectorIdentifierKey : @(kMonospacedNumbersSelector),
            } ];
        }
        CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)descAttrs);
        if (desc) {
            CTFontRef styled = CTFontCreateCopyWithAttributes(base, pt, NULL, desc);
            CFRelease(desc);
            if (styled) { CFRelease(base); result = styled; }
        }
        if (italic && result && (CTFontGetSymbolicTraits(result) & kCTFontTraitItalic) == 0) {
            CTFontRef obl = CTFontCreateCopyWithSymbolicTraits(result, pt, NULL, kCTFontTraitItalic, kCTFontTraitItalic);
            if (obl) { CFRelease(result); result = obl; }
        }
    }

    os_unfair_lock_lock(&_fontLock);
    for (NSUInteger i = 0; i < _fontCount; i++) {
        if (_fonts[i].key == key) {
            CTFontRef existing = _fonts[i].font;
            os_unfair_lock_unlock(&_fontLock);
            if (result) CFRelease(result);
            return existing;
        }
    }
    if (result && _fontCount < WA_MAX_FONT_CACHE_ENTRIES) {
        _fonts[_fontCount++] = (WAFontSlot){ key, result };
        os_unfair_lock_unlock(&_fontLock);
        return result;
    }
    os_unfair_lock_unlock(&_fontLock);
    return result ? (CTFontRef)CFAutorelease(result) : NULL;
}

- (CFAttributedStringRef)_createAttributedString:(NSString *)text style:(WATextStyle)style italic:(BOOL)italic
                                           color:(CGColorRef _Nullable)color wrapped:(BOOL)wrapped
                                       alignment:(NSTextAlignment)alignment CF_RETURNS_RETAINED {
    CTFontRef font = [self _fontForStyle:style italic:italic];
    CFMutableDictionaryRef attrs = CFDictionaryCreateMutable(kCFAllocatorDefault, 4,
                                                             &kCFTypeDictionaryKeyCallBacks,
                                                             &kCFTypeDictionaryValueCallBacks);
    if (font) CFDictionarySetValue(attrs, kCTFontAttributeName, font);
    if (color) CFDictionarySetValue(attrs, kCTForegroundColorAttributeName, color);
    if (fabs(style.tracking) > 0.001) {
        double kern = (double)style.tracking;
        CFNumberRef kernNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberDoubleType, &kern);
        if (kernNum) { CFDictionarySetValue(attrs, kCTKernAttributeName, kernNum); CFRelease(kernNum); }
    }
    if (wrapped) {
        CTLineBreakMode lbm = kCTLineBreakByWordWrapping;
        CGFloat minLH = style.lineHeight;
        CTTextAlignment ctAlign = (alignment == NSTextAlignmentCenter) ? kCTTextAlignmentCenter :
                                  (alignment == NSTextAlignmentRight) ? kCTTextAlignmentRight :
                                  (alignment == NSTextAlignmentLeft) ? kCTTextAlignmentLeft : kCTTextAlignmentNatural;
        CTParagraphStyleSetting settings[3] = {
            {kCTParagraphStyleSpecifierLineBreakMode, sizeof(lbm), &lbm},
            {kCTParagraphStyleSpecifierMinimumLineHeight, sizeof(minLH), &minLH},
            {kCTParagraphStyleSpecifierAlignment, sizeof(ctAlign), &ctAlign},
        };
        CTParagraphStyleRef pStyle = CTParagraphStyleCreate(settings, 3);
        if (pStyle) { CFDictionarySetValue(attrs, kCTParagraphStyleAttributeName, pStyle); CFRelease(pStyle); }
    }
    CFAttributedStringRef attrStr = CFAttributedStringCreate(kCFAllocatorDefault, (__bridge CFStringRef)(text ?: @""), attrs);
    CFRelease(attrs);
    return attrStr;
}

- (CFAttributedStringRef)_createAttributedString:(NSString *)text style:(WATextStyle)style italic:(BOOL)italic
                                           color:(CGColorRef _Nullable)color wrapped:(BOOL)wrapped CF_RETURNS_RETAINED {
    return [self _createAttributedString:text style:style italic:italic color:color wrapped:wrapped alignment:NSTextAlignmentNatural];
}

#pragma mark - LRU Cache Management

- (void)_lruMoveToHeadLocked:(WALayoutCacheNode *)node {
    if (_lruHead == node) return;
    if (node->_prev) node->_prev->_next = node->_next;
    if (node->_next) node->_next->_prev = node->_prev;
    if (_lruTail == node) _lruTail = node->_prev;

    node->_prev = nil;
    node->_next = _lruHead;
    if (_lruHead) _lruHead->_prev = node;
    _lruHead = node;
    if (!_lruTail) _lruTail = node;
}

- (void)_lruInsertLocked:(WALayoutCacheNode *)node {
    WALayoutCacheNode *existing = _cacheMap[node.cacheKey];
    if (existing) {
        existing->_layout = node->_layout;
        [self _lruMoveToHeadLocked:existing];
        return;
    }

    _cacheMap[node.cacheKey] = node;
    node->_prev = nil;
    node->_next = _lruHead;
    if (_lruHead) _lruHead->_prev = node;
    _lruHead = node;
    if (!_lruTail) _lruTail = node;

    while (_cacheMap.count > WA_MAX_LAYOUT_CACHE_ENTRIES && _lruTail) {
        WALayoutCacheNode *victim = _lruTail;
        _lruTail = victim->_prev;
        if (_lruTail) _lruTail->_next = nil; else _lruHead = nil;
        victim->_prev = victim->_next = nil;
        [_cacheMap removeObjectForKey:victim.cacheKey];
    }
}

- (void)invalidateCache {
    os_unfair_lock_lock(&_cacheLock);
    [_cacheMap removeAllObjects]; _lruHead = nil; _lruTail = nil;
    os_unfair_lock_unlock(&_cacheLock);
}

#pragma mark - Bubble Measurement (Single-Pass CoreText)

static int64_t WACurrentLocalDayKey(void) {
    time_t now = time(NULL);
    struct tm localTm;
    localtime_r(&now, &localTm);
    return ((int64_t)(localTm.tm_year + 1900) * 10000) + ((int64_t)(localTm.tm_mon + 1) * 100) + (int64_t)localTm.tm_mday;
}

static NSString *WABuildLayoutCacheKey(WAMessage *message, int32_t quantizedWidth, BOOL showDate, BOOL showSender,
                                       BOOL isFirstInGroup, BOOL isLastInGroup, BOOL isGroupChat) {
    uint64_t h = 14695981039346656037ULL;
    h = WAFNV1aMixString(h, message.text);
    h = WAFNV1aMixString(h, message.caption);
    h = WAFNV1aMixString(h, message.replySenderName);
    h = WAFNV1aMixString(h, message.replyPreview);
    h = WAFNV1aMixString(h, message.senderName);
    h = WAFNV1aMixString(h, message.senderJID);
    if (message.media) {
        int32_t mw = message.media.width, mh = message.media.height;
        h = WAFNV1aMixBytes(h, &mw, sizeof(mw));
        h = WAFNV1aMixBytes(h, &mh, sizeof(mh));
        h = WAFNV1aMixString(h, message.media.fileName);
    }
    if (message.extraJSON.length) {
        h = WAFNV1aMixString(h, message.extraJSON);
    }
    if (message.effectiveThumbPath.length) {
        h = WAFNV1aMixString(h, message.effectiveThumbPath);
    }
    if (message.reactions.count > 0) {
        NSMutableDictionary<NSString *, NSNumber *> *rxCounts = [NSMutableDictionary dictionaryWithCapacity:message.reactions.count];
        for (WAReaction *r in message.reactions) {
            if (r.emoji.length) rxCounts[r.emoji] = @(rxCounts[r.emoji].integerValue + 1);
        }
        for (NSString *emoji in [rxCounts.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            h = WAFNV1aMixString(h, emoji);
            int32_t cnt = (int32_t)rxCounts[emoji].integerValue;
            h = WAFNV1aMixBytes(h, &cnt, sizeof(cnt));
        }
    }
    int64_t tsMin = message.timestampMs / 60000LL;
    h = WAFNV1aMixBytes(h, &tsMin, sizeof(tsMin));
    if (showDate) { int64_t todayKey = WACurrentLocalDayKey(); h = WAFNV1aMixBytes(h, &todayKey, sizeof(todayKey)); }

    uint32_t flags = (message.fromMe ? 1u : 0u) | (message.edited ? 2u : 0u) |
                     ((message.replyToID.length > 0 || message.replyPreview.length > 0) ? 4u : 0u) |
                     (message.forwarded ? 8u : 0u) | (message.starred ? 16u : 0u) | (message.pinnedInChat ? 32u : 0u) |
                     (showDate ? 64u : 0u) | (showSender ? 128u : 0u) |
                     (isFirstInGroup ? 256u : 0u) | (isLastInGroup ? 512u : 0u) | (isGroupChat ? 1024u : 0u);
    return [NSString stringWithFormat:@"%@|%lu|%llx|%ld|%u|%lu|%d",
            message.msgID, (unsigned long)(message.text.length + message.caption.length),
            (unsigned long long)h, (long)message.kind, flags, (unsigned long)message.reactions.count, quantizedWidth];
}

- (CGFloat)_measureTextBlock:(NSString *)text style:(WATextStyle)style italic:(BOOL)italic
                    maxWidth:(CGFloat)maxWidth outMeasuredW:(CGFloat *)outW
                outLastLineW:(CGFloat *)outLastLineW outLastLineRTL:(BOOL *)outLastLineRTL {
    if (outW) *outW = 0.0;
    if (outLastLineW) *outLastLineW = 0.0;
    if (outLastLineRTL) *outLastLineRTL = NO;
    if (!text.length || maxWidth <= 0.0) return 0.0;

    CFAttributedStringRef attrStr = [self _createAttributedString:text style:style italic:italic color:NULL wrapped:YES];
    if (!attrStr) return 0.0;

    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString(attrStr);
    CFRelease(attrStr);
    if (!framesetter) return 0.0;

    // Single CoreText layout pass: compute max width, exact height, last-line width, and RTL direction from one CTFrame.
    CGFloat measuredW = 0.0;
    CGFloat measuredH = style.lineHeight;
    CGFloat lastLineW = 0.0;
    BOOL lastLineRTL = NO;

    CGPathRef path = CGPathCreateWithRect(CGRectMake(0.0, 0.0, maxWidth, kWAMeasureMaxHeight), NULL);
    if (path) {
        CTFrameRef frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, NULL);
        if (frame) {
            CFArrayRef lines = CTFrameGetLines(frame);
            CFIndex lineCount = lines ? CFArrayGetCount(lines) : 0;
            if (lineCount > 0) {
                CGPoint stackOrigins[64];
                CGPoint *origins = (lineCount <= 64)
                    ? stackOrigins
                    : (CGPoint *)malloc((size_t)lineCount * sizeof(CGPoint));
                if (origins) {
                    CTFrameGetLineOrigins(frame, CFRangeMake(0, lineCount), origins);

                    double maxLineW = 0.0;
                    CGFloat lastDescent = 0.0;
                    CGFloat lastLeading = 0.0;
                    CTLineRef lastLine = NULL;

                    for (CFIndex i = 0; i < lineCount; i++) {
                        CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, i);
                        CGFloat ascent = 0.0, descent = 0.0, leading = 0.0;
                        double visibleW = MAX(0.0, CTLineGetTypographicBounds(line, &ascent, &descent, &leading) - CTLineGetTrailingWhitespaceWidth(line));
                        if (visibleW > maxLineW) maxLineW = visibleW;
                        if (i == lineCount - 1) { lastLine = line; lastLineW = ceil(visibleW); lastDescent = descent; lastLeading = leading; }
                    }
                    CGPoint lastOrigin = origins[lineCount - 1];
                    measuredW = MIN(maxWidth, ceil(maxLineW));
                    measuredH = MAX(style.lineHeight, ceil(kWAMeasureMaxHeight - (lastOrigin.y - lastDescent - MAX(0.0, lastLeading))));
                    if (lastOrigin.x > 1.0) {
                        lastLineRTL = YES;
                    } else if (lastLine) {
                        CFArrayRef runs = CTLineGetGlyphRuns(lastLine);
                        CFIndex runCount = runs ? CFArrayGetCount(runs) : 0;
                        for (CFIndex r = 0; r < runCount; r++) {
                            if ((CTRunGetStatus((CTRunRef)CFArrayGetValueAtIndex(runs, r)) & kCTRunStatusRightToLeft) != 0) { lastLineRTL = YES; break; }
                        }
                    }
                    if (origins != stackOrigins) free(origins);
                }
            }
            CFRelease(frame);
        }
        CGPathRelease(path);
    }
    CFRelease(framesetter);
    if (outW) *outW = measuredW;
    if (outLastLineW) *outLastLineW = lastLineW;
    if (outLastLineRTL) *outLastLineRTL = lastLineRTL;
    return measuredH;
}

- (WABubbleLayout)measureMessage:(WAMessage *)message maxRowWidth:(CGFloat)rowWidth
                  showDateHeader:(BOOL)showDate showSenderName:(BOOL)showSender {
    return [self measureMessage:message maxRowWidth:rowWidth showDateHeader:showDate
                 showSenderName:showSender isFirstInGroup:YES isLastInGroup:YES isGroupChat:NO];
}

- (WABubbleLayout)measureMessage:(WAMessage *)message maxRowWidth:(CGFloat)rowWidth
                  showDateHeader:(BOOL)showDate showSenderName:(BOOL)showSender
                  isFirstInGroup:(BOOL)isFirstInGroup isLastInGroup:(BOOL)isLastInGroup
                     isGroupChat:(BOOL)isGroupChat {
    CGFloat clampedRowW = MAX(200.0, rowWidth);
    int32_t qWidth = (int32_t)llround(clampedRowW);
    NSString *cacheKey = WABuildLayoutCacheKey(message, qWidth, showDate, showSender,
                                               isFirstInGroup, isLastInGroup, isGroupChat);

    os_unfair_lock_lock(&_cacheLock);
    WALayoutCacheNode *cached = _cacheMap[cacheKey];
    if (cached) {
        [self _lruMoveToHeadLocked:cached];
        WABubbleLayout hit = cached->_layout;
        os_unfair_lock_unlock(&_cacheLock);
        return hit;
    }
    os_unfair_lock_unlock(&_cacheLock);

    WABubbleLayout layout;
    memset(&layout, 0, sizeof(layout));
    layout.isFirstInGroup = isFirstInGroup;
    layout.isLastInGroup = isLastInGroup;

    const WALayoutMetrics *metrics = WAThemeMetrics();
    const WATypographyScale *typo = WAThemeTypography();
    const CGFloat sideMargin = 16.0;
    const CGFloat halfGrouped = metrics->bubbleGroupedSpacing * 0.5;
    const CGFloat topGap = isFirstInGroup ? 4.0 : halfGrouped;
    const CGFloat bottomGap = isLastInGroup ? MAX(4.0, metrics->bubbleRowSpacing - 4.0) : halfGrouped;
    CGFloat y = topGap;

    // 1. Optional centered date header pill (26pt tall + 10pt vertical margin)
    if (showDate) {
        layout.showDateHeader = YES;
        NSString *dateStr = WAFormatDateSeparatorMs(message.timestampMs);
        CGFloat dateW = [self measureSingleLineWidth:dateStr style:typo->pill];
        CGFloat pillW = MIN(clampedRowW - 32.0, MAX(84.0, ceil(dateW) + 24.0));
        layout.dateHeaderRect = CGRectMake(floor((clampedRowW - pillW) * 0.5), y + 2.0, pillW, 26.0);
        y = CGRectGetMaxY(layout.dateHeaderRect) + 10.0;
    }

    // 2. System messages: centered compact pill
    if (message.kind == WAMessageKindSystem) {
        NSString *sysText = message.text.length ? message.text : @"";
        CGFloat maxSysTextW = MIN(clampedRowW - 64.0, 420.0);
        CGFloat tw = 0.0;
        CGFloat th = [self _measureTextBlock:sysText style:typo->pill italic:NO
                                    maxWidth:maxSysTextW outMeasuredW:&tw outLastLineW:NULL outLastLineRTL:NULL];
        if (th < typo->pill.lineHeight) th = typo->pill.lineHeight;
        CGFloat bw = MAX(80.0, ceil(tw) + 24.0);
        CGFloat bh = MAX(24.0, ceil(th) + 10.0);
        CGFloat bx = floor((clampedRowW - bw) * 0.5);
        layout.bubbleRect = CGRectMake(bx, y, bw, bh);
        layout.textRect = CGRectMake(bx + 12.0, y + floor((bh - th) * 0.5), ceil(tw), th);
        layout.totalHeight = ceil(CGRectGetMaxY(layout.bubbleRect) + 8.0);

        os_unfair_lock_lock(&_cacheLock);
        [self _lruInsertLocked:[[WALayoutCacheNode alloc] initWithKey:cacheKey layout:layout]];
        os_unfair_lock_unlock(&_cacheLock);
        return layout;
    }

    // 3. Regular / media / revoked message bubble
    const CGFloat groupAvatarSize = 28.0;
    const CGFloat groupAvatarIndent = (isGroupChat && !message.fromMe) ? 34.0 : 0.0;
    const CGFloat leftEdge = sideMargin + groupAvatarIndent;
    CGFloat maxAllowedByRow = MAX(metrics->bubbleMinWidth, clampedRowW - leftEdge - sideMargin);
    CGFloat maxBubbleW = clampedRowW * metrics->bubbleMaxWidthRatio;
    if (maxBubbleW < metrics->bubbleMinWidth) maxBubbleW = metrics->bubbleMinWidth;
    if (maxBubbleW > 560.0) maxBubbleW = 560.0;
    if (maxBubbleW > maxAllowedByRow) maxBubbleW = maxAllowedByRow;

    const CGFloat padH = metrics->bubblePaddingH;
    const CGFloat padV = metrics->bubblePaddingV;
    const CGFloat maxContentW = MAX(40.0, maxBubbleW - padH * 2.0);

    // Inline metadata (pin + star + "Edited " + timestamp + delivery ticks for outgoing)
    NSString *timeStr = WAFormatMessageTimeMs(message.timestampMs);
    NSString *metaStr = message.edited ? [NSString stringWithFormat:@"Edited %@", timeStr] : timeStr;
    CGFloat metaTextW = [self measureSingleLineWidth:metaStr style:typo->messageMeta];
    CGFloat badgeSpace = (message.pinnedInChat ? 13.0 : 0.0) + (message.starred ? 13.0 : 0.0);
    const CGFloat tickSpace = message.fromMe ? 18.0 : 0.0;
    const CGFloat metaW = ceil(badgeSpace + metaTextW) + tickSpace;
    const CGFloat metaH = 14.0;

    CGFloat contentW = metaW;

    // Sender header for incoming group messages
    BOOL showSenderBlock = (showSender && !message.fromMe);
    if (showSenderBlock) {
        layout.showSenderName = YES;
        NSString *senderLabel = message.senderName.length ? message.senderName : WAFormatPhoneFromJID(message.senderJID);
        CGFloat sw = [self measureSingleLineWidth:senderLabel style:typo->senderName];
        contentW = MAX(contentW, MIN(ceil(sw), maxContentW));
    }

    // Forwarded label
    BOOL showForwardedBlock = (message.forwarded && message.kind != WAMessageKindRevoked);
    if (showForwardedBlock) {
        layout.showForwarded = YES;
        CGFloat fw = 15.0 + [self measureSingleLineWidth:@"Forwarded" style:typo->messageMeta];
        contentW = MAX(contentW, MIN(ceil(fw), maxContentW));
    }

    // Quoted reply block
    BOOL hasReply = (message.replyToID.length > 0 || message.replyPreview.length > 0);
    if (hasReply) {
        layout.hasReply = YES;
        CGFloat rSenderW = [self measureSingleLineWidth:(message.replySenderName ?: @"") style:typo->senderName];
        CGFloat rPrevW = [self measureSingleLineWidth:(message.replyPreview ?: @"") style:typo->preview];
        CGFloat desiredReplyW = MAX(MAX(rSenderW, rPrevW) + 20.0, 180.0);
        contentW = MAX(contentW, MIN(ceil(desiredReplyW), maxContentW));
    }

    // Media / Rich Card area
    BOOL hasMedia = (message.kind == WAMessageKindImage || message.kind == WAMessageKindVideo ||
                     message.kind == WAMessageKindSticker || message.kind == WAMessageKindAudio ||
                     message.kind == WAMessageKindPTT || message.kind == WAMessageKindDocument ||
                     message.kind == WAMessageKindContact || message.kind == WAMessageKindLocation ||
                     message.kind == WAMessageKindPoll);
    CGFloat mediaW = 0.0, mediaH = 0.0;
    if (hasMedia) {
        layout.hasMedia = YES;
        switch (message.kind) {
            case WAMessageKindImage:
            case WAMessageKindVideo: {
                CGFloat minImgW = MIN(240.0, maxContentW), maxImgW = MIN(320.0, maxContentW);
                if (message.media && message.media.width > 0 && message.media.height > 0) {
                    CGFloat aspect = (CGFloat)message.media.width / (CGFloat)message.media.height;
                    CGFloat w = maxImgW, h = w / aspect;
                    if (h > 280.0) { h = 280.0; w = h * aspect; }
                    if (h < 120.0) h = 120.0;
                    mediaW = floor(MIN(maxImgW, MAX(minImgW, w)));
                    mediaH = floor(h);
                } else {
                    mediaW = MIN(260.0, maxImgW); mediaH = 190.0;
                }
                break;
            }
            case WAMessageKindSticker: mediaW = MIN(150.0, maxContentW); mediaH = mediaW; break;
            case WAMessageKindAudio:
            case WAMessageKindPTT: mediaW = MIN(250.0, maxContentW); mediaH = 48.0; break;
            case WAMessageKindDocument: mediaW = MIN(260.0, maxContentW); mediaH = 54.0; break;
            case WAMessageKindContact: mediaW = MIN(264.0, maxContentW); mediaH = 98.0; break;
            case WAMessageKindLocation: mediaW = MIN(264.0, maxContentW); mediaH = 154.0; break;
            case WAMessageKindPoll: {
                WAPollPayload *poll = WAParsePollFromExtraJSON(message.extraJSON);
                NSUInteger optCount = MIN((NSUInteger)6, MAX((NSUInteger)1, poll ? poll.options.count : 0));
                mediaW = MIN(272.0, maxContentW);
                mediaH = 44.0 + (CGFloat)optCount * 30.0 + 4.0;
                break;
            }
            default: break;
        }
        contentW = MAX(contentW, mediaW);
    }

    // Link preview card inside rich ExtendedTextMessage
    BOOL hasLinkPreview = NO;
    CGFloat linkPreviewH = 0.0;
    if (!hasMedia && message.kind == WAMessageKindText && message.extraJSON.length) {
        WALinkPreviewPayload *lp = WAParseLinkPreviewFromExtraJSON(message.extraJSON);
        if (lp && (lp.title.length || lp.descriptionText.length)) {
            hasLinkPreview = YES;
            layout.hasLinkPreview = YES;
            linkPreviewH = 66.0;
            contentW = MAX(contentW, MIN(276.0, maxContentW));
        }
    }

    // Text body (message text, media caption, or revoked placeholder)
    NSString *bodyText = nil;
    BOOL bodyItalic = NO;
    if (message.kind == WAMessageKindRevoked) { bodyText = @"This message was deleted"; bodyItalic = YES; }
    else if (message.kind == WAMessageKindContact || message.kind == WAMessageKindLocation ||
             message.kind == WAMessageKindPoll) {
        bodyText = message.caption;
    } else {
        bodyText = hasMedia ? message.caption : message.text;
    }

    // Flush edge-to-edge media framing for photo/video bubbles (official WhatsApp macOS style).
    BOOL flushVisualMedia = ((message.kind == WAMessageKindImage || message.kind == WAMessageKindVideo) &&
                             !showSenderBlock && !showForwardedBlock && !hasReply);
    BOOL metaOverMedia = (flushVisualMedia && bodyText.length == 0);
    layout.metaOverMedia = metaOverMedia;

    CGFloat textW = 0.0, textH = 0.0, lastLineW = 0.0;
    BOOL lastLineRTL = NO, metaInline = NO;
    const CGFloat inlineMetaGap = 10.0;

    if (bodyText.length > 0) {
        textH = [self _measureTextBlock:bodyText style:typo->messageBody italic:bodyItalic maxWidth:maxContentW
                           outMeasuredW:&textW outLastLineW:&lastLineW outLastLineRTL:&lastLineRTL];
        if (!lastLineRTL && lastLineW + inlineMetaGap + metaW <= maxContentW) {
            metaInline = YES;
            contentW = MAX(contentW, MIN(ceil(MAX(textW, lastLineW + inlineMetaGap + metaW)), maxContentW));
        } else {
            contentW = MAX(contentW, textW);
        }
    }

    CGFloat effPadH = flushVisualMedia ? 3.0 : padH;
    CGFloat effPadV = flushVisualMedia ? 3.0 : padV;
    CGFloat bubbleW = MAX(metrics->bubbleMinWidth, MIN(maxBubbleW, ceil(contentW) + effPadH * 2.0));
    if (flushVisualMedia && bodyText.length > 0) {
        bubbleW = MAX(bubbleW, MIN(maxBubbleW, ceil(MAX(mediaW, textW)) + padH * 2.0));
    }
    CGFloat innerW = bubbleW - padH * 2.0;
    CGFloat bx = message.fromMe ? floor(clampedRowW - sideMargin - bubbleW) : leftEdge;
    CGFloat by = y;
    CGFloat curY = effPadV;

    if (isGroupChat && !message.fromMe && isFirstInGroup) {
        layout.showAvatar = YES;
        layout.avatarRect = CGRectMake(sideMargin, by, groupAvatarSize, groupAvatarSize);
    }

    if (showSenderBlock) {
        layout.senderRect = CGRectMake(bx + padH, by + curY, innerW, 18.0);
        curY += 21.0;
    }

    if (showForwardedBlock) { layout.forwardedRect = CGRectMake(bx + padH, by + curY, innerW, 15.0); curY += 17.0; }
    if (hasReply) { layout.replyRect = CGRectMake(bx + padH, by + curY, innerW, 42.0); curY += 48.0; }
    if (hasLinkPreview) {
        layout.linkPreviewRect = CGRectMake(bx + padH, by + curY, innerW, linkPreviewH);
        curY += linkPreviewH + 6.0;
    }

    if (hasMedia) {
        if (flushVisualMedia) {
            CGFloat fw = bubbleW - effPadH * 2.0;
            layout.mediaRect = CGRectMake(bx + effPadH, by + curY, fw, mediaH);
            curY += mediaH + (bodyText.length > 0 ? 6.0 : 0.0);
        } else {
            CGFloat drawMediaW = (message.kind == WAMessageKindAudio || message.kind == WAMessageKindPTT ||
                                  message.kind == WAMessageKindDocument || message.kind == WAMessageKindContact ||
                                  message.kind == WAMessageKindLocation || message.kind == WAMessageKindPoll)
                ? innerW : MIN(mediaW, innerW);
            CGFloat mx = bx + padH + ((message.kind == WAMessageKindSticker && innerW > drawMediaW)
                                      ? floor((innerW - drawMediaW) * 0.5) : 0.0);
            layout.mediaRect = CGRectMake(mx, by + curY, drawMediaW, mediaH);
            curY += mediaH + (bodyText.length > 0 ? 6.0 : 4.0);
        }
    }

    if (bodyText.length > 0) {
        layout.textRect = CGRectMake(bx + padH, by + curY, innerW, textH);
        if (metaInline) {
            layout.metaRect = CGRectMake(bx + bubbleW - padH - metaW, by + curY + MAX(0.0, textH - metaH), metaW, metaH);
            curY += textH;
        } else {
            curY += textH + 2.0;
            layout.metaRect = CGRectMake(bx + bubbleW - padH - metaW, by + curY, metaW, metaH);
            curY += metaH;
        }
    } else if (metaOverMedia) {
        CGFloat pillPad = 6.0;
        layout.metaRect = CGRectMake(CGRectGetMaxX(layout.mediaRect) - metaW - pillPad,
                                     CGRectGetMaxY(layout.mediaRect) - metaH - pillPad,
                                     metaW, metaH);
    } else {
        layout.metaRect = CGRectMake(bx + bubbleW - padH - metaW, by + curY, metaW, metaH);
        curY += metaH;
    }

    CGFloat bottomPad = (flushVisualMedia && bodyText.length > 0) ? padV : effPadV;
    layout.bubbleRect = CGRectMake(bx, by, bubbleW, ceil(curY + bottomPad));
    CGFloat bottomEdge = CGRectGetMaxY(layout.bubbleRect);

    // Optional reactions pill strip overlapping bottom edge of bubble by 6pt
    if (message.reactions.count > 0) {
        NSMutableArray<NSString *> *order = [NSMutableArray arrayWithCapacity:message.reactions.count];
        NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionaryWithCapacity:message.reactions.count];
        for (WAReaction *r in message.reactions) {
            if (!r.emoji.length) continue;
            NSNumber *c = counts[r.emoji];
            if (!c) { [order addObject:r.emoji]; counts[r.emoji] = @1; }
            else counts[r.emoji] = @(c.integerValue + 1);
        }
        if (order.count > 0) {
            layout.hasReactions = YES;
            CGFloat totalReactW = 4.0 * (CGFloat)(order.count - 1);
            for (NSString *emoji in order) {
                NSInteger cnt = counts[emoji].integerValue;
                NSString *label = (cnt > 1) ? [NSString stringWithFormat:@"%@ %ld", emoji, (long)cnt] : emoji;
                totalReactW += MAX(26.0, ceil([self measureSingleLineWidth:label style:typo->pill]) + 14.0);
            }
            CGFloat reactW = MIN(MAX(26.0, totalReactW), clampedRowW - leftEdge - sideMargin);
            CGFloat reactX = message.fromMe ? (CGRectGetMaxX(layout.bubbleRect) - reactW - 8.0) : (CGRectGetMinX(layout.bubbleRect) + 8.0);
            reactX = MIN(MAX(reactX, leftEdge), clampedRowW - sideMargin - reactW);
            layout.reactionsRect = CGRectMake(floor(reactX), floor(CGRectGetMaxY(layout.bubbleRect) - 6.0), ceil(reactW), 22.0);
            bottomEdge = CGRectGetMaxY(layout.reactionsRect);
        }
    }

    layout.totalHeight = ceil(bottomEdge + bottomGap);
    os_unfair_lock_lock(&_cacheLock);
    [self _lruInsertLocked:[[WALayoutCacheNode alloc] initWithKey:cacheKey layout:layout]];
    os_unfair_lock_unlock(&_cacheLock);
    return layout;
}

#pragma mark - Pure CoreText Drawing

- (void)drawWrappedText:(NSString *)text inContext:(CGContextRef)ctx rect:(CGRect)rect
                  style:(WATextStyle)style color:(CGColorRef)color {
    [self drawWrappedText:text inContext:ctx rect:rect style:style italic:NO alignment:NSTextAlignmentNatural color:color linkColor:NULL];
}

- (void)drawWrappedText:(NSString *)text inContext:(CGContextRef)ctx rect:(CGRect)rect
                  style:(WATextStyle)style italic:(BOOL)italic color:(CGColorRef)color {
    [self drawWrappedText:text inContext:ctx rect:rect style:style italic:italic alignment:NSTextAlignmentNatural color:color linkColor:NULL];
}

- (void)drawWrappedText:(NSString *)text inContext:(CGContextRef)ctx rect:(CGRect)rect
                  style:(WATextStyle)style italic:(BOOL)italic alignment:(NSTextAlignment)alignment color:(CGColorRef)color {
    [self drawWrappedText:text inContext:ctx rect:rect style:style italic:italic alignment:alignment color:color linkColor:NULL];
}

- (void)drawWrappedText:(NSString *)text inContext:(CGContextRef)ctx rect:(CGRect)rect
                  style:(WATextStyle)style italic:(BOOL)italic alignment:(NSTextAlignment)alignment
                  color:(CGColorRef)color linkColor:(CGColorRef _Nullable)linkColor {
    if (!text.length || !ctx || !color || rect.size.width <= 0.0 || rect.size.height <= 0.0) return;

    CFAttributedStringRef baseAttr = [self _createAttributedString:text style:style italic:italic
                                                             color:color wrapped:YES alignment:alignment];
    if (!baseAttr) return;
    CFAttributedStringRef drawAttr = baseAttr;
    if (linkColor) {
        NSArray<WADetectedLink *> *links = WADetectLinksInText(text);
        if (links.count > 0) {
            CFMutableAttributedStringRef mut = CFAttributedStringCreateMutableCopy(kCFAllocatorDefault, 0, baseAttr);
            if (mut) {
                int32_t ul = kCTUnderlineStyleSingle;
                CFNumberRef ulNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &ul);
                for (WADetectedLink *lnk in links) {
                    CFRange r = CFRangeMake((CFIndex)lnk.range.location, (CFIndex)lnk.range.length);
                    CFAttributedStringSetAttribute(mut, r, kCTForegroundColorAttributeName, linkColor);
                    CFAttributedStringSetAttribute(mut, r, kCTUnderlineColorAttributeName, linkColor);
                    if (ulNum) CFAttributedStringSetAttribute(mut, r, kCTUnderlineStyleAttributeName, ulNum);
                }
                if (ulNum) CFRelease(ulNum);
                CFRelease(baseAttr);
                drawAttr = mut;
            }
        }
    }

    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString(drawAttr);
    CFRelease(drawAttr);
    if (!framesetter) return;

    BOOL flipped = MCContextIsFlipped(ctx);
    CGContextSaveGState(ctx);
    CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
    CGRect frameRect;
    if (flipped) {
        CGContextTranslateCTM(ctx, rect.origin.x, rect.origin.y + rect.size.height);
        CGContextScaleCTM(ctx, 1.0, -1.0);
        // Slight bottom slack prevents subpixel rounding from dropping the last line.
        CGContextClipToRect(ctx, CGRectMake(0.0, -2.0, rect.size.width, rect.size.height + 4.0));
        frameRect = CGRectMake(0.0, -4.0, rect.size.width, rect.size.height + 4.0);
    } else {
        CGContextClipToRect(ctx, CGRectInset(rect, 0.0, -2.0));
        frameRect = CGRectMake(rect.origin.x, rect.origin.y - 4.0, rect.size.width, rect.size.height + 4.0);
    }
    CGPathRef path = CGPathCreateWithRect(frameRect, NULL);
    CTFrameRef frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, NULL);
    if (frame) { CTFrameDraw(frame, ctx); CFRelease(frame); }
    CGPathRelease(path);
    CGContextRestoreGState(ctx);
    CFRelease(framesetter);
}

- (nullable NSURL *)linkURLAtPoint:(CGPoint)point inText:(NSString *)text rect:(CGRect)rect style:(WATextStyle)style {
    if (!text.length || !CGRectContainsPoint(rect, point)) return nil;
    NSArray<WADetectedLink *> *links = WADetectLinksInText(text);
    if (links.count == 0) return nil;

    CFAttributedStringRef attrStr = [self _createAttributedString:text style:style italic:NO color:NULL wrapped:YES alignment:NSTextAlignmentNatural];
    if (!attrStr) return nil;
    CTFramesetterRef fs = CTFramesetterCreateWithAttributedString(attrStr);
    CFRelease(attrStr);
    if (!fs) return nil;

    CGRect frameRect = CGRectMake(0.0, -4.0, rect.size.width, rect.size.height + 4.0);
    CGPathRef path = CGPathCreateWithRect(frameRect, NULL);
    CTFrameRef frame = path ? CTFramesetterCreateFrame(fs, CFRangeMake(0, 0), path, NULL) : NULL;
    NSURL *hitURL = nil;
    if (frame) {
        CGFloat localX = point.x - rect.origin.x;
        CGFloat localY = (rect.origin.y + rect.size.height) - point.y;
        CFArrayRef lines = CTFrameGetLines(frame);
        CFIndex count = lines ? CFArrayGetCount(lines) : 0;
        if (count > 0) {
            CGPoint stackOrig[64];
            CGPoint *origins = (count <= 64) ? stackOrig : (CGPoint *)malloc((size_t)count * sizeof(CGPoint));
            if (origins) {
                CTFrameGetLineOrigins(frame, CFRangeMake(0, count), origins);
                for (CFIndex li = 0; li < count && !hitURL; li++) {
                    CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, li);
                    CGFloat asc = 0.0, desc = 0.0, lead = 0.0;
                    (void)CTLineGetTypographicBounds(line, &asc, &desc, &lead);
                    CGFloat baseY = origins[li].y + frameRect.origin.y;
                    CGFloat lineX = origins[li].x + frameRect.origin.x;
                    if (localY < baseY - desc - 2.0 || localY > baseY + asc + 2.0) continue;
                    CFRange lr = CTLineGetStringRange(line);
                    NSRange lineNS = NSMakeRange((NSUInteger)lr.location, (NSUInteger)lr.length);
                    for (WADetectedLink *lnk in links) {
                        NSRange inter = NSIntersectionRange(lineNS, lnk.range);
                        if (inter.length == 0) continue;
                        CGFloat x0 = CTLineGetOffsetForStringIndex(line, (CFIndex)inter.location, NULL);
                        CGFloat x1 = CTLineGetOffsetForStringIndex(line, (CFIndex)NSMaxRange(inter), NULL);
                        if (localX >= lineX + MIN(x0, x1) - 1.5 && localX <= lineX + MAX(x0, x1) + 1.5) {
                            hitURL = [NSURL URLWithString:lnk.urlString];
                            break;
                        }
                    }
                }
                if (origins != stackOrig) free(origins);
            }
        }
        CFRelease(frame);
    }
    if (path) CGPathRelease(path);
    CFRelease(fs);
    return hitURL;
}

- (void)drawSingleLineText:(NSString *)text inContext:(CGContextRef)ctx rect:(CGRect)rect
                     style:(WATextStyle)style color:(CGColorRef)color alignment:(NSTextAlignment)alignment {
    if (!text.length || !ctx || !color || rect.size.width <= 0.0 || rect.size.height <= 0.0) return;

    NSString *single = WASanitizeSingleLine(text);
    CFAttributedStringRef attrStr = [self _createAttributedString:single style:style italic:NO color:color wrapped:NO];
    if (!attrStr) return;

    CTLineRef line = CTLineCreateWithAttributedString(attrStr);
    CFRelease(attrStr);
    if (!line) return;

    CGFloat ascent = 0.0, descent = 0.0, leading = 0.0;
    double lineWidth = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);

    if (lineWidth > (double)rect.size.width + 0.5) {
        CFAttributedStringRef ellipAttr = [self _createAttributedString:@"…" style:style italic:NO color:color wrapped:NO];
        if (ellipAttr) {
            CTLineRef token = CTLineCreateWithAttributedString(ellipAttr);
            CFRelease(ellipAttr);
            if (token) {
                CTLineRef truncated = CTLineCreateTruncatedLine(line, (double)rect.size.width, kCTLineTruncationEnd, token);
                CFRelease(token);
                if (truncated) {
                    CFRelease(line);
                    line = truncated;
                    lineWidth = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
                }
            }
        }
    }

    CGFloat drawX = 0.0;
    if (alignment == NSTextAlignmentCenter) {
        drawX = MAX(0.0, (rect.size.width - (CGFloat)lineWidth) * 0.5);
    } else if (alignment == NSTextAlignmentRight) {
        drawX = MAX(0.0, rect.size.width - (CGFloat)lineWidth);
    }
    CGFloat drawY = floor((rect.size.height - (ascent + descent)) * 0.5 + descent);

    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx, rect);
    CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
    if (MCContextIsFlipped(ctx)) {
        CGContextTranslateCTM(ctx, rect.origin.x, rect.origin.y + rect.size.height);
        CGContextScaleCTM(ctx, 1.0, -1.0);
        CGContextSetTextPosition(ctx, drawX, drawY);
    } else {
        CGContextSetTextPosition(ctx, rect.origin.x + drawX, rect.origin.y + drawY);
    }
    CTLineDraw(line, ctx);
    CGContextRestoreGState(ctx);
    CFRelease(line);
}

- (CGFloat)measureSingleLineWidth:(NSString *)text style:(WATextStyle)style {
    if (!text.length) return 0.0;
    CFAttributedStringRef attrStr = [self _createAttributedString:WASanitizeSingleLine(text) style:style italic:NO color:NULL wrapped:NO];
    if (!attrStr) return 0.0;
    CTLineRef line = CTLineCreateWithAttributedString(attrStr);
    CFRelease(attrStr);
    if (!line) return 0.0;
    double w = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    CFRelease(line);
    return (CGFloat)w;
}

@end
