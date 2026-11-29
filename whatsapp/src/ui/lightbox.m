// Full-window translucent media lightbox overlay with async ImageIO decode, 1:1/fit zoom, Save As, and Finder/Preview actions.
#import "ui/lightbox.h"

#import <QuartzCore/QuartzCore.h>

#import "mc_image.h"
#import "mc_mem.h"
#import "mc_view.h"
#import "ui/controls.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

static const CGFloat kWALightboxHeaderHeight = 56.0;
static const CGFloat kWALightboxCaptionHeight = 56.0;
static const NSUInteger kWALightboxMaxDecodePx = 2560;

static NSString *WALightboxFormatBytes(uint64_t bytes) {
    if (bytes == 0) return @"";
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", (unsigned long long)bytes];
    double kb = (double)bytes / 1024.0;
    if (kb < 1024.0) return [NSString stringWithFormat:@"%.0f KB", kb];
    double mb = kb / 1024.0;
    return (mb < 1024.0) ? [NSString stringWithFormat:@"%.1f MB", mb] : [NSString stringWithFormat:@"%.2f GB", mb / 1024.0];
}

static WAButton *WALightboxMakeBtn(NSString * _Nullable title, WAIconName icon, BOOL hasIcon, WAButtonStyle style, void (^onPress)(void)) {
    WAButton *b = [[WAButton alloc] initWithFrame:NSZeroRect title:title icon:icon hasIcon:hasIcon style:style];
    b.onPress = onPress;
    return b;
}

#pragma mark - Lightbox Leaf Views

@interface WALightboxHeaderView : MCDrawnView
@property (nonatomic, copy) NSString *titleText;
@property (nonatomic, copy, nullable) NSString *subtitleText;
@end

@implementation WALightboxHeaderView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    CGRect b = self.bounds;

    CGColorRef bg = WAColorCreateCG(WAColorHex(0x000000, 0.45));
    CGContextSetFillColorWithColor(ctx, bg);
    CGContextFillRect(ctx, b);
    CGColorRelease(bg);

    CGFloat maxW = MAX(80.0, b.size.width - 320.0);
    CGColorRef white = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.96)), sub = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.68));
    [eng drawSingleLineText:_titleText ?: @"Media" inContext:ctx rect:CGRectMake(20.0, 10.0, maxW, 19.0)
                      style:typo->headerTitle color:white alignment:NSTextAlignmentLeft];
    if (_subtitleText.length > 0) {
        [eng drawSingleLineText:_subtitleText inContext:ctx rect:CGRectMake(20.0, 30.0, maxW, 16.0)
                          style:typo->headerSubtitle color:sub alignment:NSTextAlignmentLeft];
    }
    CGColorRelease(white); CGColorRelease(sub);
}
@end

@interface WALightboxImageCanvas : MCDrawnView
@property (nonatomic) BOOL zoomedActualSize;
@property (nonatomic) CGSize viewportSize;
@property (nonatomic, copy, nullable) void (^onToggleZoom)(void);
@property (nonatomic, copy, nullable) void (^onClickBackdrop)(void);
- (void)setImage:(nullable CGImageRef)image;
- (void)relayoutForViewport:(CGSize)viewport;
@end

@implementation WALightboxImageCanvas {
    CGImageRef _image;
    CGRect _drawnImageRect;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)dealloc { if (_image) { CGImageRelease(_image); _image = NULL; } }

- (void)setImage:(nullable CGImageRef)image {
    if (_image == image) return;
    if (_image) CGImageRelease(_image);
    _image = image ? CGImageRetain(image) : NULL;
    [self relayoutForViewport:_viewportSize];
    [self setNeedsDisplay:YES];
}

