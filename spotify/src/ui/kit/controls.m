// Native macOS Spotifly-styled AppKit controls, DetailHeader, and virtualized TrackTable.
#import "ui/kit/controls.h"
#import "theme/theme.h"

#import <math.h>

#pragma mark - SPButton

@implementation SPButton {
    NSTrackingArea *_tracking;
    BOOL _hovered;
    BOOL _pressed;
}

+ (instancetype)iconButton:(SPIconName)icon size:(CGFloat)iconSize frame:(NSRect)frame {
    SPButton *b = [[self alloc] initWithFrame:frame];
    b.hasIcon = YES;
    b.icon = icon;
    b.iconSize = iconSize;
    b.style = SPButtonStyleGhost;
    return b;
}

+ (instancetype)pillButtonWithTitle:(NSString *)title style:(SPButtonStyle)style frame:(NSRect)frame {
    SPButton *b = [[self alloc] initWithFrame:frame];
    b.title = title;
    b.style = style;
    return b;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _enabled = YES;
    _iconSize = 15.0;
    _iconWeight = NSFontWeightRegular;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityButtonRole; }
- (BOOL)isAccessibilityEnabled { return _enabled; }
- (NSString *)accessibilityLabel {
    if (_title.length) return _title;
    if (self.toolTip.length) return self.toolTip;
    if (_hasIcon) return SPSFSymbolNameForIcon(_icon);
    return @"Button";
}
- (BOOL)accessibilityPerformPress {
    if (!_enabled) return NO;
    if (_onClick) _onClick();
    return YES;
}

- (void)setActive:(BOOL)active {
    if (_active == active) return;
    _active = active;
    self.needsDisplay = YES;
}

- (void)setEnabled:(BOOL)enabled {
    if (_enabled == enabled) return;
    _enabled = enabled;
    if (!enabled) { _hovered = NO; _pressed = NO; }
    self.needsDisplay = YES;
}

- (void)setIcon:(SPIconName)icon {
    _icon = icon;
    _hasIcon = YES;
    self.needsDisplay = YES;
}

- (void)setTitle:(NSString *)title {
    _title = [title copy];
    self.needsDisplay = YES;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                             options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseEntered:(NSEvent *)event { (void)event; if (_enabled) { _hovered = YES; self.needsDisplay = YES; } }
- (void)mouseExited:(NSEvent *)event { (void)event; _hovered = NO; _pressed = NO; self.needsDisplay = YES; }

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    if (![self.superview isKindOfClass:SPSearchField.class] &&
        [self.window.firstResponder isKindOfClass:NSText.class]) {
        [self.window makeFirstResponder:nil];
    }
    if (_enabled) { _pressed = YES; self.needsDisplay = YES; }
}

- (void)mouseUp:(NSEvent *)event {
    BOOL fire = _enabled && _pressed && NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds);
    _pressed = NO;
    self.needsDisplay = YES;
    if (fire && _onClick) _onClick();
}

