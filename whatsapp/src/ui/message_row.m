// Reusable CoreGraphics/CoreText message row view with grouping, avatars, rich cards, animated stickers, and hover bar.
#import "ui/message_row.h"

#import <ImageIO/ImageIO.h>

#import "mc_image.h"
#import "mc_view.h"
#import "ui/icons.h"
#import "ui/theme.h"

#include <math.h>

static NSString *WAFormatDurationSeconds(int32_t seconds) {
    if (seconds < 0) seconds = 0;
    return [NSString stringWithFormat:@"%d:%02d", seconds / 60, seconds % 60];
}

static NSString *WAFormatByteSize(uint64_t bytes) {
    if (bytes == 0) return @"";
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", (unsigned long long)bytes];
    double kb = (double)bytes / 1024.0;
    if (kb < 1024.0) return [NSString stringWithFormat:@"%.0f KB", kb];
    double mb = kb / 1024.0;
    if (mb < 1024.0) return [NSString stringWithFormat:@"%.1f MB", mb];
    return [NSString stringWithFormat:@"%.2f GB", mb / 1024.0];
}

static NSString *WAFormatPlaybackRate(float rate) {
    if (rate >= 1.75f) return @"2x";
    if (rate >= 1.25f) return @"1.5x";
    return @"1x";
}

static uint32_t WAMessageHash(NSString * _Nullable str) {
    uint32_t h = 2166136261u;
    const char *s = str.UTF8String;
    if (s) {
        while (*s) {
            h ^= (uint8_t)(*s++);
            h *= 16777619u;
        }
    }
    return h;
}

static void WADrawRoundedBox(CGContextRef ctx, CGRect rect, CGFloat radius,
                             WAColorToken fill, BOOL drawBorder, WAColorToken border, CGFloat borderWidth) {
    if (rect.size.width <= 0.0 || rect.size.height <= 0.0) return;
    CGColorRef fillCG = WAColorCreateCG(fill);
    MCFillRoundedRect(ctx, rect, radius, fillCG);
    CGColorRelease(fillCG);
    if (drawBorder && borderWidth > 0.0) {
        CGColorRef strokeCG = WAColorCreateCG(border);
        MCStrokeRoundedRect(ctx, rect, radius, borderWidth, strokeCG);
        CGColorRelease(strokeCG);
    }
}

static void WAAddBubblePath(CGContextRef ctx, CGRect r, CGFloat rad, BOOL fromMe, BOOL isFirstInGroup) {
    CGFloat maxR = MIN(r.size.width * 0.5, r.size.height * 0.5);
    CGFloat cr = MIN(rad, maxR);
    CGFloat sharpR = MIN(4.0, maxR);
    // Authentic macOS WhatsApp bubble corners: 12pt rounded with crisp 4pt top-outer corner on burst leader.
    CGFloat tl = (!fromMe && isFirstInGroup) ? sharpR : cr;
    CGFloat tr = (fromMe && isFirstInGroup) ? sharpR : cr;
    MCAddRoundedRectCornersPath(ctx, r, tl, tr, cr, cr);
}

static void WADrawBubbleBox(CGContextRef ctx, CGRect rect, CGFloat radius,
                            BOOL fromMe, BOOL isFirstInGroup, WAColorToken fill) {
    if (rect.size.width <= 0.0 || rect.size.height <= 0.0) return;
    CGColorRef fillCG = WAColorCreateCG(fill);
    CGContextSaveGState(ctx);
    CGContextSetFillColorWithColor(ctx, fillCG);
    CGContextBeginPath(ctx);
    WAAddBubblePath(ctx, rect, radius, fromMe, isFirstInGroup);
    CGContextFillPath(ctx);
    CGContextRestoreGState(ctx);
    CGColorRelease(fillCG);
}

#pragma mark - WAMessageHoverBarView

@interface WAMessageHoverBarView : MCDrawnView
@property (nonatomic, copy, nullable) void (^onReact)(NSView *anchorView);
@property (nonatomic, copy, nullable) void (^onMenu)(NSView *anchorView);
@end

@implementation WAMessageHoverBarView {
    NSInteger _hoveredPart; // -1 none, 0 react, 1 menu
    NSTrackingArea *_trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _hoveredPart = -1;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    NSTrackingAreaOptions opts = NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved |
                                 NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect;
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:opts owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (NSInteger)_partAtPoint:(NSPoint)pt {
    return NSPointInRect(pt, self.bounds) ? ((pt.x < self.bounds.size.width * 0.5) ? 0 : 1) : -1;
}

- (void)mouseMoved:(NSEvent *)event {
    NSInteger next = [self _partAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (_hoveredPart != next) { _hoveredPart = next; [self setNeedsDisplay:YES]; }
}

- (void)mouseExited:(NSEvent *)event {
    if (_hoveredPart != -1) { _hoveredPart = -1; [self setNeedsDisplay:YES]; }
}

- (void)mouseDown:(NSEvent *)event {
    NSInteger part = [self _partAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (part == 0 && _onReact) _onReact(self);
    else if (part == 1 && _onMenu) _onMenu(self);
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    CGRect b = self.bounds;
    WADrawRoundedBox(ctx, CGRectInset(b, 0.5, 0.5), (b.size.height - 1.0) * 0.5,
                     pal->bgHoverAction, YES, pal->bubbleBorder, 0.75);
    CGFloat halfW = floor(b.size.width * 0.5);
    CGRect leftSlot = CGRectMake(2.0, 2.0, halfW - 3.0, b.size.height - 4.0);
    CGRect rightSlot = CGRectMake(halfW + 1.0, 2.0, b.size.width - halfW - 3.0, b.size.height - 4.0);
    WAColorToken hoverBg = WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.12 : 0.08);
    if (_hoveredPart == 0) WADrawRoundedBox(ctx, leftSlot, leftSlot.size.height * 0.5, hoverBg, NO, pal->bubbleBorder, 0.0);
    else if (_hoveredPart == 1) WADrawRoundedBox(ctx, rightSlot, rightSlot.size.height * 0.5, hoverBg, NO, pal->bubbleBorder, 0.0);

    CGColorRef idle = WAColorCreateCG(pal->textSecondary), active = WAColorCreateCG(pal->textPrimary);
    WADrawIcon(ctx, WAIconSmile, CGRectInset(leftSlot, 4.5, 4.0), _hoveredPart == 0 ? active : idle);
    WADrawIcon(ctx, WAIconChevronDown, CGRectInset(rightSlot, 4.5, 4.0), _hoveredPart == 1 ? active : idle);
    CGColorRelease(idle);
    CGColorRelease(active);
}

@end

#pragma mark - WAMessageRowView

@implementation WAMessageRowView {
    WAMessage *_message;
    BOOL _showDateHeader, _showSenderName, _isFirstInGroup, _isLastInGroup, _isGroupChat;
    BOOL _isAudioActive, _isAudioPlaying;
    double _audioCurrentTime, _audioDuration;
    float _audioPlaybackRate;

    NSString *_mediaImagePath, *_mediaLoadFailedPath, *_senderAvatarPath;
    CGImageRef _mediaImage, _senderAvatarImage;
    BOOL _mediaLoadInFlight, _senderAvatarRequested, _hitRectsDirty, _mouseInside;
    BOOL _mediaIsThumbnailOnly;

    // Animated WebP sticker playback (bounded frames, active only while visible in window).
    NSString *_animatedStickerPath;
    NSArray<id> *_animatedFrames;
    NSArray<NSNumber *> *_animatedDelays;
    NSUInteger _animatedFrameIndex;
    NSTimer *_animatedTimer;

    WABubbleLayout _cachedLayout;
    CGFloat _cachedLayoutWidth;
    CGRect _mediaHitRect, _audioPlayRect, _audioWaveformRect, _audioRateRect;
    CGRect _contactPrimaryActionRect, _contactCopyActionRect;
    NSTrackingArea *_trackingArea;
    WAMessageHoverBarView *_hoverBar;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _isFirstInGroup = _isLastInGroup = _hitRectsDirty = YES;
    _audioPlaybackRate = 1.0f;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (WATextMeasureEngine *)_resolvedTextEngine { return _textEngine ?: [WATextMeasureEngine sharedEngine]; }

- (void)dealloc {
    [self _stopAnimatedStickerAndReleaseFrames:YES];
    if (_mediaImage) { CGImageRelease(_mediaImage); _mediaImage = NULL; }
    if (_senderAvatarImage) { CGImageRelease(_senderAvatarImage); _senderAvatarImage = NULL; }
}

- (void)_stopAnimatedStickerAndReleaseFrames:(BOOL)releaseFrames {
    if (_animatedTimer) {
        [_animatedTimer invalidate];
        _animatedTimer = nil;
    }
    if (releaseFrames) {
        _animatedFrames = nil;
        _animatedDelays = nil;
        _animatedStickerPath = nil;
        _animatedFrameIndex = 0;
    }
}

- (void)_scheduleNextAnimatedFrame {
    if (_animatedTimer) {
        [_animatedTimer invalidate];
        _animatedTimer = nil;
    }
    if (!self.window || self.hidden || _animatedFrames.count < 2) return;
    double delay = (_animatedFrameIndex < _animatedDelays.count)
        ? MAX(0.04, MIN(0.5, _animatedDelays[_animatedFrameIndex].doubleValue))
        : 0.08;
    __weak typeof(self) weakSelf = self;
    _animatedTimer = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        WAMessageRowView *s = weakSelf;
        if (!s || !s.window || s.hidden || s->_animatedFrames.count < 2) return;
        s->_animatedFrameIndex = (s->_animatedFrameIndex + 1) % s->_animatedFrames.count;
        CGImageRef nextImg = (__bridge CGImageRef)s->_animatedFrames[s->_animatedFrameIndex];
        if (nextImg) {
            if (s->_mediaImage) CGImageRelease(s->_mediaImage);
            s->_mediaImage = CGImageRetain(nextImg);
            [s setNeedsDisplay:YES];
        }
        [s _scheduleNextAnimatedFrame];
    }];
}

- (void)_loadAnimatedStickerIfNeeded:(NSString *)path {
    if (!path.length) {
        [self _stopAnimatedStickerAndReleaseFrames:YES];
        return;
    }
    if ([_animatedStickerPath isEqualToString:path] && _animatedFrames.count > 1) {
        if (self.window && !self.hidden && !_animatedTimer) {
            [self _scheduleNextAnimatedFrame];
        }
        return;
    }
    [self _stopAnimatedStickerAndReleaseFrames:YES];
    _animatedStickerPath = [path copy];
    NSString *expectedPath = _animatedStickerPath;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSURL *url = [NSURL fileURLWithPath:expectedPath];
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        if (!src) return;
        size_t count = CGImageSourceGetCount(src);
        if (count < 2) {
            CFRelease(src);
            return;
        }
        size_t maxFrames = MIN(count, (size_t)48);
        NSMutableArray<id> *frames = [NSMutableArray arrayWithCapacity:maxFrames];
        NSMutableArray<NSNumber *> *delays = [NSMutableArray arrayWithCapacity:maxFrames];
        NSDictionary *thumbOpts = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize : @220,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform : @YES,
        };
        for (size_t i = 0; i < maxFrames; i++) {
            CGImageRef frameImg = CGImageSourceCreateThumbnailAtIndex(src, i, (__bridge CFDictionaryRef)thumbOpts);
            if (!frameImg) continue;
            double delay = 0.08;
            CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, i, NULL);
            if (props) {
                NSDictionary *d = (__bridge NSDictionary *)props;
                NSDictionary *webp = d[(__bridge NSString *)kCGImagePropertyWebPDictionary]
                    ?: d[(__bridge NSString *)kCGImagePropertyGIFDictionary];
                NSNumber *unclamped = webp[@"UnclampedDelayTime"];
                NSNumber *clamped = webp[@"DelayTime"];
                double v = unclamped ? unclamped.doubleValue : (clamped ? clamped.doubleValue : 0.08);
                if (v >= 0.02 && v <= 2.0) delay = v;
                CFRelease(props);
            }
            [frames addObject:(__bridge_transfer id)frameImg];
            [delays addObject:@(delay)];
        }
        CFRelease(src);
        if (frames.count < 2) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            WAMessageRowView *s = weakSelf;
            if (!s || ![s->_animatedStickerPath isEqualToString:expectedPath]) return;
            s->_animatedFrames = frames;
            s->_animatedDelays = delays;
            s->_animatedFrameIndex = 0;
            if (s.window && !s.hidden) {
                [s _scheduleNextAnimatedFrame];
            }
        });
    });
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) {
        [self _stopAnimatedStickerAndReleaseFrames:NO];
    } else if (_animatedFrames.count > 1 && !self.hidden && !_animatedTimer) {
        [self _scheduleNextAnimatedFrame];
    }
}

