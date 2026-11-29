// Lazy CoreGraphics search field that tears down its NSTextField when unfocused & empty to reclaim TextKit 2 RAM.
#import "ui/search_field.h"

#import "mc_mem.h"
#import "ui/controls.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

#pragma mark - WASearchInnerTextField

@interface WASearchInnerTextField : NSTextField
@property (nonatomic, copy, nullable) void (^onBecomeFirstResponder)(void);
@end

@implementation WASearchInnerTextField

- (BOOL)becomeFirstResponder {
    BOOL became = [super becomeFirstResponder];
    if (became && self.onBecomeFirstResponder) {
        self.onBecomeFirstResponder();
    }
    return became;
}

@end

#pragma mark - WASearchField

@interface WASearchField () <NSTextFieldDelegate>
@end

@implementation WASearchField {
    WASearchInnerTextField *_textField; // Created lazily on focus/input; torn down when unfocused & empty
    WAKeyCapButton *_keyCapButton;
    WAButton *_clearButton;
    BOOL _isFocused;
    BOOL _inDidEndEditing;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _text = @"";
    _placeholder = @"Search";
    _showKeyCap = YES;
    _keyCapLabel = @"⌘K";

    _keyCapButton = [[WAKeyCapButton alloc] initWithFrame:NSZeroRect label:_keyCapLabel];
    __weak WASearchField *weakSelf = self;
    _keyCapButton.onPress = ^{
        WASearchField *strongSelf = weakSelf;
        if (!strongSelf) return;
        // When focused or non-empty, the keycap displays "Esc" and clears/resigns first.
        if (strongSelf->_isFocused || strongSelf->_text.length > 0) {
            if (strongSelf.onEscape) {
                strongSelf.onEscape();
            } else {
                [strongSelf clearAndResign:YES];
            }
        } else if (strongSelf.onKeyCapPress) {
            strongSelf.onKeyCapPress();
        } else {
            [strongSelf focusSelectingAll:YES];
        }
    };
    [self addSubview:_keyCapButton];

    _clearButton = [[WAButton alloc] initWithFrame:NSZeroRect
                                             title:nil
                                              icon:WAIconClose
                                           hasIcon:YES
                                             style:WAButtonStyleIcon];
    _clearButton.accessibilityTitle = @"Clear search";
    _clearButton.hidden = YES;
    _clearButton.onPress = ^{
        WASearchField *strongSelf = weakSelf;
        if (strongSelf) {
            [strongSelf clearAndResign:NO];
        }
    };
    [self addSubview:_clearButton];
    [self _layoutChildren];
    return self;
}

- (void)dealloc {
    _textField.delegate = nil;
    _textField.onBecomeFirstResponder = nil;
}

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)isFocused {
    return _isFocused;
}

- (void)setText:(NSString *)text {
    NSString *next = [text ?: @"" copy];
    if ([_text isEqualToString:next]) return;
    _text = next;
    if (_textField) {
        _textField.stringValue = _text;
        NSText *editor = self.window ? [self.window fieldEditor:NO forObject:_textField] : nil;
        if (editor && self.window.firstResponder == editor) {
            editor.string = _text;
            editor.selectedRange = NSMakeRange(_text.length, 0);
        }
    }
    [self _syncKeyCap];
    if (!_isFocused && _text.length == 0) {
        [self _teardownTextFieldIfIdle];
    }
    [self setNeedsDisplay:YES];
}

- (void)setPlaceholder:(NSString *)placeholder {
    _placeholder = [placeholder ?: @"" copy];
    [self setNeedsDisplay:YES];
}

- (void)setHostedInGlass:(BOOL)hostedInGlass {
    if (_hostedInGlass == hostedInGlass) return;
    _hostedInGlass = hostedInGlass;
    [self setNeedsDisplay:YES];
}

