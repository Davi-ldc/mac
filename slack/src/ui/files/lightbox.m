// Owns the in-app image preview overlay: progressive full-res loading via SNImageHolder,
// zoom/pan gestures, multi-image gallery arrows, clipboard copy, download and keyboard handling.
#import <QuartzCore/QuartzCore.h>
#import <math.h>

#import "render/icon.h"
#import "render/images.h"
#import "render/strings.h"
#import "theme/theme.h"
#import "ui/files/filenet.h"
#import "ui/files/lightbox.h"
#import "ui/kit/button.h"
#import "ui/kit/dialog.h"
#import "ui/kit/label.h"
#import "ui/kit/overlay.h"

static const CGFloat kTopBarHeight = 56, kTrafficLightsClearance = 84, kTopBarRightInset = 16;
static const CGFloat kActionSize = 32, kActionGap = 6, kStagePadding = 24, kNavButtonSize = 40;
static const CGFloat kMinZoom = 1.0, kMaxZoom = 5.0, kZoomStep = 1.35, kClickToggleZoom = 2.0;
static const CFTimeInterval kOpenDuration = 0.08;
static const SNColorToken kBackdropColor = 0x0b0d0fe8;
static const SNColorToken kTopBarColor = 0x111317cc;
static const SNColorToken kTopBarHairline = 0xffffff18;
static const SNColorToken kControlFill = 0xffffff14;
static const SNColorToken kControlHover = 0xffffff28;
static const SNColorToken kControlBorder = 0xffffff1c;
static const SNColorToken kImageFrameStroke = 0xffffff1c;
static const SNColorToken kPlaceholderFill = 0x1d2024ff;

static const unsigned short kKeyEscape = 53, kKeySpace = 49, kKeyLeft = 123, kKeyRight = 124;
static const unsigned short kKeyEqual = 24, kKeyKeypadPlus = 69, kKeyMinus = 27, kKeyKeypadMinus = 78;
static const unsigned short kKeyZero = 29, kKeyKeypadZero = 82, kKeyC = 8, kKeyS = 1;

static BOOL IsSVGFile(SNFile *file) {
    return [file.mimeType isEqualToString:@"image/svg+xml"] || [file.fileType.lowercaseString isEqualToString:@"svg"];
}

static BOOL IsImageFileType(SNFile *file) {
    if ([file.mimeType hasPrefix:@"image/"]) return YES;
    NSString *ft = file.fileType.lowercaseString;
    if (!ft.length) return NO;
    static NSSet<NSString *> *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        types = [NSSet setWithObjects:@"png", @"jpg", @"jpeg", @"gif", @"webp", @"bmp", @"tiff", @"tif", @"heic", @"heif", @"avif", @"ico", @"svg", nil];
    });
    return [types containsObject:ft];
}

static NSURL *_Nullable LargestThumbnailURL(SNFile *file) {
    if (!file.thumbnailURLs.count) return nil;
    NSNumber *best = nil;
    for (NSNumber *size in file.thumbnailURLs) {
        if (!best || size.doubleValue > best.doubleValue) best = size;
    }
    return best ? file.thumbnailURLs[best] : nil;
}

BOOL SNCanPreviewImageFile(SNFile *file) {
    if (!file || [file.mode isEqualToString:@"tombstone"]) return NO;
    if (!IsImageFileType(file)) return NO;
    if (IsSVGFile(file)) return file.thumbnailURLs.count > 0;
    if (file.isExternal) return file.thumbnailURLs.count > 0;
    return file.localURL != nil || file.privateURL != nil || file.thumbnailURLs.count > 0;
}

#pragma mark - Canvas view

@interface SNImageLightboxCanvas : NSView
@property (nonatomic, nullable) SNFile *file;
@property (nonatomic, nullable) NSURL *directURL;
@property (nonatomic) CGFloat zoomScale;
@property (nonatomic) NSPoint panOffset;
@property (nonatomic, readonly) NSRect drawnImageRect;
@property (nonatomic, copy, nullable) void (^onBackdropClick)(void);
@property (nonatomic, copy, nullable) void (^onZoomChanged)(void);
- (nullable CGImageRef)currentCGImage;
- (void)setZoomScale:(CGFloat)zoomScale anchor:(NSPoint)anchor;
- (void)resetTransform;
@end