- (void)releaseImages {
    [super releaseImages];
    [self _stopAnimatedStickerAndReleaseFrames:YES];
    if (_mediaImage) { CGImageRelease(_mediaImage); _mediaImage = NULL; }
    _mediaImagePath = _mediaLoadFailedPath = nil;
    _mediaLoadInFlight = NO;
    _mediaIsThumbnailOnly = NO;
    if (_senderAvatarImage) { CGImageRelease(_senderAvatarImage); _senderAvatarImage = NULL; }
    _senderAvatarRequested = NO;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self _stopAnimatedStickerAndReleaseFrames:YES];
    _message = nil;
    _showDateHeader = _showSenderName = _isGroupChat = _isAudioActive = _isAudioPlaying = _isAudioDownloading = _mediaLoadInFlight = _senderAvatarRequested = _mouseInside = _mediaIsThumbnailOnly = NO;
    _isFirstInGroup = _isLastInGroup = _hitRectsDirty = YES;
    _audioCurrentTime = _audioDuration = _cachedLayoutWidth = 0.0;
    _audioPlaybackRate = 1.0f;
    _mediaImagePath = _mediaLoadFailedPath = _senderAvatarPath = nil;
    memset(&_cachedLayout, 0, sizeof(_cachedLayout));
    _mediaHitRect = _audioPlayRect = _audioWaveformRect = _audioRateRect = CGRectZero;
    _contactPrimaryActionRect = _contactCopyActionRect = CGRectZero;
    if (_hoverBar) _hoverBar.hidden = YES;
    if (_mediaImage) { CGImageRelease(_mediaImage); _mediaImage = NULL; }
    if (_senderAvatarImage) { CGImageRelease(_senderAvatarImage); _senderAvatarImage = NULL; }
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
    [_hoverBar setNeedsDisplay:YES];
}

- (void)setFrameSize:(NSSize)newSize {
    BOOL widthChanged = fabs(newSize.width - self.bounds.size.width) >= 0.5;
    [super setFrameSize:newSize];
    if (widthChanged) {
        _hitRectsDirty = YES;
        if (_hoverBar && !_hoverBar.hidden) [self _syncHoverBar];
    }
}

- (void)setHovered:(BOOL)hovered { [super setHovered:hovered]; [self _syncHoverBar]; }
- (void)setIsAudioDownloading:(BOOL)v { if (_isAudioDownloading != v) { _isAudioDownloading = v; [self setNeedsDisplay:YES]; } }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    NSTrackingAreaOptions opts = NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect;
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:opts owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)mouseEntered:(NSEvent *)event { _mouseInside = YES; [self _syncHoverBar]; }
- (void)mouseExited:(NSEvent *)event { _mouseInside = NO; [self _syncHoverBar]; }

- (void)_syncHoverBar {
    BOOL show = (self.hovered || _mouseInside) &&
                _message != nil &&
                _message.kind != WAMessageKindSystem &&
                _message.kind != WAMessageKindRevoked &&
                self.bounds.size.width > 120.0;
    if (!show) {
        if (_hoverBar) _hoverBar.hidden = YES;
        return;
    }
    WABubbleLayout layout = [self _ensureLayoutAndHitRects];
    if (CGRectIsEmpty(layout.bubbleRect)) {
        if (_hoverBar) _hoverBar.hidden = YES;
        return;
    }
    if (!_hoverBar) {
        _hoverBar = [[WAMessageHoverBarView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 56.0, 26.0)];
        __weak typeof(self) weakSelf = self;
        _hoverBar.onReact = ^(NSView *anchor) {
            WAMessageRowView *s = weakSelf;
            if (!s || !s->_message) return;
            id<WAMessageRowDelegate> del = s.delegate;
            if ([del respondsToSelector:@selector(messageRow:didClickReactForMessage:fromView:)]) {
                [del messageRow:s didClickReactForMessage:s->_message fromView:anchor];
            }
        };
        _hoverBar.onMenu = ^(NSView *anchor) {
            WAMessageRowView *s = weakSelf;
            if (!s || !s->_message) return;
            NSPoint pt = NSMakePoint(CGRectGetMidX(anchor.frame), CGRectGetMaxY(anchor.frame) + 2.0);
            id<WAMessageRowDelegate> del = s.delegate;
            if ([del respondsToSelector:@selector(messageRow:didRequestContextMenuForMessage:atPoint:)]) {
                [del messageRow:s didRequestContextMenuForMessage:s->_message atPoint:pt];
            } else if ([del respondsToSelector:@selector(messageRow:contextMenuForMessage:)]) {
                NSMenu *menu = [del messageRow:s contextMenuForMessage:s->_message];
                if (menu) [menu popUpMenuPositioningItem:nil atLocation:pt inView:s];
            }
        };
        [self addSubview:_hoverBar];
    }

    const CGFloat barW = 56.0, barH = 26.0;
    CGFloat bx = _message.fromMe
        ? MAX(8.0, CGRectGetMinX(layout.bubbleRect) - barW - 6.0)
        : MIN(self.bounds.size.width - barW - 8.0, CGRectGetMaxX(layout.bubbleRect) + 6.0);
    CGFloat by = MAX(2.0, MIN(self.bounds.size.height - barH - 2.0, CGRectGetMinY(layout.bubbleRect) + 2.0));
    _hoverBar.frame = CGRectMake(floor(bx), floor(by), barW, barH);
    _hoverBar.hidden = NO;
}

- (nullable NSString *)_resolvedVisualImagePathForMessage:(WAMessage *)message outIsThumbnailOnly:(BOOL *)outThumbOnly {
    if (outThumbOnly) *outThumbOnly = NO;
    if (!message) return nil;
    NSString *thumbPath = message.effectiveThumbPath;
    if (message.kind == WAMessageKindImage || message.kind == WAMessageKindSticker) {
        if (message.media.localPath.length > 0) {
            return message.media.localPath;
        }
        if (thumbPath.length > 0) {
            if (outThumbOnly) *outThumbOnly = YES;
            return thumbPath;
        }
        return nil;
    }
    if (message.kind == WAMessageKindVideo || message.kind == WAMessageKindLocation) {
        if (thumbPath.length > 0) {
            if (outThumbOnly) *outThumbOnly = (message.kind == WAMessageKindVideo && message.media.localPath.length == 0);
            return thumbPath;
        }
        return nil;
    }
    if (message.kind == WAMessageKindText && message.extraJSON.length > 0 && thumbPath.length > 0) {
        if (outThumbOnly) *outThumbOnly = YES;
        return thumbPath;
    }
    return nil;
}

- (void)_loadVisualMediaIfNeeded:(WAMessage *)message {
    BOOL thumbOnly = NO;
    NSString *path = [self _resolvedVisualImagePathForMessage:message outIsThumbnailOnly:&thumbOnly];
    _mediaIsThumbnailOnly = thumbOnly;

    if (message.kind == WAMessageKindSticker && !thumbOnly && path.length > 0 &&
        (message.media.isAnimated || [path.lowercaseString hasSuffix:@".webp"])) {
        [self _loadAnimatedStickerIfNeeded:path];
    } else {
        [self _stopAnimatedStickerAndReleaseFrames:YES];
    }

    BOOL samePath = ((!_mediaImagePath.length && !path.length) ||
                     (_mediaImagePath && path && [_mediaImagePath isEqualToString:path]));
    if (samePath && (_mediaImage != NULL || _mediaLoadInFlight || !path.length)) return;
    if (_mediaImage) { CGImageRelease(_mediaImage); _mediaImage = NULL; }
    _mediaImagePath = [path copy];
    _mediaLoadInFlight = NO;
    _mediaLoadFailedPath = nil;
    if (!path.length) return;

    NSUInteger maxPx = (message.kind == WAMessageKindSticker) ? 256
                     : (message.kind == WAMessageKindText ? 140 : 560);
    MCImageCache *cache = [MCImageCache sharedCache];
    CGImageRef cached = [cache cachedImageForPath:path maxPixelSize:maxPx];
    if (cached) {
        _mediaImage = CGImageRetain(cached);
        return;
    }

    _mediaLoadInFlight = YES;
    __weak typeof(self) weakSelf = self;
    NSString *expectedPath = _mediaImagePath;
    [cache loadImageAtPath:expectedPath maxPixelSize:maxPx completion:^(CGImageRef _Nullable image) {
        WAMessageRowView *strongSelf = weakSelf;
        if (!strongSelf || ![strongSelf->_mediaImagePath isEqualToString:expectedPath]) return;
        strongSelf->_mediaLoadInFlight = NO;
        if (!image) {
            if (![NSFileManager.defaultManager fileExistsAtPath:expectedPath]) {
                strongSelf->_mediaLoadFailedPath = expectedPath;
            }
            return;
        }
        if (strongSelf->_mediaImage) CGImageRelease(strongSelf->_mediaImage);
        strongSelf->_mediaImage = CGImageRetain(image);
        [strongSelf setNeedsDisplay:YES];
    }];
}