- (void)setShowKeyCap:(BOOL)showKeyCap {
    if (_showKeyCap == showKeyCap) return;
    _showKeyCap = showKeyCap;
    [self _syncKeyCap];
    [self setNeedsDisplay:YES];
}

- (void)setKeyCapLabel:(NSString *)keyCapLabel {
    _keyCapLabel = [keyCapLabel ?: @"" copy];
    [self _syncKeyCap];
}

- (void)_syncKeyCap {
    NSString *effective = (_isFocused || _text.length > 0) ? @"Esc" : (_keyCapLabel.length ? _keyCapLabel : @"⌘K");
    _keyCapButton.labelText = effective;
    _keyCapButton.hidden = !_showKeyCap;
    _clearButton.hidden = (_showKeyCap || _text.length == 0);
    [self _layoutChildren];
}

- (void)_syncTextFieldAppearance {
    if (!_textField) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    _textField.textColor = MCColorFromHex(pal->textPrimary.hex, pal->textPrimary.a);
}

- (void)_ensureTextField {
    if (_textField) return;
    _textField = [[WASearchInnerTextField alloc] initWithFrame:NSZeroRect];
    _textField.bordered = NO;
    _textField.bezeled = NO;
    _textField.drawsBackground = NO;
    _textField.focusRingType = NSFocusRingTypeNone;
    _textField.usesSingleLineMode = YES;
    _textField.lineBreakMode = NSLineBreakByTruncatingTail;
    _textField.font = [NSFont systemFontOfSize:WAThemeTypography()->searchField.size
                                        weight:NSFontWeightRegular];
    _textField.delegate = self;
    _textField.stringValue = _text ?: @"";
    __weak WASearchField *weakSelf = self;
    _textField.onBecomeFirstResponder = ^{
        WASearchField *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isFocused) return;
        strongSelf->_isFocused = YES;
        [strongSelf _syncKeyCap];
        [strongSelf setNeedsDisplay:YES];
    };
    [self _syncTextFieldAppearance];
    [self addSubview:_textField];
    [self _layoutChildren];
}

- (BOOL)_fieldOwnsFirstResponder {
    if (!self.window || !_textField) return NO;
    NSResponder *fr = self.window.firstResponder;
    return (fr == _textField) ||
           ([fr isKindOfClass:[NSTextView class]] && [(NSTextView *)fr delegate] == (id)_textField);
}

- (void)_teardownTextFieldIfIdle {
    if (_isFocused || _text.length > 0 || !_textField || _inDidEndEditing) return;
    if ([self _fieldOwnsFirstResponder]) return;
    _textField.delegate = nil;
    _textField.onBecomeFirstResponder = nil;
    [_textField removeFromSuperview];
    _textField = nil;
    MCRelieveMallocPressureAfterCommit();
    [self setNeedsDisplay:YES];
}

- (void)_scheduleIdleTextFieldTeardown {
    if (_isFocused || _text.length > 0 || !_textField) return;
    __weak WASearchField *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        WASearchField *strongSelf = weakSelf;
        if (strongSelf) {
            [strongSelf _teardownTextFieldIfIdle];
        }
    });
}

- (CGRect)_textContentRect {
    CGRect bounds = self.bounds;
    CGFloat leftX = 30.0;
    CGFloat rightPad = 10.0;
    if (_showKeyCap && !_keyCapButton.hidden) {
        rightPad = _keyCapButton.frame.size.width + 12.0;
    } else if (!_showKeyCap && !_clearButton.hidden) {
        rightPad = 30.0;
    }
    return CGRectMake(leftX, 0.0, MAX(0.0, bounds.size.width - leftX - rightPad), bounds.size.height);
}