@implementation SNImageLightboxCanvas {
    NSPoint _dragStart;
    NSPoint _panAtDragStart;
    BOOL _mouseDownOnImage;
    BOOL _didDrag;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _zoomScale = kMinZoom;
    self.wantsLayer = YES;
    return self;
}

- (BOOL)isFlipped { return YES; }

- (nullable NSURL *)primaryURL {
    if (_directURL) return _directURL;
    if (!_file) return nil;
    if (_file.localURL) return _file.localURL;
    if (!IsSVGFile(_file) && _file.privateURL) return _file.privateURL;
    return LargestThumbnailURL(_file);
}

- (nullable NSURL *)fallbackURL {
    if (_directURL || !_file) return nil;
    NSURL *primary = [self primaryURL];
    NSURL *thumb = LargestThumbnailURL(_file);
    return (thumb && ![thumb isEqual:primary]) ? thumb : nil;
}

- (CGFloat)requestedPixels {
    CGFloat scale = self.window.backingScaleFactor ?: 2.0;
    CGFloat stage = MAX(MAX(self.bounds.size.width - 2 * kStagePadding, 320), MAX(self.bounds.size.height - kTopBarHeight - 2 * kStagePadding, 240));
    CGFloat wanted = stage * scale * MAX(1.0, _zoomScale);
    return MIN(6144.0, MAX(1024.0, wanted));
}

- (nullable CGImageRef)currentCGImage {
    NSURL *primary = [self primaryURL];
    CGImageRef image = primary ? [self.imageHolder imageWithURL:primary pixels:[self requestedPixels]] : NULL;
    if (image) return image;
    NSURL *fallback = [self fallbackURL];
    return fallback ? [self.imageHolder imageWithURL:fallback pixels:1024.0] : NULL;
}

- (NSRect)stageRect {
    CGFloat top = kTopBarHeight + kStagePadding;
    CGFloat w = MAX(1.0, self.bounds.size.width - 2 * kStagePadding);
    CGFloat h = MAX(1.0, self.bounds.size.height - top - kStagePadding);
    return NSMakeRect(kStagePadding, top, w, h);
}

- (NSRect)fitRectForNaturalSize:(NSSize)natural {
    NSRect stage = [self stageRect];
    if (natural.width <= 0 || natural.height <= 0) {
        CGFloat w = MIN(260, stage.size.width), h = MIN(180, stage.size.height);
        return NSMakeRect(round(NSMidX(stage) - w / 2), round(NSMidY(stage) - h / 2), w, h);
    }
    CGFloat scale = self.window.backingScaleFactor ?: 2.0;
    // Natural size in points at 1:1 display pixels, allowing up to 1.5x upscale for small images while fitting stage.
    CGFloat maxNaturalW = (natural.width / scale) * 1.5;
    CGFloat maxNaturalH = (natural.height / scale) * 1.5;
    CGFloat fitW = MIN(stage.size.width, MAX(natural.width / scale, MIN(stage.size.width, maxNaturalW)));
    CGFloat fitH = MIN(stage.size.height, MAX(natural.height / scale, MIN(stage.size.height, maxNaturalH)));
    CGFloat ratio = MIN(stage.size.width / natural.width, stage.size.height / natural.height);
    // If image is smaller than the stage at 1:1 pixels, cap fit at 1.5x points (or natural points for crisp screenshots).
    CGFloat capRatio = MIN(fitW / natural.width, fitH / natural.height);
    CGFloat usedRatio = MIN(ratio, MAX(1.0 / scale, capRatio));
    // For regular screenshots/photos larger than 160pt, fill the stage up to natural pixels (ratio).
    if (natural.width / scale >= 160 || natural.height / scale >= 160) {
        usedRatio = MIN(ratio, 1.0);
    }
    CGFloat w = MAX(1.0, round(natural.width * usedRatio));
    CGFloat h = MAX(1.0, round(natural.height * usedRatio));
    return NSMakeRect(round(NSMidX(stage) - w / 2), round(NSMidY(stage) - h / 2), w, h);
}

