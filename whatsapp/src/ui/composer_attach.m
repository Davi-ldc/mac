// Inline pending-attachment preview banner and ImageIO pasteboard extraction helpers for WAComposerView.
#import "ui/composer_attach.h"

#import <ImageIO/ImageIO.h>
#include <math.h>
#include <sys/stat.h>

#import "mc_image.h"
#import "ui/controls.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

const CGFloat kWAAttachmentBannerHeight = 52.0;

static BOOL WAIsImageFileExtension(NSString *ext) {
    return [ext isEqualToString:@"png"] || [ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"] ||
           [ext isEqualToString:@"gif"] || [ext isEqualToString:@"webp"] || [ext isEqualToString:@"heic"] ||
           [ext isEqualToString:@"heif"] || [ext isEqualToString:@"tif"] || [ext isEqualToString:@"tiff"] ||
           [ext isEqualToString:@"bmp"];
}

static BOOL WAIsVideoFileExtension(NSString *ext) {
    return [ext isEqualToString:@"mp4"] || [ext isEqualToString:@"m4v"] || [ext isEqualToString:@"mov"] ||
           [ext isEqualToString:@"mkv"] || [ext isEqualToString:@"webm"] || [ext isEqualToString:@"avi"] ||
           [ext isEqualToString:@"3gp"];
}

static BOOL WAIsImageURLOrFilenameString(NSString *trimmed) {
    if (!trimmed.length) return YES;
    if ([trimmed rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound) return NO;
    NSString *lower = trimmed.lowercaseString;
    if (([lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"] || [lower hasPrefix:@"file://"]) &&
        [trimmed rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet].location == NSNotFound) {
        return YES;
    }
    return trimmed.length <= 260 && WAIsImageFileExtension(trimmed.pathExtension.lowercaseString);
}

static NSString *WAFormatAttachmentBytes(uint64_t bytes) {
    if (bytes == 0) return @"";
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", (unsigned long long)bytes];
    double kb = (double)bytes / 1024.0;
    if (kb < 1024.0) return [NSString stringWithFormat:@"%.0f KB", kb];
    double mb = kb / 1024.0;
    return (mb < 1024.0) ? [NSString stringWithFormat:@"%.1f MB", mb] : [NSString stringWithFormat:@"%.2f GB", mb / 1024.0];
}

static void WAReadImageDimensionsFromSource(CGImageSourceRef src, int32_t *outW, int32_t *outH, int *outOrientation) {
    if (outW) *outW = 0;
    if (outH) *outH = 0;
    if (outOrientation) *outOrientation = 1;
    if (!src || CGImageSourceGetCount(src) == 0) return;
    NSDictionary *noCache = @{ (__bridge NSString *)kCGImageSourceShouldCache: @NO };
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, (__bridge CFDictionaryRef)noCache));
    int32_t w = [props[(__bridge id)kCGImagePropertyPixelWidth] intValue];
    int32_t h = [props[(__bridge id)kCGImagePropertyPixelHeight] intValue];
    int orient = [props[(__bridge id)kCGImagePropertyOrientation] intValue];
    if (orient <= 0) orient = 1;
    if (orient >= 5 && orient <= 8) { int32_t tmp = w; w = h; h = tmp; }
    if (outW) *outW = MAX(0, w);
    if (outH) *outH = MAX(0, h);
    if (outOrientation) *outOrientation = orient;
}

static void WAReadImageSizeAtPath(NSString *path, int32_t *outW, int32_t *outH) {
    if (outW) *outW = 0;
    if (outH) *outH = 0;
    if (!path.length || !WAIsImageFileExtension(path.pathExtension.lowercaseString)) return;
    NSDictionary *noCache = @{ (__bridge NSString *)kCGImageSourceShouldCache: @NO };
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], (__bridge CFDictionaryRef)noCache);
    if (!src) return;
    WAReadImageDimensionsFromSource(src, outW, outH, NULL);
    CFRelease(src);
}

