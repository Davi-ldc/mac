// CPU-drawn view, dynamic colors, Liquid Glass surface helper, borderless MCWindow, and CG rounded rects.
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Draws `-drawRect:` on the CPU into a plain CALayer (keeping large surfaces off the GPU
/// rasterizer) and drops `layer.contents` automatically whenever hidden.
@interface MCDrawnView : NSView
/// Drops this view's CPU-drawn backing store (`layer.contents = nil`) for memory reclaim.
- (void)mcClearBackingStore;
@end

// Appearance & sRGB color helpers.
BOOL MCAppearanceIsDark(NSAppearance * _Nullable appearance);
NSColor *MCColorFromHex(uint32_t hex, CGFloat alpha);
CGColorRef MCCGColorFromHex(uint32_t hex, CGFloat alpha) CF_RETURNS_RETAINED;
NSColor *MCDynamicColor(uint32_t lightHex, CGFloat lightAlpha,
                        uint32_t darkHex, CGFloat darkAlpha);

// Liquid Glass surface helper with runtime ABI checks and NSVisualEffectView fallback.
typedef NS_ENUM(NSUInteger, MCGlassSurfaceRole) {
    MCGlassSurfaceRegular = 0,
    MCGlassSurfaceSidebar = 1,
    MCGlassSurfaceControl = 2,
};

NSView *MCCreateGlassSurface(NSRect frame,
                             CGFloat cornerRadius,
                             MCGlassSurfaceRole role,
                             NSView *contentView);
NSView * _Nullable MCGlassContentView(NSView * _Nullable glassContainer);
void MCUpdateGlassCornerRadius(NSView * _Nullable glassContainer, CGFloat cornerRadius);

/// Masks out CapsLock, NumericPad, and Function flags from device-independent event modifiers.
NSEventModifierFlags MCEffectiveModifiers(NSEvent *event);

/// Borderless full-size transparent-titlebar window with custom traffic-light inset and keyboard hook.
@interface MCWindow : NSWindow
/// When > 0, positions the traffic-light buttons at this inset from the top-left corner.
@property (nonatomic) CGFloat trafficLightsInset;
/// Invoked with YES on becomeKeyWindow and NO on resignKeyWindow.
@property (nonatomic, copy, nullable) void (^onKeyStateChange)(BOOL isKey);
@property (nonatomic, readonly) BOOL isEditingText;
@property (nonatomic, readonly) BOOL hasActiveIMEMarkedText;

- (instancetype)initWithContentRect:(NSRect)contentRect;

/// Override point called from performKeyEquivalent: and keyDown:; return YES if consumed.
- (BOOL)handleKeyEvent:(NSEvent *)event;
@end

// Stack-only CoreGraphics rounded-rectangle path helpers (zero heap CGPath allocations).
BOOL MCContextIsFlipped(CGContextRef ctx);
void MCAddRoundedRectPath(CGContextRef ctx, CGRect rect, CGFloat radius);
void MCAddRoundedRectCornersPath(CGContextRef ctx,
                                 CGRect rect,
                                 CGFloat topLeft,
                                 CGFloat topRight,
                                 CGFloat bottomRight,
                                 CGFloat bottomLeft);
void MCFillRoundedRect(CGContextRef ctx, CGRect rect, CGFloat radius, CGColorRef fillColor);
void MCStrokeRoundedRect(CGContextRef ctx,
                         CGRect rect,
                         CGFloat radius,
                         CGFloat lineWidth,
                         CGColorRef strokeColor);

NS_ASSUME_NONNULL_END
