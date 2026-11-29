// CPU-drawn view, dynamic colors, Liquid Glass container, borderless window, and CG geometry helpers.
#import "mc_view.h"

#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <objc/message.h>

#pragma mark - MCDrawnView

/// Core Animation otherwise rasterizes layers even when hidden or inside a hidden ancestor.
@interface MCDrawnLayer : CALayer
@end

@implementation MCDrawnLayer
- (void)display {
    if (!((NSView *)self.delegate).hiddenOrHasHiddenAncestor) {
        [super display];
    }
}
@end

@implementation MCDrawnView

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.clipsToBounds = YES;
    self.wantsLayer = YES;
    self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
    return self;
}

- (CALayer *)makeBackingLayer {
    return [MCDrawnLayer layer];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window) {
        self.layer.contentsScale = self.window.backingScaleFactor;
        self.needsDisplay = YES;
    }
}

- (void)mcClearBackingStore {
    if (self.layer) {
        self.layer.contents = nil;
    }
}

- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    if (!self.window) return;
    self.layer.contentsScale = self.window.backingScaleFactor;
    self.needsDisplay = YES;
}

- (void)viewDidHide {
    [super viewDidHide];
    self.layer.contents = nil;
}

- (void)viewDidUnhide {
    [super viewDidUnhide];
    self.needsDisplay = YES;
}

@end

#pragma mark - Appearance & Color Helpers

BOOL MCAppearanceIsDark(NSAppearance *appearance) {
    NSAppearance *eff = appearance;
    if (!eff && NSApp) {
        eff = NSApp.effectiveAppearance;
    }
    if (!eff) {
        return YES;
    }
    NSAppearanceName match = [eff bestMatchFromAppearancesWithNames:@[
        NSAppearanceNameDarkAqua,
        NSAppearanceNameVibrantDark,
        NSAppearanceNameAqua,
        NSAppearanceNameVibrantLight,
    ]];
    if (!match) {
        return YES;
    }
    return ([match isEqualToString:NSAppearanceNameDarkAqua] ||
            [match isEqualToString:NSAppearanceNameVibrantDark]);
}

NSColor *MCColorFromHex(uint32_t hex, CGFloat alpha) {
    CGFloat r = (CGFloat)((hex >> 16) & 0xFF) / 255.0;
    CGFloat g = (CGFloat)((hex >> 8) & 0xFF) / 255.0;
    CGFloat b = (CGFloat)(hex & 0xFF) / 255.0;
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:alpha];
}

CGColorRef MCCGColorFromHex(uint32_t hex, CGFloat alpha) {
    static CGColorSpaceRef sRGB = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sRGB = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    });
    CGFloat comps[4] = {
        (CGFloat)((hex >> 16) & 0xFF) / 255.0,
        (CGFloat)((hex >> 8) & 0xFF) / 255.0,
        (CGFloat)(hex & 0xFF) / 255.0,
        alpha,
    };
    return CGColorCreate(sRGB, comps);
}

NSColor *MCDynamicColor(uint32_t lightHex, CGFloat lightAlpha,
                        uint32_t darkHex, CGFloat darkAlpha) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        return MCAppearanceIsDark(appearance)
            ? MCColorFromHex(darkHex, darkAlpha)
            : MCColorFromHex(lightHex, lightAlpha);
    }];
}

#pragma mark - Liquid Glass Surface

@interface MCFallbackGlassView : NSVisualEffectView
@property (nonatomic) CGFloat glassCornerRadius;
@end

@implementation MCFallbackGlassView

- (instancetype)initWithFrame:(NSRect)frame
                 cornerRadius:(CGFloat)cornerRadius
                         role:(MCGlassSurfaceRole)role {
    if (!(self = [super initWithFrame:frame])) return nil;
    _glassCornerRadius = cornerRadius;
    self.blendingMode = (role == MCGlassSurfaceSidebar)
        ? NSVisualEffectBlendingModeBehindWindow
        : NSVisualEffectBlendingModeWithinWindow;
    self.material = (role == MCGlassSurfaceSidebar)
        ? NSVisualEffectMaterialSidebar
        : NSVisualEffectMaterialPopover;
    self.state = NSVisualEffectStateFollowsWindowActiveState;
    self.wantsLayer = YES;
    self.layer.masksToBounds = YES;
    self.layer.cornerRadius = cornerRadius;
    self.layer.borderWidth = 0.75;
    [self _syncBorderAppearance];
    return self;
}

