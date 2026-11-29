// ImageIO thumbnail decoding (ShouldCache=NO + ShouldCacheImmediately=YES) and bounded LRU cache.
#import "mc_image.h"
#import "mc_mem.h"

#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <objc/message.h>
#include <os/lock.h>

static const NSUInteger kMCDefaultMaxEntries = 64;
static const NSUInteger kMCDefaultMaxBytes = 8 * 1024 * 1024;
static const NSUInteger kMCDefaultPixelFallback = 128;

static BOOL MCIsNonImageMediaExtension(NSString *path) {
    NSString *ext = path.pathExtension.lowercaseString;
    if (!ext.length) return NO;
    static NSSet<NSString *> *skipped = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        skipped = [NSSet setWithArray:@[
            @"mp4", @"mov", @"m4v", @"mkv", @"avi", @"webm", @"3gp",
            @"ogg", @"opus", @"mp3", @"wav", @"m4a", @"aac", @"flac",
            @"wma", @"caf", @"aiff", @"aif", @"m4b",
        ]];
    });
    return [skipped containsObject:ext];
}

static NSUInteger MCImageBitmapBytes(CGImageRef image) {
    if (!image) return 0;
    return CGImageGetBytesPerRow(image) * CGImageGetHeight(image);
}

static CFDictionaryRef MCSourceOptionsNoCache(void) {
    static CFDictionaryRef opts = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        const void *keys[] = { kCGImageSourceShouldCache };
        const void *vals[] = { kCFBooleanFalse };
        opts = CFDictionaryCreate(kCFAllocatorDefault, keys, vals, 1,
                                  &kCFTypeDictionaryKeyCallBacks,
                                  &kCFTypeDictionaryValueCallBacks);
    });
    return opts;
}

CGImageRef MCDecodeThumbnailAtPath(NSString *path, NSUInteger maxPixelSize) {
    if (!path.length || MCIsNonImageMediaExtension(path)) {
        return NULL;
    }
    NSUInteger px = maxPixelSize > 0 ? maxPixelSize : kMCDefaultPixelFallback;
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, MCSourceOptionsNoCache());
    if (!src) return NULL;

    NSDictionary *opts = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform : @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize : @(px),
        (__bridge NSString *)kCGImageSourceShouldCache : @NO,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately : @YES,
    };
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    return thumb;
}

CGImageRef MCDecodeThumbnailFromData(NSData *data, NSUInteger maxPixelSize, BOOL *outIsOriginal) {
    if (outIsOriginal) *outIsOriginal = NO;
    if (!data.length) return NULL;

    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, MCSourceOptionsNoCache());
    if (!src) return NULL;

    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, MCSourceOptionsNoCache()));
    CGFloat w = [props[(__bridge id)kCGImagePropertyPixelWidth] doubleValue];
    CGFloat h = [props[(__bridge id)kCGImagePropertyPixelHeight] doubleValue];
    CGFloat natural = MAX(w, h);

    BOOL isOriginal = (natural > 0.0 && (maxPixelSize == 0 || natural <= (CGFloat)maxPixelSize));
    if (outIsOriginal) *outIsOriginal = isOriginal;

    NSUInteger targetPx = isOriginal
        ? (NSUInteger)ceil(natural)
        : (maxPixelSize > 0 ? maxPixelSize : kMCDefaultPixelFallback);

    NSDictionary *opts = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform : @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize : @(targetPx),
        (__bridge NSString *)kCGImageSourceShouldCache : @NO,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately : @YES,
    };
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    return thumb;
}

#pragma mark - MCImageCache

@interface MCImageCacheEntry : NSObject
@property (nonatomic, readonly, copy) NSString *key;
@property (nonatomic, readonly, copy) NSString *path;
@property (nonatomic, readonly) NSUInteger maxPixelSize;
@property (nonatomic, readonly) CGImageRef image;
@property (nonatomic, readonly) NSUInteger bytes;
- (instancetype)initWithKey:(NSString *)key
                       path:(NSString *)path
               maxPixelSize:(NSUInteger)maxPixelSize
                      image:(CGImageRef)image
                      bytes:(NSUInteger)bytes;