- (NSColor *)resolvedForegroundColor {
    switch (_style) {
        case SPButtonStyleGhost:
            if (!_enabled) return SPTertiaryLabelColor();
            if (_active) return SPAccentColor();
            if (_hovered || _primaryWhenIdle) return SPLabelColor();
            return SPSecondaryLabelColor();
        case SPButtonStyleSecondary:
            return _enabled ? SPLabelColor() : SPTertiaryLabelColor();
        case SPButtonStylePrimary:
        case SPButtonStyleCirclePlay:
            return SPOnAccentColor();
        case SPButtonStyleLink:
            return _enabled
                ? (_pressed ? [NSColor.linkColor colorWithAlphaComponent:0.7] : NSColor.linkColor)
                : SPTertiaryLabelColor();
        case SPButtonStyleDestructive:
            return _enabled ? NSColor.systemRedColor : SPTertiaryLabelColor();
    }
    return SPLabelColor();
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const SPTypographyScale *typo = SPThemeTypography();

    NSRect b = self.bounds;
    BOOL drawBg = NO;
    BOOL drawBorder = NO;
    NSColor *bgColor = nil;
    NSColor *fgColor = [self resolvedForegroundColor];
    CGFloat radius = _pillShape ? (b.size.height * 0.5) : 7.0;

    switch (_style) {
        case SPButtonStyleGhost:
            if (_pressed) {
                bgColor = [SPLabelColor() colorWithAlphaComponent:0.14];
                drawBg = YES;
            } else if (_hovered) {
                bgColor = SPHoverFillColor();
                drawBg = YES;
            } else if (_active && !_title.length) {
                bgColor = [SPAccentColor() colorWithAlphaComponent:0.14];
                drawBg = NO;
            }
            radius = _pillShape ? (b.size.height * 0.5) : 6.0;
            break;

        case SPButtonStyleSecondary:
            bgColor = _pressed
                ? [SPLabelColor() colorWithAlphaComponent:0.16]
                : (_hovered ? [SPLabelColor() colorWithAlphaComponent:0.11] : SPQuaternaryFillColor());
            drawBg = YES;
            drawBorder = YES;
            break;

        case SPButtonStylePrimary:
            bgColor = !_enabled
                ? [SPAccentColor() colorWithAlphaComponent:0.45]
                : (_pressed ? SPAccentPressedColor() : (_hovered ? SPAccentHoverColor() : SPAccentColor()));
            drawBg = YES;
            break;

        case SPButtonStyleCirclePlay:
            bgColor = _pressed ? SPAccentPressedColor() : (_hovered ? SPAccentHoverColor() : SPAccentColor());
            drawBg = YES;
            radius = b.size.height * 0.5;
            break;

        case SPButtonStyleLink:
            drawBg = NO;
            break;

        case SPButtonStyleDestructive:
            bgColor = _pressed
                ? [NSColor.systemRedColor colorWithAlphaComponent:0.18]
                : (_hovered ? [NSColor.systemRedColor colorWithAlphaComponent:0.10] : SPQuaternaryFillColor());
            drawBg = YES;
            drawBorder = YES;
            break;
    }

    if (drawBg && bgColor) {
        CGContextSetFillColorWithColor(ctx, bgColor.CGColor);
        if (_style == SPButtonStyleCirclePlay) {
            CGContextFillEllipseInRect(ctx, b);
        } else {
            CGFloat r = MIN(radius, MIN(b.size.width, b.size.height) * 0.5);
            CGPathRef path = CGPathCreateWithRoundedRect(b, r, r, NULL);
            CGContextAddPath(ctx, path);
            CGContextFillPath(ctx);
            CGPathRelease(path);
        }
    }

    if (drawBorder) {
        NSRect inset = NSInsetRect(b, 0.5, 0.5);
        CGFloat r = MIN(radius, MIN(inset.size.width, inset.size.height) * 0.5);
        CGPathRef path = CGPathCreateWithRoundedRect(inset, r, r, NULL);
        CGContextSetStrokeColorWithColor(ctx, SPSeparatorColor().CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextAddPath(ctx, path);
        CGContextStrokePath(ctx);
        CGPathRelease(path);
    }

    if (_title.length && _hasIcon) {
        SPTextStyle ts = (_style == SPButtonStyleLink) ? typo->body : typo->bodyMedium;
        NSDictionary *attrs = SPSemanticTextAttributes(ts, fgColor, NSLineBreakByTruncatingTail, NSTextAlignmentLeft);
        NSSize textSize = [_title sizeWithAttributes:attrs];
        CGFloat iconBox = _iconSize + 2.0;
        CGFloat gap = 6.0;
        CGFloat totalW = iconBox + gap + textSize.width;
        CGFloat startX = floor((b.size.width - totalW) * 0.5);
        CGRect iconRect = CGRectMake(startX, floor((b.size.height - iconBox) * 0.5), iconBox, iconBox);
        SPDrawIconSemantic(_icon, iconRect, _iconSize, _iconWeight, fgColor);
        [_title drawInRect:NSMakeRect(startX + iconBox + gap,
                                      floor((b.size.height - textSize.height) * 0.5),
                                      ceil(textSize.width + 2.0),
                                      ceil(textSize.height))
            withAttributes:attrs];
    } else if (_title.length) {
        SPTextStyle ts = (_style == SPButtonStyleLink) ? typo->body : typo->bodyMedium;
        NSDictionary *attrs = SPSemanticTextAttributes(ts, fgColor, NSLineBreakByTruncatingTail, NSTextAlignmentCenter);
        NSSize textSize = [_title sizeWithAttributes:attrs];
        [_title drawInRect:NSMakeRect(6.0,
                                      floor((b.size.height - textSize.height) * 0.5),
                                      MAX(0, b.size.width - 12.0),
                                      ceil(textSize.height))
            withAttributes:attrs];
    } else if (_hasIcon) {
        CGFloat s = MIN(_iconSize + 4.0, MIN(b.size.width, b.size.height));
        CGRect iconRect = CGRectMake(floor((b.size.width - s) * 0.5),
                                     floor((b.size.height - s) * 0.5),
                                     s, s);
        if (_icon == SPIconPlay && _style == SPButtonStyleCirclePlay) {
            iconRect.origin.x += 1.0;
        }
        SPDrawIconSemantic(_icon, iconRect, _iconSize, _iconWeight, fgColor);
    }
}

@end

#pragma mark - SPSegmentedControl

@implementation SPSegmentedControl {
    NSArray<NSString *> *_labels;
    NSArray<NSNumber *> *_icons;
    CGFloat _iconSize;
    NSMutableArray<NSNumber *> *_enabledFlags;
    NSMutableArray<NSNumber *> *_segWidths;
    NSInteger _hoveredSegment;
    NSInteger _pressedSegment;
    NSInteger _trackingSegment;
    NSTrackingArea *_tracking;
}

+ (instancetype)segmentedControlWithLabels:(NSArray<NSString *> *)labels {
    SPSegmentedControl *c = [[self alloc] initWithFrame:NSZeroRect];
    c->_labels = [labels copy] ?: @[];
    c->_momentary = NO;
    c->_selectedSegment = 0;
    c->_enabledFlags = [NSMutableArray arrayWithCapacity:c->_labels.count];
    for (NSUInteger i = 0; i < c->_labels.count; i++) [c->_enabledFlags addObject:@YES];
    [c sizeToFit];
    return c;
}

+ (instancetype)momentaryControlWithIcons:(NSArray<NSNumber *> *)icons iconSize:(CGFloat)iconSize {
    SPSegmentedControl *c = [[self alloc] initWithFrame:NSZeroRect];
    c->_icons = [icons copy] ?: @[];
    c->_iconSize = iconSize > 0 ? iconSize : 13.0;
    c->_momentary = YES;
    c->_selectedSegment = -1;
    c->_enabledFlags = [NSMutableArray arrayWithCapacity:c->_icons.count];
    for (NSUInteger i = 0; i < c->_icons.count; i++) [c->_enabledFlags addObject:@YES];
    [c sizeToFit];
    return c;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _hoveredSegment = -1;
    _pressedSegment = -1;
    _trackingSegment = -1;
    _segWidths = [NSMutableArray new];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityRadioGroupRole; }
- (NSString *)accessibilityLabel {
    if (self.toolTip.length) return self.toolTip;
    if (!_momentary && _selectedSegment >= 0 && (NSUInteger)_selectedSegment < _labels.count) {
        return _labels[(NSUInteger)_selectedSegment];
    }
    if (_labels.count > 0) return [_labels componentsJoinedByString:@", "];
    return @"Segmented Control";
}
- (BOOL)accessibilityPerformPress {
    NSUInteger n = self.segmentCount;
    if (n == 0) return NO;
    if (_momentary) {
        for (NSUInteger i = 0; i < n; i++) {
            if (i < _enabledFlags.count && _enabledFlags[i].boolValue) {
                if (_onSelectSegment) _onSelectSegment((NSInteger)i);
                return YES;
            }
        }
        return NO;
    }
    NSInteger next = (_selectedSegment + 1) % (NSInteger)n;
    if ((NSUInteger)next < _enabledFlags.count && !_enabledFlags[(NSUInteger)next].boolValue) return NO;
    if (next != _selectedSegment) {
        _selectedSegment = next;
        self.needsDisplay = YES;
        if (_onSelectSegment) _onSelectSegment(next);
    }
    return YES;
}

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    [super viewWillMoveToWindow:newWindow];
    if (!newWindow) {
        _hoveredSegment = -1;
        _pressedSegment = -1;
        _trackingSegment = -1;
    }
}