- (void)setGlassCornerRadius:(CGFloat)glassCornerRadius {
    _glassCornerRadius = glassCornerRadius;
    if (self.layer) {
        self.layer.cornerRadius = glassCornerRadius;
    }
}

- (void)_syncBorderAppearance {
    if (!self.layer) return;
    BOOL dark = MCAppearanceIsDark(self.effectiveAppearance);
    CGColorRef border = dark ? MCCGColorFromHex(0xFFFFFF, 0.14) : MCCGColorFromHex(0x000000, 0.10);
    self.layer.borderColor = border;
    self.layer.cornerRadius = _glassCornerRadius;
    CGColorRelease(border);
}

- (void)updateLayer {
    [super updateLayer];
    [self _syncBorderAppearance];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _syncBorderAppearance];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self _syncBorderAppearance];
}

@end

static BOOL MCSignatureMatchesVoidOneArg(id obj, SEL sel, const char *allowedArgTypes) {
    if (![obj respondsToSelector:sel]) return NO;
    NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
    if (!sig || sig.numberOfArguments != 3) return NO;
    const char *retType = sig.methodReturnType;
    const char *argType = [sig getArgumentTypeAtIndex:2];
    if (!retType || retType[0] != 'v' || !argType) return NO;
    for (const char *p = allowedArgTypes; *p != '\0'; p++) {
        if (argType[0] == *p) return YES;
    }
    return NO;
}

NSView * _Nullable MCGlassContentView(NSView *glassContainer) {
    if (!glassContainer) return nil;
    SEL contentGetSel = NSSelectorFromString(@"contentView");
    if ([glassContainer respondsToSelector:contentGetSel]) {
        NSMethodSignature *sig = [glassContainer methodSignatureForSelector:contentGetSel];
        if (sig && sig.numberOfArguments == 2 && sig.methodReturnType && sig.methodReturnType[0] == '@') {
            id cv = ((id (*)(id, SEL))objc_msgSend)(glassContainer, contentGetSel);
            if ([cv isKindOfClass:[NSView class]]) {
                return (NSView *)cv;
            }
        }
    }
    return glassContainer.subviews.firstObject;
}

static void MCApplyContentMaskCornerRadius(NSView *contentView, CGFloat cornerRadius) {
    if (!contentView) return;
    contentView.wantsLayer = YES;
    if (contentView.layer) {
        contentView.layer.masksToBounds = YES;
        contentView.layer.cornerRadius = cornerRadius;
    }
}

NSView *MCCreateGlassSurface(NSRect frame,
                             CGFloat cornerRadius,
                             MCGlassSurfaceRole role,
                             NSView *contentView) {
    Class glassClass = NSClassFromString(@"NSGlassEffectView");
    if (glassClass != Nil) {
        NSView *glass = [[glassClass alloc] initWithFrame:frame];
        if (glass) {
            SEL styleSel = NSSelectorFromString(@"setStyle:");
            if (MCSignatureMatchesVoidOneArg(glass, styleSel, "qQ")) {
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(glass, styleSel, (NSInteger)0);
            }

            SEL cornerSel = NSSelectorFromString(@"setCornerRadius:");
            if (MCSignatureMatchesVoidOneArg(glass, cornerSel, "d")) {
                ((void (*)(id, SEL, CGFloat))objc_msgSend)(glass, cornerSel, cornerRadius);
            }

            // NSGlassEffectView already clips its ContentHolderView; never force wantsLayer/masksToBounds
            // on contentView (which breaks vibrancy and adds a full-pane backing layer).
            contentView.frame = glass.bounds;
            contentView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

            SEL contentSel = NSSelectorFromString(@"setContentView:");
            if (MCSignatureMatchesVoidOneArg(glass, contentSel, "@")) {
                ((void (*)(id, SEL, NSView *))objc_msgSend)(glass, contentSel, contentView);
            } else {
                [glass addSubview:contentView];
            }

            if (role == MCGlassSurfaceSidebar) {
                SEL variantSel = NSSelectorFromString(@"set_variant:");
                @try {
                    if (MCSignatureMatchesVoidOneArg(glass, variantSel, "qQlL")) {
                        ((void (*)(id, SEL, NSInteger))objc_msgSend)(glass, variantSel, (NSInteger)16);
                    } else if (MCSignatureMatchesVoidOneArg(glass, variantSel, "iI")) {
                        ((void (*)(id, SEL, int))objc_msgSend)(glass, variantSel, 16);
                    }
                } @catch (NSException * __unused ex) {
                }
            }
            return glass;
        }
    }

    MCFallbackGlassView *fallback = [[MCFallbackGlassView alloc] initWithFrame:frame
                                                                  cornerRadius:cornerRadius
                                                                          role:role];
    contentView.frame = fallback.bounds;
    contentView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    MCApplyContentMaskCornerRadius(contentView, cornerRadius);
    [fallback addSubview:contentView];
    return fallback;
}

