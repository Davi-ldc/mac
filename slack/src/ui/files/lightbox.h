// Full-window image preview overlay on SNOverlayHost: opens immediately from already-loaded
// thumbnails, upgrades to full resolution on demand, supports zoom/pan, gallery navigation,
// copy, download and open-in-browser, and releases its bitmaps on close.
#import <AppKit/AppKit.h>

#import "model/message.h"

NS_ASSUME_NONNULL_BEGIN

/// YES when `file` can be previewed in-app as a raster image (hosted/local image or image carrying
/// Slack thumbnails; external files and SVGs require raster thumbnails).
BOOL SNCanPreviewImageFile(SNFile *_Nullable file);

@interface SNImageLightbox : NSObject
/// Opens the preview over `window` for `files[index]`. Returns nil when there is no window or
/// nothing previewable to show.
+ (nullable instancetype)showFiles:(NSArray<SNFile *> *)files index:(NSUInteger)index inWindow:(nullable NSWindow *)window;
/// Opens a single image by URL (e.g. a link-preview or Block Kit image) over `window`.
+ (nullable instancetype)showImageURL:(NSURL *)url title:(nullable NSString *)title inWindow:(nullable NSWindow *)window;
/// The preview currently open, if any.
+ (nullable SNImageLightbox *)current;
/// The file currently displayed (nil when opened from a plain URL).
@property (nonatomic, readonly, nullable) SNFile *currentFile;
/// The current gallery index (0 for a single image or URL).
@property (nonatomic, readonly) NSUInteger currentIndex;
/// The number of images in the current gallery.
@property (nonatomic, readonly) NSUInteger imageCount;
/// Current zoom factor (1.0 = fit to viewport).
@property (nonatomic, readonly) CGFloat zoomScale;
/// The overlay root view inside SNOverlayHost, for tests and snapshots.
@property (nonatomic, readonly) NSView *overlayView;
- (void)close;
- (void)showNext;
- (void)showPrevious;
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (BOOL)copyCurrentImage;
/// The lightbox's keys, as its event monitor hands them over; YES when consumed.
- (BOOL)handleKeyEvent:(NSEvent *)event;
@end

NS_ASSUME_NONNULL_END