- (NSSize)naturalSizeForImage:(nullable CGImageRef)image {
    if (image) return NSMakeSize(CGImageGetWidth(image), CGImageGetHeight(image));
    if (_file && _file.originalSize.width > 0 && _file.originalSize.height > 0) return _file.originalSize;
    return NSZeroSize;
}

- (void)clampPanForFitRect:(NSRect)fit {
    if (_zoomScale <= kMinZoom + 0.001) {
        _panOffset = NSZeroPoint;
        return;
    }
    NSRect stage = [self stageRect];
    CGFloat scaledW = fit.size.width * _zoomScale;
    CGFloat scaledH = fit.size.height * _zoomScale;
    CGFloat maxPanX = MAX(0.0, (scaledW - stage.size.width) * 0.5 + 48.0);
    CGFloat maxPanY = MAX(0.0, (scaledH - stage.size.height) * 0.5 + 48.0);
    _panOffset.x = MAX(-maxPanX, MIN(maxPanX, _panOffset.x));
    _panOffset.y = MAX(-maxPanY, MIN(maxPanY, _panOffset.y));
}

- (NSRect)imageRectForNaturalSize:(NSSize)natural {
    NSRect fit = [self fitRectForNaturalSize:natural];
    [self clampPanForFitRect:fit];
    CGFloat w = fit.size.width * _zoomScale;
    CGFloat h = fit.size.height * _zoomScale;
    CGFloat cx = NSMidX(fit) + _panOffset.x;
    CGFloat cy = NSMidY(fit) + _panOffset.y;
    return NSMakeRect(round(cx - w * 0.5), round(cy - h * 0.5), round(w), round(h));
}

- (void)setZoomScale:(CGFloat)zoomScale anchor:(NSPoint)anchor {
    CGFloat clamped = MAX(kMinZoom, MIN(kMaxZoom, zoomScale));
    if (fabs(clamped - _zoomScale) < 0.001) return;
    NSSize natural = [self naturalSizeForImage:[self currentCGImage]];
    NSRect fit = [self fitRectForNaturalSize:natural];
    if (clamped <= kMinZoom + 0.001) {
        _zoomScale = kMinZoom;
        _panOffset = NSZeroPoint;
    } else {
        CGFloat factor = clamped / _zoomScale;
        CGFloat dx = anchor.x - (NSMidX(fit) + _panOffset.x);
        CGFloat dy = anchor.y - (NSMidY(fit) + _panOffset.y);
        _panOffset.x += dx * (1.0 - factor);
        _panOffset.y += dy * (1.0 - factor);
        _zoomScale = clamped;
        [self clampPanForFitRect:fit];
    }
    self.needsDisplay = YES;
    if (self.onZoomChanged) self.onZoomChanged();
}

- (void)resetTransform {
    _zoomScale = kMinZoom;
    _panOffset = NSZeroPoint;
    self.needsDisplay = YES;
    if (self.onZoomChanged) self.onZoomChanged();
}

