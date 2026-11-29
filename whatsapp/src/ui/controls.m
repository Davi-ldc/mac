// Pure CoreGraphics UI controls built on MCDrawnView, MCAddRoundedRectPath, and WATheme tokens.
#import "ui/controls.h"

#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>
#include <stdlib.h>

#pragma mark - WAKeyCapButton

@implementation WAKeyCapButton {
    BOOL _hovered;
    BOOL _pressed;
    NSTrackingArea *_trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame {
    return [self initWithFrame:frame label:@""];
}

- (instancetype)initWithFrame:(NSRect)frame label:(NSString *)label {
    if (!(self = [super initWithFrame:frame])) return nil;
    _labelText = [label ?: @"" copy];
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (void)setLabelText:(NSString *)labelText {
    NSString *next = [labelText ?: @"" copy];
    if ([_labelText isEqualToString:next]) return;
    _labelText = next;
    [self setNeedsDisplay:YES];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) {
        [self removeTrackingArea:_trackingArea];
        _trackingArea = nil;
    }
    NSTrackingAreaOptions opts = NSTrackingMouseEnteredAndExited |
                                 NSTrackingActiveInKeyWindow |
                                 NSTrackingInVisibleRect;
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:opts owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)mouseEntered:(NSEvent *)event {
    _hovered = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)event {
    _hovered = NO;
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    _pressed = YES;
    [self setNeedsDisplay:YES];

    BOOL inside = YES;
    if (self.window) {
        NSEventMask mask = NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp;
        while (YES) {
            NSEvent *ev = [self.window nextEventMatchingMask:mask
                                                   untilDate:[NSDate distantFuture]
                                                      inMode:NSEventTrackingRunLoopMode
                                                     dequeue:YES];
            if (!ev) break;
            NSPoint p = [self convertPoint:ev.locationInWindow fromView:nil];
            inside = NSPointInRect(p, self.bounds);
            if (ev.type == NSEventTypeLeftMouseUp) {
                break;
            }
            if (_pressed != inside) {
                _pressed = inside;
                [self setNeedsDisplay:YES];
            }
        }
    }

    _pressed = NO;
    [self setNeedsDisplay:YES];
    if (inside && _onPress) {
        _onPress();
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);

    CGRect bounds = self.bounds;
    CGFloat pillH = MIN(21.0, bounds.size.height);
    CGRect pillRect = CGRectMake(0.5, floor((bounds.size.height - pillH) * 0.5) + 0.5,
                                 MAX(0.0, bounds.size.width - 1.0), MAX(0.0, pillH - 1.0));
    const CGFloat radius = 5.5;

    CGFloat fillAlpha = isDark ? (_pressed ? 0.20 : (_hovered ? 0.14 : 0.08))
                               : (_pressed ? 0.14 : (_hovered ? 0.09 : 0.05));
    CGColorRef fillColor = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, fillAlpha));
    CGColorRef borderColor = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.16 : 0.14));

    MCFillRoundedRect(ctx, pillRect, radius, fillColor);
    MCStrokeRoundedRect(ctx, pillRect, radius, 0.75, borderColor);
    CGColorRelease(fillColor);
    CGColorRelease(borderColor);

    if (_labelText.length > 0) {
        CGColorRef textColor = WAColorCreateCG(_hovered || _pressed ? pal->textPrimary : pal->textSecondary);
        [WATextMeasureEngine.sharedEngine drawSingleLineText:_labelText
                                                   inContext:ctx
                                                        rect:pillRect
                                                       style:WAThemeTypography()->keyCap
                                                       color:textColor
                                                   alignment:NSTextAlignmentCenter];
        CGColorRelease(textColor);
    }
}

- (BOOL)isAccessibilityElement {
    return YES;
}

- (NSAccessibilityRole)accessibilityRole {
    return NSAccessibilityButtonRole;
}

- (NSString *)accessibilityLabel {
    return _labelText.length ? _labelText : @"Shortcut";
}

