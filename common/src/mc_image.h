// Zero-bloat ImageIO thumbnail decoding, bounded LRU bitmap cache, and view image release.
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Decodes and downscales a local image file via ImageIO without caching the full source bitmap.
/// Returns NULL for non-image media extensions or unreadable files.
CGImageRef _Nullable MCDecodeThumbnailAtPath(NSString *path,
                                             NSUInteger maxPixelSize) CF_RETURNS_RETAINED;

/// Decodes and downscales encoded image bytes via ImageIO without caching the full source bitmap.
/// Sets `*outIsOriginal` to YES when the natural image fits within `maxPixelSize` (or `maxPixelSize == 0`).
CGImageRef _Nullable MCDecodeThumbnailFromData(NSData *data,
                                               NSUInteger maxPixelSize,
                                               BOOL * _Nullable outIsOriginal) CF_RETURNS_RETAINED;

/// Bounded LRU thumbnail cache enforcing both entry count and decoded byte limits.
@interface MCImageCache : NSObject
@property (nonatomic, readonly) NSUInteger liveImageCount;
@property (nonatomic, readonly) NSUInteger liveImageBytes;

/// Shared cache configured with 64 entries and an 8 MiB decoded byte budget.
+ (instancetype)sharedCache;

- (instancetype)initWithMaxEntries:(NSUInteger)maxEntries
                          maxBytes:(NSUInteger)maxBytes NS_DESIGNATED_INITIALIZER;
- (instancetype)init;

/// Synchronous memory lookup (returns NULL on miss; never performs disk I/O).
- (nullable CGImageRef)cachedImageForPath:(NSString *)path
                             maxPixelSize:(NSUInteger)maxPixelSize CF_RETURNS_NOT_RETAINED;

/// Coalesced async decode on a bounded queue (max 2 concurrent), generation-guarded against eviction.
/// Always invokes `completion` on the main queue.
- (void)loadImageAtPath:(NSString *)path
           maxPixelSize:(NSUInteger)maxPixelSize
             completion:(void (^)(CGImageRef _Nullable image))completion;

/// Evicts cached entries (and cancels matching in-flight decodes) for which `predicate` returns YES.
- (void)evictMatching:(BOOL (^)(NSString *path, NSUInteger maxPixelSize))predicate;

/// Evicts all cached bitmaps and invalidates all in-flight decodes.
- (void)evictAll;
@end

/// Recursively invokes `-releaseImages` when supported, clears non-glass `layer.contents`,
/// and marks affected views for redraw.
void MCReleaseViewImages(NSView * _Nullable view);

NS_ASSUME_NONNULL_END
