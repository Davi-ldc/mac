// Inline pending-attachment preview banner and ImageIO pasteboard extraction helpers for WAComposerView.
#import <AppKit/AppKit.h>

#import "mc_view.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kWAAttachmentBannerHeight;

/// Returns YES if `pasteboard` contains readable file URLs or direct image data (not overridden by non-URL prose text).
BOOL WAComposerPasteboardHasAttachment(NSPasteboard * _Nullable pasteboard);

/// Returns readable regular file paths from `pasteboard`'s file URL items.
NSArray<NSString *> *WAComposerReadableFilePathsFromPasteboard(NSPasteboard * _Nullable pasteboard);

/// Extracts direct image data from `pasteboard` and writes a PNG into `outputDir`, reporting pixel dimensions.
NSString * _Nullable WAComposerWritePastedImageFromPasteboard(NSPasteboard * _Nullable pasteboard,
                                                              NSString *outputDir,
                                                              int32_t * _Nullable outWidth,
                                                              int32_t * _Nullable outHeight);

@interface WAAttachmentBannerView : MCDrawnView
@property (nonatomic, copy, nullable) void (^onClose)(void);
@property (nonatomic, readonly, copy, nullable) NSString *titleText;
@property (nonatomic, readonly, copy, nullable) NSString *subtitleText;

- (void)setAttachmentPath:(NSString *)path
            isPastedImage:(BOOL)isPasted
                    width:(int32_t)width
                   height:(int32_t)height;
- (void)clearAttachment;
- (void)releaseImages;
@end

NS_ASSUME_NONNULL_END