- (void)_layoutChildren {
    CGRect bounds = self.bounds;
    if (_showKeyCap) {
        CGFloat labelW = ceil([WATextMeasureEngine.sharedEngine measureSingleLineWidth:_keyCapButton.labelText
                                                                                 style:WAThemeTypography()->keyCap]);
        CGFloat capW = MAX(28.0, labelW + 12.0);
        CGFloat capH = 21.0;
        CGFloat capX = MAX(0.0, bounds.size.width - capW - 6.0);
        CGFloat capY = floor((bounds.size.height - capH) * 0.5);
        _keyCapButton.frame = NSMakeRect(capX, capY, capW, capH);
    }
    if (!_clearButton.hidden) {
        const CGFloat clearSize = 20.0;
        _clearButton.frame = NSMakeRect(MAX(0.0, bounds.size.width - clearSize - 6.0),
                                        floor((bounds.size.height - clearSize) * 0.5),
                                        clearSize, clearSize);
    }

    if (_textField) {
        CGRect tr = [self _textContentRect];
        CGFloat tfH = 18.0;
        CGFloat tfY = floor((bounds.size.height - tfH) * 0.5);
        _textField.frame = NSMakeRect(tr.origin.x - 2.0, tfY, MAX(0.0, tr.size.width + 2.0), tfH);
    }
}

- (void)layout {
    [super layout];
    [self _layoutChildren];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self _layoutChildren];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _syncTextFieldAppearance];
    [_clearButton setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)focusSelectingAll:(BOOL)selectAll {
    [self _ensureTextField];
    _isFocused = YES;
    [self _syncKeyCap];
    [self setNeedsDisplay:YES];

    if (self.window) {
        [self.window makeFirstResponder:_textField];
        NSText *editor = [self.window fieldEditor:NO forObject:_textField];
        if (editor) {
            if (selectAll) {
                [editor selectAll:nil];
            } else {
                editor.selectedRange = NSMakeRange(editor.string.length, 0);
            }
        }
    }
}

- (void)resignFocus {
    _isFocused = NO;
    if ([self _fieldOwnsFirstResponder]) {
        [self.window makeFirstResponder:nil];
    }
    [self _syncKeyCap];
    if (_text.length == 0) {
        if (_inDidEndEditing) {
            [self _scheduleIdleTextFieldTeardown];
        } else {
            [self _teardownTextFieldIfIdle];
        }
    }
    [self setNeedsDisplay:YES];
}

- (void)clearAndResign:(BOOL)resign {
    BOOL hadText = (_text.length > 0);
    _text = @"";
    if (_textField) {
        _textField.stringValue = @"";
        NSText *editor = self.window ? [self.window fieldEditor:NO forObject:_textField] : nil;
        if (editor && self.window.firstResponder == editor) {
            editor.string = @"";
        }
    }
    if (resign) {
        [self resignFocus];
    } else {
        [self _syncKeyCap];
        if (!_isFocused) {
            [self _teardownTextFieldIfIdle];
        }
        [self setNeedsDisplay:YES];
    }
    if (hadText && _onTextChange) {
        _onTextChange(@"");
    }
}

- (void)typeString:(NSString *)str {
    if (!str.length) return;
    [self _ensureTextField];
    _text = [(_text ?: @"") stringByAppendingString:str];
    _textField.stringValue = _text;
    if (!_isFocused) {
        [self focusSelectingAll:NO];
    }
    if (self.window) {
        NSText *editor = [self.window fieldEditor:NO forObject:_textField];
        if (editor && self.window.firstResponder == editor) {
            editor.string = _text;
            editor.selectedRange = NSMakeRange(_text.length, 0);
        }
    }
    [self _syncKeyCap];
    [self setNeedsDisplay:YES];
    if (_onTextChange) {
        _onTextChange(_text);
    }
}