- (NSUInteger)segmentCount {
    return _labels.count > 0 ? _labels.count : _icons.count;
}

- (void)setSelectedSegment:(NSInteger)selectedSegment {
    if (_selectedSegment == selectedSegment) return;
    _selectedSegment = selectedSegment;
    self.needsDisplay = YES;
}

- (void)setHostedInGlass:(BOOL)hostedInGlass {
    if (_hostedInGlass == hostedInGlass) return;
    _hostedInGlass = hostedInGlass;
    self.needsDisplay = YES;
}

- (void)setEnabled:(BOOL)enabled forSegment:(NSInteger)segment {
    if (segment < 0 || (NSUInteger)segment >= _enabledFlags.count) return;
    if (_enabledFlags[(NSUInteger)segment].boolValue == enabled) return;
    _enabledFlags[(NSUInteger)segment] = @(enabled);
    self.needsDisplay = YES;
}

- (void)sizeToFit {
    [_segWidths removeAllObjects];
    CGFloat totalW = 4.0;
    if (_labels.count > 0) {
        SPTextStyle segBold = {12.0, 0.23, 16.0, 0.0, NO};
        NSDictionary *attrs = SPSemanticTextAttributes(segBold, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentCenter);
        for (NSString *lbl in _labels) {
            CGFloat sw = MAX(56.0, ceil([lbl sizeWithAttributes:attrs].width) + 22.0);
            [_segWidths addObject:@(sw)];
            totalW += sw;
        }
        self.frame = NSMakeRect(self.frame.origin.x, self.frame.origin.y, totalW, 26.0);
    } else {
        for (NSUInteger i = 0; i < _icons.count; i++) {
            [_segWidths addObject:@30.0];
            totalW += 30.0;
        }
        self.frame = NSMakeRect(self.frame.origin.x, self.frame.origin.y, MAX(32.0, totalW), 28.0);
    }
    [self invalidateIntrinsicContentSize];
}

