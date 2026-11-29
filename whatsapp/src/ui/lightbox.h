// Full-window translucent media lightbox overlay supporting zoomed images, videos, documents, Save As, and Quick Open.
#import <AppKit/AppKit.h>

#import "data/model.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAMediaLightboxOverlay : NSView
@property (nonatomic, readonly, getter=isVisible) BOOL visible;
@property (nonatomic, readonly, strong, nullable) WAMessage *message;
@property (nonatomic, copy, nullable) void (^onDismiss)(void);

- (void)showMessage:(WAMessage *)message;
- (void)dismiss;
- (void)releaseResources;
@end

NS_ASSUME_NONNULL_END