static BOOL WAPasteboardAllowsImageExtraction(NSPasteboard *pb) {
    NSString *plain = [[pb stringForType:NSPasteboardTypeString] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return plain.length == 0 || WAIsImageURLOrFilenameString(plain);
}

NSArray<NSString *> *WAComposerReadableFilePathsFromPasteboard(NSPasteboard * _Nullable pb) {
    if (!pb) return @[];
    NSArray *urls = [pb readObjectsForClasses:@[ [NSURL class] ] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:urls.count];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (id obj in urls) {
        if (![obj isKindOfClass:[NSURL class]]) continue;
        NSString *p = [(NSURL *)obj path];
        BOOL isDir = NO;
        if (p.length && [fm fileExistsAtPath:p isDirectory:&isDir] && !isDir) {
            [paths addObject:p];
        }
    }
    return paths;
}

BOOL WAComposerPasteboardHasAttachment(NSPasteboard * _Nullable pb) {
    if (!pb) return NO;
    if (WAComposerReadableFilePathsFromPasteboard(pb).count > 0) return YES;
    if (!WAPasteboardAllowsImageExtraction(pb)) return NO;
    NSArray<NSPasteboardType> *imgTypes = @[
        NSPasteboardTypePNG, @"public.jpeg", @"public.heic", @"org.webmproject.webp", NSPasteboardTypeTIFF
    ];
    if ([pb availableTypeFromArray:imgTypes] != nil) return YES;
    return [NSImage canInitWithPasteboard:pb];
}

NSString * _Nullable WAComposerWritePastedImageFromPasteboard(NSPasteboard * _Nullable pb,
                                                              NSString *outputDir,
                                                              int32_t * _Nullable outWidth,
                                                              int32_t * _Nullable outHeight) {
    if (outWidth) *outWidth = 0;
    if (outHeight) *outHeight = 0;
    if (!pb || !outputDir.length || !WAPasteboardAllowsImageExtraction(pb)) return nil;

    NSData *rawData = [pb dataForType:NSPasteboardTypePNG];
    BOOL rawIsPNG = (rawData.length > 0);
    if (!rawData.length) rawData = [pb dataForType:@"public.jpeg"];
    if (!rawData.length) rawData = [pb dataForType:@"public.heic"];
    if (!rawData.length) rawData = [pb dataForType:@"org.webmproject.webp"];
    if (!rawData.length) rawData = [pb dataForType:NSPasteboardTypeTIFF];
    if (!rawData.length && [NSImage canInitWithPasteboard:pb]) {
        NSArray *objs = [pb readObjectsForClasses:@[ [NSImage class] ] options:nil];
        NSImage *img = [objs.firstObject isKindOfClass:[NSImage class]] ? (NSImage *)objs.firstObject : nil;
        rawData = img.TIFFRepresentation;
    }
    if (!rawData.length) return nil;

    NSDictionary *noCache = @{ (__bridge NSString *)kCGImageSourceShouldCache: @NO };
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)rawData, (__bridge CFDictionaryRef)noCache);
    if (!src || CGImageSourceGetCount(src) == 0) {
        if (src) CFRelease(src);
        return nil;
    }

    int32_t pw = 0, ph = 0;
    int orient = 1;
    WAReadImageDimensionsFromSource(src, &pw, &ph, &orient);
    [NSFileManager.defaultManager createDirectoryAtPath:outputDir
                            withIntermediateDirectories:YES
                                             attributes:@{ NSFilePosixPermissions: @(0700) }
                                                  error:nil];
    NSString *dstPath = [outputDir stringByAppendingPathComponent:[NSString stringWithFormat:@"wa-paste-%@.png", NSUUID.UUID.UUIDString]];

    CFStringRef uti = CGImageSourceGetType(src);
    if (rawIsPNG && orient <= 1 && uti && CFEqual(uti, CFSTR("public.png"))) {
        CFRelease(src);
        if (![rawData writeToFile:dstPath atomically:YES]) return nil;
        if (dstPath.fileSystemRepresentation) chmod(dstPath.fileSystemRepresentation, 0600);
        if (outWidth) *outWidth = pw;
        if (outHeight) *outHeight = ph;
        return dstPath;
    }

    CGImageRef img = NULL;
    if (orient > 1 && MAX(pw, ph) > 0) {
        NSDictionary *opts = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(MAX(pw, ph)),
            (__bridge NSString *)kCGImageSourceShouldCache: @NO,
            (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
        };
        img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    } else {
        img = CGImageSourceCreateImageAtIndex(src, 0, (__bridge CFDictionaryRef)noCache);
    }
    CFRelease(src);
    if (!img) return nil;

    int32_t finalW = (int32_t)CGImageGetWidth(img);
    int32_t finalH = (int32_t)CGImageGetHeight(img);
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:dstPath],
                                                                CFSTR("public.png"), 1, NULL);
    BOOL ok = NO;
    if (dst) {
        CGImageDestinationAddImage(dst, img, NULL);
        ok = CGImageDestinationFinalize(dst);
        CFRelease(dst);
    }
    CGImageRelease(img);
    if (!ok) {
        [NSFileManager.defaultManager removeItemAtPath:dstPath error:nil];
        return nil;
    }
    if (dstPath.fileSystemRepresentation) chmod(dstPath.fileSystemRepresentation, 0600);
    if (outWidth) *outWidth = finalW;
    if (outHeight) *outHeight = finalH;
    return dstPath;
}