@end

@implementation MCImageCacheEntry

- (instancetype)initWithKey:(NSString *)key
                       path:(NSString *)path
               maxPixelSize:(NSUInteger)maxPixelSize
                      image:(CGImageRef)image
                      bytes:(NSUInteger)bytes {
    if (!(self = [super init])) return nil;
    _key = [key copy];
    _path = [path copy];
    _maxPixelSize = maxPixelSize;
    _image = CGImageRetain(image);
    _bytes = bytes;
    return self;
}

- (void)dealloc {
    if (_image) {
        CGImageRelease(_image);
        _image = NULL;
    }
}

@end

@interface MCImageInflight : NSObject
@property (nonatomic, readonly, copy) NSString *path;
@property (nonatomic, readonly) NSUInteger maxPixelSize;
@property (nonatomic, readonly) NSMutableArray<void (^)(CGImageRef _Nullable)> *callbacks;
@property (nonatomic) BOOL cancelled;
- (instancetype)initWithPath:(NSString *)path maxPixelSize:(NSUInteger)maxPixelSize;
@end

@implementation MCImageInflight

- (instancetype)initWithPath:(NSString *)path maxPixelSize:(NSUInteger)maxPixelSize {
    if (!(self = [super init])) return nil;
    _path = [path copy];
    _maxPixelSize = maxPixelSize;
    _callbacks = [NSMutableArray arrayWithCapacity:2];
    return self;
}

@end

@implementation MCImageCache {
    os_unfair_lock _lock;
    NSUInteger _maxEntries;
    NSUInteger _maxBytes;
    NSUInteger _liveBytes;
    uint64_t _generation;
    NSMutableDictionary<NSString *, MCImageCacheEntry *> *_entries;
    NSMutableArray<MCImageCacheEntry *> *_lruOrder;
    NSMutableDictionary<NSString *, MCImageInflight *> *_inflight;
    NSOperationQueue *_decodeQueue;
}

+ (instancetype)sharedCache {
    static MCImageCache *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[MCImageCache alloc] initWithMaxEntries:kMCDefaultMaxEntries
                                                 maxBytes:kMCDefaultMaxBytes];
    });
    return shared;
}

- (instancetype)init {
    return [self initWithMaxEntries:kMCDefaultMaxEntries maxBytes:kMCDefaultMaxBytes];
}

- (instancetype)initWithMaxEntries:(NSUInteger)maxEntries maxBytes:(NSUInteger)maxBytes {
    if (!(self = [super init])) return nil;
    _lock = OS_UNFAIR_LOCK_INIT;
    _maxEntries = maxEntries;
    _maxBytes = maxBytes;
    _entries = [NSMutableDictionary dictionaryWithCapacity:maxEntries > 0 ? maxEntries : 16];
    _lruOrder = [NSMutableArray arrayWithCapacity:maxEntries > 0 ? maxEntries : 16];
    _inflight = [NSMutableDictionary dictionary];

    _decodeQueue = [[NSOperationQueue alloc] init];
    _decodeQueue.name = @"local.mac-common.image-decode";
    _decodeQueue.maxConcurrentOperationCount = 2;
    _decodeQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    return self;
}

- (NSUInteger)liveImageCount {
    os_unfair_lock_lock(&_lock);
    NSUInteger count = _lruOrder.count;
    os_unfair_lock_unlock(&_lock);
    return count;
}

- (NSUInteger)liveImageBytes {
    os_unfair_lock_lock(&_lock);
    NSUInteger bytes = _liveBytes;
    os_unfair_lock_unlock(&_lock);
    return bytes;
}

static NSString *MCImageCacheKey(NSString *path, NSUInteger maxPixelSize) {
    return [NSString stringWithFormat:@"%lu:%@", (unsigned long)maxPixelSize, path];
}

- (void)_touchEntryLocked:(MCImageCacheEntry *)entry {
    NSUInteger idx = [_lruOrder indexOfObjectIdenticalTo:entry];
    if (idx != NSNotFound && idx + 1 < _lruOrder.count) {
        [_lruOrder removeObjectAtIndex:idx];
        [_lruOrder addObject:entry];
    }
}