- (void)relayoutForViewport:(CGSize)vp {
    _viewportSize = vp;
    if (!_image || vp.width <= 0.0 || vp.height <= 0.0) {
        _drawnImageRect = CGRectZero;
        self.frame = CGRectMake(0.0, 0.0, MAX(1.0, vp.width), MAX(1.0, vp.height));
        return;
    }
    CGFloat iw = (CGFloat)CGImageGetWidth(_image), ih = (CGFloat)CGImageGetHeight(_image);
    if (_zoomedActualSize) {
        CGFloat cw = MAX(vp.width, iw + 48.0), ch = MAX(vp.height, ih + 48.0);
        self.frame = CGRectMake(0.0, 0.0, cw, ch);
        _drawnImageRect = CGRectMake(floor((cw - iw) * 0.5), floor((ch - ih) * 0.5), iw, ih);
    } else {
        CGFloat sc = MIN(1.0, MIN(MAX(40.0, vp.width - 48.0) / MAX(1.0, iw), MAX(40.0, vp.height - 48.0) / MAX(1.0, ih)));
        CGFloat dw = floor(iw * sc), dh = floor(ih * sc);
        self.frame = CGRectMake(0.0, 0.0, vp.width, vp.height);
        _drawnImageRect = CGRectMake(floor((vp.width - dw) * 0.5), floor((vp.height - dh) * 0.5), dw, dh);
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (_image && CGRectContainsPoint(_drawnImageRect, pt)) { if (self.onToggleZoom) self.onToggleZoom(); }
    else if (self.onClickBackdrop) self.onClickBackdrop();
}

- (void)drawRect:(NSRect)dirtyRect {
    if (!_image || CGRectIsEmpty(_drawnImageRect)) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    CGContextSaveGState(ctx);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    MCAddRoundedRectPath(ctx, _drawnImageRect, _zoomedActualSize ? 2.0 : 8.0);
    CGContextClip(ctx);
    CGContextTranslateCTM(ctx, 0.0, CGRectGetMinY(_drawnImageRect) + CGRectGetMaxY(_drawnImageRect));
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextDrawImage(ctx, _drawnImageRect, _image);
    CGContextRestoreGState(ctx);
}
@end

@interface WALightboxMediaCard : MCDrawnView
@property (nonatomic) WAIconName icon;
@property (nonatomic, copy) NSString *fileTitle;
@property (nonatomic, copy, nullable) NSString *metaText;
@end

@implementation WALightboxMediaCard
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemeDarkPalette();
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    CGRect b = self.bounds;

    CGColorRef bg = WAColorCreateCG(pal->bgElevated), border = WAColorCreateCG(pal->separator);
    MCFillRoundedRect(ctx, b, 16.0, bg);
    MCStrokeRoundedRect(ctx, CGRectInset(b, 0.5, 0.5), 16.0, 1.0, border);
    CGColorRelease(bg); CGColorRelease(border);

    CGColorRef acc = WAColorCreateCG(pal->accent), primary = WAColorCreateCG(pal->textPrimary), sec = WAColorCreateCG(pal->textSecondary);
    WADrawIcon(ctx, _icon, CGRectMake(floor((b.size.width - 44.0) * 0.5), 28.0, 44.0, 44.0), acc);
    [eng drawSingleLineText:_fileTitle ?: @"Media file" inContext:ctx rect:CGRectMake(20.0, 84.0, MAX(0.0, b.size.width - 40.0), 22.0)
                      style:typo->headerTitle color:primary alignment:NSTextAlignmentCenter];
    if (_metaText.length > 0) {
        [eng drawSingleLineText:_metaText inContext:ctx rect:CGRectMake(20.0, 108.0, MAX(0.0, b.size.width - 40.0), 18.0)
                          style:typo->preview color:sec alignment:NSTextAlignmentCenter];
    }
    CGColorRelease(acc); CGColorRelease(primary); CGColorRelease(sec);
}
@end

@interface WALightboxCaptionView : MCDrawnView
@property (nonatomic, copy, nullable) NSString *captionText;
@end

@implementation WALightboxCaptionView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }

- (void)drawRect:(NSRect)dirtyRect {
    if (!_captionText.length) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    CGRect b = self.bounds;
    CGColorRef bg = WAColorCreateCG(WAColorHex(0x000000, 0.52)), white = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.94));
    CGContextSetFillColorWithColor(ctx, bg);
    CGContextFillRect(ctx, b);
    [[WATextMeasureEngine sharedEngine] drawWrappedText:_captionText inContext:ctx
                                                   rect:CGRectMake(28.0, 10.0, MAX(0.0, b.size.width - 56.0), MAX(16.0, b.size.height - 20.0))
                                                  style:WAThemeTypography()->messageBody italic:NO alignment:NSTextAlignmentCenter color:white];
    CGColorRelease(bg); CGColorRelease(white);
}
@end

#pragma mark - WAMediaLightboxOverlay

