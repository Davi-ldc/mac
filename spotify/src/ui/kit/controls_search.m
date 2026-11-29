// Keyboard shortcut cap button and toolbar search field.
#import "ui/kit/controls.h"
#import "theme/theme.h"

#import <math.h>

#pragma mark - SPKeyCapButton

@implementation SPKeyCapButton {
    NSTrackingArea *_tracking;
    BOOL _hovered;
    BOOL _pressed;
}

+ (CGFloat)keyCapHeight { return 21.0; }

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _text = @"";
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return NO; }

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel {
    if (self.toolTip.length) return self.toolTip;
    return _text.length ? _text : @"Shortcut";
}
- (BOOL)accessibilityPerformPress {
    if (_onClick) _onClick();
    return YES;
}

- (void)setText:(NSString *)text {
    NSString *next = [text copy] ?: @"";
    if ([_text isEqualToString:next]) return;
    _text = next;
    [self invalidateIntrinsicContentSize];
    self.needsDisplay = YES;
}

- (NSSize)intrinsicContentSize {
    CGFloat h = [SPKeyCapButton keyCapHeight];
    if (!_text.length) return NSMakeSize(0.0, h);
    NSFont *font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold];
    CGFloat textW = [_text sizeWithAttributes:@{NSFontAttributeName : font}].width;
    return NSMakeSize(MAX(h, ceil(textW) + 11.0), h);
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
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

- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor];
}

- (void)mouseEntered:(NSEvent *)event { (void)event; _hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { (void)event; _hovered = NO; _pressed = NO; self.needsDisplay = YES; }

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    _pressed = YES;
    self.needsDisplay = YES;
}

- (void)mouseUp:(NSEvent *)event {
    BOOL fire = _pressed && NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds);
    _pressed = NO;
    self.needsDisplay = YES;
    if (fire && _onClick) _onClick();
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!_text.length) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    NSRect b = self.bounds;
    if (b.size.width < 1.0 || b.size.height < 1.0) return;

    // Explicit sRGB alpha prevents macOS 27 NSGlassEffectView vibrancy from boosting catalog colors to harsh white.
    BOOL dark = SPIsDarkAppearance(self.effectiveAppearance);
    const CGFloat radius = 6.0;

    CGContextSaveGState(ctx);
    if (_pressed) {
        CGFloat cx = NSMidX(b);
        CGFloat cy = NSMidY(b);
        CGContextTranslateCTM(ctx, cx, cy);
        CGContextScaleCTM(ctx, 0.96, 0.96);
        CGContextTranslateCTM(ctx, -cx, -cy);
    }

    CGFloat fillAlpha = dark
        ? (_pressed ? 0.17 : (_hovered ? 0.13 : 0.08))
        : (_pressed ? 0.13 : (_hovered ? 0.09 : 0.055));
    NSColor *fillCol = dark
        ? [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:fillAlpha]
        : [NSColor colorWithSRGBRed:0.0 green:0.0 blue:0.0 alpha:fillAlpha];
    CGPathRef fillPath = CGPathCreateWithRoundedRect(b, radius, radius, NULL);
    CGContextSetFillColorWithColor(ctx, fillCol.CGColor);
    CGContextAddPath(ctx, fillPath);
    CGContextFillPath(ctx);
    CGPathRelease(fillPath);

    CGFloat borderAlpha = dark
        ? ((_hovered || _pressed) ? 0.24 : 0.16)
        : ((_hovered || _pressed) ? 0.22 : 0.14);
    NSColor *borderCol = dark
        ? [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:borderAlpha]
        : [NSColor colorWithSRGBRed:0.0 green:0.0 blue:0.0 alpha:borderAlpha];
    NSRect strokeRect = NSInsetRect(b, 0.375, 0.375);
    CGFloat strokeR = MAX(0.0, radius - 0.375);
    CGPathRef strokePath = CGPathCreateWithRoundedRect(strokeRect, strokeR, strokeR, NULL);
    CGContextSetStrokeColorWithColor(ctx, borderCol.CGColor);
    CGContextSetLineWidth(ctx, 0.75);
    CGContextAddPath(ctx, strokePath);
    CGContextStrokePath(ctx);
    CGPathRelease(strokePath);

    CGFloat textAlpha = dark
        ? ((_hovered || _pressed) ? 0.88 : 0.68)
        : ((_hovered || _pressed) ? 0.84 : 0.62);
    NSColor *textCol = dark
        ? [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:textAlpha]
        : [NSColor colorWithSRGBRed:0.0 green:0.0 blue:0.0 alpha:textAlpha];
    NSFont *font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold];
    NSDictionary *attrs = @{
        NSFontAttributeName : font,
        NSForegroundColorAttributeName : textCol,
    };
    NSSize tsz = [_text sizeWithAttributes:attrs];
    CGFloat tx = floor((b.size.width - tsz.width) * 0.5);
    CGFloat ty = floor((b.size.height - tsz.height) * 0.5);
    [_text drawAtPoint:NSMakePoint(tx, ty) withAttributes:attrs];

    CGContextRestoreGState(ctx);
}