- (void)drawRect:(NSRect)dirtyRect {
    [SNColor(kBackdropColor) setFill];
    NSRectFill(self.bounds);

    CGImageRef image = [self currentCGImage];
    NSSize natural = [self naturalSizeForImage:image];
    NSRect rect = [self imageRectForNaturalSize:natural];
    _drawnImageRect = rect;

    CGFloat radius = _zoomScale <= kMinZoom + 0.01 ? SNRadiusLarge : 0.0;
    NSBezierPath *clip = radius > 0 ? [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius]
                                    : [NSBezierPath bezierPathWithRect:rect];
    [SNColor(kPlaceholderFill) setFill];
    [clip fill];

    if (image) {
        CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
        CGContextSaveGState(ctx);
        [clip addClip];
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextTranslateCTM(ctx, 0, NSMaxY(rect) + NSMinY(rect));
        CGContextScaleCTM(ctx, 1, -1);
        CGContextDrawImage(ctx, rect, image);
        CGContextRestoreGState(ctx);
    }

    if (radius > 0) {
        [SNColor(kImageFrameStroke) setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, 0.5, 0.5) xRadius:radius - 0.5 yRadius:radius - 0.5] stroke];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    _dragStart = p;
    _panAtDragStart = _panOffset;
    _didDrag = NO;
    _mouseDownOnImage = NSPointInRect(p, _drawnImageRect);
    if (!_mouseDownOnImage && p.y > kTopBarHeight) {
        if (self.onBackdropClick) self.onBackdropClick();
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (!_mouseDownOnImage || _zoomScale <= kMinZoom + 0.01) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    CGFloat dx = p.x - _dragStart.x, dy = p.y - _dragStart.y;
    if (fabs(dx) > 3 || fabs(dy) > 3) _didDrag = YES;
    if (!_didDrag) return;
    _panOffset = NSMakePoint(_panAtDragStart.x + dx, _panAtDragStart.y + dy);
    [self clampPanForFitRect:[self fitRectForNaturalSize:[self naturalSizeForImage:[self currentCGImage]]]];
    self.needsDisplay = YES;
}

- (void)mouseUp:(NSEvent *)event {
    if (!_mouseDownOnImage) return;
    _mouseDownOnImage = NO;
    if (_didDrag) {
        _didDrag = NO;
        return;
    }
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(p, _drawnImageRect)) return;
    if (_zoomScale > kMinZoom + 0.01) [self resetTransform];
    else [self setZoomScale:kClickToggleZoom anchor:p];
}

- (void)magnifyWithEvent:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    [self setZoomScale:_zoomScale * (1.0 + event.magnification) anchor:p];
}

- (void)scrollWheel:(NSEvent *)event {
    if ((event.modifierFlags & NSEventModifierFlagCommand) != 0) {
        NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
        CGFloat factor = 1.0 + MAX(-0.25, MIN(0.25, event.scrollingDeltaY * 0.01));
        [self setZoomScale:_zoomScale * factor anchor:p];
        return;
    }
    if (_zoomScale <= kMinZoom + 0.01) return;
    CGFloat scale = event.hasPreciseScrollingDeltas ? 1.0 : 12.0;
    _panOffset.x += event.scrollingDeltaX * scale;
    _panOffset.y += event.scrollingDeltaY * scale;
    [self clampPanForFitRect:[self fitRectForNaturalSize:[self naturalSizeForImage:[self currentCGImage]]]];
    self.needsDisplay = YES;
}

- (NSCursor *)cursorAtPoint:(NSPoint)point {
    if (!NSPointInRect(point, _drawnImageRect)) return NSCursor.arrowCursor;
    if (_zoomScale > kMinZoom + 0.01) return _didDrag ? NSCursor.closedHandCursor : NSCursor.openHandCursor;
    if (@available(macOS 15, *)) return NSCursor.zoomInCursor;
    return NSCursor.pointingHandCursor;
}

@end

#pragma mark - Overlay container

@interface SNImageLightboxOverlay : NSView
@property (nonatomic, copy, nullable) void (^onLayout)(void);
@end

@implementation SNImageLightboxOverlay
- (BOOL)isFlipped { return YES; }
- (void)layout {
    [super layout];
    if (self.onLayout) self.onLayout();
}
@end

#pragma mark - Top bar

@interface SNImageLightboxTopBar : NSView
@end

@implementation SNImageLightboxTopBar
- (BOOL)isFlipped { return YES; }
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)drawRect:(NSRect)dirtyRect {
    [SNColor(kTopBarColor) setFill];
    NSRectFill(self.bounds);
    [SNColor(kTopBarHairline) setFill];
    NSRectFill(NSMakeRect(0, self.bounds.size.height - 1, self.bounds.size.width, 1));
}
@end

#pragma mark - Lightbox controller