- (void)_loadSenderAvatarAtPath:(nullable NSString *)path {
    BOOL same = ((!_senderAvatarPath.length && !path.length) ||
                 (_senderAvatarPath && path && [_senderAvatarPath isEqualToString:path]));
    if (same && (_senderAvatarImage != NULL || !path.length)) return;
    if (_senderAvatarImage) { CGImageRelease(_senderAvatarImage); _senderAvatarImage = NULL; }
    _senderAvatarPath = [path copy];
    _senderAvatarRequested = NO;
    if (!path.length) return;

    NSUInteger decodePx = WAThemeMetrics()->avatarDecodePx;
    MCImageCache *cache = [MCImageCache sharedCache];
    CGImageRef cached = [cache cachedImageForPath:path maxPixelSize:decodePx];
    if (cached) {
        _senderAvatarImage = CGImageRetain(cached);
        _senderAvatarRequested = YES;
        return;
    }
    _senderAvatarRequested = YES;
    __weak typeof(self) weakSelf = self;
    NSString *expectedPath = [path copy];
    [cache loadImageAtPath:expectedPath maxPixelSize:decodePx completion:^(CGImageRef _Nullable image) {
        WAMessageRowView *strongSelf = weakSelf;
        if (!strongSelf || !image || ![strongSelf->_senderAvatarPath isEqualToString:expectedPath]) return;
        if (strongSelf->_senderAvatarImage) CGImageRelease(strongSelf->_senderAvatarImage);
        strongSelf->_senderAvatarImage = CGImageRetain(image);
        [strongSelf setNeedsDisplay:YES];
    }];
}

- (WABubbleLayout)_ensureLayoutAndHitRects {
    CGFloat width = self.bounds.size.width;
    if (!_message || width <= 1.0) {
        _mediaHitRect = _audioPlayRect = _audioWaveformRect = _audioRateRect = CGRectZero;
        WABubbleLayout empty;
        memset(&empty, 0, sizeof(empty));
        return empty;
    }
    if (!_hitRectsDirty && fabs(_cachedLayoutWidth - width) < 0.5) return _cachedLayout;

    _cachedLayout = [[self _resolvedTextEngine] measureMessage:_message
                                                   maxRowWidth:width
                                                showDateHeader:_showDateHeader
                                                showSenderName:_showSenderName
                                                isFirstInGroup:_isFirstInGroup
                                                 isLastInGroup:_isLastInGroup
                                                   isGroupChat:_isGroupChat];
    _cachedLayoutWidth = width;
    _hitRectsDirty = NO;

    if (!_cachedLayout.hasMedia || CGRectIsEmpty(_cachedLayout.mediaRect)) {
        _mediaHitRect = _audioPlayRect = _audioWaveformRect = _audioRateRect = CGRectZero;
        return _cachedLayout;
    }

    CGRect mediaRect = _cachedLayout.mediaRect;
    if (_message.kind == WAMessageKindPTT || _message.kind == WAMessageKindAudio) {
        _mediaHitRect = CGRectZero;
        CGFloat playSize = 34.0;
        _audioPlayRect = CGRectMake(mediaRect.origin.x + 2.0,
                                    mediaRect.origin.y + floor((mediaRect.size.height - playSize) * 0.5),
                                    playSize, playSize);
        CGFloat waveX = CGRectGetMaxX(_audioPlayRect) + 10.0;
        if (_isAudioActive) {
            CGFloat rateW = 36.0, rateH = 20.0;
            _audioRateRect = CGRectMake(CGRectGetMaxX(mediaRect) - rateW - 2.0,
                                        mediaRect.origin.y + floor((mediaRect.size.height - rateH) * 0.5) - 4.0,
                                        rateW, rateH);
            CGFloat waveW = MAX(24.0, CGRectGetMinX(_audioRateRect) - 10.0 - waveX);
            _audioWaveformRect = CGRectMake(waveX, mediaRect.origin.y + 2.0, waveW, MAX(18.0, mediaRect.size.height - 18.0));
        } else {
            _audioRateRect = CGRectZero;
            CGFloat waveW = MAX(24.0, CGRectGetMaxX(mediaRect) - 4.0 - waveX);
            _audioWaveformRect = CGRectMake(waveX, mediaRect.origin.y + 2.0, waveW, MAX(18.0, mediaRect.size.height - 18.0));
        }
    } else {
        _mediaHitRect = mediaRect;
        _audioPlayRect = _audioWaveformRect = _audioRateRect = CGRectZero;
    }
    return _cachedLayout;
}

- (void)configureWithMessage:(WAMessage *)message showDateHeader:(BOOL)showDate showSenderName:(BOOL)showSender
               isAudioActive:(BOOL)isAudioActive isAudioPlaying:(BOOL)isAudioPlaying
            audioCurrentTime:(double)audioCurrentTime audioDuration:(double)audioDuration audioPlaybackRate:(float)audioPlaybackRate {
    [self configureWithMessage:message showDateHeader:showDate showSenderName:showSender
                isFirstInGroup:YES isLastInGroup:YES isGroupChat:NO senderAvatarPath:nil
                 isAudioActive:isAudioActive isAudioPlaying:isAudioPlaying
              audioCurrentTime:audioCurrentTime audioDuration:audioDuration audioPlaybackRate:audioPlaybackRate];
}

- (void)configureWithMessage:(WAMessage *)message showDateHeader:(BOOL)showDate showSenderName:(BOOL)showSender
              isFirstInGroup:(BOOL)isFirstInGroup isLastInGroup:(BOOL)isLastInGroup isGroupChat:(BOOL)isGroupChat
            senderAvatarPath:(nullable NSString *)senderAvatarPath isAudioActive:(BOOL)isAudioActive
              isAudioPlaying:(BOOL)isAudioPlaying audioCurrentTime:(double)audioCurrentTime
               audioDuration:(double)audioDuration audioPlaybackRate:(float)audioPlaybackRate {
    _message = message; _showDateHeader = showDate; _showSenderName = showSender;
    _isFirstInGroup = isFirstInGroup; _isLastInGroup = isLastInGroup; _isGroupChat = isGroupChat;
    _isAudioActive = isAudioActive; _isAudioPlaying = isAudioPlaying;
    _audioCurrentTime = audioCurrentTime; _audioDuration = audioDuration;
    _audioPlaybackRate = audioPlaybackRate > 0.1f ? audioPlaybackRate : 1.0f;
    _hitRectsDirty = YES;
    [self _loadVisualMediaIfNeeded:message];
    [self _loadSenderAvatarAtPath:(isGroupChat && !message.fromMe && isFirstInGroup) ? senderAvatarPath : nil];
    if (_hoverBar && !_hoverBar.hidden) [self _syncHoverBar];
    [self setNeedsDisplay:YES];
}

#pragma mark - Input & Context Menu

- (void)mouseDown:(NSEvent *)event {
    if (_message) {
        WABubbleLayout layout = [self _ensureLayoutAndHitRects];
        NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
        id<WAMessageRowDelegate> del = _delegate;
        if (layout.hasReply && _message.replyToID.length > 0 &&
            !CGRectIsEmpty(layout.replyRect) && CGRectContainsPoint(layout.replyRect, pt)) {
            if ([del respondsToSelector:@selector(messageRow:didClickReplyForMessage:)]) {
                [del messageRow:self didClickReplyForMessage:_message];
                return;
            }
        }
        if (layout.hasLinkPreview && !CGRectIsEmpty(layout.linkPreviewRect) &&
            CGRectContainsPoint(layout.linkPreviewRect, pt)) {
            WALinkPreviewPayload *lp = WAParseLinkPreviewFromExtraJSON(_message.extraJSON);
            NSString *urlStr = lp.url;
            if (!urlStr.length) {
                WADetectedLink *first = WADetectLinksInText(_message.text).firstObject;
                urlStr = first.urlString;
            }
            if (urlStr.length) {
                if ([del respondsToSelector:@selector(messageRow:didClickOpenURLString:)]) {
                    [del messageRow:self didClickOpenURLString:urlStr];
                } else {
                    NSURL *u = [NSURL URLWithString:urlStr];
                    if (u) [[NSWorkspace sharedWorkspace] openURL:u];
                }
                return;
            }
        }
        if (_message.kind == WAMessageKindContact && !CGRectIsEmpty(_mediaHitRect) &&
            CGRectContainsPoint(_mediaHitRect, pt)) {
            [self _handleContactCardClickAtPoint:pt];
            return;
        }
        if (_message.kind == WAMessageKindLocation && !CGRectIsEmpty(_mediaHitRect) &&
            CGRectContainsPoint(_mediaHitRect, pt)) {
            WALocationPayload *loc = WAParseLocationFromExtraJSON(_message.extraJSON);
            if (loc) {
                if ([del respondsToSelector:@selector(messageRow:didClickOpenLocationLatitude:longitude:label:)]) {
                    [del messageRow:self didClickOpenLocationLatitude:loc.latitude longitude:loc.longitude label:loc.name ?: loc.address];
                }
            }
            return;
        }
        if (_message.kind == WAMessageKindPoll && !CGRectIsEmpty(_mediaHitRect) &&
            CGRectContainsPoint(_mediaHitRect, pt)) {
            return;
        }
        if (_message.kind == WAMessageKindPTT || _message.kind == WAMessageKindAudio) {
            if (!CGRectIsEmpty(_audioPlayRect) && CGRectContainsPoint(_audioPlayRect, pt)) {
                [del messageRow:self didToggleAudioForMessage:_message]; return;
            }
            if (!CGRectIsEmpty(_audioRateRect) && CGRectContainsPoint(_audioRateRect, pt)) {
                [del messageRowDidCycleAudioRate:self]; return;
            }
            if (!CGRectIsEmpty(_audioWaveformRect) && CGRectContainsPoint(_audioWaveformRect, pt)) {
                double frac = (_audioWaveformRect.size.width > 1.0)
                    ? (double)((pt.x - _audioWaveformRect.origin.x) / _audioWaveformRect.size.width) : 0.0;
                [del messageRow:self didSeekAudioForMessage:_message fraction:MIN(1.0, MAX(0.0, frac))]; return;
            }
        } else if (!CGRectIsEmpty(_mediaHitRect) && CGRectContainsPoint(_mediaHitRect, pt)) {
            [del messageRow:self didClickMediaForMessage:_message]; return;
        }
        if (_message.kind != WAMessageKindSystem && _message.kind != WAMessageKindRevoked &&
            !CGRectIsEmpty(layout.textRect) && CGRectContainsPoint(layout.textRect, pt)) {
            NSString *body = layout.hasMedia ? _message.caption : _message.text;
            NSURL *url = [[self _resolvedTextEngine] linkURLAtPoint:pt inText:body rect:layout.textRect
                                                              style:WAThemeTypography()->messageBody];
            if (url) { [[NSWorkspace sharedWorkspace] openURL:url]; return; }
        }
    }
    [super mouseDown:event];
}