@end

#pragma mark - SPSearchField

@interface SPSearchClearButton : NSView
@property (nonatomic, copy, nullable) void (^onClick)(void);
@end

@implementation SPSearchClearButton {
    NSTrackingArea *_tracking;
    BOOL _hovered;
    BOOL _pressed;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel { return @"Clear search"; }
- (BOOL)accessibilityPerformPress {
    if (_onClick) _onClick();
    return YES;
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

- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor];
}

- (void)mouseEntered:(NSEvent *)event { (void)event; _hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { (void)event; _hovered = NO; _pressed = NO; self.needsDisplay = YES; }

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    _pressed = YES;
    self.needsDisplay = YES;
}

- (void)mouseUp:(NSEvent *)event {
    BOOL fire = _pressed && NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds);
    _pressed = NO;
    self.needsDisplay = YES;
    if (fire && _onClick) _onClick();
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    BOOL dark = SPIsDarkAppearance(self.effectiveAppearance);
    CGFloat side = 15.0;
    CGRect disc = CGRectMake(floor((self.bounds.size.width - side) * 0.5),
                             floor((self.bounds.size.height - side) * 0.5),
                             side, side);
    CGFloat discAlpha = dark
        ? (_pressed ? 0.36 : (_hovered ? 0.28 : 0.20))
        : (_pressed ? 0.28 : (_hovered ? 0.22 : 0.16));
    NSColor *discColor = dark
        ? [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:discAlpha]
        : [NSColor colorWithSRGBRed:0.0 green:0.0 blue:0.0 alpha:discAlpha];
    CGContextSetFillColorWithColor(ctx, discColor.CGColor);
    CGContextFillEllipseInRect(ctx, disc);

    CGFloat cx = CGRectGetMidX(disc);
    CGFloat cy = CGRectGetMidY(disc);
    CGFloat arm = 2.75;
    NSColor *xColor = dark
        ? [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:(_hovered || _pressed ? 0.96 : 0.84)]
        : [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.96];
    CGContextSetStrokeColorWithColor(ctx, xColor.CGColor);
    CGContextSetLineWidth(ctx, 1.5);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextMoveToPoint(ctx, cx - arm, cy - arm);
    CGContextAddLineToPoint(ctx, cx + arm, cy + arm);
    CGContextMoveToPoint(ctx, cx + arm, cy - arm);
    CGContextAddLineToPoint(ctx, cx - arm, cy + arm);
    CGContextStrokePath(ctx);
}

@end

@interface SPInnerSearchTextField : NSTextField
@property (nonatomic, weak) SPSearchField *owner;
@end

@interface SPSearchField ()
- (void)handleInnerFieldFocused;
- (void)handleInnerFieldEndedEditing;
@end

