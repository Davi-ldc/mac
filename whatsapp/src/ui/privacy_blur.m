// Conversation privacy blur overlay (Shift+Cmd+H) and 8pt sidebar resize splitter handle.
#import "ui/privacy_blur.h"

#import "mc_view.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

const CGFloat kWASidebarResizeHandleWidth = 8.0;

#pragma mark - WAPrivacyBlurVeilView

@interface WAPrivacyBlurVeilView : MCDrawnView
@property (nonatomic, copy, nullable) void (^onUnlock)(void);
@property (nonatomic, copy, nullable) void (^onHoverPeekChange)(BOOL peeking, BOOL overPill);
@property (nonatomic) BOOL showPill;
@end

@implementation WAPrivacyBlurVeilView {
    NSTrackingArea *_trackingArea;
    CGRect _pillRect;
    BOOL _pillHovered;
    BOOL _mouseInside;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _showPill = YES;
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)isOpaque {
    return NO;
}

- (BOOL)acceptsFirstResponder {
    return NO;
}

- (void)setShowPill:(BOOL)showPill {
    if (_showPill == showPill) return;
    _showPill = showPill;
    if (!_showPill) {
        _pillRect = CGRectZero;
        _pillHovered = NO;
    }
    [self setNeedsDisplay:YES];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) {
        [self removeTrackingArea:_trackingArea];
        _trackingArea = nil;
    }
    NSTrackingAreaOptions opts = NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                 NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect;
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:opts owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)mouseEntered:(NSEvent *)event {
    _mouseInside = YES;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    _pillHovered = _showPill && NSPointInRect(p, _pillRect);
    if (_onHoverPeekChange) _onHoverPeekChange(YES, _pillHovered);
    [self setNeedsDisplay:YES];
}

