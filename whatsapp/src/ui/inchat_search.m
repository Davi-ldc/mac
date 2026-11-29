// Collapsible 44pt in-chat search bar with FTS match counter, up/down chevrons, and Return/Shift+Return/Esc handling.
#import "ui/inchat_search.h"

#import "ui/controls.h"
#import "ui/icons.h"
#import "ui/search_field.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

const CGFloat kWAInChatSearchBarHeight = 44.0;
static const CGFloat kWANavBtnSize = 28.0;

#pragma mark - WAInChatChevronButton

@interface WAInChatChevronButton : MCDrawnView
@property (nonatomic) BOOL pointsUp;
@property (nonatomic) BOOL enabled;
@property (nonatomic, copy, nullable) void (^onPress)(void);
@end

@implementation WAInChatChevronButton {
    BOOL _hovered;
    BOOL _pressed;
    NSTrackingArea *_trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame pointsUp:(BOOL)pointsUp {
    if (!(self = [super initWithFrame:frame])) return nil;
    _pointsUp = pointsUp;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)setEnabled:(BOOL)enabled {
    if (_enabled == enabled) return;
    _enabled = enabled;
    if (!_enabled) { _hovered = NO; _pressed = NO; }
    [self setNeedsDisplay:YES];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                 options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                                   owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)mouseEntered:(NSEvent *)ev { if (_enabled) { _hovered = YES; [self setNeedsDisplay:YES]; } }
- (void)mouseExited:(NSEvent *)ev { _hovered = NO; [self setNeedsDisplay:YES]; }

- (void)mouseDown:(NSEvent *)event {
    if (!_enabled) return;
    _pressed = YES;
    [self setNeedsDisplay:YES];
    BOOL inside = YES;
    if (self.window) {
        while (YES) {
            NSEvent *ev = [self.window nextEventMatchingMask:(NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp)
                                                   untilDate:[NSDate distantFuture]
                                                      inMode:NSEventTrackingRunLoopMode dequeue:YES];
            if (!ev) break;
            inside = NSPointInRect([self convertPoint:ev.locationInWindow fromView:nil], self.bounds);
            if (ev.type == NSEventTypeLeftMouseUp) break;
            if (_pressed != inside) { _pressed = inside; [self setNeedsDisplay:YES]; }
        }
    }
    _pressed = NO;
    [self setNeedsDisplay:YES];
    if (inside && _enabled && _onPress) _onPress();
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    CGRect b = self.bounds;

    CGContextSaveGState(ctx);
    if (!_enabled) CGContextSetAlpha(ctx, 0.35);
    if (_hovered || _pressed) {
        CGColorRef bg = WAColorCreateCG(pal->bgHoverAction);
        MCFillRoundedRect(ctx, CGRectInset(b, 0.5, 0.5), b.size.height * 0.5, bg);
        CGColorRelease(bg);
    }

    CGColorRef fg = WAColorCreateCG((_hovered || _pressed) ? pal->textPrimary : pal->textSecondary);
    CGRect iconRect = CGRectMake(floor((b.size.width - 15.0) * 0.5), floor((b.size.height - 15.0) * 0.5), 15.0, 15.0);
    if (_pointsUp) {
        CGContextSaveGState(ctx);
        CGContextTranslateCTM(ctx, 0.0, CGRectGetMidY(iconRect) * 2.0);
        CGContextScaleCTM(ctx, 1.0, -1.0);
        WADrawIcon(ctx, WAIconChevronDown, iconRect, fg);
        CGContextRestoreGState(ctx);
    } else {
        WADrawIcon(ctx, WAIconChevronDown, iconRect, fg);
    }
    CGColorRelease(fg);
    CGContextRestoreGState(ctx);
}

@end

#pragma mark - WAInChatSearchBar

@implementation WAInChatSearchBar {
    WAStore *_store;
    WASearchField *_searchField;
    WAInChatChevronButton *_prevButton;
    WAInChatChevronButton *_nextButton;
    WAButton *_closeButton;

    BOOL _open;
    NSString *_chatJID;
    NSString *_query;
    NSArray<WASearchHit *> *_hits;
    NSInteger _currentMatchIndex;
}

@synthesize open = _open;
@synthesize chatJID = _chatJID;
@synthesize currentMatchIndex = _currentMatchIndex;

- (instancetype)initWithFrame:(NSRect)frame store:(WAStore *)store {
    if (frame.size.height <= 0.0) frame.size.height = kWAInChatSearchBarHeight;
    if (!(self = [super initWithFrame:frame])) return nil;
    _store = store;
    _query = @"";
    _hits = @[];
    _currentMatchIndex = -1;
    self.hidden = YES;

    __weak typeof(self) weakSelf = self;

    _searchField = [[WASearchField alloc] initWithFrame:NSZeroRect];
    _searchField.placeholder = @"Search in conversation";
    _searchField.showKeyCap = NO;
    _searchField.onTextChange = ^(NSString *text) {
        WAInChatSearchBar *s = weakSelf;
        if (!s) return;
        s->_query = [text ?: @"" copy];
        [s _runSearch];
    };
    _searchField.onSubmit = ^(NSString *text) {
        WAInChatSearchBar *s = weakSelf;
        if (!s) return;
        NSEvent *ev = [NSApp currentEvent];
        BOOL shift = (ev != nil) && ((MCEffectiveModifiers(ev) & NSEventModifierFlagShift) != 0);
        if (shift) [s selectPreviousMatch];
        else [s selectNextMatch];
    };
    _searchField.onEscape = ^{ [weakSelf closeSearch]; };
    [self addSubview:_searchField];

    _prevButton = [[WAInChatChevronButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWANavBtnSize, kWANavBtnSize) pointsUp:YES];
    _prevButton.onPress = ^{ [weakSelf selectPreviousMatch]; };
    [self addSubview:_prevButton];

    _nextButton = [[WAInChatChevronButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWANavBtnSize, kWANavBtnSize) pointsUp:NO];
    _nextButton.onPress = ^{ [weakSelf selectNextMatch]; };
    [self addSubview:_nextButton];

    _closeButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWANavBtnSize, kWANavBtnSize)
                                             title:nil icon:WAIconClose hasIcon:YES style:WAButtonStyleIcon];
    _closeButton.accessibilityTitle = @"Close in-chat search";
    _closeButton.onPress = ^{ [weakSelf closeSearch]; };
    [self addSubview:_closeButton];

    [self _layoutSubcomponents];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSUInteger)matchCount { return _hits.count; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)_layoutSubcomponents {
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat btnY = floor((h - kWANavBtnSize) * 0.5);
    CGFloat closeX = MAX(12.0, w - 12.0 - kWANavBtnSize);
    CGFloat nextX = MAX(12.0, closeX - 4.0 - kWANavBtnSize);
    CGFloat prevX = MAX(12.0, nextX - 2.0 - kWANavBtnSize);
    _closeButton.frame = CGRectMake(closeX, btnY, kWANavBtnSize, kWANavBtnSize);
    _nextButton.frame = CGRectMake(nextX, btnY, kWANavBtnSize, kWANavBtnSize);
    _prevButton.frame = CGRectMake(prevX, btnY, kWANavBtnSize, kWANavBtnSize);
    _searchField.frame = CGRectMake(12.0, floor((h - 30.0) * 0.5), MAX(120.0, prevX - 100.0), 30.0);
}