- (void)_handleContactCardClickAtPoint:(NSPoint)pt {
    NSArray<WASharedContactItem *> *contacts = WAParseSharedContactsFromExtraJSON(_message.extraJSON);
    if (!contacts.count) return;
    id<WAMessageRowDelegate> del = _delegate;

    if (contacts.count == 1) {
        WASharedContactItem *c = contacts.firstObject;
        if (!CGRectIsEmpty(_contactCopyActionRect) && CGRectContainsPoint(_contactCopyActionRect, pt)) {
            NSString *copyVal = c.primaryPhone.length ? c.primaryPhone : (c.email.length ? c.email : c.displayName);
            if (copyVal.length) {
                [NSPasteboard.generalPasteboard clearContents];
                [NSPasteboard.generalPasteboard setString:copyVal forType:NSPasteboardTypeString];
            }
            return;
        }
        NSString *phone = c.waid.length ? c.waid : c.primaryPhone;
        if (phone.length && [del respondsToSelector:@selector(messageRow:didClickStartChatWithPhone:)]) {
            [del messageRow:self didClickStartChatWithPhone:phone];
            return;
        }
    }

    // Multi-contact card (or single contact without WAID): present a crisp action menu for every shared contact.
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Shared Contacts"];
    for (WASharedContactItem *c in contacts) {
        NSString *phone = c.waid.length ? c.waid : c.primaryPhone;
        if (phone.length) {
            NSMenuItem *msgItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"Message %@ (%@)", c.displayName, phone]
                                                             action:@selector(_menuMessageSharedContact:)
                                                      keyEquivalent:@""];
            msgItem.target = self;
            msgItem.representedObject = phone;
            [menu addItem:msgItem];
        }
        NSString *copyVal = c.primaryPhone.length ? c.primaryPhone : (c.email.length ? c.email : c.displayName);
        if (copyVal.length) {
            NSMenuItem *copyItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"Copy %@", copyVal]
                                                              action:@selector(_menuCopySharedContact:)
                                                       keyEquivalent:@""];
            copyItem.target = self;
            copyItem.representedObject = copyVal;
            [menu addItem:copyItem];
        }
    }
    if (menu.numberOfItems > 0) {
        [menu popUpMenuPositioningItem:nil atLocation:pt inView:self];
    }
}

- (void)_menuMessageSharedContact:(NSMenuItem *)sender {
    NSString *phone = sender.representedObject;
    if (phone.length && [_delegate respondsToSelector:@selector(messageRow:didClickStartChatWithPhone:)]) {
        [_delegate messageRow:self didClickStartChatWithPhone:phone];
    }
}

- (void)_menuCopySharedContact:(NSMenuItem *)sender {
    NSString *val = sender.representedObject;
    if (val.length) {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:val forType:NSPasteboardTypeString];
    }
}

- (nullable NSMenu *)menuForEvent:(NSEvent *)event {
    if (_message && [_delegate respondsToSelector:@selector(messageRow:contextMenuForMessage:)]) {
        return [_delegate messageRow:self contextMenuForMessage:_message];
    }
    return [super menuForEvent:event];
}

#pragma mark - Drawing Helpers

- (void)_drawImageVideoStickerInContext:(CGContextRef)ctx rect:(CGRect)mediaRect
                                palette:(const WAColorPalette *)palette
                                   typo:(const WATypographyScale *)typo
                             textEngine:(WATextMeasureEngine *)textEngine {
    CGFloat radius = 8.0;
    if (_mediaImage) {
        CGContextSaveGState(ctx);
        MCAddRoundedRectPath(ctx, mediaRect, radius);
        CGContextClip(ctx);
        CGFloat imgW = (CGFloat)CGImageGetWidth(_mediaImage);
        CGFloat imgH = (CGFloat)CGImageGetHeight(_mediaImage);
        CGRect drawRect = mediaRect;
        if (imgW > 0.0 && imgH > 0.0) {
            CGFloat sx = mediaRect.size.width / imgW, sy = mediaRect.size.height / imgH;
            CGFloat sc = (_message.kind == WAMessageKindSticker) ? MIN(sx, sy) : MAX(sx, sy);
            CGFloat w = imgW * sc, h = imgH * sc;
            drawRect = CGRectMake(mediaRect.origin.x + (mediaRect.size.width - w) * 0.5,
                                  mediaRect.origin.y + (mediaRect.size.height - h) * 0.5, w, h);
        }
        CGContextTranslateCTM(ctx, CGRectGetMinX(drawRect), CGRectGetMaxY(drawRect));
        CGContextScaleCTM(ctx, 1.0, -1.0);
        CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, drawRect.size.width, drawRect.size.height), _mediaImage);
        CGContextRestoreGState(ctx);

        if (_message.kind == WAMessageKindVideo) {
            BOOL hasLocal = (_message.media.localPath.length > 0);
            if (!hasLocal) {
                NSString *sizeStr = WAFormatByteSize(_message.media.fileLength);
                NSString *label = sizeStr.length ? sizeStr : @"Video";
                WATextStyle pillStyle = typo->searchField;
                pillStyle.size = 12.0; pillStyle.weight = 0.25;
                CGFloat labelW = ceil([textEngine measureSingleLineWidth:label style:pillStyle]);
                CGFloat pillW = MIN(MAX(74.0, 44.0 + labelW), MAX(74.0, mediaRect.size.width - 24.0));
                CGRect pillRect = CGRectMake(floor(CGRectGetMidX(mediaRect) - pillW * 0.5),
                                             floor(CGRectGetMidY(mediaRect) - 18.0), pillW, 36.0);
                WADrawRoundedBox(ctx, pillRect, 18.0, WAColorHex(0x0B141A, 0.72), YES, WAColorHex(0xFFFFFF, 0.18), 0.75);
                CGColorRef whiteCG = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.96));
                WADrawIcon(ctx, WAIconDownload, CGRectMake(pillRect.origin.x + 12.0, floor(CGRectGetMidY(pillRect) - 8.0), 16.0, 16.0), whiteCG);
                [textEngine drawSingleLineText:label inContext:ctx
                                          rect:CGRectMake(pillRect.origin.x + 33.0, floor(CGRectGetMidY(pillRect) - 8.0),
                                                          MAX(0.0, pillRect.size.width - 43.0), 16.0)
                                         style:pillStyle color:whiteCG alignment:NSTextAlignmentLeft];
                CGColorRelease(whiteCG);
            } else {
                CGRect playCircle = CGRectMake(CGRectGetMidX(mediaRect) - 22.0, CGRectGetMidY(mediaRect) - 22.0, 44.0, 44.0);
                WADrawRoundedBox(ctx, playCircle, 22.0, WAColorHex(0x000000, 0.55), NO, palette->bubbleBorder, 0.0);
                CGColorRef whiteCG = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.96));
                WADrawIcon(ctx, WAIconPlay, CGRectInset(playCircle, 12.0, 12.0), whiteCG);
                CGColorRelease(whiteCG);
            }
            if (_message.media.durationSec > 0) {
                NSString *dur = WAFormatDurationSeconds(_message.media.durationSec);
                CGFloat durW = ceil([textEngine measureSingleLineWidth:dur style:typo->pill]) + 12.0;
                CGRect durPill = CGRectMake(mediaRect.origin.x + 8.0, CGRectGetMaxY(mediaRect) - 24.0, durW, 18.0);
                WADrawRoundedBox(ctx, durPill, 9.0, WAColorHex(0x000000, 0.55), NO, palette->bubbleBorder, 0.0);
                CGColorRef whiteCG = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.96));
                [textEngine drawSingleLineText:dur inContext:ctx
                                          rect:CGRectMake(durPill.origin.x, durPill.origin.y + 2.0, durPill.size.width, 14.0)
                                         style:typo->pill color:whiteCG alignment:NSTextAlignmentCenter];
                CGColorRelease(whiteCG);
            }
        } else if (_mediaIsThumbnailOnly && _message.kind == WAMessageKindImage &&
                   (_message.media.directPath.length > 0 || _message.media.fileLength > 0)) {
            NSString *sizeStr = WAFormatByteSize(_message.media.fileLength);
            NSString *label = sizeStr.length ? sizeStr : @"HD";
            WATextStyle pillStyle = typo->searchField;
            pillStyle.size = 12.0; pillStyle.weight = 0.25;
            CGFloat labelW = ceil([textEngine measureSingleLineWidth:label style:pillStyle]);
            CGFloat pillW = MIN(MAX(68.0, 42.0 + labelW), MAX(68.0, mediaRect.size.width - 24.0));
            CGRect pillRect = CGRectMake(floor(CGRectGetMidX(mediaRect) - pillW * 0.5),
                                         floor(CGRectGetMidY(mediaRect) - 18.0), pillW, 36.0);
            WADrawRoundedBox(ctx, pillRect, 18.0, WAColorHex(0x0B141A, 0.72), YES, WAColorHex(0xFFFFFF, 0.18), 0.75);
            CGColorRef whiteCG = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.96));
            WADrawIcon(ctx, WAIconDownload, CGRectMake(pillRect.origin.x + 12.0, floor(CGRectGetMidY(pillRect) - 8.0), 16.0, 16.0), whiteCG);
            [textEngine drawSingleLineText:label inContext:ctx
                                      rect:CGRectMake(pillRect.origin.x + 33.0, floor(CGRectGetMidY(pillRect) - 8.0),
                                                      MAX(0.0, pillRect.size.width - 43.0), 16.0)
                                     style:pillStyle color:whiteCG alignment:NSTextAlignmentLeft];
            CGColorRelease(whiteCG);
        }
        return;
    }

    if (_message.kind == WAMessageKindVideo && _message.media.localPath.length > 0) {
        WADrawRoundedBox(ctx, mediaRect, radius, WAColorHex(0x161717, 0.90), YES, palette->bubbleBorder, 0.75);
        CGRect playCircle = CGRectMake(floor(CGRectGetMidX(mediaRect) - 22.0), floor(CGRectGetMidY(mediaRect) - 28.0), 44.0, 44.0);
        WADrawRoundedBox(ctx, playCircle, 22.0, palette->accent, NO, palette->bubbleBorder, 0.0);
        CGColorRef whiteCG = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.98));
        WADrawIcon(ctx, WAIconPlay, CGRectInset(playCircle, 12.0, 12.0), whiteCG);
        NSString *label = (_message.media.durationSec > 0)
            ? [NSString stringWithFormat:@"Play video • %@", WAFormatDurationSeconds(_message.media.durationSec)]
            : @"Play video";
        [textEngine drawSingleLineText:label inContext:ctx
                                  rect:CGRectMake(mediaRect.origin.x + 10.0, CGRectGetMaxY(playCircle) + 8.0,
                                                  MAX(0.0, mediaRect.size.width - 20.0), 16.0)
                                 style:typo->messageMeta color:whiteCG alignment:NSTextAlignmentCenter];
        CGColorRelease(whiteCG);
        return;
    }

    WADrawRoundedBox(ctx, mediaRect, radius, palette->bgReplySurface, YES, palette->bubbleBorder, 0.75);
    BOOL downloadable = (_message.media.directPath.length > 0 || _message.media.fileLength > 0);
    if (!downloadable) {
        WAIconName fallbackIcon = (_message.kind == WAMessageKindVideo) ? WAIconVideo
            : (_message.kind == WAMessageKindSticker ? WAIconSticker : WAIconPhoto);
        CGColorRef mutedCG = WAColorCreateCG(palette->textSecondary);
        CGRect iconRect = CGRectMake(floor(CGRectGetMidX(mediaRect) - 14.0), floor(CGRectGetMidY(mediaRect) - 14.0), 28.0, 28.0);
        WADrawIcon(ctx, fallbackIcon, iconRect, mutedCG);
        CGColorRelease(mutedCG);
        return;
    }

    NSString *sizeStr = WAFormatByteSize(_message.media.fileLength);
    NSString *label = sizeStr.length ? sizeStr : (_message.kind == WAMessageKindVideo ? @"Video" : @"Download");
    WATextStyle pillStyle = typo->searchField;
    pillStyle.size = 12.5; pillStyle.weight = 0.23;
    CGFloat labelW = ceil([textEngine measureSingleLineWidth:label style:pillStyle]);
    const CGFloat iconSide = 16.0, iconGap = 7.0, padH = 15.0, pillH = 38.0;
    CGFloat pillW = MIN(MAX(76.0, padH * 2.0 + iconSide + iconGap + labelW), MAX(76.0, mediaRect.size.width - 24.0));
    CGRect pillRect = CGRectMake(floor(CGRectGetMidX(mediaRect) - pillW * 0.5), floor(CGRectGetMidY(mediaRect) - pillH * 0.5), pillW, pillH);
    WADrawRoundedBox(ctx, pillRect, pillH * 0.5, WAColorHex(0x0B141A, 0.74), YES, WAColorHex(0xFFFFFF, 0.16), 0.75);

    CGColorRef whiteCG = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.96));
    CGFloat startX = floor(CGRectGetMidX(pillRect) - MIN(pillW - padH * 2.0, iconSide + iconGap + labelW) * 0.5);
    CGRect dlIconRect = CGRectMake(startX, floor(CGRectGetMidY(pillRect) - iconSide * 0.5), iconSide, iconSide);
    WADrawIcon(ctx, WAIconDownload, dlIconRect, whiteCG);
    CGFloat tx = CGRectGetMaxX(dlIconRect) + iconGap;
    [textEngine drawSingleLineText:label inContext:ctx rect:CGRectMake(tx, floor(CGRectGetMidY(pillRect) - 8.5), MAX(0.0, CGRectGetMaxX(pillRect) - padH - tx), 17.0)
                             style:pillStyle color:whiteCG alignment:NSTextAlignmentLeft];
    CGColorRelease(whiteCG);
}

