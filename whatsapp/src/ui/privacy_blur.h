// Conversation privacy blur overlay (Shift+Cmd+H) and 8pt sidebar resize splitter handle.
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kWASidebarResizeHandleWidth;

/// Covers conversation panes with a within-window sheet blur, translucent veil, optional unlock pill, and hover-to-peek.
@interface WAPrivacyBlurOverlayView : NSVisualEffectView
@property (nonatomic, copy, nullable) void (^onUnlock)(void);
/// Shows the centered "Conversation blurred · ⇧⌘H" unlock pill (YES on timeline, NO on chatlist sidebar).
@property (nonatomic) BOOL showPill;
/// Allows gently peeking through the blur while hovering the pointer over the blurred region (default YES).
@property (nonatomic) BOOL hoverToReveal;
@property (nonatomic, readonly, getter=isHoverPeeking) BOOL hoverPeeking;
@end

/// Invisible 8pt vertical splitter with resizeLeftRightCursor and screen-coordinate drag callbacks.
@interface WASidebarResizeHandleView : NSView
/// Optional callback fired on mouseDown when a resize drag starts.
@property (nonatomic, copy, nullable) void (^onDragBegin)(void);
/// Fired during drag with cumulative horizontal delta in screen points since mouseDown.
@property (nonatomic, copy, nullable) void (^onDragDelta)(CGFloat deltaX);
/// Fired on mouseUp when a resize drag completes.
@property (nonatomic, copy, nullable) void (^onDragEnd)(void);
@end

NS_ASSUME_NONNULL_END