- (void)mouseDown:(NSEvent *)event {
    [self focusSelectingAll:NO];
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    CGRect bounds = self.bounds;
    if (bounds.size.width <= 0.0 || bounds.size.height <= 0.0) return;

    BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    CGRect pillRect = CGRectInset(bounds, 0.75, 0.75);
    CGFloat radius = pillRect.size.height * 0.5;

    if (!_hostedInGlass) {
        CGColorRef bg = WAColorCreateCG(pal->bgSearchPill);
        MCFillRoundedRect(ctx, pillRect, radius, bg);
        CGColorRelease(bg);

        if (_isFocused) {
            CGColorRef border = WAColorCreateCG(pal->focusRing);
            MCStrokeRoundedRect(ctx, pillRect, radius, 1.5, border);
            CGColorRelease(border);
        } else if (!isDark) {
            CGColorRef border = WAColorCreateCG(pal->separator);
            MCStrokeRoundedRect(ctx, pillRect, radius, 0.5, border);
            CGColorRelease(border);
        }
    } else {
        CGColorRef bg = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.08 : 0.06));
        MCFillRoundedRect(ctx, pillRect, radius, bg);
        CGColorRelease(bg);

        CGColorRef border = WAColorCreateCG(_isFocused ? pal->focusRing
                                                       : WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.11 : 0.09));
        MCStrokeRoundedRect(ctx, pillRect, radius, _isFocused ? 1.5 : 0.75, border);
        CGColorRelease(border);
    }

    // Magnifying glass icon
    CGFloat iconSide = 14.0;
    CGRect iconRect = CGRectMake(10.0, floor((bounds.size.height - iconSide) * 0.5), iconSide, iconSide);
    CGColorRef iconColor = WAColorCreateCG(_isFocused ? (isDark ? pal->accent : pal->textOnline) : pal->textSecondary);
    WADrawIcon(ctx, WAIconSearch, iconRect, iconColor);
    CGColorRelease(iconColor);

    // Draw placeholder (when empty) or static text (when lazy NSTextField is torn down)
    CGRect textRect = [self _textContentRect];
    WATextStyle fieldStyle = WAThemeTypography()->searchField;
    if (!_textField && _text.length > 0) {
        CGColorRef tc = WAColorCreateCG(pal->textPrimary);
        [WATextMeasureEngine.sharedEngine drawSingleLineText:_text
                                                   inContext:ctx
                                                        rect:textRect
                                                       style:fieldStyle
                                                       color:tc
                                                   alignment:NSTextAlignmentLeft];
        CGColorRelease(tc);
    } else if (_text.length == 0 && _placeholder.length > 0) {
        CGColorRef pc = WAColorCreateCG(_hostedInGlass ? pal->textSecondary : pal->textMuted);
        [WATextMeasureEngine.sharedEngine drawSingleLineText:_placeholder
                                                   inContext:ctx
                                                        rect:textRect
                                                       style:fieldStyle
                                                       color:pc
                                                   alignment:NSTextAlignmentLeft];
        CGColorRelease(pc);
    }
}

#pragma mark - NSTextFieldDelegate

- (void)controlTextDidBeginEditing:(NSNotification *)obj {
    _isFocused = YES;
    [self _syncKeyCap];
    [self setNeedsDisplay:YES];
}

- (void)controlTextDidChange:(NSNotification *)obj {
    NSString *val = _textField.stringValue ?: @"";
    _text = [val copy];
    [self _syncKeyCap];
    [self setNeedsDisplay:YES];
    if (_onTextChange) {
        _onTextChange(_text);
    }
}

- (void)controlTextDidEndEditing:(NSNotification *)obj {
    _inDidEndEditing = YES;
    _isFocused = NO;
    [self _syncKeyCap];
    [self setNeedsDisplay:YES];
    // Defer removal until AppKit unwinds the field editor stack.
    [self _scheduleIdleTextFieldTeardown];
    _inDidEndEditing = NO;
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    if (commandSelector == @selector(cancelOperation:)) {
        if (_onEscape) {
            _onEscape();
        } else {
            [self clearAndResign:YES];
        }
        return YES;
    }
    if (commandSelector == @selector(insertNewline:)) {
        if (_onSubmit) {
            _onSubmit(_text ?: @"");
        }
        return YES;
    }
    return NO;
}

@end