- (void)layout { [super layout]; [self _layoutSubcomponents]; }
- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; [self _layoutSubcomponents]; [self setNeedsDisplay:YES]; }

- (void)_syncNavButtons {
    BOOL hasMatches = (_hits.count > 0);
    _prevButton.enabled = hasMatches;
    _nextButton.enabled = hasMatches;
    [self setNeedsDisplay:YES];
}

- (void)_runSearch {
    NSString *trimmed = [_query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    _hits = (_chatJID.length && trimmed.length && _store)
        ? ([_store searchMessagesInChat:_chatJID query:trimmed limit:100] ?: @[]) : @[];
    _currentMatchIndex = (_hits.count > 0) ? 0 : -1;
    [self _syncNavButtons];
    [self _notifyCurrentMatch];
}

- (void)_notifyCurrentMatch {
    if (_currentMatchIndex >= 0 && (NSUInteger)_currentMatchIndex < _hits.count) {
        NSString *msgID = _hits[(NSUInteger)_currentMatchIndex].msgID;
        if (msgID.length && self.onSelectMessageID) self.onSelectMessageID(msgID);
    }
}

- (void)openForChatJID:(NSString *)chatJID {
    BOOL changed = !([_chatJID isEqualToString:chatJID]);
    _chatJID = [chatJID copy];
    _open = YES;
    self.hidden = NO;
    if (changed) {
        _query = @"";
        _hits = @[];
        _currentMatchIndex = -1;
        _searchField.text = @"";
    } else if (_query.length > 0) {
        [self _runSearch];
    }
    [self _syncNavButtons];
    [_searchField focusSelectingAll:YES];
}

- (void)closeSearch {
    BOOL wasOpen = _open;
    _open = NO;
    _query = @"";
    _hits = @[];
    _currentMatchIndex = -1;
    self.hidden = YES;
    [_searchField clearAndResign:YES];
    [self _syncNavButtons];
    if (wasOpen && self.onClose) self.onClose();
}

- (void)selectNextMatch {
    if (_hits.count == 0) return;
    _currentMatchIndex = (_currentMatchIndex + 1) % (NSInteger)_hits.count;
    [self setNeedsDisplay:YES];
    [self _notifyCurrentMatch];
}

- (void)selectPreviousMatch {
    if (_hits.count == 0) return;
    NSInteger count = (NSInteger)_hits.count;
    _currentMatchIndex = (_currentMatchIndex <= 0) ? (count - 1) : (_currentMatchIndex - 1);
    [self setNeedsDisplay:YES];
    [self _notifyCurrentMatch];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (!_open) return [super performKeyEquivalent:event];
    NSString *chars = event.charactersIgnoringModifiers ?: @"";
    unichar ch = chars.length ? [chars characterAtIndex:0] : 0;
    if (ch == 27 || event.keyCode == 53) { [self closeSearch]; return YES; }
    return [super performKeyEquivalent:event];
}

- (void)keyDown:(NSEvent *)event {
    if (!_open) { [super keyDown:event]; return; }
    NSString *chars = event.charactersIgnoringModifiers ?: @"";
    unichar ch = chars.length ? [chars characterAtIndex:0] : 0;
    if (ch == 27 || event.keyCode == 53) { [self closeSearch]; return; }
    if (ch == '\r' || ch == '\n' || event.keyCode == 36 || event.keyCode == 76) {
        if (MCEffectiveModifiers(event) == NSEventModifierFlagShift) [self selectPreviousMatch];
        else [self selectNextMatch];
        return;
    }
    [super keyDown:event];
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    CGRect b = self.bounds;

    CGColorRef bg = WAColorCreateCG(pal->bgHeader);
    CGContextSetFillColorWithColor(ctx, bg);
    CGContextFillRect(ctx, b);
    CGColorRelease(bg);

    CGColorRef sep = WAColorCreateCG(pal->separator);
    CGContextSetFillColorWithColor(ctx, sep);
    CGContextFillRect(ctx, CGRectMake(0.0, b.size.height - 0.5, b.size.width, 0.5));
    CGColorRelease(sep);

    NSString *trimmed = [_query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length > 0) {
        NSString *counter = (_hits.count > 0 && _currentMatchIndex >= 0)
            ? [NSString stringWithFormat:@"%ld of %lu", (long)(_currentMatchIndex + 1), (unsigned long)_hits.count]
            : @"No results";
        WATextStyle st = WAThemeTypography()->timestamp;
        st.monospacedDigits = YES;
        CGFloat x = CGRectGetMaxX(_searchField.frame) + 6.0;
        CGFloat w = MAX(0.0, CGRectGetMinX(_prevButton.frame) - x - 6.0);
        if (w > 12.0) {
            CGColorRef secCG = WAColorCreateCG(pal->textSecondary);
            [[WATextMeasureEngine sharedEngine] drawSingleLineText:counter inContext:ctx
                                                              rect:CGRectMake(x, floor((b.size.height - st.lineHeight) * 0.5), w, st.lineHeight)
                                                             style:st color:secCG alignment:NSTextAlignmentRight];
            CGColorRelease(secCG);
        }
    }
}

@end