- (void)_drawAudioPTTInContext:(CGContextRef)ctx palette:(const WAColorPalette *)palette
                          typo:(const WATypographyScale *)typo textEngine:(WATextMeasureEngine *)textEngine {
    BOOL hasLocal = (_message.media.localPath.length > 0);
    if (!hasLocal && _isAudioDownloading) {
        WADrawRoundedBox(ctx, _audioPlayRect, _audioPlayRect.size.height * 0.5, palette->accentSubtle, NO, palette->accent, 0.0);
        CGColorRef accCG = WAColorCreateCG(palette->accent);
        CGContextSaveGState(ctx);
        CGContextSetStrokeColorWithColor(ctx, accCG); CGContextSetLineWidth(ctx, 2.0); CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextAddArc(ctx, CGRectGetMidX(_audioPlayRect), CGRectGetMidY(_audioPlayRect), _audioPlayRect.size.width * 0.5 - 3.0, -M_PI_2, M_PI * 0.85, 0);
        CGContextStrokePath(ctx);
        CGContextRestoreGState(ctx);
        WADrawIcon(ctx, WAIconClock, CGRectInset(_audioPlayRect, 10.0, 10.0), accCG);
        CGColorRelease(accCG);
    } else {
        WADrawRoundedBox(ctx, _audioPlayRect, _audioPlayRect.size.height * 0.5,
                         hasLocal ? palette->accent : palette->accentSubtle, !hasLocal, palette->accent, 1.0);
        WAIconName playIcon = !hasLocal ? WAIconDownload : (_isAudioPlaying ? WAIconPause : WAIconPlay);
        CGColorRef iconColor = WAColorCreateCG(hasLocal ? palette->textOnAccent : palette->accent);
        WADrawIcon(ctx, playIcon, CGRectInset(_audioPlayRect, 9.0, 9.0), iconColor);
        CGColorRelease(iconColor);
    }

    if (_isAudioActive && !CGRectIsEmpty(_audioRateRect)) {
        WADrawRoundedBox(ctx, _audioRateRect, _audioRateRect.size.height * 0.5,
                         palette->bgReplySurface, YES, palette->bubbleBorder, 0.5);
        CGColorRef rateTextCG = WAColorCreateCG(palette->textPrimary);
        [textEngine drawSingleLineText:WAFormatPlaybackRate(_audioPlaybackRate) inContext:ctx
                                  rect:CGRectMake(_audioRateRect.origin.x, _audioRateRect.origin.y + 3.0,
                                                  _audioRateRect.size.width, 14.0)
                                 style:typo->pill color:rateTextCG alignment:NSTextAlignmentCenter];
        CGColorRelease(rateTextCG);
    }

    CGFloat waveX = _audioWaveformRect.origin.x, waveW = _audioWaveformRect.size.width, waveH = _audioWaveformRect.size.height;
    const NSUInteger barCount = 28;
    CGFloat slotW = waveW / (CGFloat)barCount;
    CGFloat barW = MAX(2.0, MIN(3.0, slotW * 0.58));
    NSData *wfData = _message.media.waveformData;
    const uint8_t *wfBytes = wfData.length > 0 ? (const uint8_t *)wfData.bytes : NULL;
    NSUInteger wfLen = wfData.length;
    uint32_t seed = WAMessageHash(_message.msgID);
    double totalDur = (_isAudioActive && _audioDuration > 0.05) ? _audioDuration : (double)_message.media.durationSec;
    double progress = (_isAudioActive && totalDur > 0.05) ? MIN(1.0, MAX(0.0, _audioCurrentTime / totalDur)) : 0.0;

    CGColorRef playedCG = WAColorCreateCG(_message.fromMe ? palette->accent : palette->readTick);
    WAColorToken unplayedTok = palette->textMuted;
    unplayedTok.a = 0.55;
    CGColorRef unplayedCG = WAColorCreateCG(unplayedTok);
    CGFloat midY = CGRectGetMidY(_audioWaveformRect);
    for (NSUInteger i = 0; i < barCount; i++) {
        CGFloat amp = 0.35;
        if (wfBytes && wfLen > 0) {
            NSUInteger idx = MIN(wfLen - 1, (i * wfLen) / barCount);
            uint8_t raw = wfBytes[idx];
            CGFloat norm = (raw <= 100) ? ((CGFloat)raw / 100.0) : ((CGFloat)raw / 255.0);
            amp = 0.16 + 0.84 * MIN(1.0, MAX(0.0, norm));
        } else {
            uint32_t x = seed ^ (uint32_t)(i * 2654435761u);
            x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15;
            CGFloat env = 0.55 + 0.45 * sin(((CGFloat)i / (CGFloat)barCount) * M_PI);
            amp = 0.18 + 0.78 * ((CGFloat)(x & 0xFFu) / 255.0) * env;
        }
        CGFloat h = MAX(3.0, waveH * amp);
        CGFloat bx = waveX + (CGFloat)i * slotW + (slotW - barW) * 0.5;
        CGFloat frac = ((CGFloat)i + 0.5) / (CGFloat)barCount;
        MCFillRoundedRect(ctx, CGRectMake(bx, midY - h * 0.5, barW, h), barW * 0.5,
                          (frac <= progress) ? playedCG : unplayedCG);
    }
    CGColorRelease(playedCG);
    CGColorRelease(unplayedCG);

    int32_t shownSec = (_isAudioActive && (_isAudioPlaying || _audioCurrentTime > 0.1))
        ? (int32_t)llround(_audioCurrentTime)
        : (_message.media.durationSec > 0 ? _message.media.durationSec : (int32_t)llround(_audioDuration));
    CGColorRef metaCG = WAColorCreateCG(palette->textBubbleMeta);
    [textEngine drawSingleLineText:WAFormatDurationSeconds(shownSec) inContext:ctx
                              rect:CGRectMake(waveX, CGRectGetMaxY(_audioWaveformRect) + 1.0, 60.0, 14.0)
                             style:typo->messageMeta color:metaCG alignment:NSTextAlignmentLeft];
    CGColorRelease(metaCG);
}

- (void)_drawDocumentInContext:(CGContextRef)ctx rect:(CGRect)mediaRect
                       palette:(const WAColorPalette *)palette
                          typo:(const WATypographyScale *)typo textEngine:(WATextMeasureEngine *)textEngine {
    WADrawRoundedBox(ctx, mediaRect, 8.0, palette->bgReplySurface, YES, palette->bubbleBorder, 0.75);
    CGRect iconBox = CGRectMake(mediaRect.origin.x + 10.0, mediaRect.origin.y + floor((mediaRect.size.height - 34.0) * 0.5), 34.0, 34.0);
    WADrawRoundedBox(ctx, iconBox, 7.0, palette->accentSubtle, NO, palette->bubbleBorder, 0.0);
    CGColorRef accentCG = WAColorCreateCG(palette->accent);
    WADrawIcon(ctx, WAIconDocument, CGRectInset(iconBox, 7.0, 7.0), accentCG);
    CGColorRelease(accentCG);

    CGFloat textX = CGRectGetMaxX(iconBox) + 10.0;
    CGFloat textW = MAX(0.0, CGRectGetMaxX(mediaRect) - textX - 10.0);
    NSString *fileName = _message.media.fileName.length ? _message.media.fileName : @"Document";
    NSString *sizeStr = WAFormatByteSize(_message.media.fileLength);
    NSString *action = (_message.media.localPath.length > 0) ? @"Click to open" : @"Click to download";
    NSString *subText = sizeStr.length ? [NSString stringWithFormat:@"%@ • %@", sizeStr, action] : action;

    CGColorRef primaryCG = WAColorCreateCG(palette->textPrimary);
    CGColorRef secondaryCG = WAColorCreateCG(palette->textSecondary);
    [textEngine drawSingleLineText:fileName inContext:ctx rect:CGRectMake(textX, iconBox.origin.y + 1.0, textW, 18.0)
                             style:typo->chatName color:primaryCG alignment:NSTextAlignmentLeft];
    [textEngine drawSingleLineText:subText inContext:ctx rect:CGRectMake(textX, iconBox.origin.y + 19.0, textW, 14.0)
                             style:typo->messageMeta color:secondaryCG alignment:NSTextAlignmentLeft];
    CGColorRelease(primaryCG);
    CGColorRelease(secondaryCG);
}