static const CGFloat kSearchRightPad = 9.0;
static const CGFloat kSearchCapGap = 4.0;
static const CGFloat kSearchClearSide = 20.0;
static const CGFloat kSearchClearToCapGap = 4.0;
static const CGFloat kSearchMinWidthForCaps = 170.0;

@implementation SPSearchField {
    SPInnerSearchTextField *_field;
    SPSearchClearButton *_clearBtn;
    SPKeyCapButton *_keyCapButton;
    SPKeyCapButton *_escapeKeyCapButton;
    NSTrackingArea *_tracking;
    NSString *_storedText;
    NSString *_storedPlaceholder;
    BOOL _hovered;
    BOOL _windowResignedKey;
    BOOL _suppressFocusCallback;
}

- (NSColor *)resolvedPlaceholderColor {
    // Use explicit sRGB alpha instead of raw catalog secondaryLabelColor so macOS 27
    // NSGlassEffectView vibrancy never promotes placeholder text to opaque white.
    BOOL dark = SPIsDarkAppearance(self.effectiveAppearance);
    return dark
        ? [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.48]
        : [NSColor colorWithSRGBRed:0.0 green:0.0 blue:0.0 alpha:0.46];
}

- (NSColor *)resolvedIconColorForFocused:(BOOL)focused {
    BOOL dark = SPIsDarkAppearance(self.effectiveAppearance);
    if (focused) {
        return dark
            ? [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.90]
            : [NSColor colorWithSRGBRed:0.0 green:0.0 blue:0.0 alpha:0.85];
    }
    return dark
        ? [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.52]
        : [NSColor colorWithSRGBRed:0.0 green:0.0 blue:0.0 alpha:0.48];
}

- (void)syncFieldPlaceholderAppearance {
    if (!_field) return;
    const SPTypographyScale *typo = SPThemeTypography();
    NSDictionary *attrs = SPSemanticTextAttributes(typo->body, [self resolvedPlaceholderColor],
                                                   NSLineBreakByTruncatingTail, NSTextAlignmentLeft);
    _field.placeholderAttributedString = [[NSAttributedString alloc] initWithString:_storedPlaceholder ?: @"" attributes:attrs];
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _storedText = @"";
    _storedPlaceholder = @"Songs, Artists, Albums, Playlists";
    self.toolTip = @"Search (⌘K)";

    // Defer NSTextField (TextKit2) creation until first focus/click/typing to save ~2.4 MB cold-launch RAM.
    _clearBtn = [[SPSearchClearButton alloc] initWithFrame:NSZeroRect];
    _clearBtn.hidden = YES;
    _clearBtn.toolTip = @"Clear";
    __weak typeof(self) weakSelf = self;
    _clearBtn.onClick = ^{
        [weakSelf clearAndResign:NO];
        [weakSelf focusSelectingAll:NO];
    };
    [self addSubview:_clearBtn];

    _keyCapButton = [[SPKeyCapButton alloc] initWithFrame:NSZeroRect];
    _keyCapButton.text = @"⌘K";
    _keyCapButton.toolTip = @"Search (⌘K)";
    _keyCapButton.onClick = ^{
        [weakSelf focusSelectingAll:YES];
    };
    [self addSubview:_keyCapButton];

    _escapeKeyCapButton = [[SPKeyCapButton alloc] initWithFrame:NSZeroRect];
    _escapeKeyCapButton.text = @"Esc";
    _escapeKeyCapButton.toolTip = @"Exit Search (Esc)";
    _escapeKeyCapButton.onClick = ^{
        SPSearchField *s = weakSelf;
        if (!s) return;
        [s clearAndResign:YES];
        if (s.onEscape) s.onEscape();
    };
    [self addSubview:_escapeKeyCapButton];

    if (frame.size.width > 0.0 && frame.size.height > 0.0) {
        [self layout];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self syncFieldPlaceholderAppearance];
    self.needsDisplay = YES;
    _clearBtn.needsDisplay = YES;
    _keyCapButton.needsDisplay = YES;
    _escapeKeyCapButton.needsDisplay = YES;
}

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (self.window) {
        [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowDidResignKeyNotification object:self.window];
        [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowDidBecomeKeyNotification object:self.window];
    }
    [super viewWillMoveToWindow:newWindow];
    if (newWindow) {
        _windowResignedKey = NO;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(spWindowDidResignKey:) name:NSWindowDidResignKeyNotification object:newWindow];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(spWindowDidBecomeKey:) name:NSWindowDidBecomeKeyNotification object:newWindow];
    }
}