- (void)_removeEntryLocked:(MCImageCacheEntry *)entry {
    if (!entry) return;
    if (_entries[entry.key] == entry) {
        [_entries removeObjectForKey:entry.key];
    }
    NSUInteger idx = [_lruOrder indexOfObjectIdenticalTo:entry];
    if (idx != NSNotFound) {
        [_lruOrder removeObjectAtIndex:idx];
        _liveBytes = (_liveBytes >= entry.bytes) ? (_liveBytes - entry.bytes) : 0;
    }
}

- (void)_insertEntryLocked:(MCImageCacheEntry *)entry {
    if (_maxEntries == 0 || (_maxBytes > 0 && entry.bytes > _maxBytes)) {
        return;
    }

    MCImageCacheEntry *existing = _entries[entry.key];
    if (existing) {
        [self _removeEntryLocked:existing];
    }

    _entries[entry.key] = entry;
    [_lruOrder addObject:entry];
    _liveBytes += entry.bytes;

    while (_lruOrder.count > _maxEntries || (_maxBytes > 0 && _liveBytes > _maxBytes)) {
        MCImageCacheEntry *oldest = _lruOrder.firstObject;
        if (!oldest) break;
        [self _removeEntryLocked:oldest];
    }
}

- (nullable CGImageRef)cachedImageForPath:(NSString *)path maxPixelSize:(NSUInteger)maxPixelSize {
    if (!path.length) return NULL;
    NSUInteger px = maxPixelSize > 0 ? maxPixelSize : kMCDefaultPixelFallback;
    NSString *key = MCImageCacheKey(path, px);

    CGImageRef retained = NULL;
    os_unfair_lock_lock(&_lock);
    MCImageCacheEntry *entry = _entries[key];
    if (entry && entry.image) {
        [self _touchEntryLocked:entry];
        retained = CGImageRetain(entry.image);
    }
    os_unfair_lock_unlock(&_lock);

    return retained ? (CGImageRef)CFAutorelease(retained) : NULL;
}

- (void)loadImageAtPath:(NSString *)path
           maxPixelSize:(NSUInteger)maxPixelSize
             completion:(void (^)(CGImageRef _Nullable image))completion {
    if (!completion) return;
    if (!path.length) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(NULL);
        });
        return;
    }

    NSUInteger px = maxPixelSize > 0 ? maxPixelSize : kMCDefaultPixelFallback;
    NSString *key = MCImageCacheKey(path, px);

    CGImageRef hit = NULL;
    MCImageInflight *inflightTask = nil;
    uint64_t expectedGen = 0;

    os_unfair_lock_lock(&_lock);
    MCImageCacheEntry *entry = _entries[key];
    if (entry && entry.image) {
        [self _touchEntryLocked:entry];
        hit = CGImageRetain(entry.image);
    } else {
        MCImageInflight *existing = _inflight[key];
        if (existing && !existing.cancelled) {
            [existing.callbacks addObject:[completion copy]];
        } else {
            inflightTask = [[MCImageInflight alloc] initWithPath:path maxPixelSize:px];
            [inflightTask.callbacks addObject:[completion copy]];
            _inflight[key] = inflightTask;
            expectedGen = _generation;
        }
    }
    os_unfair_lock_unlock(&_lock);

    if (hit) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(hit);
            CGImageRelease(hit);
        });
        return;
    }

    if (!inflightTask) {
        return;
    }

    NSString *pathCopy = [path copy];
    __weak MCImageCache *weakSelf = self;
    [_decodeQueue addOperationWithBlock:^{
        CGImageRef decoded = MCDecodeThumbnailAtPath(pathCopy, px);
        MCImageCache *strongSelf = weakSelf;
        if (!strongSelf) {
            if (decoded) CGImageRelease(decoded);
            return;
        }

        NSArray<void (^)(CGImageRef _Nullable)> *callbacks = nil;
        BOOL stale = NO;
        os_unfair_lock_lock(&strongSelf->_lock);
        stale = (strongSelf->_generation != expectedGen) || inflightTask.cancelled;
        if (decoded && !stale) {
            NSUInteger bytes = MCImageBitmapBytes(decoded);
            MCImageCacheEntry *newEntry = [[MCImageCacheEntry alloc] initWithKey:key
                                                                            path:pathCopy
                                                                    maxPixelSize:px
                                                                           image:decoded
                                                                           bytes:bytes];
            [strongSelf _insertEntryLocked:newEntry];
        }
        callbacks = [inflightTask.callbacks copy];
        if (strongSelf->_inflight[key] == inflightTask) {
            [strongSelf->_inflight removeObjectForKey:key];
        }
        os_unfair_lock_unlock(&strongSelf->_lock);

        CGImageRef callbackImage = (!stale && decoded) ? CGImageRetain(decoded) : NULL;
        if (decoded) {
            CGImageRelease(decoded);
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            for (void (^cb)(CGImageRef _Nullable) in callbacks) {
                cb(callbackImage);
            }
            if (callbackImage) {
                CGImageRelease(callbackImage);
            }
        });
    }];
}