- (void)_drawReactionsInContext:(CGContextRef)ctx rect:(CGRect)reactionsRect
                        palette:(const WAColorPalette *)palette
                           typo:(const WATypographyScale *)typo textEngine:(WATextMeasureEngine *)textEngine {
    if (!_message.reactions.count || CGRectIsEmpty(reactionsRect)) return;
    NSMutableArray<NSString *> *order = [NSMutableArray arrayWithCapacity:_message.reactions.count];
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionaryWithCapacity:_message.reactions.count];
    for (WAReaction *r in _message.reactions) {
        if (!r.emoji.length) continue;
        NSNumber *c = counts[r.emoji];
        if (!c) { [order addObject:r.emoji]; counts[r.emoji] = @1; }
        else { counts[r.emoji] = @(c.integerValue + 1); }
    }
    if (!order.count) return;

    CGFloat pillH = 22.0, gap = 4.0, totalW = 0.0;
    NSMutableArray<NSString *> *labels = [NSMutableArray arrayWithCapacity:order.count];
    NSMutableArray<NSNumber *> *widths = [NSMutableArray arrayWithCapacity:order.count];
    for (NSString *emoji in order) {
        NSInteger cnt = counts[emoji].integerValue;
        NSString *label = (cnt > 1) ? [NSString stringWithFormat:@"%@ %ld", emoji, (long)cnt] : emoji;
        CGFloat w = MAX(26.0, ceil([textEngine measureSingleLineWidth:label style:typo->pill]) + 14.0);
        [labels addObject:label];
        [widths addObject:@(w)];
        totalW += w;
    }
    totalW += gap * (CGFloat)(order.count - 1);

    CGFloat x = _message.fromMe
        ? MAX(16.0, CGRectGetMaxX(reactionsRect) - totalW)
        : MIN(reactionsRect.origin.x, MAX(16.0, self.bounds.size.width - 16.0 - totalW));
    CGFloat y = reactionsRect.origin.y + floor((reactionsRect.size.height - pillH) * 0.5);

    CGColorRef textCG = WAColorCreateCG(palette->textPrimary);
    for (NSUInteger i = 0; i < labels.count; i++) {
        CGFloat w = widths[i].doubleValue;
        CGRect pillRect = CGRectMake(x, y, w, pillH);
        WADrawRoundedBox(ctx, pillRect, pillH * 0.5, palette->bgReactionPill, YES, palette->bubbleBorder, 0.75);
        [textEngine drawSingleLineText:labels[i] inContext:ctx
                                  rect:CGRectMake(pillRect.origin.x, pillRect.origin.y + 4.0, pillRect.size.width, 14.0)
                                 style:typo->pill color:textCG alignment:NSTextAlignmentCenter];
        x += w + gap;
    }
    CGColorRelease(textCG);
}

#pragma mark - Rich Card Draw Helpers

- (void)_drawContactInContext:(CGContextRef)ctx rect:(CGRect)cardRect
                      palette:(const WAColorPalette *)palette
                         typo:(const WATypographyScale *)typo
                   textEngine:(WATextMeasureEngine *)textEngine {
    WADrawRoundedBox(ctx, cardRect, 10.0, palette->bgReplySurface, YES, palette->bubbleBorder, 0.5);
    NSArray<WASharedContactItem *> *contacts = WAParseSharedContactsFromExtraJSON(_message.extraJSON);
    WASharedContactItem *primary = contacts.firstObject;
    NSString *title = primary.displayName.length ? primary.displayName : (_message.text.length ? _message.text : @"Contact");
    if (contacts.count > 1) {
        title = [NSString stringWithFormat:@"%@ (+%lu)", title, (unsigned long)(contacts.count - 1)];
    }
    NSString *sub = primary.primaryPhone.length ? primary.primaryPhone
                  : (primary.organization.length ? primary.organization : (primary.email ?: @"Shared contact"));
    if (contacts.count > 1) {
        sub = [NSString stringWithFormat:@"%lu shared contacts", (unsigned long)contacts.count];
    }

    CGRect avatarRect = CGRectMake(cardRect.origin.x + 10.0, cardRect.origin.y + 10.0, 42.0, 42.0);
    WADrawAvatar(ctx, NULL, title, primary.waid ?: title, (contacts.count > 1), avatarRect);

    CGFloat tx = CGRectGetMaxX(avatarRect) + 10.0;
    CGFloat tw = MAX(20.0, CGRectGetMaxX(cardRect) - tx - 10.0);
    CGColorRef primaryCG = WAColorCreateCG(palette->textPrimary);
    CGColorRef secCG = WAColorCreateCG(palette->textSecondary);
    CGColorRef accentCG = WAColorCreateCG(palette->accent);
    CGColorRef sepCG = WAColorCreateCG(palette->separator);

    [textEngine drawSingleLineText:title inContext:ctx
                              rect:CGRectMake(tx, cardRect.origin.y + 12.0, tw, 19.0)
                             style:typo->chatName color:primaryCG alignment:NSTextAlignmentLeft];
    [textEngine drawSingleLineText:sub inContext:ctx
                              rect:CGRectMake(tx, cardRect.origin.y + 33.0, tw, 16.0)
                             style:typo->preview color:secCG alignment:NSTextAlignmentLeft];

    CGFloat btnTop = CGRectGetMaxY(cardRect) - 34.0;
    CGContextSetFillColorWithColor(ctx, sepCG);
    CGContextFillRect(ctx, CGRectMake(cardRect.origin.x + 8.0, btnTop, cardRect.size.width - 16.0, 0.5));

    if (contacts.count > 1) {
        _contactPrimaryActionRect = CGRectMake(cardRect.origin.x, btnTop, cardRect.size.width, 34.0);
        _contactCopyActionRect = CGRectZero;
        NSString *btnLabel = [NSString stringWithFormat:@"View all (%lu)", (unsigned long)contacts.count];
        [textEngine drawSingleLineText:btnLabel inContext:ctx
                                  rect:CGRectMake(cardRect.origin.x + 8.0, btnTop + 8.0, cardRect.size.width - 16.0, 18.0)
                                 style:typo->senderName color:accentCG alignment:NSTextAlignmentCenter];
    } else {
        CGFloat halfW = floor(cardRect.size.width * 0.5);
        _contactPrimaryActionRect = CGRectMake(cardRect.origin.x, btnTop, halfW, 34.0);
        _contactCopyActionRect = CGRectMake(cardRect.origin.x + halfW, btnTop, cardRect.size.width - halfW, 34.0);
        CGContextFillRect(ctx, CGRectMake(cardRect.origin.x + halfW, btnTop + 6.0, 0.5, 22.0));
        [textEngine drawSingleLineText:@"Message" inContext:ctx
                                  rect:CGRectMake(_contactPrimaryActionRect.origin.x + 4.0, btnTop + 8.0, halfW - 8.0, 18.0)
                                 style:typo->senderName color:accentCG alignment:NSTextAlignmentCenter];
        [textEngine drawSingleLineText:@"Copy" inContext:ctx
                                  rect:CGRectMake(_contactCopyActionRect.origin.x + 4.0, btnTop + 8.0, _contactCopyActionRect.size.width - 8.0, 18.0)
                                 style:typo->senderName color:primaryCG alignment:NSTextAlignmentCenter];
    }

    CGColorRelease(primaryCG);
    CGColorRelease(secCG);
    CGColorRelease(accentCG);
    CGColorRelease(sepCG);
}

- (void)_drawLocationInContext:(CGContextRef)ctx rect:(CGRect)cardRect
                       palette:(const WAColorPalette *)palette
                          typo:(const WATypographyScale *)typo
                    textEngine:(WATextMeasureEngine *)textEngine {
    WADrawRoundedBox(ctx, cardRect, 10.0, palette->bgReplySurface, YES, palette->bubbleBorder, 0.5);
    WALocationPayload *loc = WAParseLocationFromExtraJSON(_message.extraJSON);

    CGRect mapRect = CGRectMake(cardRect.origin.x, cardRect.origin.y, cardRect.size.width, 102.0);
    CGContextSaveGState(ctx);
    MCAddRoundedRectCornersPath(ctx, mapRect, 10.0, 10.0, 0.0, 0.0);
    CGContextClip(ctx);
    if (_mediaImage) {
        CGFloat iw = (CGFloat)CGImageGetWidth(_mediaImage), ih = (CGFloat)CGImageGetHeight(_mediaImage);
        CGRect drawR = mapRect;
        if (iw > 0.0 && ih > 0.0) {
            CGFloat sc = MAX(mapRect.size.width / iw, mapRect.size.height / ih);
            CGFloat dw = iw * sc, dh = ih * sc;
            drawR = CGRectMake(mapRect.origin.x + (mapRect.size.width - dw) * 0.5,
                               mapRect.origin.y + (mapRect.size.height - dh) * 0.5, dw, dh);
        }
        CGContextTranslateCTM(ctx, CGRectGetMinX(drawR), CGRectGetMaxY(drawR));
        CGContextScaleCTM(ctx, 1.0, -1.0);
        CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, drawR.size.width, drawR.size.height), _mediaImage);
    } else {
        CGColorRef mapBg = WAColorCreateCG(WAColorHex(0x1B2B26, 1.0));
        CGColorRef gridCG = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.08));
        CGContextSetFillColorWithColor(ctx, mapBg);
        CGContextFillRect(ctx, mapRect);
        CGContextSetStrokeColorWithColor(ctx, gridCG);
        CGContextSetLineWidth(ctx, 1.0);
        for (CGFloat gx = mapRect.origin.x + 24.0; gx < CGRectGetMaxX(mapRect); gx += 28.0) {
            CGContextMoveToPoint(ctx, gx, mapRect.origin.y);
            CGContextAddLineToPoint(ctx, gx, CGRectGetMaxY(mapRect));
        }
        for (CGFloat gy = mapRect.origin.y + 20.0; gy < CGRectGetMaxY(mapRect); gy += 24.0) {
            CGContextMoveToPoint(ctx, mapRect.origin.x, gy);
            CGContextAddLineToPoint(ctx, CGRectGetMaxX(mapRect), gy);
        }
        CGContextStrokePath(ctx);
        CGColorRelease(mapBg);
        CGColorRelease(gridCG);
    }
    CGContextRestoreGState(ctx);

    // Centered pin marker badge
    CGRect pinCircle = CGRectMake(floor(CGRectGetMidX(mapRect) - 16.0), floor(CGRectGetMidY(mapRect) - 16.0), 32.0, 32.0);
    WADrawRoundedBox(ctx, pinCircle, 16.0, palette->accent, NO, palette->bubbleBorder, 0.0);
    CGColorRef onAccentCG = WAColorCreateCG(palette->textOnAccent);
    WADrawIcon(ctx, WAIconLocation, CGRectInset(pinCircle, 7.0, 7.0), onAccentCG);
    if (loc && loc.isLive) {
        CGRect livePill = CGRectMake(mapRect.origin.x + 8.0, mapRect.origin.y + 8.0, 44.0, 18.0);
        WADrawRoundedBox(ctx, livePill, 9.0, palette->accent, NO, palette->bubbleBorder, 0.0);
        [textEngine drawSingleLineText:@"LIVE" inContext:ctx
                                  rect:CGRectMake(livePill.origin.x, livePill.origin.y + 2.0, livePill.size.width, 14.0)
                                 style:typo->pill color:onAccentCG alignment:NSTextAlignmentCenter];
    }
    CGColorRelease(onAccentCG);

    NSString *title = loc.name.length ? loc.name : (loc.isLive ? @"Live Location" : @"Shared Location");
    NSString *sub = loc.address.length ? loc.address
                  : (loc ? [NSString stringWithFormat:@"%.5f, %.5f", loc.latitude, loc.longitude] : @"Open in Maps");
    CGColorRef primaryCG = WAColorCreateCG(palette->textPrimary);
    CGColorRef secCG = WAColorCreateCG(palette->textSecondary);
    [textEngine drawSingleLineText:title inContext:ctx
                              rect:CGRectMake(cardRect.origin.x + 10.0, CGRectGetMaxY(mapRect) + 8.0, cardRect.size.width - 20.0, 18.0)
                             style:typo->senderName color:primaryCG alignment:NSTextAlignmentLeft];
    [textEngine drawSingleLineText:sub inContext:ctx
                              rect:CGRectMake(cardRect.origin.x + 10.0, CGRectGetMaxY(mapRect) + 27.0, cardRect.size.width - 20.0, 16.0)
                             style:typo->preview color:secCG alignment:NSTextAlignmentLeft];
    CGColorRelease(primaryCG);
    CGColorRelease(secCG);
}