- (void)mouseMoved:(NSEvent *)event {
    _mouseInside = YES;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    BOOL over = _showPill && NSPointInRect(p, _pillRect);
    if (over != _pillHovered) {
        _pillHovered = over;
        if (_onHoverPeekChange) _onHoverPeekChange(YES, _pillHovered);
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent *)event {
    BOOL changed = (_mouseInside || _pillHovered);
    _mouseInside = NO;
    _pillHovered = NO;
    if (changed) {
        if (_onHoverPeekChange) _onHoverPeekChange(NO, NO);
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (_showPill && NSPointInRect(p, _pillRect) && _onUnlock) {
        _onUnlock();
    }
}

- (void)rightMouseDown:(NSEvent *)event {
    // Swallow context clicks over blurred conversation.
}

- (void)otherMouseDown:(NSEvent *)event {
    // Swallow auxiliary clicks over blurred conversation.
}

- (void)scrollWheel:(NSEvent *)event {
    // Swallow scrolling over blurred conversation.
}

- (void)resetCursorRects {
    [super resetCursorRects];
    if (_showPill && !CGRectIsEmpty(_pillRect)) {
        [self addCursorRect:_pillRect cursor:NSCursor.pointingHandCursor];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *palette = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    CGRect bounds = self.bounds;

    // Soft translucent tint over the NSVisualEffectView blur so high-contrast media/text stay unreadable.
    WAColorToken veil = _showPill ? palette->bgChatCanvas : palette->bgSidebar;
    veil.a = isDark ? 0.38 : 0.46;
    CGColorRef veilCG = WAColorCreateCG(veil);
    CGContextSetFillColorWithColor(ctx, veilCG);
    CGContextFillRect(ctx, CGRectIntersection(dirtyRect, bounds));
    CGColorRelease(veilCG);

    if (!_showPill) {
        _pillRect = CGRectZero;
        return;
    }

    NSString *label = @"Privacy Blur · ⇧⌘H";
    WATextMeasureEngine *textEngine = [WATextMeasureEngine sharedEngine];
    CGFloat textW = ceil([textEngine measureSingleLineWidth:label style:typo->pill]);
    const CGFloat iconSide = 13.0;
    const CGFloat gap = 6.0;
    const CGFloat padH = 14.0;
    const CGFloat pillH = 30.0;
    CGFloat pillW = MIN(MAX(120.0, padH * 2.0 + iconSide + gap + textW + 4.0), MAX(0.0, bounds.size.width - 32.0));
    CGRect pillRect = CGRectMake(floor((bounds.size.width - pillW) * 0.5),
                                 floor((bounds.size.height - pillH) * 0.5),
                                 pillW, pillH);
    if (!CGRectEqualToRect(_pillRect, pillRect)) {
        _pillRect = pillRect;
        [self.window invalidateCursorRectsForView:self];
    }

    if (pillRect.size.width < 60.0 || pillRect.size.height < 20.0) return;

    WAColorToken pillBg = _pillHovered ? palette->bgElevated : palette->bgDatePill;
    pillBg.a = isDark ? (_pillHovered ? 0.92 : 0.78) : (_pillHovered ? 0.95 : 0.84);
    CGColorRef fillCG = WAColorCreateCG(pillBg);
    CGColorRef borderCG = WAColorCreateCG(palette->separator);

    MCFillRoundedRect(ctx, pillRect, pillH * 0.5, fillCG);
    MCStrokeRoundedRect(ctx, pillRect, pillH * 0.5, 0.75, borderCG);

    CGColorRelease(fillCG);
    CGColorRelease(borderCG);

    CGColorRef fgCG = WAColorCreateCG(_pillHovered ? palette->textPrimary : palette->textSecondary);
    CGFloat contentW = iconSide + gap + MIN(textW, MAX(0.0, pillRect.size.width - padH * 2.0 - iconSide - gap));
    CGFloat startX = floor(pillRect.origin.x + (pillRect.size.width - contentW) * 0.5);
    CGRect iconRect = CGRectMake(startX, floor(pillRect.origin.y + (pillH - iconSide) * 0.5), iconSide, iconSide);
    WADrawIcon(ctx, WAIconLock, iconRect, fgCG);
    CGRect textRect = CGRectMake(startX + iconSide + gap,
                                 pillRect.origin.y,
                                 MAX(0.0, CGRectGetMaxX(pillRect) - (startX + iconSide + gap) - 8.0),
                                 pillH);
    [textEngine drawSingleLineText:label
                         inContext:ctx
                              rect:textRect
                             style:typo->pill
                             color:fgCG
                         alignment:NSTextAlignmentLeft];
    CGColorRelease(fgCG);
}

@end

#pragma mark - WAPrivacyBlurOverlayView

@implementation WAPrivacyBlurOverlayView {
    WAPrivacyBlurVeilView *_veilView;
    BOOL _hoverPeeking;
}

@synthesize hoverPeeking = _hoverPeeking;

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    self.material = NSVisualEffectMaterialSheet;
    self.state = NSVisualEffectStateActive;
    _showPill = YES;
    _hoverToReveal = YES;

    __weak typeof(self) weakSelf = self;
    _veilView = [[WAPrivacyBlurVeilView alloc] initWithFrame:self.bounds];
    _veilView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _veilView.showPill = YES;
    _veilView.onHoverPeekChange = ^(BOOL inside, BOOL overPill) {
        WAPrivacyBlurOverlayView *s = weakSelf;
        if (!s) return;
        BOOL peek = s->_hoverToReveal && inside && !overPill;
        if (s->_hoverPeeking == peek) return;
        s->_hoverPeeking = peek;
        CGFloat targetAlpha = peek ? (s->_showPill ? 0.14 : 0.08) : 1.0;
        if (s.window) {
            [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
                ctx.duration = peek ? 0.16 : 0.12;
                s.animator.alphaValue = targetAlpha;
            } completionHandler:nil];
        } else {
            s.alphaValue = targetAlpha;
        }
    };
    [self addSubview:_veilView];
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)acceptsFirstResponder {
    return NO;
}

- (void)setShowPill:(BOOL)showPill {
    _showPill = showPill;
    _veilView.showPill = showPill;
}

- (void)setHoverToReveal:(BOOL)hoverToReveal {
    _hoverToReveal = hoverToReveal;
    if (!_hoverToReveal && _hoverPeeking) {
        _hoverPeeking = NO;
        self.alphaValue = 1.0;
    }
}

- (void)setOnUnlock:(void (^)(void))onUnlock {
    _onUnlock = [onUnlock copy];
    _veilView.onUnlock = _onUnlock;
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [_veilView setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {}
- (void)rightMouseDown:(NSEvent *)event {}
- (void)otherMouseDown:(NSEvent *)event {}
- (void)scrollWheel:(NSEvent *)event {}

@end

#pragma mark - WASidebarResizeHandleView

@implementation WASidebarResizeHandleView {
    BOOL _dragging;
    CGFloat _dragStartScreenX;
}

- (BOOL)isFlipped {
    return YES;
}

- (void)resetCursorRects {
    [super resetCursorRects];
    [self addCursorRect:self.bounds cursor:NSCursor.resizeLeftRightCursor];
}

- (void)mouseDown:(NSEvent *)event {
    _dragging = YES;
    _dragStartScreenX = NSEvent.mouseLocation.x;
    if (self.onDragBegin) {
        self.onDragBegin();
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (!_dragging) return;
    CGFloat delta = NSEvent.mouseLocation.x - _dragStartScreenX;
    if (self.onDragDelta) {
        self.onDragDelta(delta);
    }
}

- (void)mouseUp:(NSEvent *)event {
    if (!_dragging) return;
    _dragging = NO;
    if (self.onDragEnd) {
        self.onDragEnd();
    }
}

@end