#pragma mark - WAAttachmentBannerView

@implementation WAAttachmentBannerView {
    WAButton *_closeButton;
    NSString *_attachmentPath;
    NSString *_titleText;
    NSString *_subtitleText;
    CGImageRef _thumbnail;
    BOOL _isImage;
    WAIconName _fallbackIcon;
}

@synthesize titleText = _titleText;
@synthesize subtitleText = _subtitleText;

- (instancetype)initWithFrame:(NSRect)frameRect {
    if (!(self = [super initWithFrame:frameRect])) return nil;
    __weak typeof(self) weakSelf = self;
    _closeButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, 26.0, 26.0)
                                             title:nil icon:WAIconClose hasIcon:YES style:WAButtonStyleIcon];
    _closeButton.accessibilityTitle = @"Remove attachment";
    _closeButton.onPress = ^{ WAAttachmentBannerView *s = weakSelf; if (s && s.onClose) s.onClose(); };
    [self addSubview:_closeButton];
    return self;
}

- (void)dealloc { [self releaseImages]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }
- (void)layout { [super layout]; _closeButton.frame = CGRectMake(MAX(0.0, self.bounds.size.width - 32.0), floor((self.bounds.size.height - 26.0) * 0.5), 26.0, 26.0); }
- (void)setFrameSize:(NSSize)sz { [super setFrameSize:sz]; _closeButton.frame = CGRectMake(MAX(0.0, self.bounds.size.width - 32.0), floor((self.bounds.size.height - 26.0) * 0.5), 26.0, 26.0); }

- (void)releaseImages {
    if (_thumbnail) { CGImageRelease(_thumbnail); _thumbnail = NULL; }
}

- (void)clearAttachment {
    [self releaseImages];
    _attachmentPath = nil;
    _titleText = nil;
    _subtitleText = nil;
    _isImage = NO;
    [self setNeedsDisplay:YES];
}