void MCUpdateGlassCornerRadius(NSView *glassContainer, CGFloat cornerRadius) {
    if (!glassContainer) return;
    if ([glassContainer isKindOfClass:[MCFallbackGlassView class]]) {
        NSView *cv = MCGlassContentView(glassContainer);
        if (cv && cv.wantsLayer && cv.layer && cv.layer.masksToBounds) {
            cv.layer.cornerRadius = cornerRadius;
        }
        ((MCFallbackGlassView *)glassContainer).glassCornerRadius = cornerRadius;
        return;
    }
    SEL cornerSel = NSSelectorFromString(@"setCornerRadius:");
    if (MCSignatureMatchesVoidOneArg(glassContainer, cornerSel, "d")) {
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(glassContainer, cornerSel, cornerRadius);
        return;
    }
    if (glassContainer.wantsLayer && glassContainer.layer) {
        glassContainer.layer.cornerRadius = cornerRadius;
    }
}

#pragma mark - Keyboard Modifiers & MCWindow

static const NSEventModifierFlags kMCIgnoredModifierFlags =
    (NSEventModifierFlagCapsLock | NSEventModifierFlagNumericPad | NSEventModifierFlagFunction);

NSEventModifierFlags MCEffectiveModifiers(NSEvent *event) {
    return (event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) & ~kMCIgnoredModifierFlags;
}

@implementation MCWindow {
    CGFloat _trafficLightStep;
    BOOL _placingTrafficLights;
    __weak NSView *_observedTitlebarContainer;
    __weak NSView *_observedTrafficButtons[3];
}

- (instancetype)initWithContentRect:(NSRect)contentRect {
    NSWindowStyleMask style = NSWindowStyleMaskTitled |
                              NSWindowStyleMaskClosable |
                              NSWindowStyleMaskMiniaturizable |
                              NSWindowStyleMaskResizable |
                              NSWindowStyleMaskFullSizeContentView;
    if (!(self = [super initWithContentRect:contentRect
                                  styleMask:style
                                    backing:NSBackingStoreBuffered
                                      defer:YES])) {
        return nil;
    }

    self.titleVisibility = NSWindowTitleHidden;
    self.titlebarAppearsTransparent = YES;
    self.movableByWindowBackground = NO;
    self.tabbingMode = NSWindowTabbingModeDisallowed;
    self.releasedWhenClosed = NO;

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSString *name in @[
        NSWindowDidResizeNotification,
        NSWindowDidExitFullScreenNotification,
        NSWindowDidEndLiveResizeNotification,
    ]) {
        [nc addObserver:self selector:@selector(_mcPlaceTrafficLights) name:name object:self];
    }

    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (BOOL)canBecomeKeyWindow {
    return YES;
}

- (BOOL)canBecomeMainWindow {
    return YES;
}

- (void)setTrafficLightsInset:(CGFloat)trafficLightsInset {
    _trafficLightsInset = trafficLightsInset;
    [self _mcUpdateTrafficLightObservers];
    [self _mcPlaceTrafficLights];
}