@implementation WAMediaLightboxOverlay {
    BOOL _visible, _showingImage;
    WAMessage *_message;
    uint64_t _decodeGen;

    WALightboxHeaderView *_headerView;
    WAButton *_zoomButton, *_openButton, *_saveButton, *_closeButton;
    NSScrollView *_imageScrollView;
    WALightboxImageCanvas *_imageCanvas;
    WALightboxMediaCard *_mediaCard;
    WAButton *_cardOpenButton, *_cardRevealButton, *_cardSaveButton;
    WALightboxCaptionView *_captionView;
}

@synthesize visible = _visible;
@synthesize message = _message;

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES; self.clipsToBounds = YES; self.hidden = YES;

    __weak typeof(self) weakSelf = self;
    _headerView = [[WALightboxHeaderView alloc] initWithFrame:NSZeroRect];
    [self addSubview:_headerView];

    _zoomButton = WALightboxMakeBtn(@"1:1", WAIconSearch, NO, WAButtonStyleSecondary, ^{ [weakSelf _toggleZoom]; });
    _openButton = WALightboxMakeBtn(@"Open", WAIconPhoto, NO, WAButtonStyleSecondary, ^{ [weakSelf _openExternally]; });
    _saveButton = WALightboxMakeBtn(@"Save As", WAIconDownload, NO, WAButtonStyleSecondary, ^{ [weakSelf _saveAsAction]; });
    _closeButton = WALightboxMakeBtn(nil, WAIconClose, YES, WAButtonStyleIcon, ^{ [weakSelf dismiss]; });
    _closeButton.accessibilityTitle = @"Close lightbox";
    [_headerView addSubview:_zoomButton]; [_headerView addSubview:_openButton];
    [_headerView addSubview:_saveButton]; [_headerView addSubview:_closeButton];

    _imageScrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _imageScrollView.drawsBackground = NO; _imageScrollView.borderType = NSNoBorder;
    _imageScrollView.hasHorizontalScroller = YES; _imageScrollView.hasVerticalScroller = YES;
    _imageScrollView.autohidesScrollers = YES; _imageScrollView.scrollerStyle = NSScrollerStyleOverlay;
    _imageScrollView.automaticallyAdjustsContentInsets = NO;

    _imageCanvas = [[WALightboxImageCanvas alloc] initWithFrame:NSZeroRect];
    _imageCanvas.onToggleZoom = ^{ [weakSelf _toggleZoom]; };
    _imageCanvas.onClickBackdrop = ^{ [weakSelf dismiss]; };
    _imageScrollView.documentView = _imageCanvas;
    [self addSubview:_imageScrollView];

    _mediaCard = [[WALightboxMediaCard alloc] initWithFrame:NSZeroRect];
    _mediaCard.hidden = YES;
    [self addSubview:_mediaCard];

    _cardOpenButton = WALightboxMakeBtn(@"Quick Open", WAIconPlay, NO, WAButtonStyleAccent, ^{ [weakSelf _openExternally]; });
    _cardRevealButton = WALightboxMakeBtn(@"Reveal in Finder", WAIconDocument, NO, WAButtonStyleSecondary, ^{ [weakSelf _revealInFinder]; });
    _cardSaveButton = WALightboxMakeBtn(@"Save As", WAIconDownload, NO, WAButtonStyleSecondary, ^{ [weakSelf _saveAsAction]; });
    [_mediaCard addSubview:_cardOpenButton]; [_mediaCard addSubview:_cardRevealButton]; [_mediaCard addSubview:_cardSaveButton];

    _captionView = [[WALightboxCaptionView alloc] initWithFrame:NSZeroRect];
    _captionView.hidden = YES;
    [self addSubview:_captionView];

    [self _syncBackdrop];
    [self _layoutSubcomponents];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (BOOL)wantsUpdateLayer { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)_syncBackdrop {
    if (!self.layer) return;
    CGColorRef scrim = WAColorCreateCG(WAColorHex(0x0B0E11, 0.88));
    self.layer.backgroundColor = scrim;
    CGColorRelease(scrim);
}

- (void)updateLayer { [self _syncBackdrop]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self _syncBackdrop]; }
- (void)layout { [super layout]; [self _layoutSubcomponents]; }
- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; [self _layoutSubcomponents]; }