- (void)spWindowDidResignKey:(NSNotification *)note {
    (void)note;
    _windowResignedKey = YES;
    self.needsDisplay = YES;
}

- (void)spWindowDidBecomeKey:(NSNotification *)note {
    (void)note;
    _windowResignedKey = NO;
    self.needsDisplay = YES;
}

- (SPKeyCapButton *)keyCapButton { return _keyCapButton; }
- (SPKeyCapButton *)escapeKeyCapButton { return _escapeKeyCapButton; }

- (void)setHostedInGlass:(BOOL)hostedInGlass {
    if (_hostedInGlass == hostedInGlass) return;
    _hostedInGlass = hostedInGlass;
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

- (void)resetCursorRects {
    CGFloat rightEdge = self.bounds.size.width - 10.0;
    if (!_clearBtn.hidden) {
        rightEdge = _clearBtn.frame.origin.x - 2.0;
    } else if (_keyCapButton && !_keyCapButton.hidden) {
        rightEdge = _keyCapButton.frame.origin.x - 2.0;
    } else if (_escapeKeyCapButton && !_escapeKeyCapButton.hidden) {
        rightEdge = _escapeKeyCapButton.frame.origin.x - 2.0;
    }
    if (rightEdge > 32.0) {
        [self addCursorRect:NSMakeRect(32.0, 2.0, rightEdge - 32.0, MAX(0.0, self.bounds.size.height - 4.0))
                     cursor:NSCursor.IBeamCursor];
    }
}

- (void)mouseEntered:(NSEvent *)event { (void)event; _hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { (void)event; _hovered = NO; self.needsDisplay = YES; }

- (SPInnerSearchTextField *)ensureTextField {
    if (_field) return _field;
    const SPTypographyScale *typo = SPThemeTypography();
    _field = [[SPInnerSearchTextField alloc] initWithFrame:NSZeroRect];
    _field.owner = self;
    _field.editable = YES;
    _field.selectable = YES;
    _field.bordered = NO;
    _field.bezeled = NO;
    _field.drawsBackground = NO;
    _field.focusRingType = NSFocusRingTypeNone;
    _field.font = SPNSFont(typo->body);
    _field.textColor = SPLabelColor();
    _field.usesSingleLineMode = YES;
    _field.cell.scrollable = YES;
    _field.cell.wraps = NO;
    _field.delegate = self;
    _field.stringValue = _storedText ?: @"";
    [self syncFieldPlaceholderAppearance];
    [self addSubview:_field positioned:NSWindowBelow relativeTo:_clearBtn];
    [self layout];
    return _field;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (NSTextField *)textField { return [self ensureTextField]; }

- (NSSize)intrinsicContentSize {
    return NSMakeSize(380.0, 36.0);
}

- (NSString *)stringValue {
    return _field ? (_field.stringValue ?: @"") : (_storedText ?: @"");
}

- (void)setStringValue:(NSString *)stringValue {
    _storedText = [stringValue copy] ?: @"";
    if (_field) {
        _field.stringValue = _storedText;
        NSText *editor = [_field currentEditor];
        if (editor) {
            editor.string = _storedText;
            editor.selectedRange = NSMakeRange(_storedText.length, 0);
        }
    }
    _clearBtn.hidden = (_storedText.length == 0);
    self.needsLayout = YES;
    self.needsDisplay = YES;
}

- (NSString *)placeholderString {
    return _storedPlaceholder ?: @"";
}

- (void)setPlaceholderString:(NSString *)placeholderString {
    _storedPlaceholder = [placeholderString copy] ?: @"";
    [self syncFieldPlaceholderAppearance];
    self.needsDisplay = YES;
}

- (BOOL)isFocused {
    if (_windowResignedKey) return NO;
    if (!_field || !self.window) return NO;
    NSResponder *fr = self.window.firstResponder;
    if (!fr) return NO;
    if (fr == _field) return YES;
    if ([fr isKindOfClass:NSTextView.class]) {
        NSTextView *tv = (NSTextView *)fr;
        return tv.delegate == (id)_field;
    }
    return NO;
}

- (void)handleInnerFieldFocused {
    _windowResignedKey = NO;
    self.needsDisplay = YES;
    if (!_suppressFocusCallback && _onFocus) _onFocus();
}

- (void)handleInnerFieldEndedEditing {
    self.needsDisplay = YES;
}

- (void)focusSelectingAll:(BOOL)selectAll {
    if (!self.window) return;
    _windowResignedKey = NO;
    SPInnerSearchTextField *field = [self ensureTextField];
    _suppressFocusCallback = YES;
    [self.window makeFirstResponder:field];
    _suppressFocusCallback = NO;
    NSText *editor = [field currentEditor];
    if (editor) {
        if (selectAll) {
            editor.selectedRange = NSMakeRange(0, field.stringValue.length);
        } else {
            editor.selectedRange = NSMakeRange(field.stringValue.length, 0);
        }
    }
    if (_onFocus) _onFocus();
    self.needsDisplay = YES;
}

- (void)clearAndResign:(BOOL)resign {
    BOOL hadText = self.stringValue.length > 0;
    _storedText = @"";
    if (_field) {
        _field.stringValue = @"";
        NSText *editor = [_field currentEditor];
        if (editor) {
            editor.string = @"";
            editor.selectedRange = NSMakeRange(0, 0);
        }
    }
    _clearBtn.hidden = YES;
    self.needsLayout = YES;
    if (hadText && _onTextChange) _onTextChange(@"");
    if (resign && self.window) {
        [self.window makeFirstResponder:nil];
    }
    self.needsDisplay = YES;
}

- (void)typeString:(NSString *)text {
    if (!self.isFocused) [self focusSelectingAll:NO];
    SPInnerSearchTextField *field = [self ensureTextField];
    NSString *next = [(field.stringValue ?: @"") stringByAppendingString:text ?: @""];
    _storedText = next;
    field.stringValue = next;
    NSText *editor = [field currentEditor];
    if (editor) {
        editor.string = next;
        editor.selectedRange = NSMakeRange(next.length, 0);
    }
    _clearBtn.hidden = (next.length == 0);
    self.needsLayout = YES;
    if (_onTextChange) _onTextChange(next);
    self.needsDisplay = YES;
}

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    // 1-click focus anywhere on the search capsule.
    [self focusSelectingAll:NO];
}

- (BOOL)showsKeyCapsForWidth:(CGFloat)w {
    return _keyCapButton != nil && _escapeKeyCapButton != nil && w >= kSearchMinWidthForCaps;
}

- (CGFloat)trailingTextEdgeForWidth:(CGFloat)w {
    CGFloat edge = w - 12.0;
    if ([self showsKeyCapsForWidth:w]) {
        CGFloat escW = _escapeKeyCapButton.intrinsicContentSize.width;
        CGFloat cmdKW = _keyCapButton.intrinsicContentSize.width;
        CGFloat escX = MAX(34.0, w - kSearchRightPad - escW);
        CGFloat cmdKX = MAX(34.0, escX - kSearchCapGap - cmdKW);
        if (!_clearBtn.hidden) {
            CGFloat clearX = MAX(34.0, cmdKX - kSearchClearToCapGap - kSearchClearSide);
            edge = clearX - 4.0;
        } else {
            edge = cmdKX - 8.0;
        }
    } else if (!_clearBtn.hidden) {
        edge = MAX(34.0, w - kSearchClearSide - 8.0) - 4.0;
    }
    return edge;
}

- (void)layout {
    [super layout];
    CGFloat h = self.bounds.size.height;
    CGFloat w = self.bounds.size.width;
    CGFloat fieldH = 18.0;

    CGFloat clearX = MAX(34.0, w - kSearchClearSide - 8.0);
    if ([self showsKeyCapsForWidth:w]) {
        NSSize escSz = _escapeKeyCapButton.intrinsicContentSize;
        NSSize cmdKSz = _keyCapButton.intrinsicContentSize;
        CGFloat escX = MAX(34.0, w - kSearchRightPad - escSz.width);
        CGFloat cmdKX = MAX(34.0, escX - kSearchCapGap - cmdKSz.width);
        _escapeKeyCapButton.hidden = NO;
        _escapeKeyCapButton.frame = NSMakeRect(escX, floor((h - escSz.height) * 0.5), escSz.width, escSz.height);
        _keyCapButton.hidden = NO;
        _keyCapButton.frame = NSMakeRect(cmdKX, floor((h - cmdKSz.height) * 0.5), cmdKSz.width, cmdKSz.height);
        clearX = MAX(34.0, cmdKX - kSearchClearToCapGap - kSearchClearSide);
    } else {
        _keyCapButton.hidden = YES;
        _keyCapButton.frame = NSZeroRect;
        _escapeKeyCapButton.hidden = YES;
        _escapeKeyCapButton.frame = NSZeroRect;
    }

    _clearBtn.frame = NSMakeRect(clearX, floor((h - kSearchClearSide) * 0.5), kSearchClearSide, kSearchClearSide);

    CGFloat textRightEdge = [self trailingTextEdgeForWidth:w];
    if (_field) {
        // NSTextFieldCell adds 2pt left text inset, so x=32 aligns glyphs cleanly with x=34 idle drawing.
        _field.frame = NSMakeRect(32.0, floor((h - fieldH) * 0.5), MAX(0.0, textRightEdge - 32.0), fieldH);
    }
    [self.window invalidateCursorRectsForView:self];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    NSRect b = self.bounds;
    CGFloat r = b.size.height * 0.5;
    BOOL focused = self.isFocused;
    BOOL dark = SPIsDarkAppearance(self.effectiveAppearance);

    if (_hostedInGlass) {
        // Hosted inside a genuine macOS 27 NSGlassEffectView pill (variant 0): add only subtle hover sheen & crisp accent focus ring.
        if (_hovered && !focused) {
            NSColor *hoverTint = dark ? [NSColor colorWithWhite:1.0 alpha:0.04] : [NSColor colorWithWhite:0.0 alpha:0.03];
            CGPathRef hp = CGPathCreateWithRoundedRect(b, r, r, NULL);
            CGContextSetFillColorWithColor(ctx, hoverTint.CGColor);
            CGContextAddPath(ctx, hp);
            CGContextFillPath(ctx);
            CGPathRelease(hp);
        }
        if (focused) {
            CGPathRef path = CGPathCreateWithRoundedRect(NSInsetRect(b, 1.0, 1.0), MAX(0.0, r - 1.0), MAX(0.0, r - 1.0), NULL);
            CGContextSetStrokeColorWithColor(ctx, [SPAccentColor() colorWithAlphaComponent:0.82].CGColor);
            CGContextSetLineWidth(ctx, 1.75);
            CGContextAddPath(ctx, path);
            CGContextStrokePath(ctx);
            CGPathRelease(path);
        }
    } else {
        NSColor *fillCol = dark
            ? [NSColor colorWithWhite:1.0 alpha:(focused ? 0.13 : (_hovered ? 0.11 : 0.09))]
            : [NSColor colorWithWhite:0.0 alpha:(focused ? 0.07 : (_hovered ? 0.06 : 0.05))];
        CGPathRef path = CGPathCreateWithRoundedRect(NSInsetRect(b, 0.5, 0.5), MAX(0.0, r - 0.5), MAX(0.0, r - 0.5), NULL);
        CGContextSetFillColorWithColor(ctx, fillCol.CGColor);
        CGContextAddPath(ctx, path);
        CGContextFillPath(ctx);

        NSColor *strokeCol = focused
            ? [SPAccentColor() colorWithAlphaComponent:0.80]
            : (dark ? [NSColor colorWithWhite:1.0 alpha:0.14] : [NSColor colorWithWhite:0.0 alpha:0.12]);
        CGContextSetStrokeColorWithColor(ctx, strokeCol.CGColor);
        CGContextSetLineWidth(ctx, focused ? 1.5 : 1.0);
        CGContextAddPath(ctx, path);
        CGContextStrokePath(ctx);
        CGPathRelease(path);
    }

    // Native macOS 27 toolbar search magnifying glass (15x15pt box at x=12pt, optically centered)
    CGRect iconRect = CGRectMake(12.0, floor((b.size.height - 15.0) * 0.5), 15.0, 15.0);
    SPDrawIconSemantic(SPIconSearch, iconRect, 13.5, NSFontWeightMedium, [self resolvedIconColorForFocused:focused]);

    // Before NSTextField is mounted, draw the placeholder or stored text directly at the exact same coordinates.
    if (!_field) {
        const SPTypographyScale *typo = SPThemeTypography();
        BOOL hasText = (_storedText.length > 0);
        NSString *display = hasText ? _storedText : (_storedPlaceholder ?: @"");
        NSColor *col = hasText ? SPLabelColor() : [self resolvedPlaceholderColor];
        CGFloat textW = [self trailingTextEdgeForWidth:b.size.width] - 34.0;
        if (textW > 4.0) {
            NSDictionary *attrs = SPSemanticTextAttributes(typo->body, col, NSLineBreakByTruncatingTail, NSTextAlignmentLeft);
            NSSize tsz = [display sizeWithAttributes:attrs];
            [display drawInRect:NSMakeRect(34.0, floor((b.size.height - tsz.height) * 0.5),
                                           textW, ceil(tsz.height))
                 withAttributes:attrs];
        }
    }
}

#pragma mark - NSTextFieldDelegate

- (void)controlTextDidBeginEditing:(NSNotification *)obj {
    (void)obj;
    _windowResignedKey = NO;
    self.needsDisplay = YES;
}

- (void)controlTextDidChange:(NSNotification *)obj {
    (void)obj;
    NSString *val = _field.stringValue ?: @"";
    _storedText = val;
    _clearBtn.hidden = (val.length == 0);
    self.needsLayout = YES;
    self.needsDisplay = YES;
    if (_onTextChange) _onTextChange(val);
}

- (void)controlTextDidEndEditing:(NSNotification *)obj {
    (void)obj;
    self.needsDisplay = YES;
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    (void)control;
    (void)textView;
    if (commandSelector == @selector(insertNewline:)) {
        NSString *val = _field.stringValue ?: @"";
        if (_onSubmit) _onSubmit(val);
        return YES;
    }
    if (commandSelector == @selector(cancelOperation:)) {
        [self clearAndResign:YES];
        if (_onEscape) _onEscape();
        return YES;
    }
    return NO;
}

@end

@implementation SPInnerSearchTextField

- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok) {
        [_owner handleInnerFieldFocused];
    }
    return ok;
}

- (void)textDidEndEditing:(NSNotification *)notification {
    [super textDidEndEditing:notification];
    [_owner handleInnerFieldEndedEditing];
}

@end