@implementation SNImageLightbox {
    __weak NSWindow *_window;
    NSArray<SNFile *> *_files;
    NSURL *_directURL;
    NSString *_directTitle;
    NSUInteger _index;
    SNImageLightboxOverlay *_overlay;
    SNImageLightboxCanvas *_canvas;
    SNImageLightboxTopBar *_topBar;
    SNLabel *_titleLabel, *_metaLabel;
    SNButton *_zoomOutButton, *_zoomResetButton, *_zoomInButton;
    SNButton *_copyButton, *_downloadButton, *_browserButton, *_closeButton;
    SNButton *_prevButton, *_nextButton;
    id _keyMonitor;
    id _closeObserver;
}

static SNImageLightbox *currentLightbox;

+ (SNImageLightbox *)current { return currentLightbox; }

+ (instancetype)showFiles:(NSArray<SNFile *> *)files index:(NSUInteger)index inWindow:(NSWindow *)window {
    if (!files.count) return nil;
    NSWindow *target = window ?: NSApp.keyWindow ?: NSApp.mainWindow;
    SNOverlayHost *host = [SNOverlayHost hostForWindow:target];
    if (!host) return nil;
    [currentLightbox close];
    SNImageLightbox *box = [self new];
    box->_window = target;
    box->_files = [files copy];
    box->_index = MIN(index, files.count - 1);
    [box buildInHost:host];
    currentLightbox = box;
    return box;
}

+ (instancetype)showImageURL:(NSURL *)url title:(NSString *)title inWindow:(NSWindow *)window {
    if (!url) return nil;
    NSWindow *target = window ?: NSApp.keyWindow ?: NSApp.mainWindow;
    SNOverlayHost *host = [SNOverlayHost hostForWindow:target];
    if (!host) return nil;
    [currentLightbox close];
    SNImageLightbox *box = [self new];
    box->_window = target;
    box->_directURL = url;
    box->_directTitle = [title copy];
    [box buildInHost:host];
    currentLightbox = box;
    return box;
}

- (SNFile *)currentFile { return _index < _files.count ? _files[_index] : nil; }
- (NSUInteger)currentIndex { return _index; }
- (NSUInteger)imageCount { return _files.count ?: (_directURL ? 1 : 0); }
- (CGFloat)zoomScale { return _canvas ? _canvas.zoomScale : kMinZoom; }
- (NSView *)overlayView { return _overlay; }

static SNButton *MakeBarIconButton(NSString *icon, NSString *tooltipKey, void (^action)(SNButton *)) {
    SNButton *button = [SNButton iconButtonNamed:icon size:kActionSize iconSize:16];
    button.fillColor = kControlFill;
    button.hoverFillColor = kControlHover;
    button.borderColor = kControlBorder;
    button.cornerRadius = SNRadiusBase;
    button.contentColor = SNColorContentInvSec;
    button.hoverContentColor = button.pressedContentColor = SNColorContentInvPry;
    button.disabledAlpha = 0.35;
    button.tooltip = SNLocalized(tooltipKey);
    button.action = action;
    return button;
}

static SNButton *MakeNavButton(NSString *icon, NSString *tooltipKey, void (^action)(SNButton *)) {
    SNButton *button = [SNButton iconButtonNamed:icon size:kNavButtonSize iconSize:18];
    button.fillColor = 0x111317cc;
    button.hoverFillColor = 0x26292fe6;
    button.borderColor = kControlBorder;
    button.cornerRadius = kNavButtonSize / 2;
    button.contentColor = SNColorContentInvPry;
    button.hoverContentColor = button.pressedContentColor = SNColorContentInvPry;
    button.disabledAlpha = 0.28;
    button.tooltip = SNLocalized(tooltipKey);
    button.action = action;
    return button;
}