- (void)_layoutSubcomponents {
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    _headerView.frame = CGRectMake(0.0, 0.0, w, kWALightboxHeaderHeight);

    CGFloat btnH = 28.0, btnY = floor((kWALightboxHeaderHeight - btnH) * 0.5), rx = w - 16.0;
    _closeButton.frame = CGRectMake(rx - 30.0, btnY - 1.0, 30.0, 30.0); rx -= 40.0;
    CGFloat sw = [_saveButton preferredWidth]; _saveButton.frame = CGRectMake(rx - sw, btnY, sw, btnH); rx -= (sw + 8.0);
    CGFloat ow = [_openButton preferredWidth]; _openButton.frame = CGRectMake(rx - ow, btnY, ow, btnH); rx -= (ow + 8.0);
    CGFloat zw = [_zoomButton preferredWidth]; _zoomButton.frame = CGRectMake(rx - zw, btnY, zw, btnH);

    CGFloat capH = _captionView.hidden ? 0.0 : kWALightboxCaptionHeight;
    _captionView.frame = CGRectMake(0.0, MAX(kWALightboxHeaderHeight, h - capH), w, capH);

    CGRect stage = CGRectMake(0.0, kWALightboxHeaderHeight, w, MAX(0.0, h - kWALightboxHeaderHeight - capH));
    _imageScrollView.frame = stage;
    [_imageCanvas relayoutForViewport:stage.size];

    CGFloat cardW = MIN(380.0, MAX(260.0, w - 48.0)), cardH = 212.0;
    _mediaCard.frame = CGRectMake(floor((w - cardW) * 0.5), stage.origin.y + floor((stage.size.height - cardH) * 0.5), cardW, cardH);

    CGFloat c1 = [_cardOpenButton preferredWidth], c2 = [_cardRevealButton preferredWidth], c3 = [_cardSaveButton preferredWidth];
    CGFloat cx = floor((cardW - (c1 + c2 + c3 + 16.0)) * 0.5);
    _cardOpenButton.frame = CGRectMake(cx, 152.0, c1, 30.0); cx += c1 + 8.0;
    _cardRevealButton.frame = CGRectMake(cx, 152.0, c2, 30.0); cx += c2 + 8.0;
    _cardSaveButton.frame = CGRectMake(cx, 152.0, c3, 30.0);
}

- (void)showMessage:(WAMessage *)message {
    if (!message) return;
    _message = message; _visible = YES; _decodeGen++; self.hidden = NO;

    NSString *sender = message.fromMe ? @"You" : (message.senderName.length ? message.senderName : (WAFormatPhoneFromJID(message.senderJID) ?: @"Media"));
    _headerView.titleText = sender;
    NSString *ts = WAFormatChatTimestampMs(message.timestampMs), *sz = WALightboxFormatBytes(message.media.fileLength);
    _headerView.subtitleText = sz.length ? [NSString stringWithFormat:@"%@ · %@", ts, sz] : ts;
    [_headerView setNeedsDisplay:YES];

    NSString *caption = message.caption.length ? message.caption : (message.kind != WAMessageKindText ? message.text : nil);
    _captionView.captionText = caption;
    _captionView.hidden = (caption.length == 0);
    if (!_captionView.hidden) [_captionView setNeedsDisplay:YES];

    NSString *path = message.media.localPath;
    BOOL exists = path.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:path];
    BOOL isImg = (message.kind == WAMessageKindImage || message.kind == WAMessageKindSticker);

    _openButton.enabled = _saveButton.enabled = _cardOpenButton.enabled = _cardRevealButton.enabled = _cardSaveButton.enabled = exists;
    _imageCanvas.zoomedActualSize = NO; _zoomButton.title = @"1:1"; [_imageCanvas setImage:NULL];

    if (isImg && exists) {
        _showingImage = YES; _zoomButton.hidden = NO; _imageScrollView.hidden = NO; _mediaCard.hidden = YES;
        uint64_t expectedGen = _decodeGen;
        NSString *targetPath = [path copy];
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            CGImageRef decoded = MCDecodeThumbnailAtPath(targetPath, kWALightboxMaxDecodePx);
            dispatch_async(dispatch_get_main_queue(), ^{
                WAMediaLightboxOverlay *s = weakSelf;
                if (!s || !s->_visible || s->_decodeGen != expectedGen) { if (decoded) CGImageRelease(decoded); return; }
                if (decoded) { [s->_imageCanvas setImage:decoded]; CGImageRelease(decoded); }
                else { [s _fallbackToMediaCard]; }
            });
        });
    } else {
        [self _fallbackToMediaCard];
    }
    [self _layoutSubcomponents];
    if (self.window) [self.window makeFirstResponder:self];
}