- (void)_drawPollInContext:(CGContextRef)ctx rect:(CGRect)cardRect
                   palette:(const WAColorPalette *)palette
                      typo:(const WATypographyScale *)typo
                textEngine:(WATextMeasureEngine *)textEngine {
    WAPollPayload *poll = WAParsePollFromExtraJSON(_message.extraJSON);
    NSString *question = poll.question.length ? poll.question : (_message.text.length ? _message.text : @"Poll");
    NSArray<NSString *> *options = poll.options ?: @[];

    CGColorRef primaryCG = WAColorCreateCG(palette->textPrimary);
    CGColorRef secCG = WAColorCreateCG(palette->textSecondary);
    CGColorRef accentCG = WAColorCreateCG(palette->accent);

    WADrawIcon(ctx, WAIconPoll, CGRectMake(cardRect.origin.x, cardRect.origin.y + 2.0, 16.0, 16.0), accentCG);
    [textEngine drawSingleLineText:question inContext:ctx
                              rect:CGRectMake(cardRect.origin.x + 22.0, cardRect.origin.y, MAX(20.0, cardRect.size.width - 22.0), 20.0)
                             style:typo->chatName color:primaryCG alignment:NSTextAlignmentLeft];
    NSString *hint = (poll && poll.selectableCount == 1) ? @"Poll • Select one" : @"Poll • Select one or more";
    [textEngine drawSingleLineText:hint inContext:ctx
                              rect:CGRectMake(cardRect.origin.x, cardRect.origin.y + 21.0, cardRect.size.width, 14.0)
                             style:typo->messageMeta color:secCG alignment:NSTextAlignmentLeft];

    CGFloat optY = cardRect.origin.y + 42.0;
    NSUInteger maxOpts = MIN(options.count, (NSUInteger)6);
    for (NSUInteger i = 0; i < maxOpts; i++) {
        CGRect pillR = CGRectMake(cardRect.origin.x, optY, cardRect.size.width, 26.0);
        WADrawRoundedBox(ctx, pillR, 8.0, palette->bgReplySurface, YES, palette->bubbleBorder, 0.5);
        CGRect dotR = CGRectMake(pillR.origin.x + 8.0, pillR.origin.y + 7.0, 12.0, 12.0);
        CGContextSaveGState(ctx);
        CGContextSetStrokeColorWithColor(ctx, secCG);
        CGContextSetLineWidth(ctx, 1.3);
        CGContextStrokeEllipseInRect(ctx, dotR);
        CGContextRestoreGState(ctx);
        [textEngine drawSingleLineText:options[i] inContext:ctx
                                  rect:CGRectMake(pillR.origin.x + 26.0, pillR.origin.y + 4.5, MAX(20.0, pillR.size.width - 34.0), 17.0)
                                 style:typo->preview color:primaryCG alignment:NSTextAlignmentLeft];
        optY += 30.0;
    }

    CGColorRelease(primaryCG);
    CGColorRelease(secCG);
    CGColorRelease(accentCG);
}

- (void)_drawLinkPreviewInContext:(CGContextRef)ctx rect:(CGRect)lpRect
                          palette:(const WAColorPalette *)palette
                             typo:(const WATypographyScale *)typo
                       textEngine:(WATextMeasureEngine *)textEngine {
    WALinkPreviewPayload *lp = WAParseLinkPreviewFromExtraJSON(_message.extraJSON);
    if (!lp) return;
    CGColorRef stripeCG = WAColorCreateCG(_message.fromMe ? palette->bgReplyStripeOutgoing : palette->bgReplyStripeIncoming);
    CGContextSaveGState(ctx);
    MCAddRoundedRectPath(ctx, lpRect, 8.0);
    CGContextClip(ctx);
    CGColorRef bgCG = WAColorCreateCG(palette->bgReplySurface);
    CGContextSetFillColorWithColor(ctx, bgCG);
    CGContextFillRect(ctx, lpRect);
    CGColorRelease(bgCG);
    CGContextSetFillColorWithColor(ctx, stripeCG);
    CGContextFillRect(ctx, CGRectMake(lpRect.origin.x, lpRect.origin.y, 3.0, lpRect.size.height));
    CGContextRestoreGState(ctx);
    CGColorRelease(stripeCG);

    CGFloat tx = lpRect.origin.x + 10.0;
    if (_mediaImage) {
        CGFloat thumbSide = lpRect.size.height - 10.0;
        CGRect thumbR = CGRectMake(lpRect.origin.x + 6.0, lpRect.origin.y + 5.0, thumbSide, thumbSide);
        CGContextSaveGState(ctx);
        MCAddRoundedRectPath(ctx, thumbR, 6.0);
        CGContextClip(ctx);
        CGContextTranslateCTM(ctx, CGRectGetMinX(thumbR), CGRectGetMaxY(thumbR));
        CGContextScaleCTM(ctx, 1.0, -1.0);
        CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, thumbR.size.width, thumbR.size.height), _mediaImage);
        CGContextRestoreGState(ctx);
        tx = CGRectGetMaxX(thumbR) + 8.0;
    }

    CGFloat tw = MAX(20.0, CGRectGetMaxX(lpRect) - tx - 8.0);
    CGColorRef primaryCG = WAColorCreateCG(palette->textPrimary);
    CGColorRef secCG = WAColorCreateCG(palette->textSecondary);
    CGColorRef mutedCG = WAColorCreateCG(palette->textMuted);
    if (lp.title.length) {
        [textEngine drawSingleLineText:lp.title inContext:ctx
                                  rect:CGRectMake(tx, lpRect.origin.y + 7.0, tw, 17.0)
                                 style:typo->senderName color:primaryCG alignment:NSTextAlignmentLeft];
    }
    if (lp.descriptionText.length) {
        [textEngine drawSingleLineText:lp.descriptionText inContext:ctx
                                  rect:CGRectMake(tx, lpRect.origin.y + 25.0, tw, 16.0)
                                 style:typo->preview color:secCG alignment:NSTextAlignmentLeft];
    }
    NSString *host = lp.url.length ? ([NSURL URLWithString:lp.url].host ?: lp.url) : @"";
    if (host.length) {
        [textEngine drawSingleLineText:host inContext:ctx
                                  rect:CGRectMake(tx, lpRect.origin.y + 44.0, tw, 14.0)
                                 style:typo->messageMeta color:mutedCG alignment:NSTextAlignmentLeft];
    }
    CGColorRelease(primaryCG);
    CGColorRelease(secCG);
    CGColorRelease(mutedCG);
}

#pragma mark - drawRect

