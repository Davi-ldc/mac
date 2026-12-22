// Owns turning pasteboards into files to attach.
#import <ImageIO/ImageIO.h>

#import "ui/composer/pasteboard.h"

static NSPasteboardType const SNTypeJPEG = @"public.jpeg";
static NSPasteboardType const SNTypeGIF = @"com.compuserve.gif";
static NSPasteboardType const SNTypeWebP = @"org.webmproject.webp";
static NSPasteboardType const SNTypeHEIC = @"public.heic";

static NSArray<NSPasteboardType> *SNImagePasteboardTypes(void) {
    static NSArray<NSPasteboardType> *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ types = @[ NSPasteboardTypePNG, SNTypeJPEG, SNTypeGIF, SNTypeWebP, SNTypeHEIC, NSPasteboardTypeTIFF ]; });
    return types;
}

NSArray<NSPasteboardType> *SNComposerFileTypes(void) {
    static NSArray<NSPasteboardType> *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ types = [@[ NSPasteboardTypeFileURL ] arrayByAddingObjectsFromArray:SNImagePasteboardTypes()]; });
    return types;
}

/// YES when HTML carries an <img> element and no visible text outside tags (browsers' "Copy Image").
static BOOL SNHTMLIsImageOnly(NSString *html) {
    if (!html.length) return NO;
    if ([html rangeOfString:@"<img" options:NSCaseInsensitiveSearch].location == NSNotFound) return NO;
    NSString *cleaned = [html stringByReplacingOccurrencesOfString:@"<(style|script|head)\\b[^>]*>[\\s\\S]*?</\\1>"
                                                        withString:@""
                                                           options:NSRegularExpressionSearch | NSCaseInsensitiveSearch
                                                             range:NSMakeRange(0, html.length)];
    cleaned = [cleaned stringByReplacingOccurrencesOfString:@"<!--[\\s\\S]*?-->"
                                                 withString:@""
                                                    options:NSRegularExpressionSearch
                                                      range:NSMakeRange(0, cleaned.length)];
    cleaned = [cleaned stringByReplacingOccurrencesOfString:@"<[^>]+>"
                                                 withString:@""
                                                    options:NSRegularExpressionSearch
                                                      range:NSMakeRange(0, cleaned.length)];
    return [cleaned stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length == 0;
}

/// Copied text often carries a picture of itself (spreadsheet cells): real text wins over an image,
/// whereas empty strings, pure <img> HTML, or a bare image URL from a browser's "Copy Image" let the image win.
static BOOL SNPasteboardPrefersTextOverImage(NSPasteboard *pasteboard) {
    NSString *plain = [pasteboard stringForType:NSPasteboardTypeString];
    NSString *trimmed = [plain stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return NO;
    NSString *html = [pasteboard stringForType:NSPasteboardTypeHTML];
    if (SNHTMLIsImageOnly(html)) return NO;
    BOOL singleToken = [trimmed rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location == NSNotFound;
    if (singleToken && ([trimmed hasPrefix:@"http://"] || [trimmed hasPrefix:@"https://"] || [trimmed hasPrefix:@"data:image/"])) return NO;
    return YES;
}

static NSData *SNConvertImageDataToPNG(NSData *data) {
    if (!data.length) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (source) {
        NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
        NSInteger orient = [props[(__bridge id)kCGImagePropertyOrientation] integerValue];
        CGImageRef image = NULL;
        if (orient > 1) {
            CGFloat maxDim = MAX([props[(__bridge id)kCGImagePropertyPixelWidth] doubleValue],
                                 [props[(__bridge id)kCGImagePropertyPixelHeight] doubleValue]);
            NSDictionary *opts = @{
                (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
                (__bridge id)kCGImageSourceCreateThumbnailWithTransform : @YES,
                (__bridge id)kCGImageSourceThumbnailMaxPixelSize : @(MAX(1, maxDim)),
            };
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)opts);
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
        }
        CFRelease(source);
        if (image) {
            NSMutableData *out = [NSMutableData new];
            CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, CFSTR("public.png"), 1, NULL);
            if (dest) {
                CGImageDestinationAddImage(dest, image, NULL);
                BOOL ok = CGImageDestinationFinalize(dest);
                CFRelease(dest);
                CGImageRelease(image);
                if (ok && out.length) return out;
            } else {
                CGImageRelease(image);
            }
        }
    }
    NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:data];
    return rep ? [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] : nil;
}