- (void)_mcUpdateTrafficLightObservers {
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    if (_trafficLightsInset <= 0.0) {
        if (_observedTitlebarContainer) {
            [nc removeObserver:self name:NSViewFrameDidChangeNotification object:_observedTitlebarContainer];
            _observedTitlebarContainer = nil;
        }
        for (int i = 0; i < 3; i++) {
            if (_observedTrafficButtons[i]) {
                [nc removeObserver:self name:NSViewFrameDidChangeNotification object:_observedTrafficButtons[i]];
                _observedTrafficButtons[i] = nil;
            }
        }
        return;
    }

    NSButton *closeBtn = [self standardWindowButton:NSWindowCloseButton];
    NSView *container = closeBtn.superview.superview;
    // Capture AppKit's native horizontal spacing once before moving buttons so partial re-layouts never corrupt it.
    if (_trafficLightStep <= 0.0 && closeBtn) {
        NSButton *miniBtn = [self standardWindowButton:NSWindowMiniaturizeButton];
        CGFloat step = miniBtn ? (miniBtn.frame.origin.x - closeBtn.frame.origin.x) : 0.0;
        _trafficLightStep = (step > 0.0) ? step : 20.0;
    }
    if (container && _observedTitlebarContainer != container) {
        if (_observedTitlebarContainer) {
            [nc removeObserver:self name:NSViewFrameDidChangeNotification object:_observedTitlebarContainer];
        }
        container.postsFrameChangedNotifications = YES;
        [nc addObserver:self selector:@selector(_mcTitlebarFrameDidChange:) name:NSViewFrameDidChangeNotification object:container];
        _observedTitlebarContainer = container;
    }
    NSWindowButton buttons[3] = {
        NSWindowCloseButton,
        NSWindowMiniaturizeButton,
        NSWindowZoomButton,
    };
    for (int i = 0; i < 3; i++) {
        NSButton *btn = [self standardWindowButton:buttons[i]];
        if (btn && _observedTrafficButtons[i] != btn) {
            if (_observedTrafficButtons[i]) {
                [nc removeObserver:self name:NSViewFrameDidChangeNotification object:_observedTrafficButtons[i]];
            }
            btn.postsFrameChangedNotifications = YES;
            [nc addObserver:self selector:@selector(_mcTitlebarFrameDidChange:) name:NSViewFrameDidChangeNotification object:btn];
            _observedTrafficButtons[i] = btn;
        }
    }
}

- (void)_mcTitlebarFrameDidChange:(NSNotification *)note {
    (void)note;
    [self _mcPlaceTrafficLights];
}

- (void)_mcPlaceTrafficLights {
    if (_placingTrafficLights || _trafficLightsInset <= 0.0) return;
    if ((self.styleMask & NSWindowStyleMaskFullScreen) != 0) return;
    NSButton *closeBtn = [self standardWindowButton:NSWindowCloseButton];
    NSView *container = closeBtn.superview.superview;
    if (!container) return;

    _placingTrafficLights = YES;
    [self _mcUpdateTrafficLightObservers];

    CGFloat inset = _trafficLightsInset;
    CGFloat height = 2.0 * inset + closeBtn.frame.size.height;
    NSRect frame = container.frame;
    CGFloat wantY = self.frame.size.height - height;
    if (fabs(frame.size.height - height) > 0.5 || fabs(frame.origin.y - wantY) > 0.5) {
        frame.size.height = height;
        frame.origin.y = wantY;
        container.frame = frame;
    }

    CGFloat step = (_trafficLightStep > 0.0) ? _trafficLightStep : 20.0;
    NSWindowButton buttons[3] = {
        NSWindowCloseButton,
        NSWindowMiniaturizeButton,
        NSWindowZoomButton,
    };
    for (int i = 0; i < 3; i++) {
        NSButton *btn = [self standardWindowButton:buttons[i]];
        if (btn) {
            NSPoint want = NSMakePoint(inset + (CGFloat)i * step,
                                       (height - btn.frame.size.height) * 0.5);
            if (fabs(btn.frame.origin.x - want.x) > 0.5 || fabs(btn.frame.origin.y - want.y) > 0.5) {
                [btn setFrameOrigin:want];
            }
        }
    }
    _placingTrafficLights = NO;
}

- (void)layoutIfNeeded {
    [super layoutIfNeeded];
    [self _mcPlaceTrafficLights];
}

- (void)becomeKeyWindow {
    [super becomeKeyWindow];
    [self _mcPlaceTrafficLights];
    if (_onKeyStateChange) _onKeyStateChange(YES);
}

- (void)resignKeyWindow {
    [super resignKeyWindow];
    [self _mcPlaceTrafficLights];
    if (_onKeyStateChange) _onKeyStateChange(NO);
}

- (BOOL)isEditingText {
    NSResponder *fr = self.firstResponder;
    return [fr isKindOfClass:[NSTextView class]] || [fr isKindOfClass:[NSText class]];
}

- (BOOL)hasActiveIMEMarkedText {
    NSResponder *fr = self.firstResponder;
    return [fr isKindOfClass:[NSTextView class]] && [(NSTextView *)fr hasMarkedText];
}

- (BOOL)handleKeyEvent:(NSEvent *)event {
    return NO;
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (event.type == NSEventTypeKeyDown && [self handleKeyEvent:event]) {
        return YES;
    }
    return [super performKeyEquivalent:event];
}

- (void)keyDown:(NSEvent *)event {
    if ([self handleKeyEvent:event]) return;
    [super keyDown:event];
}

@end

#pragma mark - Stack-Only Rounded-Rect CG Path Helpers