- (void)drawRect:(NSRect)dirtyRect {
    if (!_message) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    BOOL thumbOnlyCheck = NO;
    NSString *expectedImgPath = [self _resolvedVisualImagePathForMessage:_message outIsThumbnailOnly:&thumbOnlyCheck];
    if (!_mediaImage && !_mediaLoadInFlight && expectedImgPath.length > 0 &&
        ![_mediaLoadFailedPath isEqualToString:expectedImgPath]) {
        [self _loadVisualMediaIfNeeded:_message];
    }
    if (!_senderAvatarImage && _senderAvatarPath.length && !_senderAvatarRequested) {
        [self _loadSenderAvatarAtPath:_senderAvatarPath];
    }

    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *palette = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    const WALayoutMetrics *metrics = WAThemeMetrics();
    WATextMeasureEngine *textEngine = [self _resolvedTextEngine];
    CGRect bounds = self.bounds;
    WABubbleLayout layout = [self _ensureLayoutAndHitRects];

    // 1. Date header pill
    if (layout.showDateHeader && !CGRectIsEmpty(layout.dateHeaderRect)) {
        NSString *dateStr = WAFormatDateSeparatorMs(_message.timestampMs);
        CGFloat dateW = ceil([textEngine measureSingleLineWidth:dateStr style:typo->pill]) + 22.0;
        CGFloat pillH = MIN(24.0, MAX(20.0, layout.dateHeaderRect.size.height));
        CGRect pillRect = CGRectMake(floor((bounds.size.width - dateW) * 0.5),
                                     layout.dateHeaderRect.origin.y + floor((layout.dateHeaderRect.size.height - pillH) * 0.5),
                                     dateW, pillH);
        WADrawRoundedBox(ctx, pillRect, pillH * 0.5, palette->bgDatePill, !isDark, palette->bubbleBorder, 0.5);
        CGColorRef dateCG = WAColorCreateCG(isDark ? WAColorHex(0xF0F0F0, 1.0) : palette->textSecondary);
        [textEngine drawSingleLineText:dateStr inContext:ctx
                                  rect:CGRectMake(pillRect.origin.x, pillRect.origin.y + floor((pillH - 14.0) * 0.5),
                                                  pillRect.size.width, 14.0)
                                 style:typo->pill color:dateCG alignment:NSTextAlignmentCenter];
        CGColorRelease(dateCG);
    }

    // 2. System message centered pill
    if (_message.kind == WAMessageKindSystem) {
        WADrawRoundedBox(ctx, layout.bubbleRect, 10.0, palette->bgBubbleSystem, !isDark, palette->bubbleBorder, 0.5);
        NSString *sysText = _message.text ?: @"";
        if (sysText.length) {
            CGColorRef secCG = WAColorCreateCG(palette->textSecondary);
            CGRect tRect = CGRectIsEmpty(layout.textRect) ? CGRectInset(layout.bubbleRect, 10.0, 5.0) : layout.textRect;
            if (tRect.size.height > typo->pill.lineHeight * 1.45) {
                [textEngine drawWrappedText:sysText inContext:ctx rect:tRect style:typo->pill
                                     italic:NO alignment:NSTextAlignmentCenter color:secCG];
            } else {
                [textEngine drawSingleLineText:sysText inContext:ctx rect:tRect
                                         style:typo->pill color:secCG alignment:NSTextAlignmentCenter];
            }
            CGColorRelease(secCG);
        }
        return;
    }

    // 2b. Incoming group sender circular avatar beside first bubble of a run
    if (layout.showAvatar && !CGRectIsEmpty(layout.avatarRect)) {
        NSString *senderLabel = _message.senderName.length ? _message.senderName : WAFormatPhoneFromJID(_message.senderJID);
        WADrawAvatar(ctx, _senderAvatarImage, senderLabel, _message.senderJID ?: senderLabel, NO, layout.avatarRect);
    }

    // 3. Borderless message bubble container with authentic macOS WhatsApp burst-leader corner
    BOOL isBareSticker = (_message.kind == WAMessageKindSticker && _mediaImage != NULL &&
                          !layout.hasReply && !_message.caption.length && !layout.showForwarded);
    if (!isBareSticker) {
        WAColorToken bubbleFill = _message.fromMe ? palette->bgBubbleOutgoing : palette->bgBubbleIncoming;
        WADrawBubbleBox(ctx, layout.bubbleRect, metrics->bubbleRadius,
                        _message.fromMe, layout.isFirstInGroup, bubbleFill);
    }

    // 4. Group sender name
    if (layout.showSenderName && !CGRectIsEmpty(layout.senderRect)) {
        NSString *senderLabel = _message.senderName.length ? _message.senderName : WAFormatPhoneFromJID(_message.senderJID);
        if (senderLabel.length) {
            CGColorRef senderCG = WAColorCreateCG(WAAvatarColorForJID(_message.senderJID ?: senderLabel));
            [textEngine drawSingleLineText:senderLabel inContext:ctx rect:layout.senderRect
                                     style:typo->senderName color:senderCG alignment:NSTextAlignmentLeft];
            CGColorRelease(senderCG);
        }
    }

    // 4b. Forwarded indicator
    if (layout.showForwarded && !CGRectIsEmpty(layout.forwardedRect)) {
        CGRect fRect = layout.forwardedRect;
        CGColorRef metaCG = WAColorCreateCG(palette->textBubbleMeta);
        WADrawIcon(ctx, WAIconForward, CGRectMake(fRect.origin.x, fRect.origin.y + 1.5, 11.0, 11.0), metaCG);
        [textEngine drawWrappedText:@"Forwarded" inContext:ctx
                               rect:CGRectMake(fRect.origin.x + 14.0, fRect.origin.y, MAX(0.0, fRect.size.width - 14.0), fRect.size.height)
                              style:typo->messageMeta italic:YES color:metaCG];
        CGColorRelease(metaCG);
    }

    // 5. Quoted reply block
    if (layout.hasReply && !CGRectIsEmpty(layout.replyRect)) {
        CGRect rRect = layout.replyRect;
        CGColorRef stripeCG = WAColorCreateCG(_message.fromMe ? palette->bgReplyStripeOutgoing : palette->bgReplyStripeIncoming);
        CGContextSaveGState(ctx);
        MCAddRoundedRectPath(ctx, rRect, 6.0);
        CGContextClip(ctx);
        CGColorRef bgCG = WAColorCreateCG(palette->bgReplySurface);
        CGContextSetFillColorWithColor(ctx, bgCG);
        CGContextFillRect(ctx, rRect);
        CGColorRelease(bgCG);
        CGContextSetFillColorWithColor(ctx, stripeCG);
        CGContextFillRect(ctx, CGRectMake(rRect.origin.x, rRect.origin.y, 3.0, rRect.size.height));
        CGContextRestoreGState(ctx);

        CGFloat rx = rRect.origin.x + 9.0, rw = MAX(0.0, rRect.size.width - 15.0);
        [textEngine drawSingleLineText:(_message.replySenderName.length ? _message.replySenderName : @"Quoted message")
                             inContext:ctx rect:CGRectMake(rx, rRect.origin.y + 4.0, rw, 16.0)
                                 style:typo->senderName color:stripeCG alignment:NSTextAlignmentLeft];
        CGColorRelease(stripeCG);
        if (_message.replyPreview.length) {
            CGColorRef secCG = WAColorCreateCG(palette->textSecondary);
            [textEngine drawSingleLineText:_message.replyPreview inContext:ctx
                                      rect:CGRectMake(rx, rRect.origin.y + 21.0, rw, 16.0)
                                     style:typo->preview color:secCG alignment:NSTextAlignmentLeft];
            CGColorRelease(secCG);
        }
    }

    // 5b. Link preview card
    if (layout.hasLinkPreview && !CGRectIsEmpty(layout.linkPreviewRect)) {
        [self _drawLinkPreviewInContext:ctx rect:layout.linkPreviewRect palette:palette typo:typo textEngine:textEngine];
    }

    // 6. Media / Rich Card payload
    if (layout.hasMedia && !CGRectIsEmpty(layout.mediaRect)) {
        switch (_message.kind) {
            case WAMessageKindImage:
            case WAMessageKindVideo:
            case WAMessageKindSticker: [self _drawImageVideoStickerInContext:ctx rect:layout.mediaRect palette:palette typo:typo textEngine:textEngine]; break;
            case WAMessageKindPTT:
            case WAMessageKindAudio: [self _drawAudioPTTInContext:ctx palette:palette typo:typo textEngine:textEngine]; break;
            case WAMessageKindDocument: [self _drawDocumentInContext:ctx rect:layout.mediaRect palette:palette typo:typo textEngine:textEngine]; break;
            case WAMessageKindContact: [self _drawContactInContext:ctx rect:layout.mediaRect palette:palette typo:typo textEngine:textEngine]; break;
            case WAMessageKindLocation: [self _drawLocationInContext:ctx rect:layout.mediaRect palette:palette typo:typo textEngine:textEngine]; break;
            case WAMessageKindPoll: [self _drawPollInContext:ctx rect:layout.mediaRect palette:palette typo:typo textEngine:textEngine]; break;
            default: break;
        }
    }

    // 7. Message text / caption / revoked notice
    if (_message.kind == WAMessageKindRevoked) {
        CGRect tRect = CGRectIsEmpty(layout.textRect) ? CGRectInset(layout.bubbleRect, 10.0, 8.0) : layout.textRect;
        CGColorRef mutedCG = WAColorCreateCG(palette->textMuted);
        [textEngine drawWrappedText:@"This message was deleted" inContext:ctx rect:tRect style:typo->messageBody italic:YES color:mutedCG];
        CGColorRelease(mutedCG);
    } else {
        NSString *body = layout.hasMedia ? _message.caption : _message.text;
        if (body.length > 0 && !CGRectIsEmpty(layout.textRect)) {
            CGColorRef textCG = WAColorCreateCG(palette->textPrimary), linkCG = WAColorCreateCG(palette->textLink);
            [textEngine drawWrappedText:body inContext:ctx rect:layout.textRect style:typo->messageBody
                                 italic:NO alignment:NSTextAlignmentNatural color:textCG linkColor:linkCG];
            CGColorRelease(linkCG); CGColorRelease(textCG);
        }
    }

    // 8. Bottom-right pin + star + edited + timestamp + delivery ticks
    if (!CGRectIsEmpty(layout.metaRect)) {
        CGRect mRect = layout.metaRect;
        if (isBareSticker || layout.metaOverMedia) {
            CGRect pill = CGRectInset(mRect, -5.0, -2.0);
            WAColorToken pillFill = layout.metaOverMedia ? WAColorHex(0x000000, 0.56) : palette->bgDatePill;
            WADrawRoundedBox(ctx, pill, pill.size.height * 0.5, pillFill, NO, palette->bubbleBorder, 0.0);
        }
        CGFloat rightX = CGRectGetMaxX(mRect);
        if (_message.fromMe) {
            WADrawDeliveryTicks(ctx, _message.status, CGRectMake(rightX - 15.0, mRect.origin.y + floor((mRect.size.height - 12.0) * 0.5), 15.0, 12.0), palette);
            rightX -= 18.0;
        }
        NSString *timeText = WAFormatMessageTimeMs(_message.timestampMs);
        NSString *metaText = _message.edited ? [NSString stringWithFormat:@"Edited %@", timeText] : timeText;
        CGFloat textStartX = MAX(mRect.origin.x, rightX - ceil([textEngine measureSingleLineWidth:metaText style:typo->messageMeta]));
        CGColorRef metaCG = WAColorCreateCG(layout.metaOverMedia ? WAColorHex(0xFFFFFF, 0.92) : palette->textBubbleMeta);
        [textEngine drawSingleLineText:metaText inContext:ctx rect:CGRectMake(textStartX, mRect.origin.y, MAX(0.0, rightX - textStartX), mRect.size.height)
                                 style:typo->messageMeta color:metaCG alignment:NSTextAlignmentRight];
        CGFloat iconRight = textStartX - 3.0, iconY = mRect.origin.y + floor((mRect.size.height - 10.0) * 0.5);
        if (_message.starred && iconRight - 10.0 >= mRect.origin.x - 1.0) { WADrawIcon(ctx, WAIconStarFilled, CGRectMake(iconRight - 10.0, iconY, 10.0, 10.0), metaCG); iconRight -= 13.0; }
        if (_message.pinnedInChat && iconRight - 10.0 >= mRect.origin.x - 1.0) WADrawIcon(ctx, WAIconPin, CGRectMake(iconRight - 10.0, iconY, 10.0, 10.0), metaCG);
        CGColorRelease(metaCG);
    }

    // 9. Overlapping reaction pills
    if (layout.hasReactions && _message.reactions.count > 0 && !CGRectIsEmpty(layout.reactionsRect)) {
        [self _drawReactionsInContext:ctx rect:layout.reactionsRect palette:palette typo:typo textEngine:textEngine];
    }
}

@end