- (void)_fallbackToMediaCard {
    _showingImage = NO; _zoomButton.hidden = YES; _imageScrollView.hidden = YES; _mediaCard.hidden = NO;
    WAMessageKind k = _message.kind;
    _mediaCard.icon = (k == WAMessageKindVideo) ? WAIconVideo : ((k == WAMessageKindDocument) ? WAIconDocument : WAIconPhoto);
    NSString *fallback = _message.media.localPath.lastPathComponent;
    _mediaCard.fileTitle = _message.media.fileName.length ? _message.media.fileName : (fallback.length ? fallback : @"Media file");

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (_message.media.mimeType.length) [parts addObject:_message.media.mimeType];
    NSString *sz = WALightboxFormatBytes(_message.media.fileLength);
    if (sz.length) [parts addObject:sz];
    if (k == WAMessageKindVideo && _message.media.durationSec > 0) {
        [parts addObject:[NSString stringWithFormat:@"%d:%02d", _message.media.durationSec / 60, _message.media.durationSec % 60]];
    }
    _mediaCard.metaText = [parts componentsJoinedByString:@" · "];
    [_mediaCard setNeedsDisplay:YES];
}

- (void)dismiss {
    BOOL was = _visible;
    _visible = NO; _decodeGen++; self.hidden = YES;
    [self releaseResources];
    if (was && self.onDismiss) self.onDismiss();
}

- (void)releaseResources {
    [_imageCanvas setImage:NULL];
    [_imageCanvas mcClearBackingStore]; [_headerView mcClearBackingStore];
    [_mediaCard mcClearBackingStore]; [_captionView mcClearBackingStore];
    MCRelieveMallocPressureAfterCommit();
}

- (void)_toggleZoom {
    if (!_showingImage) return;
    _imageCanvas.zoomedActualSize = !_imageCanvas.zoomedActualSize;
    _zoomButton.title = _imageCanvas.zoomedActualSize ? @"Fit" : @"1:1";
    [self _layoutSubcomponents];
}

- (void)_openExternally {
    if (_message.media.localPath.length) [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:_message.media.localPath]];
}

- (void)_revealInFinder {
    if (_message.media.localPath.length) {
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:_message.media.localPath] ]];
    }
}

- (void)_saveAsAction {
    NSString *srcPath = _message.media.localPath;
    if (!srcPath.length) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.nameFieldStringValue = _message.media.fileName.length ? _message.media.fileName : srcPath.lastPathComponent;
    panel.canCreateDirectories = YES;
    void (^done)(NSModalResponse) = ^(NSModalResponse result) {
        if (result != NSModalResponseOK || !panel.URL) return;
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtURL:panel.URL error:nil];
        [fm copyItemAtURL:[NSURL fileURLWithPath:srcPath] toURL:panel.URL error:nil];
    };
    if (self.window) [panel beginSheetModalForWindow:self.window completionHandler:done];
    else [panel beginWithCompletionHandler:done];
}

- (void)mouseDown:(NSEvent *)event {
    if (!_visible) { [super mouseDown:event]; return; }
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSPointInRect(pt, _headerView.frame)) return;
    if (!_captionView.hidden && NSPointInRect(pt, _captionView.frame)) return;
    if (!_mediaCard.hidden && NSPointInRect(pt, _mediaCard.frame)) return;
    [self dismiss];
}

- (void)cancelOperation:(nullable id)sender { if (_visible) [self dismiss]; }

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (!_visible) return [super performKeyEquivalent:event];
    NSString *chars = event.charactersIgnoringModifiers ?: @"";
    unichar ch = chars.length ? [chars characterAtIndex:0] : 0;
    if (ch == 27 || event.keyCode == 53) { [self dismiss]; return YES; }
    return [super performKeyEquivalent:event];
}

- (void)keyDown:(NSEvent *)event {
    if (!_visible) { [super keyDown:event]; return; }
    NSString *chars = event.charactersIgnoringModifiers ?: @"";
    unichar ch = chars.length ? [chars characterAtIndex:0] : 0;
    if (ch == 27 || event.keyCode == 53) { [self dismiss]; return; }
    [super keyDown:event];
}

@end