BOOL MCContextIsFlipped(CGContextRef ctx) {
    NSGraphicsContext *nsCtx = NSGraphicsContext.currentContext;
    if (nsCtx && nsCtx.CGContext == ctx) {
        return nsCtx.isFlipped;
    }
    return CGContextGetCTM(ctx).d < 0.0;
}

void MCAddRoundedRectCornersPath(CGContextRef ctx,
                                 CGRect rect,
                                 CGFloat topLeft,
                                 CGFloat topRight,
                                 CGFloat bottomRight,
                                 CGFloat bottomLeft) {
    if (!ctx || rect.size.width <= 0.0 || rect.size.height <= 0.0) return;

    CGFloat w = rect.size.width;
    CGFloat h = rect.size.height;
    CGFloat tl = MAX(0.0, topLeft);
    CGFloat tr = MAX(0.0, topRight);
    CGFloat br = MAX(0.0, bottomRight);
    CGFloat bl = MAX(0.0, bottomLeft);

    // Clamp proportionally so adjacent corner arcs never overlap.
    CGFloat scale = 1.0;
    if (tl + tr > w) scale = MIN(scale, w / (tl + tr));
    if (bl + br > w) scale = MIN(scale, w / (bl + br));
    if (tl + bl > h) scale = MIN(scale, h / (tl + bl));
    if (tr + br > h) scale = MIN(scale, h / (tr + br));
    tl *= scale;
    tr *= scale;
    br *= scale;
    bl *= scale;

    BOOL flipped = MCContextIsFlipped(ctx);
    CGFloat rMinYLeft = flipped ? tl : bl;
    CGFloat rMinYRight = flipped ? tr : br;
    CGFloat rMaxYRight = flipped ? br : tr;
    CGFloat rMaxYLeft = flipped ? bl : tl;

    CGFloat minX = CGRectGetMinX(rect);
    CGFloat maxX = CGRectGetMaxX(rect);
    CGFloat minY = CGRectGetMinY(rect);
    CGFloat maxY = CGRectGetMaxY(rect);

    CGContextMoveToPoint(ctx, minX + rMinYLeft, minY);
    CGContextAddLineToPoint(ctx, maxX - rMinYRight, minY);
    if (rMinYRight > 0.0) {
        CGContextAddArcToPoint(ctx, maxX, minY, maxX, minY + rMinYRight, rMinYRight);
    }
    CGContextAddLineToPoint(ctx, maxX, maxY - rMaxYRight);
    if (rMaxYRight > 0.0) {
        CGContextAddArcToPoint(ctx, maxX, maxY, maxX - rMaxYRight, maxY, rMaxYRight);
    }
    CGContextAddLineToPoint(ctx, minX + rMaxYLeft, maxY);
    if (rMaxYLeft > 0.0) {
        CGContextAddArcToPoint(ctx, minX, maxY, minX, maxY - rMaxYLeft, rMaxYLeft);
    }
    CGContextAddLineToPoint(ctx, minX, minY + rMinYLeft);
    if (rMinYLeft > 0.0) {
        CGContextAddArcToPoint(ctx, minX, minY, minX + rMinYLeft, minY, rMinYLeft);
    }
    CGContextClosePath(ctx);
}

void MCAddRoundedRectPath(CGContextRef ctx, CGRect rect, CGFloat radius) {
    MCAddRoundedRectCornersPath(ctx, rect, radius, radius, radius, radius);
}

void MCFillRoundedRect(CGContextRef ctx, CGRect rect, CGFloat radius, CGColorRef fillColor) {
    if (!ctx || !fillColor || rect.size.width <= 0.0 || rect.size.height <= 0.0) return;
    CGContextSaveGState(ctx);
    CGContextSetFillColorWithColor(ctx, fillColor);
    MCAddRoundedRectPath(ctx, rect, radius);
    CGContextFillPath(ctx);
    CGContextRestoreGState(ctx);
}

void MCStrokeRoundedRect(CGContextRef ctx,
                         CGRect rect,
                         CGFloat radius,
                         CGFloat lineWidth,
                         CGColorRef strokeColor) {
    if (!ctx || !strokeColor || lineWidth <= 0.0 || rect.size.width <= 0.0 || rect.size.height <= 0.0) return;
    CGContextSaveGState(ctx);
    CGContextSetStrokeColorWithColor(ctx, strokeColor);
    CGContextSetLineWidth(ctx, lineWidth);
    MCAddRoundedRectPath(ctx, rect, radius);
    CGContextStrokePath(ctx);
    CGContextRestoreGState(ctx);
}