- (void)buildInHost:(SNOverlayHost *)host {
    __weak SNImageLightbox *weakSelf = self;
    _overlay = [[SNImageLightboxOverlay alloc] initWithFrame:host.bounds];
    _overlay.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _overlay.wantsLayer = YES;
    _overlay.onLayout = ^{ [weakSelf layoutOverlay]; };
    [host addSubview:_overlay];

    _canvas = [[SNImageLightboxCanvas alloc] initWithFrame:_overlay.bounds];
    _canvas.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _canvas.onBackdropClick = ^{ [weakSelf close]; };
    _canvas.onZoomChanged = ^{ [weakSelf syncZoomUI]; };
    [_overlay addSubview:_canvas];

    _topBar = [[SNImageLightboxTopBar alloc] initWithFrame:NSMakeRect(0, 0, _overlay.bounds.size.width, kTopBarHeight)];
    [_overlay addSubview:_topBar];

    _titleLabel = [SNLabel labelWithText:@"" font:SNFont(SNFontSizeBase, SNFontWeightBold) color:SNColorContentInvPry];
    _titleLabel.lineHeight = 20;
    _metaLabel = [SNLabel labelWithText:@"" font:SNFont(SNFontSizeCaption, SNFontWeightRegular) color:SNColorContentInvSec];
    _metaLabel.lineHeight = 16;
    [_topBar addSubview:_titleLabel];
    [_topBar addSubview:_metaLabel];

    _zoomOutButton = MakeBarIconButton(@"zoom-out", @"files.preview.zoomOut", ^(SNButton *b) { [weakSelf zoomOut]; });
    _zoomResetButton = [[SNButton alloc] initWithFrame:NSZeroRect];
    _zoomResetButton.title = @"100%";
    _zoomResetButton.font = SNFont(SNFontSizeCaption, SNFontWeightBold);
    _zoomResetButton.fillColor = kControlFill;
    _zoomResetButton.hoverFillColor = kControlHover;
    _zoomResetButton.borderColor = kControlBorder;
    _zoomResetButton.cornerRadius = SNRadiusBase;
    _zoomResetButton.contentColor = SNColorContentInvSec;
    _zoomResetButton.hoverContentColor = _zoomResetButton.pressedContentColor = SNColorContentInvPry;
    _zoomResetButton.tooltip = SNLocalized(@"files.preview.zoomReset");
    _zoomResetButton.action = ^(SNButton *b) { [weakSelf resetZoom]; };
    _zoomInButton = MakeBarIconButton(@"zoom-in", @"files.preview.zoomIn", ^(SNButton *b) { [weakSelf zoomIn]; });
    _copyButton = MakeBarIconButton(@"copy", @"files.preview.copy", ^(SNButton *b) { [weakSelf copyCurrentImage]; });
    _downloadButton = MakeBarIconButton(@"download", @"channel.file.download", ^(SNButton *b) { [weakSelf downloadCurrent]; });
    _browserButton = MakeBarIconButton(@"new-window", @"channel.file.browser", ^(SNButton *b) { [weakSelf openCurrentInBrowser]; });
    _closeButton = MakeBarIconButton(@"close", @"files.preview.close", ^(SNButton *b) { [weakSelf close]; });
    for (NSView *btn in @[ _zoomOutButton, _zoomResetButton, _zoomInButton, _copyButton, _downloadButton, _browserButton, _closeButton ]) {
        [_topBar addSubview:btn];
    }

    if (_files.count > 1) {
        _prevButton = MakeNavButton(@"caret-left-full", @"files.preview.prev", ^(SNButton *b) { [weakSelf showPrevious]; });
        _nextButton = MakeNavButton(@"caret-right-full", @"files.preview.next", ^(SNButton *b) { [weakSelf showNext]; });
        [_overlay addSubview:_prevButton];
        [_overlay addSubview:_nextButton];
    }

    [self syncCurrentItem];
    [self layoutOverlay];

    // Subtle fade-in matching SNConfirmDialog's 80 ms cadence.
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0;
    fade.toValue = @1;
    fade.duration = kOpenDuration;
    [_overlay.layer addAnimation:fade forKey:@"open"];

    _keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        SNImageLightbox *box = weakSelf;
        if (!box) return event;
        if (event.window && box->_window && event.window != box->_window) return event;
        return [box handleKeyEvent:event] ? nil : event;
    }];
    _closeObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification object:_window queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [weakSelf close];
    }];
}