- (NSSize)intrinsicContentSize {
    return self.frame.size;
}

- (NSRect)rectForSegment:(NSUInteger)idx {
    CGFloat h = self.bounds.size.height;
    CGFloat pad = 2.0;
    CGFloat x = pad;
    CGFloat availW = MAX(1.0, self.bounds.size.width - pad * 2.0);
    CGFloat sumW = 0.0;
    for (NSNumber *n in _segWidths) sumW += n.doubleValue;
    CGFloat scale = sumW > 0.0 ? (availW / sumW) : 1.0;
    for (NSUInteger i = 0; i < idx && i < _segWidths.count; i++) {
        x += _segWidths[i].doubleValue * scale;
    }
    CGFloat sw = (idx < _segWidths.count) ? (_segWidths[idx].doubleValue * scale) : 30.0;
    return NSMakeRect(x, pad, sw, MAX(1.0, h - pad * 2.0));
}

- (NSInteger)segmentAtPoint:(NSPoint)pt {
    NSUInteger n = self.segmentCount;
    for (NSUInteger i = 0; i < n; i++) {
        if (NSPointInRect(pt, [self rectForSegment:i])) return (NSInteger)i;
    }
    return -1;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                             options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                                     NSTrackingActiveAlways | NSTrackingInVisibleRect
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseMoved:(NSEvent *)event {
    NSInteger seg = [self segmentAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (seg != _hoveredSegment) { _hoveredSegment = seg; self.needsDisplay = YES; }
}

- (void)mouseEntered:(NSEvent *)event { [self mouseMoved:event]; }

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    if (_hoveredSegment != -1 || _pressedSegment != -1) {
        _hoveredSegment = -1;
        _pressedSegment = -1;
        self.needsDisplay = YES;
    }
}

- (void)mouseDown:(NSEvent *)event {
    if ([self.window.firstResponder isKindOfClass:NSText.class]) {
        [self.window makeFirstResponder:nil];
    }
    NSInteger seg = [self segmentAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (seg >= 0 && (NSUInteger)seg < _enabledFlags.count && _enabledFlags[(NSUInteger)seg].boolValue) {
        _trackingSegment = seg;
        _pressedSegment = seg;
        self.needsDisplay = YES;
    } else {
        _trackingSegment = -1;
        _pressedSegment = -1;
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (_trackingSegment < 0) return;
    NSInteger seg = [self segmentAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    NSInteger nextPressed = (seg == _trackingSegment) ? _trackingSegment : -1;
    if (nextPressed != _pressedSegment) {
        _pressedSegment = nextPressed;
        self.needsDisplay = YES;
    }
}

- (void)mouseUp:(NSEvent *)event {
    NSInteger tracked = _trackingSegment;
    _trackingSegment = -1;
    _pressedSegment = -1;
    NSInteger seg = [self segmentAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (tracked >= 0 && seg == tracked && (NSUInteger)seg < _enabledFlags.count && _enabledFlags[(NSUInteger)seg].boolValue) {
        if (!_momentary) {
            if (_selectedSegment == seg) {
                self.needsDisplay = YES;
                return;
            }
            _selectedSegment = seg;
        }
        self.needsDisplay = YES;
        if (_onSelectSegment) _onSelectSegment(seg);
        return;
    }
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    NSRect b = self.bounds;
    CGFloat r = b.size.height * 0.5;
    BOOL dark = SPIsDarkAppearance(self.effectiveAppearance);

    // Translucent macOS 27 glass-like capsule track (skipped when hosted inside real NSGlassEffectView)
    if (!_hostedInGlass) {
        NSColor *trackBg = dark
            ? [NSColor colorWithWhite:1.0 alpha:0.085]
            : [NSColor colorWithWhite:0.0 alpha:0.055];
        NSColor *trackBorder = dark
            ? [NSColor colorWithWhite:1.0 alpha:0.13]
            : [NSColor colorWithWhite:0.0 alpha:0.10];

        CGPathRef bgPath = CGPathCreateWithRoundedRect(NSInsetRect(b, 0.5, 0.5), r - 0.5, r - 0.5, NULL);
        CGContextSetFillColorWithColor(ctx, trackBg.CGColor);
        CGContextAddPath(ctx, bgPath);
        CGContextFillPath(ctx);
        CGContextSetStrokeColorWithColor(ctx, trackBorder.CGColor);
        CGContextSetLineWidth(ctx, 0.75);
        CGContextAddPath(ctx, bgPath);
        CGContextStrokePath(ctx);
        CGPathRelease(bgPath);
    }

    NSUInteger n = self.segmentCount;
    for (NSUInteger i = 0; i < n; i++) {
        NSRect sr = [self rectForSegment:i];
        BOOL enabled = (i < _enabledFlags.count) ? _enabledFlags[i].boolValue : YES;
        BOOL selected = (!_momentary && (NSInteger)i == _selectedSegment);
        BOOL hovered = (enabled && (NSInteger)i == _hoveredSegment);
        BOOL pressed = (enabled && (NSInteger)i == _pressedSegment);

        if (selected) {
            CGFloat pr = sr.size.height * 0.5;
            CGPathRef pp = CGPathCreateWithRoundedRect(sr, pr, pr, NULL);
            // The system's segmented control: a neutral raised pill, not the accent.
            CGContextSetFillColorWithColor(ctx, (dark ? [NSColor colorWithWhite:1.0 alpha:0.22] : NSColor.whiteColor).CGColor);
            CGContextAddPath(ctx, pp);
            CGContextFillPath(ctx);
            CGPathRelease(pp);
        } else if (pressed || hovered) {
            CGFloat pr = sr.size.height * 0.5;
            CGPathRef pp = CGPathCreateWithRoundedRect(sr, pr, pr, NULL);
            NSColor *hc = pressed
                ? [SPLabelColor() colorWithAlphaComponent:0.16]
                : [SPLabelColor() colorWithAlphaComponent:0.08];
            CGContextSetFillColorWithColor(ctx, hc.CGColor);
            CGContextAddPath(ctx, pp);
            CGContextFillPath(ctx);
            CGPathRelease(pp);
        }

        // Hairline separator between unselected segments
        if (i + 1 < n && !selected && (_momentary || (NSInteger)(i + 1) != _selectedSegment)) {
            CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
            CGContextFillRect(ctx, CGRectMake(floor(NSMaxX(sr)), 6.0, 1.0, MAX(0.0, b.size.height - 12.0)));
        }

        if (_labels.count > 0) {
            NSColor *fg = enabled ? SPLabelColor() : SPTertiaryLabelColor();
            SPTextStyle segBold = {12.0, 0.23, 16.0, 0.0, NO};
            SPTextStyle ts = selected ? segBold : typo->callout;
            NSDictionary *attrs = SPSemanticTextAttributes(ts, fg, NSLineBreakByTruncatingTail, NSTextAlignmentCenter);
            NSSize tsz = [_labels[i] sizeWithAttributes:attrs];
            [_labels[i] drawInRect:NSMakeRect(sr.origin.x,
                                              floor(sr.origin.y + (sr.size.height - tsz.height) * 0.5),
                                              sr.size.width,
                                              ceil(tsz.height))
                    withAttributes:attrs];
        } else if (i < _icons.count) {
            NSColor *fg = enabled ? SPLabelColor() : SPTertiaryLabelColor();
            SPIconName icon = (SPIconName)_icons[i].integerValue;
            CGRect ir = CGRectMake(floor(CGRectGetMidX(sr) - (_iconSize + 2.0) * 0.5),
                                   floor(CGRectGetMidY(sr) - (_iconSize + 2.0) * 0.5),
                                   _iconSize + 2.0,
                                   _iconSize + 2.0);
            SPDrawIconSemantic(icon, ir, _iconSize, NSFontWeightMedium, fg);
        }
    }
}

@end

#pragma mark - SPHeartButton

@implementation SPHeartButton {
    NSTrackingArea *_tracking;
    BOOL _hovered;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _iconPointSize = 13.0;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel {
    if (self.toolTip.length) return self.toolTip;
    return _favorited ? @"Remove from Liked Songs" : @"Add to Liked Songs";
}
- (BOOL)accessibilityPerformPress {
    if (_onToggle) _onToggle();
    return YES;
}

- (void)setFavorited:(BOOL)favorited {
    if (_favorited == favorited) return;
    _favorited = favorited;
    self.needsDisplay = YES;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                             options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseEntered:(NSEvent *)event { (void)event; _hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { (void)event; _hovered = NO; self.needsDisplay = YES; }

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    if ([self.window.firstResponder isKindOfClass:NSText.class]) {
        [self.window makeFirstResponder:nil];
    }
    if (_onToggle) _onToggle();
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    // Spotifly uses systemRed for favorited hearts (both NowPlayingBarView and TrackTable RowActions).
    NSColor *col = _favorited
        ? SPHeartRedColor()
        : ((_hovered || _primaryWhenUnfavorited) ? SPLabelColor() : SPSecondaryLabelColor());
    SPIconName icon = _favorited ? SPIconHeartFilled : SPIconHeart;
    SPDrawIconSemantic(icon, self.bounds, _iconPointSize, NSFontWeightRegular, col);
}

@end

#pragma mark - SPSlider (Native macOS Liquid Glass NSSlider matching Spotifly 1:1)

@interface SPNativeSlider : NSSlider
@property (nonatomic, weak) SPSlider *owner;
@end

@interface SPSlider () {
  @package
    SPNativeSlider *_nativeSlider;
    BOOL _dragging;
}
- (void)nativeSliderAction:(NSSlider *)sender;
- (void)nativeSliderDidFinishTracking:(double)finalValue;
@end

@implementation SPNativeSlider

- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)mouseDown:(NSEvent *)event {
    if (!self.enabled) return;
    if ([self.window.firstResponder isKindOfClass:NSText.class]) {
        [self.window makeFirstResponder:nil];
    }
    SPSlider *owner = _owner;
    if (owner) owner->_dragging = YES;
    [super mouseDown:event];
    if (owner) {
        owner->_dragging = NO;
        [owner nativeSliderDidFinishTracking:self.doubleValue];
    }
}

@end

@implementation SPSlider

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _minValue = 0.0;
    _maxValue = 1.0;
    _doubleValue = 0.0;
    _controlSize = NSControlSizeSmall;
    _accentFill = YES;
    _enabled = YES;
    _alwaysShowKnob = YES;

    _nativeSlider = [[SPNativeSlider alloc] initWithFrame:self.bounds];
    _nativeSlider.owner = self;
    _nativeSlider.sliderType = NSSliderTypeLinear;
    _nativeSlider.controlSize = _controlSize;
    _nativeSlider.minValue = _minValue;
    _nativeSlider.maxValue = _maxValue;
    _nativeSlider.doubleValue = _doubleValue;
    _nativeSlider.continuous = YES;
    _nativeSlider.enabled = _enabled;
    _nativeSlider.refusesFirstResponder = YES;
    _nativeSlider.focusRingType = NSFocusRingTypeNone;
    _nativeSlider.target = self;
    _nativeSlider.action = @selector(nativeSliderAction:);
    [self syncTrackFillColor];
    [self addSubview:_nativeSlider];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (BOOL)isDragging { return _dragging; }

- (void)syncTrackFillColor {
    if (!_nativeSlider) return;
    if (_accentFill) {
        // When the bundle's AccentColor (#1DB954) is compiled into Assets.car, leaving trackFillColor nil
        // lets macOS 27 render native Liquid Glass active green / inactive adaptive gray identical to Spotifly.
        static BOOL hasBundleAccent = NO;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            hasBundleAccent = ([NSColor colorNamed:@"AccentColor"] != nil);
        });
        _nativeSlider.trackFillColor = hasBundleAccent ? nil : SPAccentColor();
    } else {
        _nativeSlider.trackFillColor = [SPLabelColor() colorWithAlphaComponent:0.85];
    }
}

- (void)setToolTip:(NSString *)toolTip {
    [super setToolTip:toolTip];
    _nativeSlider.toolTip = toolTip;
}

- (void)setControlSize:(NSControlSize)controlSize {
    if (_controlSize == controlSize) return;
    _controlSize = controlSize;
    _nativeSlider.controlSize = controlSize;
    self.needsLayout = YES;
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat intrinsicH = _nativeSlider.intrinsicContentSize.height;
    if (intrinsicH <= 0.0) {
        intrinsicH = (_controlSize == NSControlSizeMini) ? 12.0 : 14.0;
    }
    CGFloat sliderH = MIN(MAX(intrinsicH, 10.0), MAX(intrinsicH, h));
    CGFloat y = floor((h - sliderH) * 0.5);
    _nativeSlider.frame = NSMakeRect(0.0, y, w, sliderH);
}

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    [super viewWillMoveToWindow:newWindow];
    if (!newWindow) {
        _dragging = NO;
    }
}

- (void)setEnabled:(BOOL)enabled {
    if (_enabled == enabled) return;
    _enabled = enabled;
    _nativeSlider.enabled = enabled;
    if (!enabled) _dragging = NO;
}

- (void)setAccentFill:(BOOL)accentFill {
    if (_accentFill == accentFill) return;
    _accentFill = accentFill;
    [self syncTrackFillColor];
}

- (void)setMinValue:(double)minValue {
    if (fabs(_minValue - minValue) < 1e-6) return;
    _minValue = minValue;
    _nativeSlider.minValue = minValue;
    if (_doubleValue < _minValue) {
        _doubleValue = _minValue;
        _nativeSlider.doubleValue = _doubleValue;
    }
}

- (void)setMaxValue:(double)maxValue {
    if (fabs(_maxValue - maxValue) < 1e-6) return;
    _maxValue = maxValue;
    _nativeSlider.maxValue = maxValue;
    if (_doubleValue > _maxValue) {
        _doubleValue = _maxValue;
        _nativeSlider.doubleValue = _doubleValue;
    }
}

- (void)setDoubleValue:(double)doubleValue {
    double clamped = MIN(MAX(_minValue, doubleValue), _maxValue);
    if (fabs(clamped - _doubleValue) < 1e-6 && fabs(clamped - _nativeSlider.doubleValue) < 1e-6) return;
    _doubleValue = clamped;
    _nativeSlider.doubleValue = clamped;
}

- (void)nativeSliderAction:(NSSlider *)sender {
    if (!_enabled) return;
    double val = MIN(MAX(_minValue, sender.doubleValue), _maxValue);
    _doubleValue = val;
    if (_onChange) _onChange(val);
    if (!_dragging && _onCommit) {
        // Keyboard / VoiceOver / programmatic action outside mouseDown tracking commits immediately.
        _onCommit(val);
    }
}

- (void)nativeSliderDidFinishTracking:(double)finalValue {
    if (!_enabled) return;
    double val = MIN(MAX(_minValue, finalValue), _maxValue);
    _doubleValue = val;
    if (_onChange) _onChange(val);
    if (_onCommit) _onCommit(val);
}

@end