static NSData *SNExtractImageData(NSData * (^readType)(NSPasteboardType type), NSString **outExtension) {
    NSArray<NSArray *> *direct = @[
        @[ NSPasteboardTypePNG, @"png" ],
        @[ SNTypeJPEG, @"jpg" ],
        @[ SNTypeGIF, @"gif" ],
        @[ SNTypeWebP, @"webp" ],
    ];
    for (NSArray *spec in direct) {
        NSData *bytes = readType(spec[0]);
        if (bytes.length) {
            if (outExtension) *outExtension = spec[1];
            return bytes;
        }
    }
    for (NSPasteboardType convertible in @[ SNTypeHEIC, NSPasteboardTypeTIFF ]) {
        NSData *raw = readType(convertible);
        if (raw.length) {
            NSData *png = SNConvertImageDataToPNG(raw);
            if (png.length) {
                if (outExtension) *outExtension = @"png";
                return png;
            }
        }
    }
    return nil;
}

static NSURL *SNWriteTempImage(NSData *data, NSString *extension, NSUInteger index) {
    NSURL *folder = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:[@"sn-paste-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSString *name = index == 0 ? [NSString stringWithFormat:@"image.%@", extension]
                                : [NSString stringWithFormat:@"image-%lu.%@", (unsigned long)(index + 1), extension];
    NSURL *file = [folder URLByAppendingPathComponent:name];
    BOOL written = [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil] &&
                   [data writeToURL:file atomically:YES];
    return written ? file : nil;
}

BOOL SNComposerPasteboardHasFilesOrImage(NSPasteboard *pasteboard) {
    if (!pasteboard) return NO;
    if ([pasteboard availableTypeFromArray:@[ NSPasteboardTypeFileURL ]]) return YES;
    if ([pasteboard availableTypeFromArray:SNImagePasteboardTypes()] && !SNPasteboardPrefersTextOverImage(pasteboard)) return YES;
    return NO;
}

NSArray<NSURL *> *SNComposerFilesFromPasteboard(NSPasteboard *pasteboard) {
    NSArray<NSURL *> *rawFiles = [pasteboard readObjectsForClasses:@[ NSURL.class ] options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    if (rawFiles.count) {
        NSMutableArray<NSURL *> *resolved = [NSMutableArray arrayWithCapacity:rawFiles.count];
        for (NSURL *url in rawFiles) [resolved addObject:url.isFileReferenceURL ? (url.filePathURL ?: url) : url];
        return resolved;
    }
    if (SNPasteboardPrefersTextOverImage(pasteboard)) return @[];

    NSMutableArray<NSURL *> *written = [NSMutableArray new];
    for (NSPasteboardItem *item in pasteboard.pasteboardItems) {
        NSString *ext = nil;
        NSData *bytes = SNExtractImageData(^NSData *(NSPasteboardType t) { return [item dataForType:t]; }, &ext);
        if (!bytes.length) continue;
        NSURL *file = SNWriteTempImage(bytes, ext ?: @"png", written.count);
        if (file) [written addObject:file];
    }
    if (!written.count) {
        NSString *ext = nil;
        NSData *bytes = SNExtractImageData(^NSData *(NSPasteboardType t) { return [pasteboard dataForType:t]; }, &ext);
        if (bytes.length) {
            NSURL *file = SNWriteTempImage(bytes, ext ?: @"png", 0);
            if (file) [written addObject:file];
        }
    }
    return written;
}