- (void)syncCurrentItem {
    SNFile *file = self.currentFile;
    _canvas.file = file;
    _canvas.directURL = _directURL;
    [_canvas resetTransform];

    NSString *title = file ? (file.title.length ? file.title : file.name) : (_directTitle.length ? _directTitle : _directURL.lastPathComponent ?: @"");
    _titleLabel.text = title ?: @"";

    NSMutableArray<NSString *> *parts = [NSMutableArray new];
    if (_files.count > 1) [parts addObject:[NSString stringWithFormat:@"%lu / %lu", (unsigned long)(_index + 1), (unsigned long)_files.count]];
    if (file && file.originalSize.width > 0 && file.originalSize.height > 0) {
        [parts addObject:[NSString stringWithFormat:@"%.0f × %.0f", file.originalSize.width, file.originalSize.height]];
    }
    _metaLabel.text = [parts componentsJoinedByString:@" · "];
    _metaLabel.hidden = parts.count == 0;

    _downloadButton.hidden = !(file && !file.isExternal && (file.downloadURL || file.privateURL));
    NSURL *browserURL = [self currentBrowserURL];
    _browserButton.hidden = browserURL == nil;

    if (_prevButton) _prevButton.enabled = _index > 0;
    if (_nextButton) _nextButton.enabled = _index + 1 < _files.count;
    [self syncZoomUI];
    [self layoutOverlay];
}

- (void)syncZoomUI {
    int pct = (int)llround(_canvas.zoomScale * 100.0);
    _zoomResetButton.title = [NSString stringWithFormat:@"%d%%", pct];
    _zoomOutButton.enabled = _canvas.zoomScale > kMinZoom + 0.01;
    _zoomInButton.enabled = _canvas.zoomScale < kMaxZoom - 0.01;
}

- (void)layoutOverlay {
    CGFloat w = _overlay.bounds.size.width, h = _overlay.bounds.size.height;
    _topBar.frame = NSMakeRect(0, 0, w, kTopBarHeight);
    CGFloat buttonY = round((kTopBarHeight - kActionSize) * 0.5);
    CGFloat rx = w - kTopBarRightInset;

    NSArray<SNButton *> *rightButtons = @[ _closeButton, _browserButton, _downloadButton, _copyButton, _zoomInButton, _zoomResetButton, _zoomOutButton ];
    for (SNButton *button in rightButtons) {
        if (button.hidden) continue;
        CGFloat bw = (button == _zoomResetButton) ? 50.0 : kActionSize;
        rx -= bw;
        button.frame = NSMakeRect(rx, buttonY, bw, kActionSize);
        rx -= kActionGap;
    }

    CGFloat titleX = kTrafficLightsClearance;
    CGFloat titleMaxW = MAX(40.0, rx - titleX - 12.0);
    if (_metaLabel.hidden) {
        _titleLabel.frame = NSMakeRect(titleX, round((kTopBarHeight - 20.0) * 0.5), titleMaxW, 20.0);
    } else {
        _titleLabel.frame = NSMakeRect(titleX, 9.0, titleMaxW, 20.0);
        _metaLabel.frame = NSMakeRect(titleX, 31.0, titleMaxW, 16.0);
    }

    if (_prevButton && _nextButton) {
        CGFloat navY = round(kTopBarHeight + (h - kTopBarHeight - kNavButtonSize) * 0.5);
        _prevButton.frame = NSMakeRect(16.0, navY, kNavButtonSize, kNavButtonSize);
        _nextButton.frame = NSMakeRect(w - 16.0 - kNavButtonSize, navY, kNavButtonSize, kNavButtonSize);
    }
    _canvas.needsDisplay = YES;
}

- (nullable NSURL *)currentBrowserURL {
    SNFile *file = self.currentFile;
    if (file) return file.isExternal ? (file.privateURL ?: file.permalink) : (file.permalink ?: file.privateURL);
    return _directURL;
}

- (void)openCurrentInBrowser {
    NSURL *url = [self currentBrowserURL];
    if (url) [NSWorkspace.sharedWorkspace openURL:url];
}