- (void)setAttachmentPath:(NSString *)path isPastedImage:(BOOL)isPasted width:(int32_t)w height:(int32_t)h {
    [self releaseImages];
    _attachmentPath = [path copy];
    NSString *ext = path.pathExtension.lowercaseString;
    _isImage = isPasted || WAIsImageFileExtension(ext);
    if (_isImage) {
        if (w <= 0 || h <= 0) WAReadImageSizeAtPath(path, &w, &h);
        _thumbnail = MCDecodeThumbnailAtPath(path, 96);
        _fallbackIcon = WAIconPhoto;
    } else {
        _fallbackIcon = WAIsVideoFileExtension(ext) ? WAIconVideo : WAIconDocument;
    }
    struct stat st;
    uint64_t bytes = (path.fileSystemRepresentation && stat(path.fileSystemRepresentation, &st) == 0 && st.st_size > 0)
        ? (uint64_t)st.st_size : 0;
    NSString *sizeStr = WAFormatAttachmentBytes(bytes);

    if (isPasted) {
        _titleText = (w > 0 && h > 0) ? [NSString stringWithFormat:@"Image · %d×%d", w, h] : @"Image";
        _subtitleText = sizeStr.length ? [NSString stringWithFormat:@"%@ · Press Return to send", sizeStr] : @"Press Return to send";
    } else {
        _titleText = path.lastPathComponent.length ? path.lastPathComponent : @"Attachment";
        if (w > 0 && h > 0 && sizeStr.length) _subtitleText = [NSString stringWithFormat:@"%d×%d · %@", w, h, sizeStr];
        else if (w > 0 && h > 0) _subtitleText = [NSString stringWithFormat:@"%d×%d", w, h];
        else _subtitleText = sizeStr.length ? sizeStr : @"Press Return to send";
    }
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    if (!_titleText.length) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    if (!_thumbnail && _isImage && _attachmentPath.length) {
        _thumbnail = MCDecodeThumbnailAtPath(_attachmentPath, 96);
    }

    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    CGRect b = self.bounds;

    CGColorRef bgCG = WAColorCreateCG(pal->bgReplySurface);
    CGColorRef borderCG = WAColorCreateCG(pal->bubbleBorder);
    MCFillRoundedRect(ctx, b, 8.0, bgCG);
    MCStrokeRoundedRect(ctx, CGRectInset(b, 0.5, 0.5), 8.0, 0.75, borderCG);
    CGColorRelease(bgCG); CGColorRelease(borderCG);

    CGRect thumbRect = CGRectMake(6.0, floor((b.size.height - 40.0) * 0.5), 40.0, 40.0);
    if (_thumbnail) {
        CGContextSaveGState(ctx);
        MCAddRoundedRectPath(ctx, thumbRect, 6.0);
        CGContextClip(ctx);
        CGFloat iw = (CGFloat)CGImageGetWidth(_thumbnail), ih = (CGFloat)CGImageGetHeight(_thumbnail);
        CGRect dr = thumbRect;
        if (iw > 0.0 && ih > 0.0) {
            CGFloat sc = MAX(thumbRect.size.width / iw, thumbRect.size.height / ih);
            CGFloat dw = iw * sc, dh = ih * sc;
            dr = CGRectMake(thumbRect.origin.x + (thumbRect.size.width - dw) * 0.5,
                            thumbRect.origin.y + (thumbRect.size.height - dh) * 0.5, dw, dh);
        }
        CGContextTranslateCTM(ctx, CGRectGetMinX(dr), CGRectGetMaxY(dr));
        CGContextScaleCTM(ctx, 1.0, -1.0);
        CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, dr.size.width, dr.size.height), _thumbnail);
        CGContextRestoreGState(ctx);
    } else {
        CGColorRef boxBg = WAColorCreateCG(pal->accentSubtle);
        CGColorRef accCG = WAColorCreateCG(pal->accent);
        MCFillRoundedRect(ctx, thumbRect, 6.0, boxBg);
        WADrawIcon(ctx, _fallbackIcon, CGRectInset(thumbRect, 10.0, 10.0), accCG);
        CGColorRelease(boxBg); CGColorRelease(accCG);
    }

    CGFloat tx = CGRectGetMaxX(thumbRect) + 10.0;
    CGFloat tw = MAX(0.0, b.size.width - tx - 38.0);
    CGColorRef primaryCG = WAColorCreateCG(pal->textPrimary);
    CGColorRef secCG = WAColorCreateCG(pal->textSecondary);
    [eng drawSingleLineText:_titleText inContext:ctx rect:CGRectMake(tx, 9.0, tw, 17.0)
                      style:typo->senderName color:primaryCG alignment:NSTextAlignmentLeft];
    if (_subtitleText.length) {
        [eng drawSingleLineText:_subtitleText inContext:ctx rect:CGRectMake(tx, 27.0, tw, 16.0)
                          style:typo->preview color:secCG alignment:NSTextAlignmentLeft];
    }
    CGColorRelease(primaryCG); CGColorRelease(secCG);
}

@end