- (BOOL)accessibilityPerformPress {
    if (_onPress) {
        _onPress();
        return YES;
    }
    return NO;
}

@end

#pragma mark - WAButton

@implementation WAButton {
    BOOL _hovered;
    BOOL _pressed;
    NSTrackingArea *_trackingArea;
}

@synthesize accessibilityTitle = _accessibilityTitle;

- (instancetype)initWithFrame:(NSRect)frame {
    return [self initWithFrame:frame title:nil icon:WAIconPlus hasIcon:NO style:WAButtonStylePlain];
}

- (instancetype)initWithFrame:(NSRect)frame
                        title:(NSString *)title
                         icon:(WAIconName)icon
                      hasIcon:(BOOL)hasIcon
                        style:(WAButtonStyle)style {
    if (!(self = [super initWithFrame:frame])) return nil;
    _title = [title copy];
    _icon = icon;
    _hasIcon = hasIcon;
    _style = style;
    _enabled = YES;
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (void)setTitle:(NSString *)title {
    _title = [title copy];
    [self setNeedsDisplay:YES];
}

- (void)setHasIcon:(BOOL)hasIcon {
    if (_hasIcon == hasIcon) return;
    _hasIcon = hasIcon;
    [self setNeedsDisplay:YES];
}

- (void)setIcon:(WAIconName)icon {
    if (_icon == icon) return;
    _icon = icon;
    [self setNeedsDisplay:YES];
}

- (void)setStyle:(WAButtonStyle)style {
    if (_style == style) return;
    _style = style;
    [self setNeedsDisplay:YES];
}

- (void)setEnabled:(BOOL)enabled {
    if (_enabled == enabled) return;
    _enabled = enabled;
    if (!_enabled) {
        _hovered = NO;
        _pressed = NO;
    }
    [self setNeedsDisplay:YES];
}

- (void)setSelected:(BOOL)selected {
    if (_selected == selected) return;
    _selected = selected;
    [self setNeedsDisplay:YES];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}

- (WATextStyle)_titleStyle {
    WATextStyle base = WAThemeTypography()->searchField;
    base.weight = (_style == WAButtonStyleAccent ? 0.30 : 0.23);
    return base;
}

- (CGFloat)preferredWidth {
    if (_style == WAButtonStyleIcon && !_title.length) {
        return MAX(28.0, self.bounds.size.height > 0.0 ? self.bounds.size.height : 32.0);
    }
    CGFloat padH = (_style == WAButtonStylePlain) ? 9.0 : 13.0;
    CGFloat w = padH * 2.0;
    if (_hasIcon) w += 16.0;
    if (_hasIcon && _title.length) w += 6.0;
    if (_title.length) {
        w += ceil([WATextMeasureEngine.sharedEngine measureSingleLineWidth:_title style:[self _titleStyle]]);
    }
    return MAX(32.0, w);
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) {
        [self removeTrackingArea:_trackingArea];
        _trackingArea = nil;
    }
    NSTrackingAreaOptions opts = NSTrackingMouseEnteredAndExited |
                                 NSTrackingActiveInKeyWindow |
                                 NSTrackingInVisibleRect;
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:opts owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)mouseEntered:(NSEvent *)event {
    if (!_enabled) return;
    _hovered = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)event {
    _hovered = NO;
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    if (!_enabled) return;
    _pressed = YES;
    [self setNeedsDisplay:YES];

    BOOL inside = YES;
    if (self.window) {
        NSEventMask mask = NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp;
        while (YES) {
            NSEvent *ev = [self.window nextEventMatchingMask:mask
                                                   untilDate:[NSDate distantFuture]
                                                      inMode:NSEventTrackingRunLoopMode
                                                     dequeue:YES];
            if (!ev) break;
            NSPoint p = [self convertPoint:ev.locationInWindow fromView:nil];
            inside = NSPointInRect(p, self.bounds);
            if (ev.type == NSEventTypeLeftMouseUp) {
                break;
            }
            if (_pressed != inside) {
                _pressed = inside;
                [self setNeedsDisplay:YES];
            }
        }
    }

    _pressed = NO;
    [self setNeedsDisplay:YES];
    if (inside && _enabled && _onPress) {
        _onPress();
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    CGRect bounds = self.bounds;
    if (bounds.size.width <= 0.0 || bounds.size.height <= 0.0) return;

    CGContextSaveGState(ctx);
    if (!_enabled) {
        CGContextSetAlpha(ctx, 0.42);
    }

    CGFloat radius = (_style == WAButtonStyleIcon || (_hasIcon && !_title.length))
        ? MIN(bounds.size.width, bounds.size.height) * 0.5
        : MIN(8.0, bounds.size.height * 0.5);
    CGRect bgRect = CGRectInset(bounds, 0.5, 0.5);

    WAColorToken fgToken = pal->textPrimary;

    switch (_style) {
        case WAButtonStyleAccent: {
            WAColorToken bgToken = _pressed ? pal->accentPressed : (_hovered ? pal->accentHover : pal->accent);
            CGColorRef bg = WAColorCreateCG(bgToken);
            MCFillRoundedRect(ctx, bgRect, radius, bg);
            CGColorRelease(bg);
            fgToken = pal->textOnAccent;
            break;
        }
        case WAButtonStyleSecondary: {
            WAColorToken bgToken = _selected
                ? pal->accentSubtle
                : WAColorHex(isDark ? 0xFFFFFF : 0x000000,
                             isDark ? (_pressed ? 0.16 : (_hovered ? 0.12 : 0.08))
                                    : (_pressed ? 0.12 : (_hovered ? 0.08 : 0.05)));
            CGColorRef bg = WAColorCreateCG(bgToken);
            CGColorRef border = WAColorCreateCG(pal->separator);
            MCFillRoundedRect(ctx, bgRect, radius, bg);
            MCStrokeRoundedRect(ctx, bgRect, radius, 0.75, border);
            CGColorRelease(bg);
            CGColorRelease(border);
            fgToken = _selected ? (isDark ? pal->accent : pal->textOnline) : pal->textPrimary;
            break;
        }
        case WAButtonStylePlain: {
            if (_selected || _pressed || _hovered) {
                WAColorToken bgToken = _selected
                    ? pal->accentSubtle
                    : WAColorHex(isDark ? 0xFFFFFF : 0x000000,
                                 _pressed ? (isDark ? 0.14 : 0.10) : (isDark ? 0.08 : 0.06));
                CGColorRef bg = WAColorCreateCG(bgToken);
                MCFillRoundedRect(ctx, bgRect, radius, bg);
                CGColorRelease(bg);
            }
            fgToken = _selected ? (isDark ? pal->accent : pal->textOnline) : pal->textPrimary;
            break;
        }
        case WAButtonStyleIcon: {
            if (_selected || _pressed || _hovered) {
                WAColorToken bgToken = _selected
                    ? pal->accentSubtle
                    : WAColorHex(isDark ? 0xFFFFFF : 0x000000,
                                 _pressed ? (isDark ? 0.16 : 0.12) : (isDark ? 0.09 : 0.07));
                CGColorRef bg = WAColorCreateCG(bgToken);
                MCFillRoundedRect(ctx, bgRect, radius, bg);
                CGColorRelease(bg);
            }
            if (_selected) {
                fgToken = isDark ? pal->accent : pal->textOnline;
            } else {
                fgToken = (_hovered || _pressed) ? pal->textPrimary : pal->textSecondary;
            }
            break;
        }
    }

    CGColorRef fgColor = WAColorCreateCG(fgToken);
    WATextStyle titleStyle = [self _titleStyle];

    if (_hasIcon && !_title.length) {
        CGFloat iconSide = MIN(18.0, MIN(bounds.size.width, bounds.size.height) - 10.0);
        if (iconSide < 12.0) iconSide = MIN(bounds.size.width, bounds.size.height) * 0.7;
        CGRect iconRect = CGRectMake(floor((bounds.size.width - iconSide) * 0.5),
                                     floor((bounds.size.height - iconSide) * 0.5),
                                     iconSide, iconSide);
        WADrawIcon(ctx, _icon, iconRect, fgColor);
    } else if (_hasIcon && _title.length > 0) {
        CGFloat iconSide = 15.0;
        CGFloat gap = 6.0;
        CGFloat textW = ceil([WATextMeasureEngine.sharedEngine measureSingleLineWidth:_title style:titleStyle]);
        CGFloat maxTextW = MAX(0.0, bounds.size.width - iconSide - gap - 16.0);
        CGFloat drawTextW = MIN(textW, maxTextW);
        CGFloat totalW = iconSide + gap + drawTextW;
        CGFloat startX = floor((bounds.size.width - totalW) * 0.5);
        CGRect iconRect = CGRectMake(startX, floor((bounds.size.height - iconSide) * 0.5), iconSide, iconSide);
        CGRect textRect = CGRectMake(startX + iconSide + gap, 0.0, drawTextW, bounds.size.height);
        WADrawIcon(ctx, _icon, iconRect, fgColor);
        [WATextMeasureEngine.sharedEngine drawSingleLineText:_title
                                                   inContext:ctx
                                                        rect:textRect
                                                       style:titleStyle
                                                       color:fgColor
                                                   alignment:NSTextAlignmentLeft];
    } else if (_title.length > 0) {
        CGRect textRect = CGRectInset(bounds, 8.0, 0.0);
        [WATextMeasureEngine.sharedEngine drawSingleLineText:_title
                                                   inContext:ctx
                                                        rect:textRect
                                                       style:titleStyle
                                                       color:fgColor
                                                   alignment:NSTextAlignmentCenter];
    }

    CGColorRelease(fgColor);
    CGContextRestoreGState(ctx);
}

- (BOOL)isAccessibilityElement {
    return YES;
}

- (NSAccessibilityRole)accessibilityRole {
    return NSAccessibilityButtonRole;
}

- (NSString *)accessibilityLabel {
    if (_accessibilityTitle.length) return _accessibilityTitle;
    if (_title.length) return _title;
    return @"Button";
}

- (BOOL)isAccessibilityEnabled {
    return _enabled;
}

- (BOOL)accessibilityPerformPress {
    if (_enabled && _onPress) {
        _onPress();
        return YES;
    }
    return NO;
}

@end

#pragma mark - WASegmentedControl

@implementation WASegmentedControl {
    NSInteger _hoveredSegment;
    NSInteger _pressedSegment;
    NSTrackingArea *_trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame {
    return [self initWithFrame:frame segments:@[]];
}

- (instancetype)initWithFrame:(NSRect)frame segments:(NSArray<NSString *> *)segments {
    if (!(self = [super initWithFrame:frame])) return nil;
    _segments = [segments ?: @[] copy];
    _selectedSegment = _segments.count > 0 ? 0 : -1;
    _hoveredSegment = -1;
    _pressedSegment = -1;
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (void)setSegments:(NSArray<NSString *> *)segments {
    _segments = [segments ?: @[] copy];
    if (_segments.count == 0) {
        _selectedSegment = -1;
    } else if (_selectedSegment < 0 || (NSUInteger)_selectedSegment >= _segments.count) {
        _selectedSegment = 0;
    }
    _hoveredSegment = -1;
    _pressedSegment = -1;
    [self setNeedsDisplay:YES];
}

- (void)setSelectedSegment:(NSInteger)selectedSegment {
    if (_segments.count == 0) {
        _selectedSegment = -1;
        return;
    }
    NSInteger clamped = selectedSegment;
    if (clamped < 0) clamped = 0;
    if ((NSUInteger)clamped >= _segments.count) clamped = (NSInteger)_segments.count - 1;
    if (_selectedSegment == clamped) return;
    _selectedSegment = clamped;
    [self setNeedsDisplay:YES];
}

- (void)setHostedInGlass:(BOOL)hostedInGlass {
    if (_hostedInGlass == hostedInGlass) return;
    _hostedInGlass = hostedInGlass;
    [self setNeedsDisplay:YES];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}

- (WATextStyle)_segmentStyle {
    WATextStyle s = WAThemeTypography()->headerSubtitle;
    s.size = 11.5;
    s.weight = 0.25;
    return s;
}

- (CGFloat)preferredWidth {
    if (_segments.count == 0) return 0.0;
    WATextStyle style = [self _segmentStyle];
    CGFloat total = 4.0;
    for (NSString *title in _segments) {
        CGFloat tw = ceil([WATextMeasureEngine.sharedEngine measureSingleLineWidth:title style:style]);
        total += MAX(30.0, tw + 14.0);
    }
    return total;
}

- (void)_computeSegmentRects:(CGRect *)outRects count:(NSUInteger)count {
    CGRect bounds = self.bounds;
    CGFloat inset = 2.0;
    CGFloat availW = MAX(0.0, bounds.size.width - inset * 2.0);
    CGFloat segH = MAX(0.0, bounds.size.height - inset * 2.0);
    if (count == 0) return;

    WATextStyle style = [self _segmentStyle];
    CGFloat weights[32];
    CGFloat totalWeight = 0.0;
    NSUInteger n = MIN(count, 32U);
    for (NSUInteger i = 0; i < n; i++) {
        CGFloat tw = ceil([WATextMeasureEngine.sharedEngine measureSingleLineWidth:_segments[i] style:style]);
        weights[i] = tw + 12.0;
        totalWeight += weights[i];
    }

    CGFloat x = inset;
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat w = (i < n && totalWeight > 0.0) ? (availW * (weights[i] / totalWeight)) : (availW / (CGFloat)count);
        if (i + 1 == count) {
            w = MAX(0.0, (inset + availW) - x);
        }
        outRects[i] = CGRectMake(x, inset, w, segH);
        x += w;
    }
}

- (NSInteger)_segmentIndexAtPoint:(NSPoint)p {
    NSUInteger count = _segments.count;
    if (count == 0 || !NSPointInRect(p, self.bounds)) return -1;
    CGRect stackRects[32];
    CGRect *rects = (count <= 32) ? stackRects : (CGRect *)calloc(count, sizeof(CGRect));
    [self _computeSegmentRects:rects count:count];
    NSInteger found = -1;
    for (NSUInteger i = 0; i < count; i++) {
        if (CGRectContainsPoint(rects[i], p)) {
            found = (NSInteger)i;
            break;
        }
    }
    if (rects != stackRects) free(rects);
    return found;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) {
        [self removeTrackingArea:_trackingArea];
        _trackingArea = nil;
    }
    NSTrackingAreaOptions opts = NSTrackingMouseEnteredAndExited |
                                 NSTrackingMouseMoved |
                                 NSTrackingActiveInKeyWindow |
                                 NSTrackingInVisibleRect;
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:opts owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self _segmentIndexAtPoint:p];
    if (_hoveredSegment != idx) {
        _hoveredSegment = idx;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent *)event {
    if (_hoveredSegment != -1) {
        _hoveredSegment = -1;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint startP = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger targetIdx = [self _segmentIndexAtPoint:startP];
    if (targetIdx < 0 || targetIdx == _selectedSegment) {
        return;
    }

    _pressedSegment = targetIdx;
    [self setNeedsDisplay:YES];

    BOOL commit = YES;
    if (self.window) {
        NSEventMask mask = NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp;
        while (YES) {
            NSEvent *ev = [self.window nextEventMatchingMask:mask
                                                   untilDate:[NSDate distantFuture]
                                                      inMode:NSEventTrackingRunLoopMode
                                                     dequeue:YES];
            if (!ev) break;
            NSPoint p = [self convertPoint:ev.locationInWindow fromView:nil];
            NSInteger curIdx = [self _segmentIndexAtPoint:p];
            commit = (curIdx == targetIdx);
            if (ev.type == NSEventTypeLeftMouseUp) {
                break;
            }
            NSInteger nextPressed = commit ? targetIdx : -1;
            if (_pressedSegment != nextPressed) {
                _pressedSegment = nextPressed;
                [self setNeedsDisplay:YES];
            }
        }
    }

    _pressedSegment = -1;
    if (commit && targetIdx != _selectedSegment && (NSUInteger)targetIdx < _segments.count) {
        _selectedSegment = targetIdx;
        [self setNeedsDisplay:YES];
        if (_onSelectSegment) {
            _onSelectSegment(targetIdx);
        }
    } else {
        [self setNeedsDisplay:YES];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    CGRect bounds = self.bounds;
    if (bounds.size.width <= 0.0 || bounds.size.height <= 0.0) return;

    BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);

    NSUInteger count = _segments.count;
    if (count == 0) return;

    CGRect stackRects[32];
    CGRect *rects = (count <= 32) ? stackRects : (CGRect *)calloc(count, sizeof(CGRect));
    [self _computeSegmentRects:rects count:count];

    WATextStyle style = [self _segmentStyle];
    for (NSUInteger i = 0; i < count; i++) {
        CGRect segRect = CGRectInset(rects[i], 2.0, 0.0);
        CGFloat segR = segRect.size.height * 0.5;
        BOOL isSelected = ((NSInteger)i == _selectedSegment);
        BOOL isPressed = ((NSInteger)i == _pressedSegment);
        BOOL isHovered = ((NSInteger)i == _hoveredSegment);

        if (isSelected) {
            CGColorRef fill = WAColorCreateCG(pal->accentSubtle);
            MCFillRoundedRect(ctx, segRect, segR, fill);
            CGColorRelease(fill);
        } else if (isPressed || isHovered) {
            CGFloat alpha = isPressed ? (isDark ? 0.16 : 0.12) : (isDark ? 0.12 : 0.09);
            CGColorRef fill = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, alpha));
            MCFillRoundedRect(ctx, segRect, segR, fill);
            CGColorRelease(fill);
        } else {
            WAColorToken idleTok = _hostedInGlass
                ? WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.07 : 0.05)
                : (isDark ? WAColorHex(0xFFFFFF, 0.08) : pal->bgSearchPill);
            CGColorRef fill = WAColorCreateCG(idleTok);
            MCFillRoundedRect(ctx, segRect, segR, fill);
            CGColorRelease(fill);
        }

        WAColorToken textTok = isSelected
            ? (isDark ? pal->accent : pal->textOnline)
            : (isHovered ? pal->textPrimary : pal->textSecondary);
        CGColorRef textColor = WAColorCreateCG(textTok);
        [WATextMeasureEngine.sharedEngine drawSingleLineText:_segments[i]
                                                   inContext:ctx
                                                        rect:CGRectInset(segRect, 4.0, 0.0)
                                                       style:style
                                                       color:textColor
                                                   alignment:NSTextAlignmentCenter];
        CGColorRelease(textColor);
    }

    if (rects != stackRects) free(rects);
}

- (BOOL)isAccessibilityElement {
    return YES;
}

- (NSAccessibilityRole)accessibilityRole {
    return NSAccessibilityRadioGroupRole;
}

- (NSString *)accessibilityLabel {
    if (_selectedSegment >= 0 && (NSUInteger)_selectedSegment < _segments.count) {
        return _segments[(NSUInteger)_selectedSegment];
    }
    return @"Filter";
}

@end