- (void)downloadCurrent {
    SNFile *file = self.currentFile;
    if (file && !file.isExternal) SNDownloadFile(file, nil);
}

- (BOOL)copyCurrentImage {
    CGImageRef cg = [_canvas currentCGImage];
    if (!cg) return NO;
    NSImage *image = [[NSImage alloc] initWithCGImage:cg size:NSMakeSize(CGImageGetWidth(cg), CGImageGetHeight(cg))];
    if (!image) return NO;
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    BOOL ok = [pb writeObjects:@[ image ]];
    if (ok) {
        _copyButton.icon.iconName = @"check";
        _copyButton.tooltip = SNLocalized(@"files.preview.copied");
        __weak SNImageLightbox *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            SNImageLightbox *box = weakSelf;
            if (!box || !box->_overlay.superview) return;
            box->_copyButton.icon.iconName = @"copy";
            box->_copyButton.tooltip = SNLocalized(@"files.preview.copy");
        });
    }
    return ok;
}

- (void)showNext {
    if (_index + 1 >= _files.count) return;
    _index++;
    [self syncCurrentItem];
}

- (void)showPrevious {
    if (_index == 0 || !_files.count) return;
    _index--;
    [self syncCurrentItem];
}

- (void)zoomIn {
    NSRect stage = NSMakeRect(kStagePadding, kTopBarHeight + kStagePadding, _canvas.bounds.size.width - 2 * kStagePadding,
                              _canvas.bounds.size.height - kTopBarHeight - 2 * kStagePadding);
    [_canvas setZoomScale:_canvas.zoomScale * kZoomStep anchor:NSMakePoint(NSMidX(stage), NSMidY(stage))];
}

- (void)zoomOut {
    NSRect stage = NSMakeRect(kStagePadding, kTopBarHeight + kStagePadding, _canvas.bounds.size.width - 2 * kStagePadding,
                              _canvas.bounds.size.height - kTopBarHeight - 2 * kStagePadding);
    [_canvas setZoomScale:_canvas.zoomScale / kZoomStep anchor:NSMakePoint(NSMidX(stage), NSMidY(stage))];
}

- (void)resetZoom { [_canvas resetTransform]; }

- (BOOL)handleKeyEvent:(NSEvent *)event {
    if (!_overlay.superview) return NO;
    if (SNConfirmDialog.current) return NO;
    NSEventModifierFlags mods = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    BOOL cmd = (mods & NSEventModifierFlagCommand) != 0;
    BOOL noExtraMods = (mods & (NSEventModifierFlagControl | NSEventModifierFlagOption)) == 0;
    unsigned short code = event.keyCode;
    if (code == kKeyEscape || (code == kKeySpace && !cmd && noExtraMods)) {
        [self close];
        return YES;
    }
    if (code == kKeyLeft && !cmd) {
        [self showPrevious];
        return YES;
    }
    if (code == kKeyRight && !cmd) {
        [self showNext];
        return YES;
    }
    if ((code == kKeyEqual || code == kKeyKeypadPlus) && noExtraMods) {
        [self zoomIn];
        return YES;
    }
    if ((code == kKeyMinus || code == kKeyKeypadMinus) && noExtraMods) {
        [self zoomOut];
        return YES;
    }
    if ((code == kKeyZero || code == kKeyKeypadZero) && noExtraMods) {
        [self resetZoom];
        return YES;
    }
    if (cmd && noExtraMods && code == kKeyC) {
        [self copyCurrentImage];
        return YES;
    }
    if (cmd && noExtraMods && code == kKeyS) {
        [self downloadCurrent];
        return YES;
    }
    return NO;
}

- (void)close {
    if (!_overlay) return;
    if (currentLightbox == self) currentLightbox = nil;
    if (_keyMonitor) {
        [NSEvent removeMonitor:_keyMonitor];
        _keyMonitor = nil;
    }
    if (_closeObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_closeObserver];
        _closeObserver = nil;
    }
    SNReleaseViewImages(_overlay);
    [_overlay removeFromSuperview];
    _overlay = nil;
    _canvas = nil;
}

- (void)dealloc { [self close]; }

@end