- (void)evictMatching:(BOOL (^)(NSString *path, NSUInteger maxPixelSize))predicate {
    if (!predicate) return;
    os_unfair_lock_lock(&_lock);
    NSMutableArray<MCImageCacheEntry *> *toRemove = nil;
    for (MCImageCacheEntry *entry in _lruOrder) {
        if (predicate(entry.path, entry.maxPixelSize)) {
            if (!toRemove) toRemove = [NSMutableArray array];
            [toRemove addObject:entry];
        }
    }
    for (MCImageCacheEntry *entry in toRemove) {
        [self _removeEntryLocked:entry];
    }
    for (MCImageInflight *task in _inflight.allValues) {
        if (predicate(task.path, task.maxPixelSize)) {
            task.cancelled = YES;
        }
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)evictAll {
    os_unfair_lock_lock(&_lock);
    _generation++;
    [_lruOrder removeAllObjects];
    [_entries removeAllObjects];
    _liveBytes = 0;
    for (MCImageInflight *task in _inflight.allValues) {
        task.cancelled = YES;
    }
    os_unfair_lock_unlock(&_lock);
}

@end

#pragma mark - View Image Release

void MCReleaseViewImages(NSView *view) {
    if (!view) return;

    SEL releaseSel = NSSelectorFromString(@"releaseImages");
    if ([view respondsToSelector:releaseSel]) {
        ((void (*)(id, SEL))objc_msgSend)(view, releaseSel);
    }

    SEL clearSel = NSSelectorFromString(@"mcClearBackingStore");
    if ([view respondsToSelector:clearSel]) {
        ((void (*)(id, SEL))objc_msgSend)(view, clearSel);
        if (!view.hidden) {
            view.needsDisplay = YES;
        }
    }

    if (MCViewIsGlassSurface(view)) {
        SEL contentSel = NSSelectorFromString(@"contentView");
        if ([view respondsToSelector:contentSel]) {
            NSMethodSignature *sig = [view methodSignatureForSelector:contentSel];
            if (sig && sig.numberOfArguments == 2 && sig.methodReturnType && sig.methodReturnType[0] == '@') {
                id content = ((id (*)(id, SEL))objc_msgSend)(view, contentSel);
                if ([content isKindOfClass:[NSView class]] && content != view) {
                    MCReleaseViewImages((NSView *)content);
                }
                return;
            }
        }
        NSArray<NSView *> *subviews = [view.subviews copy];
        for (NSView *sub in subviews) {
            NSString *cls = NSStringFromClass(sub.class);
            if (![cls hasPrefix:@"_NS"] && ![cls hasPrefix:@"_CA"] &&
                ![cls containsString:@"Hosting"] && ![cls containsString:@"Backdrop"]) {
                MCReleaseViewImages(sub);
            }
        }
        return;
    }

    NSArray<NSView *> *subviews = [view.subviews copy];
    for (NSView *sub in subviews) {
        MCReleaseViewImages(sub);
    }
}
