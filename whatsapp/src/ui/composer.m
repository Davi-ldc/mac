// Floating Liquid Glass message composer with lazy NSTextView, emoji picker, inline PTT recording, edit mode, paste & drag-drop.
#import "ui/composer.h"

#include <math.h>

#import "mc_mem.h"
#import "ui/composer_attach.h"
#import "ui/composer_record.h"
#import "ui/controls.h"
#import "ui/emoji_picker.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

static const CGFloat kWAReplyBannerHeight = 44.0;
static const CGFloat kWAReplyBannerGap = 6.0;
static const CGFloat kWAComposerVerticalInset = 5.0;
static const CGFloat kWAComposerMaxStandaloneInputHeight = 120.0;
static const CGFloat kWAComposerButtonSize = 32.0;
static const NSTimeInterval kWADraftDebounceInterval = 0.35;
static const NSTimeInterval kWATypingIdleInterval = 3.0;

static WAButton *WAComposerMakeButton(WAIconName icon, WAButtonStyle style, NSString *a11y, void (^onPress)(void)) {
    WAButton *btn = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWAComposerButtonSize, kWAComposerButtonSize)
                                              title:nil icon:icon hasIcon:YES style:style];
    btn.accessibilityTitle = a11y;
    btn.onPress = onPress;
    return btn;
}

#pragma mark - WAReplyBannerView

@implementation WAReplyBannerView {
    WAButton *_closeButton;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    if (!(self = [super initWithFrame:frameRect])) return nil;
    __weak typeof(self) weakSelf = self;
    _closeButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, 26.0, 26.0)
                                             title:nil icon:WAIconClose hasIcon:YES style:WAButtonStyleIcon];
    _closeButton.accessibilityTitle = @"Cancel";
    _closeButton.onPress = ^{ WAReplyBannerView *s = weakSelf; if (s && s.onClose) s.onClose(); };
    [self addSubview:_closeButton];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }
- (void)layout { [super layout]; _closeButton.frame = CGRectMake(MAX(0.0, self.bounds.size.width - 32.0), floor((self.bounds.size.height - 26.0) * 0.5), 26.0, 26.0); }
- (void)setFrameSize:(NSSize)sz { [super setFrameSize:sz]; _closeButton.frame = CGRectMake(MAX(0.0, self.bounds.size.width - 32.0), floor((self.bounds.size.height - 26.0) * 0.5), 26.0, 26.0); }

- (void)setReplyTarget:(nullable WAMessage *)replyTarget {
    _replyTarget = replyTarget;
    _closeButton.accessibilityTitle = _editingTarget ? @"Cancel editing" : @"Cancel reply";
    [self setNeedsDisplay:YES];
}

- (void)setEditingTarget:(nullable WAMessage *)editingTarget {
    _editingTarget = editingTarget;
    _closeButton.accessibilityTitle = _editingTarget ? @"Cancel editing" : @"Cancel reply";
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    WAMessage *target = _editingTarget ?: _replyTarget;
    if (!target) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const BOOL isEdit = (_editingTarget != nil);
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    CGRect b = self.bounds;

    CGColorRef stripeCG = WAColorCreateCG(isEdit ? pal->accent : (target.fromMe ? pal->bgReplyStripeOutgoing : pal->accent));
    CGColorRef bgCG = WAColorCreateCG(pal->bgReplySurface);
    CGContextSaveGState(ctx);
    MCAddRoundedRectPath(ctx, b, 8.0);
    CGContextClip(ctx);
    CGContextSetFillColorWithColor(ctx, bgCG);
    CGContextFillRect(ctx, b);
    CGContextSetFillColorWithColor(ctx, stripeCG);
    CGContextFillRect(ctx, CGRectMake(0.0, 0.0, 3.0, b.size.height));
    CGContextRestoreGState(ctx);
    CGColorRelease(bgCG);

    CGFloat tx = 11.0;
    if (isEdit) { WADrawIcon(ctx, WAIconEdit, CGRectMake(tx, 6.0, 13.0, 13.0), stripeCG); tx += 18.0; }
    NSString *hdr = isEdit ? @"Editing message" : (target.fromMe ? @"You" : (target.senderName.length ? target.senderName : WAFormatPhoneFromJID(target.senderJID)));
    [eng drawSingleLineText:hdr.length ? hdr : @"Message" inContext:ctx
                       rect:CGRectMake(tx, 5.0, MAX(0.0, b.size.width - tx - 38.0), 16.0)
                      style:typo->senderName color:stripeCG alignment:NSTextAlignmentLeft];
    CGColorRelease(stripeCG);

    NSString *preview = isEdit ? (target.text.length ? WASanitizeSingleLine(target.text) : target.displayPreviewText) : target.displayPreviewText;
    CGColorRef secCG = WAColorCreateCG(pal->textSecondary);
    [eng drawSingleLineText:preview inContext:ctx rect:CGRectMake(11.0, 22.0, MAX(0.0, b.size.width - 49.0), 17.0)
                      style:typo->preview color:secCG alignment:NSTextAlignmentLeft];
    CGColorRelease(secCG);
}

@end

#pragma mark - WAComposerTextView, Placeholder & ContentView

@interface WAComposerTextView : NSTextView
@property (nonatomic, copy, nullable) BOOL (^onReturnPress)(void);
@property (nonatomic, copy, nullable) BOOL (^onEscapePress)(void);
@property (nonatomic, copy, nullable) BOOL (^onUpArrowPress)(void);
@property (nonatomic, copy, nullable) void (^onShiftReturnPress)(void);
@property (nonatomic, copy, nullable) void (^onResignFirstResponder)(void);
@property (nonatomic, copy, nullable) BOOL (^onCanPasteAttachment)(NSPasteboard *pasteboard);
@property (nonatomic, copy, nullable) BOOL (^onPaste)(NSPasteboard *pasteboard);
@property (nonatomic, copy, nullable) NSPasteboard * (^pasteboardProvider)(void);
@end

@implementation WAComposerTextView
- (BOOL)resignFirstResponder { BOOL r = [super resignFirstResponder]; if (r && self.onResignFirstResponder) self.onResignFirstResponder(); return r; }
- (NSPasteboard *)_activePasteboard { return self.pasteboardProvider ? self.pasteboardProvider() : [NSPasteboard generalPasteboard]; }
- (BOOL)_canValidateAttachmentPasteAction:(SEL)action {
    if (action != @selector(paste:) && action != @selector(pasteAsPlainText:)) return NO;
    return self.onCanPasteAttachment && self.onCanPasteAttachment([self _activePasteboard]);
}
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if ([self _canValidateAttachmentPasteAction:item.action]) return YES;
    return [super validateUserInterfaceItem:item];
}
- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
    if ([self _canValidateAttachmentPasteAction:menuItem.action]) return YES;
    return [super validateMenuItem:menuItem];
}
- (void)paste:(id)sender { if (self.onPaste && self.onPaste([self _activePasteboard])) return; [super paste:sender]; }
- (void)pasteAsPlainText:(id)sender { if (self.onPaste && self.onPaste([self _activePasteboard])) return; [super pasteAsPlainText:sender]; }

- (void)keyDown:(NSEvent *)event {
    if (!self.hasMarkedText) {
        NSString *chars = event.charactersIgnoringModifiers;
        unichar ch = chars.length ? [chars characterAtIndex:0] : 0;
        NSEventModifierFlags mods = MCEffectiveModifiers(event);
        if (ch == '\r' || ch == '\n' || event.keyCode == 36 || event.keyCode == 76) {
            if (mods == NSEventModifierFlagShift) {
                [self insertNewlineIgnoringFieldEditor:nil];
                if (self.onShiftReturnPress) self.onShiftReturnPress();
                return;
            }
            if (mods == 0) { if (self.onReturnPress) (void)self.onReturnPress(); return; }
        }
        if ((ch == 27 || event.keyCode == 53) && mods == 0 && self.onEscapePress && self.onEscapePress()) return;
        if ((ch == NSUpArrowFunctionKey || event.keyCode == 126) && mods == 0 && self.onUpArrowPress && self.onUpArrowPress()) return;
    }
    [super keyDown:event];
}
@end

@interface WAComposerPlaceholderView : MCDrawnView
@property (nonatomic, copy) NSString *placeholderString;
@property (nonatomic) BOOL dragHighlighted;
@end

@implementation WAComposerPlaceholderView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    if (!_placeholderString.length) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    // Matches WAComposerTextView's textContainerInset (4, 8) + default lineFragmentPadding (5).
    CGRect rect = CGRectMake(9.0, 8.0, MAX(0.0, self.bounds.size.width - 14.0), 19.0);
    CGColorRef col = WAColorCreateCG(_dragHighlighted ? pal->accent : pal->textMuted);
    [[WATextMeasureEngine sharedEngine] drawSingleLineText:_dragHighlighted ? @"Drop file to attach" : _placeholderString
                                                 inContext:ctx rect:rect style:WAThemeTypography()->messageBody
                                                     color:col alignment:NSTextAlignmentLeft];
    CGColorRelease(col);
}
@end

@interface WAComposerContentView : MCDrawnView
@property (nonatomic) CGRect inputAreaRect;
@property (nonatomic) CGRect capsuleRect;
@property (nonatomic, copy, nullable) void (^onClickInputArea)(void);
@end

@implementation WAComposerContentView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }
- (void)resetCursorRects { [super resetCursorRects]; if (!CGRectIsEmpty(_inputAreaRect)) [self addCursorRect:_inputAreaRect cursor:NSCursor.IBeamCursor]; }
- (void)mouseDown:(NSEvent *)event {
    CGPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if ((CGRectContainsPoint(_inputAreaRect, pt) || CGRectContainsPoint(_capsuleRect, pt)) && _onClickInputArea) {
        _onClickInputArea();
        return;
    }
    [super mouseDown:event];
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    // The parent NSGlassEffectView already provides the single seamless macOS Tahoe Liquid Glass pill.
}
@end

#pragma mark - WAComposerView

@interface WAComposerView () <NSTextViewDelegate, NSDraggingDestination>
@end

@implementation WAComposerView {
    NSView *_attachGlassHost;
    NSView *_glassHost;
    WAComposerContentView *_contentView;
    WAComposerPlaceholderView *_placeholderView;
    WAReplyBannerView *_replyBanner;
    WAAttachmentBannerView *_attachmentBanner;
    WAButton *_attachButton, *_emojiButton, *_micButton, *_sendButton;
    WAComposerRecordBar *_recordBar;
    NSScrollView *_textScrollView;
    WAComposerTextView *_textView;

    WAMessage *_replyTarget, *_editingTarget;
    NSString *_currentChatJID, *_cachedText, *_pendingAttachmentPath;
    CGFloat _preferredHeight, _lastRawInputHeight, _currentCornerRadius;
    BOOL _isTyping, _suppressCallbacks, _draftDirty, _dragHighlighted, _pendingAttachmentOwned;
    MCCoalescedTimer *_typingIdleTimer, *_draftSaveTimer;
}

@synthesize replyTarget = _replyTarget;
@synthesize editingTarget = _editingTarget;
@synthesize preferredHeight = _preferredHeight;
@synthesize pendingAttachmentPath = _pendingAttachmentPath;

- (instancetype)initWithFrame:(NSRect)frameRect {
    if (!(self = [super initWithFrame:frameRect])) return nil;
    // Leave outer wrapper unclipped so NSGlassEffectView's floating rim shadow is never cropped.
    self.clipsToBounds = NO;
    _cachedText = @"";
    _preferredHeight = WAThemeMetrics()->composerMinHeight;
    _currentCornerRadius = 21.0;

    __weak typeof(self) weakSelf = self;
    _attachButton = WAComposerMakeButton(WAIconPlus, WAButtonStyleIcon, @"Attach media or document", ^{ [weakSelf _showAttachMenu]; });
    _attachGlassHost = MCCreateGlassSurface(NSMakeRect(0.0, 0.0, 36.0, 36.0), 18.0, MCGlassSurfaceRegular, _attachButton);
    [self addSubview:_attachGlassHost];

    _contentView = [[WAComposerContentView alloc] initWithFrame:self.bounds];
    _contentView.onClickInputArea = ^{ [weakSelf focusInput]; };
    _glassHost = MCCreateGlassSurface(self.bounds, 21.0, MCGlassSurfaceRegular, _contentView);
    [self addSubview:_glassHost];

    _placeholderView = [[WAComposerPlaceholderView alloc] initWithFrame:NSZeroRect];
    _placeholderView.placeholderString = @"Type a message";
    [_contentView addSubview:_placeholderView];

    _replyBanner = [[WAReplyBannerView alloc] initWithFrame:NSZeroRect];
    _replyBanner.hidden = YES;
    _replyBanner.onClose = ^{
        WAComposerView *s = weakSelf;
        if (!s) return;
        if (s->_editingTarget) [s cancelEditing]; else s.replyTarget = nil;
    };
    [_contentView addSubview:_replyBanner];

    _attachmentBanner = [[WAAttachmentBannerView alloc] initWithFrame:NSZeroRect];
    _attachmentBanner.hidden = YES;
    _attachmentBanner.onClose = ^{ [weakSelf clearPendingAttachment]; };
    [_contentView addSubview:_attachmentBanner];

    _emojiButton = WAComposerMakeButton(WAIconSmile, WAButtonStyleIcon, @"Emojis and Stickers", ^{ [weakSelf _openEmojiPicker]; });
    [_contentView addSubview:_emojiButton];

    _micButton = WAComposerMakeButton(WAIconMic, WAButtonStyleAccent, @"Record voice note", ^{ [weakSelf startVoiceNoteRecording]; });
    _sendButton = WAComposerMakeButton(WAIconSend, WAButtonStyleAccent, @"Send message", ^{ [weakSelf sendCurrentMessage]; });
    _sendButton.enabled = NO; _sendButton.hidden = YES;
    [self addSubview:_micButton];
    [self addSubview:_sendButton];

    _draftSaveTimer = [[MCCoalescedTimer alloc] initWithQueue:dispatch_get_main_queue() leeway:0.05 handler:^{ [weakSelf flushDraftNow]; }];
    _typingIdleTimer = [[MCCoalescedTimer alloc] initWithQueue:dispatch_get_main_queue() leeway:0.10 handler:^{ [weakSelf stopTypingPresence]; }];

    [self registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    [self _layoutSubcomponents];
    [self _recalculatePreferredHeightAndNotify:NO];
    return self;
}

- (void)dealloc {
    [_typingIdleTimer invalidate]; [_draftSaveTimer invalidate];
    _textView.delegate = nil; _textView.onReturnPress = nil; _textView.onShiftReturnPress = nil;
    _textView.onEscapePress = nil; _textView.onUpArrowPress = nil; _textView.onResignFirstResponder = nil;
    _textView.onCanPasteAttachment = nil; _textView.onPaste = nil; _textView.pasteboardProvider = nil;
    if (_pendingAttachmentOwned && _pendingAttachmentPath.length) {
        [NSFileManager.defaultManager removeItemAtPath:_pendingAttachmentPath error:nil];
    }
    if (_recordBar.recording) [_recordBar cancelRecording];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (BOOL)hasTextView { return _textView != nil; }
- (BOOL)hasPendingAttachment { return _pendingAttachmentPath.length > 0; }
- (BOOL)isRecordingVoiceNote { return _recordBar != nil && _recordBar.recording; }

- (void)viewWillMoveToWindow:(nullable NSWindow *)newWindow {
    if (!newWindow) { [self stopTypingPresence]; [self flushDraftNow]; [self cancelVoiceNoteRecording]; }
    [super viewWillMoveToWindow:newWindow];
}

- (BOOL)_tryUpArrowQuickEdit {
    if (_cachedText.length > 0 || _editingTarget != nil || self.isRecordingVoiceNote || _pendingAttachmentPath.length > 0) {
        return NO;
    }
    if ([self.navigator respondsToSelector:@selector(editLastSentTextMessage)]) {
        [self.navigator editLastSentTextMessage];
        return (_editingTarget != nil);
    }
    return NO;
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = event.charactersIgnoringModifiers;
    unichar ch = chars.length ? [chars characterAtIndex:0] : 0;
    if (self.isRecordingVoiceNote) {
        if (ch == 27 || event.keyCode == 53) [self cancelVoiceNoteRecording];
        else if (ch == '\r' || ch == '\n' || event.keyCode == 36) [_recordBar finishAndSend];
        return;
    }
    if (_pendingAttachmentPath.length && MCEffectiveModifiers(event) == 0) {
        if (ch == 27 || event.keyCode == 53) { [self clearPendingAttachment]; return; }
        if (ch == '\r' || ch == '\n' || event.keyCode == 36 || event.keyCode == 76) { (void)[self sendCurrentMessage]; return; }
    }
    if ((ch == NSUpArrowFunctionKey || event.keyCode == 126) && MCEffectiveModifiers(event) == 0 && [self _tryUpArrowQuickEdit]) {
        return;
    }
    [self focusInput];
    if (_textView) { [_textView keyDown:event]; return; }
    [super keyDown:event];
}

#pragma mark - Lazy NSTextView Lifecycle

- (void)_applyAppearanceColors {
    if (_textView) {
        const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
        _textView.textColor = MCColorFromHex(pal->textPrimary.hex, pal->textPrimary.a);
        _textView.insertionPointColor = MCColorFromHex(pal->accent.hex, pal->accent.a);
        [_textView setNeedsDisplay:YES];
    }
    [_contentView setNeedsDisplay:YES];
    [_placeholderView setNeedsDisplay:YES]; [_replyBanner setNeedsDisplay:YES];
    [_attachmentBanner setNeedsDisplay:YES]; [_recordBar setNeedsDisplay:YES];
}

- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self _applyAppearanceColors]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; if (self.window) [self _applyAppearanceColors]; }

- (void)_ensureTextView {
    if (_textView) return;
    CGRect initial = CGRectIsEmpty(_contentView.inputAreaRect)
        ? CGRectMake(0.0, 0.0, 200.0, [self _minInputRowHeight]) : _contentView.inputAreaRect;

    _textScrollView = [[NSScrollView alloc] initWithFrame:initial];
    _textScrollView.drawsBackground = NO; _textScrollView.borderType = NSNoBorder;
    _textScrollView.hasHorizontalScroller = NO; _textScrollView.hasVerticalScroller = NO;
    _textScrollView.autohidesScrollers = YES; _textScrollView.scrollerStyle = NSScrollerStyleOverlay;
    _textScrollView.automaticallyAdjustsContentInsets = NO;

    _textView = [[WAComposerTextView alloc] initWithFrame:NSMakeRect(0.0, 0.0, MAX(40.0, initial.size.width), MAX(24.0, initial.size.height))];
    _textView.delegate = self; _textView.drawsBackground = NO; _textView.backgroundColor = [NSColor clearColor];
    _textView.richText = NO; _textView.importsGraphics = NO; _textView.allowsUndo = YES;
    [_textView unregisterDraggedTypes];

    // Disable spell/grammar/smart-text services so AppKit never spawns AppleSpell XPC.
    _textView.continuousSpellCheckingEnabled = NO; _textView.grammarCheckingEnabled = NO;
    _textView.automaticSpellingCorrectionEnabled = NO; _textView.automaticTextReplacementEnabled = NO;
    _textView.automaticLinkDetectionEnabled = NO; _textView.automaticDataDetectionEnabled = NO;
    _textView.smartInsertDeleteEnabled = NO; _textView.automaticQuoteSubstitutionEnabled = NO;
    _textView.automaticDashSubstitutionEnabled = NO;

    _textView.verticallyResizable = YES; _textView.horizontallyResizable = NO;
    _textView.minSize = NSMakeSize(0.0, 22.0); _textView.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    _textView.textContainerInset = NSMakeSize(4.0, 8.0);
    _textView.textContainer.widthTracksTextView = YES;
    _textView.textContainer.containerSize = NSMakeSize(MAX(40.0, initial.size.width - 8.0), 1e7);
    _textView.font = [NSFont systemFontOfSize:WAThemeTypography()->messageBody.size weight:NSFontWeightRegular];

    __weak typeof(self) weakSelf = self;
    _textView.onReturnPress = ^BOOL { WAComposerView *s = weakSelf; return s ? [s sendCurrentMessage] : NO; };
    _textView.onShiftReturnPress = ^{ [weakSelf _recalculatePreferredHeightAndNotify:YES]; };
    _textView.onEscapePress = ^BOOL {
        WAComposerView *s = weakSelf;
        if (!s) return NO;
        if (s->_pendingAttachmentPath.length) { [s clearPendingAttachment]; return YES; }
        if (s->_editingTarget) { [s cancelEditing]; return YES; }
        if (s->_replyTarget) { s.replyTarget = nil; return YES; }
        return NO;
    };
    _textView.onUpArrowPress = ^BOOL { WAComposerView *s = weakSelf; return s ? [s _tryUpArrowQuickEdit] : NO; };
    _textView.onResignFirstResponder = ^{ dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf _teardownTextViewIfIdle]; }); };
    _textView.onCanPasteAttachment = ^BOOL(NSPasteboard *pb) { WAComposerView *s = weakSelf; return s ? [s canHandleAttachmentPasteFromPasteboard:pb] : NO; };
    _textView.onPaste = ^BOOL(NSPasteboard *pb) { WAComposerView *s = weakSelf; return s ? [s handlePasteFromPasteboard:pb] : NO; };
    _textView.pasteboardProvider = ^NSPasteboard *{ WAComposerView *s = weakSelf; return (s && s.pasteboardOverride) ? s.pasteboardOverride : [NSPasteboard generalPasteboard]; };

    if (_cachedText.length > 0) _textView.string = _cachedText;
    _textScrollView.documentView = _textView;
    [_contentView addSubview:_textScrollView];
    [self _applyAppearanceColors];
    [self _layoutSubcomponents];
}

- (void)_teardownTextViewIfIdle {
    if (!_textView || _cachedText.length > 0 || self.isFocused || _editingTarget) return;
    _textView.delegate = nil; _textView.onReturnPress = nil; _textView.onShiftReturnPress = nil;
    _textView.onEscapePress = nil; _textView.onUpArrowPress = nil; _textView.onResignFirstResponder = nil;
    _textView.onCanPasteAttachment = nil; _textView.onPaste = nil; _textView.pasteboardProvider = nil;
    _textScrollView.documentView = nil;
    [_textScrollView removeFromSuperview];
    _textView = nil; _textScrollView = nil; _lastRawInputHeight = 0.0;
    [self _updateSendButtonAndPlaceholder];
    MCRelieveMallocPressureAfterCommit();
}

#pragma mark - Layout & Height Measurement

- (BOOL)_hasAttachmentBanner { return _pendingAttachmentPath.length > 0 && !self.isRecordingVoiceNote; }
- (BOOL)_hasReplyBanner { return ![self _hasAttachmentBanner] && (_editingTarget != nil || _replyTarget != nil) && !self.isRecordingVoiceNote; }
- (BOOL)_hasBanner { return [self _hasAttachmentBanner] || [self _hasReplyBanner]; }
- (CGFloat)_bannerHeightAndGap {
    if ([self _hasAttachmentBanner]) return kWAAttachmentBannerHeight + kWAReplyBannerGap;
    if ([self _hasReplyBanner]) return kWAReplyBannerHeight + kWAReplyBannerGap;
    return 0.0;
}
- (CGFloat)_minInputRowHeight { return MAX(32.0, WAThemeMetrics()->composerMinHeight - kWAComposerVerticalInset * 2.0); }

- (CGFloat)_maxInputRowHeight {
    CGFloat allow = [self _bannerHeightAndGap];
    return MAX([self _minInputRowHeight], MIN(kWAComposerMaxStandaloneInputHeight, WAThemeMetrics()->composerMaxHeight - kWAComposerVerticalInset * 2.0 - allow));
}

- (void)layout { [super layout]; [self _layoutSubcomponents]; }
- (void)setFrameSize:(NSSize)sz {
    CGFloat oldW = self.bounds.size.width;
    [super setFrameSize:sz];
    [self _layoutSubcomponents];
    if (fabs(sz.width - oldW) >= 1.0 && _cachedText.length > 0) [self _recalculatePreferredHeightAndNotify:YES];
}

- (void)_layoutSubcomponents {
    CGRect bounds = self.bounds;
    CGFloat w = bounds.size.width, h = bounds.size.height;
    if (self.isRecordingVoiceNote && _recordBar) {
        _attachGlassHost.hidden = YES;
        _replyBanner.hidden = _attachmentBanner.hidden = _emojiButton.hidden = _micButton.hidden = _sendButton.hidden = YES;
        _placeholderView.hidden = _textScrollView.hidden = YES;
        _glassHost.frame = bounds;
        if (!CGRectEqualToRect(_contentView.frame, _glassHost.bounds)) _contentView.frame = _glassHost.bounds;
        _recordBar.hidden = NO;
        _recordBar.frame = CGRectMake(0.0, kWAComposerVerticalInset, w, MAX(32.0, h - kWAComposerVerticalInset * 2.0));
        _contentView.inputAreaRect = CGRectZero;
        _contentView.capsuleRect = CGRectZero;
        if (fabs(_currentCornerRadius - 21.0) >= 0.01) { _currentCornerRadius = 21.0; MCUpdateGlassCornerRadius(_glassHost, 21.0); }
        return;
    }

    _recordBar.hidden = YES;
    _attachGlassHost.hidden = NO;
    _emojiButton.hidden = _textScrollView.hidden = NO;

    const CGFloat sideCircle = 38.0;
    const CGFloat sideGap = 8.0;
    CGFloat circleY = MAX(2.0, h - sideCircle - 4.0);
    _attachGlassHost.frame = CGRectMake(0.0, circleY, sideCircle, sideCircle);
    _attachButton.frame = _attachGlassHost.bounds;

    CGRect rightCircle = CGRectMake(MAX(0.0, w - sideCircle), circleY, sideCircle, sideCircle);
    _sendButton.frame = _micButton.frame = rightCircle;

    CGFloat pillX = sideCircle + sideGap;
    CGFloat pillW = MAX(100.0, w - (sideCircle + sideGap) * 2.0);
    CGFloat pillH = MAX(38.0, h - 4.0);
    CGFloat pillY = floor((h - pillH) * 0.5);
    _glassHost.frame = CGRectMake(pillX, pillY, pillW, pillH);
    if (!CGRectEqualToRect(_contentView.frame, _glassHost.bounds)) _contentView.frame = _glassHost.bounds;

    CGFloat cw = _contentView.bounds.size.width;
    CGFloat ch = _contentView.bounds.size.height;
    CGFloat cursorY = 3.0;
    if ([self _hasAttachmentBanner]) {
        _attachmentBanner.hidden = NO;
        _attachmentBanner.frame = CGRectMake(10.0, cursorY + 2.0, MAX(0.0, cw - 20.0), kWAAttachmentBannerHeight);
        _replyBanner.hidden = YES; _replyBanner.frame = CGRectZero;
        cursorY += kWAAttachmentBannerHeight + kWAReplyBannerGap;
    } else if ([self _hasReplyBanner]) {
        _attachmentBanner.hidden = YES; _attachmentBanner.frame = CGRectZero;
        _replyBanner.hidden = NO;
        _replyBanner.frame = CGRectMake(10.0, cursorY + 2.0, MAX(0.0, cw - 20.0), kWAReplyBannerHeight);
        cursorY += kWAReplyBannerHeight + kWAReplyBannerGap;
    } else {
        _attachmentBanner.hidden = YES; _attachmentBanner.frame = CGRectZero;
        _replyBanner.hidden = YES; _replyBanner.frame = CGRectZero;
    }

    CGFloat minInputH = [self _minInputRowHeight];
    CGFloat rowH = MAX(minInputH, ch - cursorY - 3.0);
    CGFloat emojiY = cursorY + floor((rowH - kWAComposerButtonSize) * 0.5);
    if (rowH > minInputH + 6.0) emojiY = cursorY + rowH - kWAComposerButtonSize - 2.0;

    _emojiButton.frame = CGRectMake(MAX(6.0, cw - kWAComposerButtonSize - 6.0), emojiY, kWAComposerButtonSize, kWAComposerButtonSize);
    CGFloat fieldX = 12.0;
    CGFloat fieldW = MAX(40.0, CGRectGetMinX(_emojiButton.frame) - fieldX - 2.0);
    CGRect inputRect = CGRectMake(fieldX, cursorY, fieldW, rowH);
    _placeholderView.frame = inputRect;
    _contentView.capsuleRect = _contentView.bounds;
    if (!CGRectEqualToRect(_contentView.inputAreaRect, inputRect)) {
        _contentView.inputAreaRect = inputRect;
        if (self.window) [self.window invalidateCursorRectsForView:_contentView];
    }

    if (_textScrollView && _textView) {
        _textScrollView.frame = inputRect;
        CGFloat expectedW = MAX(40.0, fieldW - _textView.textContainerInset.width * 2.0);
        NSTextContainer *tc = _textView.textContainer;
        if (fieldW > 20.0 && (fabs(_textView.frame.size.width - fieldW) > 0.5 ||
                              fabs(tc.containerSize.width - expectedW) >= 0.5 || tc.containerSize.height < 1e6)) {
            _textView.frame = NSMakeRect(0.0, 0.0, fieldW, MAX(rowH, _textView.frame.size.height));
            tc.containerSize = NSMakeSize(expectedW, 1e7);
        }
        _textScrollView.hasVerticalScroller = (_lastRawInputHeight > rowH + 2.0);
    }

    CGFloat radius = ([self _hasBanner] || rowH > minInputH + 6.0) ? 18.0 : floor(pillH * 0.5);
    if (fabs(_currentCornerRadius - radius) >= 0.01) { _currentCornerRadius = radius; MCUpdateGlassCornerRadius(_glassHost, radius); }
}

- (CGFloat)_measureInputRowHeight {
    CGFloat minInputH = [self _minInputRowHeight];
    if (self.isRecordingVoiceNote || !_textView || _cachedText.length == 0) {
        _lastRawInputHeight = minInputH;
        if (_textScrollView) _textScrollView.hasVerticalScroller = NO;
        return minInputH;
    }
    NSLayoutManager *lm = _textView.layoutManager;
    NSTextContainer *tc = _textView.textContainer;
    if (!lm || !tc) return minInputH;

    CGFloat fieldW = (_textScrollView.frame.size.width >= 80.0) ? _textScrollView.frame.size.width : MAX(180.0, self.bounds.size.width - 130.0);
    CGFloat expectedW = MAX(40.0, fieldW - _textView.textContainerInset.width * 2.0);
    if (fabs(tc.containerSize.width - expectedW) >= 0.5 || tc.containerSize.height < 1e6) tc.containerSize = NSMakeSize(expectedW, 1e7);
    [lm ensureLayoutForTextContainer:tc];
    CGRect used = [lm usedRectForTextContainer:tc];
    if (CGRectIsEmpty(used) && _textView.string.length > 0) {
        [lm invalidateLayoutForCharacterRange:NSMakeRange(0, _textView.string.length) actualCharacterRange:NULL];
        [lm ensureLayoutForTextContainer:tc];
        used = [lm usedRectForTextContainer:tc];
    }
    CGRect extra = lm.extraLineFragmentUsedRect;
    CGFloat rawH = ceil((CGRectIsEmpty(extra) ? CGRectGetMaxY(used) : MAX(CGRectGetMaxY(used), CGRectGetMaxY(extra))) + _textView.textContainerInset.height * 2.0);
    _lastRawInputHeight = rawH;
    CGFloat clamped = MIN([self _maxInputRowHeight], MAX(minInputH, rawH));
    CGFloat allocH = (_textScrollView.frame.size.height > 1.0) ? MAX(minInputH, _textScrollView.frame.size.height) : clamped;
    _textScrollView.hasVerticalScroller = (rawH > allocH + 2.0);
    return clamped;
}

- (void)_recalculatePreferredHeightAndNotify:(BOOL)notify {
    const WALayoutMetrics *m = WAThemeMetrics();
    CGFloat total = [self _measureInputRowHeight] + kWAComposerVerticalInset * 2.0 + [self _bannerHeightAndGap];
    total = MIN(m->composerMaxHeight, MAX(m->composerMinHeight, total));

    BOOL changed = fabs(total - _preferredHeight) > 0.5;
    _preferredHeight = total;
    [self _layoutSubcomponents];
    if (changed && notify) {
        if (self.onPreferredHeightChange) self.onPreferredHeightChange(_preferredHeight);
        if (self.onHeightChange) self.onHeightChange(_preferredHeight);
    }
}

- (void)_updateSendButtonAndPlaceholder {
    if (self.isRecordingVoiceNote) return;
    BOOL hasText = ([_cachedText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0);
    BOOL hasAttachment = (_pendingAttachmentPath.length > 0);
    BOOL canSend = hasText || hasAttachment;
    BOOL showSend = canSend || (_editingTarget != nil);
    _sendButton.hidden = !showSend; _sendButton.enabled = canSend; _micButton.hidden = showSend;

    _placeholderView.placeholderString = hasAttachment ? @"Add a caption..." : @"Type a message";
    BOOL showPH = (_cachedText.length == 0) || _dragHighlighted;
    _placeholderView.dragHighlighted = _dragHighlighted; _placeholderView.hidden = !showPH;
    if (showPH) [_placeholderView setNeedsDisplay:YES];
}

#pragma mark - Typing Presence, Drafts & State Reset

- (void)stopTypingPresence {
    [_typingIdleTimer cancel];
    if (_isTyping) { _isTyping = NO; if (self.onTypingStateChange) self.onTypingStateChange(NO); }
}

- (void)flushDraftNow {
    [_draftSaveTimer cancel];
    if (!_draftDirty || _editingTarget) return;
    _draftDirty = NO;
    if (self.onDraftChange) self.onDraftChange(self.text);
}

- (void)_handleTextChanged {
    if (_textView) _cachedText = [_textView.string copy] ?: @"";
    [self _updateSendButtonAndPlaceholder];
    [_textView setNeedsDisplay:YES];
    [self _recalculatePreferredHeightAndNotify:YES];
    if (_suppressCallbacks || _editingTarget) return;

    _draftDirty = YES;
    [_draftSaveTimer scheduleAfter:kWADraftDebounceInterval];
    if ([_cachedText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0) {
        if (!_isTyping) { _isTyping = YES; if (self.onTypingStateChange) self.onTypingStateChange(YES); }
        [_typingIdleTimer scheduleAfter:kWATypingIdleInterval];
    } else {
        [self stopTypingPresence];
    }
}

- (void)_resetText:(NSString *)newText clearTargets:(BOOL)clearTargets {
    _suppressCallbacks = YES;
    _cachedText = [newText ?: @"" copy];
    if (_cachedText.length > 0) { [self _ensureTextView]; _textView.string = _cachedText; }
    else { if (_textView) _textView.string = @""; [self _teardownTextViewIfIdle]; }
    if (clearTargets) { _replyTarget = _editingTarget = nil; _replyBanner.replyTarget = _replyBanner.editingTarget = nil; }
    [self _updateSendButtonAndPlaceholder];
    [_textView setNeedsDisplay:YES];
    [self _recalculatePreferredHeightAndNotify:YES];
    _suppressCallbacks = NO;
}

#pragma mark - Public API

- (NSString *)text { return _textView ? ([_textView.string copy] ?: @"") : ([_cachedText copy] ?: @""); }
- (NSString *)composerText { return self.text; }
- (BOOL)isFocused { return self.window != nil && _textView != nil && self.window.firstResponder == _textView; }
- (void)focusInput { if (!self.isRecordingVoiceNote) { [self _ensureTextView]; if (self.window && _textView) [self.window makeFirstResponder:_textView]; } }
- (void)setDraftText:(nullable NSString *)draft { [self setChatJID:_currentChatJID draftText:draft]; }
- (void)setDraftText:(nullable NSString *)draft forChatJID:(nullable NSString *)chatJID { [self setChatJID:chatJID draftText:draft]; }
- (BOOL)submitCurrentMessage { return [self sendCurrentMessage]; }

- (void)setText:(NSString *)text {
    NSString *safe = text ?: @"";
    if ([_cachedText isEqualToString:safe] && (!_textView || [_textView.string isEqualToString:safe])) return;
    _cachedText = [safe copy];
    if (safe.length > 0) { [self _ensureTextView]; _textView.string = safe; }
    else if (_textView) { _textView.string = @""; [self _teardownTextViewIfIdle]; }
    [self _handleTextChanged];
}

- (void)setReplyTarget:(nullable WAMessage *)replyTarget {
    if (_replyTarget == replyTarget) return;
    if (replyTarget && _editingTarget) [self cancelEditing];
    _replyTarget = replyTarget; _replyBanner.replyTarget = replyTarget;
    [self _recalculatePreferredHeightAndNotify:YES];
    if (replyTarget) [self focusInput];
}

- (void)setEditingTarget:(nullable WAMessage *)editingTarget {
    if (editingTarget) [self beginEditingMessage:editingTarget]; else [self cancelEditing];
}

- (void)_stagePendingAttachmentAtPath:(NSString *)filePath ownedByComposer:(BOOL)owned isPastedImage:(BOOL)isPasted width:(int32_t)w height:(int32_t)h {
    if (!filePath.length) return;
    [self cancelVoiceNoteRecording];
    if (_editingTarget) [self cancelEditing];
    if (_pendingAttachmentOwned && _pendingAttachmentPath.length && ![_pendingAttachmentPath isEqualToString:filePath]) {
        [NSFileManager.defaultManager removeItemAtPath:_pendingAttachmentPath error:nil];
    }
    _pendingAttachmentPath = [filePath copy];
    _pendingAttachmentOwned = owned;
    [_attachmentBanner setAttachmentPath:filePath isPastedImage:isPasted width:w height:h];
    [self _updateSendButtonAndPlaceholder];
    [self _recalculatePreferredHeightAndNotify:YES];
}

- (void)setPendingAttachmentAtPath:(NSString *)filePath {
    [self _stagePendingAttachmentAtPath:filePath ownedByComposer:NO isPastedImage:NO width:0 height:0];
}

- (void)clearPendingAttachment {
    BOOL hadAttachment = (_pendingAttachmentPath.length > 0);
    if (_pendingAttachmentOwned && _pendingAttachmentPath.length) {
        [NSFileManager.defaultManager removeItemAtPath:_pendingAttachmentPath error:nil];
    }
    _pendingAttachmentOwned = NO;
    _pendingAttachmentPath = nil;
    [_attachmentBanner clearAttachment];
    if (hadAttachment) {
        [self _updateSendButtonAndPlaceholder];
        [self _recalculatePreferredHeightAndNotify:YES];
    }
}

- (void)beginEditingMessage:(WAMessage *)message {
    if (!message) { [self cancelEditing]; return; }
    [self clearPendingAttachment];
    [self cancelVoiceNoteRecording]; [self stopTypingPresence]; [_draftSaveTimer cancel]; _draftDirty = NO;
    _replyTarget = nil; _editingTarget = message;
    _replyBanner.replyTarget = nil; _replyBanner.editingTarget = message;
    NSString *initial = message.text.length ? message.text : (message.caption ?: @"");
    [self _resetText:initial clearTargets:NO];
    [_textView setSelectedRange:NSMakeRange(initial.length, 0)];
    [self focusInput];
}

- (void)cancelEditing { if (_editingTarget) [self _resetText:@"" clearTargets:YES]; }

- (void)clearInput {
    [self clearPendingAttachment];
    [self stopTypingPresence]; [_draftSaveTimer cancel]; _draftDirty = NO;
    [self _resetText:@"" clearTargets:YES];
    if (self.onDraftChange) self.onDraftChange(@"");
}

- (void)setChatJID:(nullable NSString *)chatJID draftText:(nullable NSString *)draft {
    BOOL chatChanged = !([_currentChatJID isEqualToString:chatJID] || (!_currentChatJID && !chatJID));
    if (chatChanged) { [self flushDraftNow]; [self stopTypingPresence]; [self cancelVoiceNoteRecording]; [self clearPendingAttachment]; _currentChatJID = [chatJID copy]; }
    else { [_draftSaveTimer cancel]; _draftDirty = NO; [_typingIdleTimer cancel]; _isTyping = NO; }
    [self _resetText:draft ?: @"" clearTargets:chatChanged];
}

- (void)_insertText:(NSString *)str atCaret:(BOOL)atCaret focus:(BOOL)focus {
    if (!str.length || self.isRecordingVoiceNote) return;
    [self _ensureTextView];
    NSString *cur = _textView.string ?: @"";
    NSRange sel = atCaret ? _textView.selectedRange : NSMakeRange(cur.length, 0);
    if (sel.location == NSNotFound || sel.location > cur.length) sel = NSMakeRange(cur.length, 0);
    else if (NSMaxRange(sel) > cur.length) sel.length = cur.length - sel.location;
    NSString *updated = [cur stringByReplacingCharactersInRange:sel withString:str];
    _cachedText = [updated copy]; _textView.string = updated;
    [_textView setSelectedRange:NSMakeRange(sel.location + str.length, 0)];
    [self _handleTextChanged];
    if (focus) [self focusInput];
}

- (void)typeString:(NSString *)str { [self _insertText:str atCaret:NO focus:NO]; }

- (BOOL)sendCurrentMessage {
    NSString *trimmed = [self.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (_pendingAttachmentPath.length > 0) {
        NSString *attachPath = _pendingAttachmentPath;
        _pendingAttachmentOwned = NO;
        _pendingAttachmentPath = nil;
        [_attachmentBanner clearAttachment];
        [self stopTypingPresence]; [_draftSaveTimer cancel]; _draftDirty = NO;
        if (self.onAttachFile) {
            self.onAttachFile(attachPath);
            [self _resetText:@"" clearTargets:YES];
        } else {
            [self _resetText:@"" clearTargets:YES];
            if (self.onDraftChange) self.onDraftChange(@"");
            [self.navigator sendMediaAtPath:attachPath caption:trimmed.length ? trimmed : nil];
        }
        return YES;
    }
    if (!trimmed.length) return NO;
    WAMessage *editTarget = _editingTarget, *reply = _replyTarget;
    [self stopTypingPresence]; [_draftSaveTimer cancel]; _draftDirty = NO;
    [self _resetText:@"" clearTargets:YES];

    if (editTarget) {
        if ([self.navigator respondsToSelector:@selector(commitEditMessage:newText:)]) [self.navigator commitEditMessage:editTarget newText:trimmed];
        return YES;
    }
    if (self.onDraftChange) self.onDraftChange(@"");
    if (self.onSendText) self.onSendText(trimmed, reply);
    else [self.navigator sendText:trimmed replyTo:reply];
    return YES;
}

#pragma mark - Emoji Picker, Voice Recording, Attach, Paste & Drag-Drop

- (void)_openEmojiPicker {
    if (self.isRecordingVoiceNote || !_emojiButton.window) return;
    __weak typeof(self) weakSelf = self;
    id<WANavigator> nav = self.navigator;
    NSArray<WAStickerItem *> *stickers = [nav respondsToSelector:@selector(stickersForPicker)] ? [nav stickersForPicker] : @[];
    BOOL canSendSticker = [nav respondsToSelector:@selector(sendSticker:replyTo:)];
    BOOL canCreateSticker = [nav respondsToSelector:@selector(createStickerFromFilePath:replyTo:)];
    BOOL canRemoveStickers = [nav respondsToSelector:@selector(removeStickers:)];
    [[WAEmojiPickerPopover sharedPicker] showRelativeToRect:_emojiButton.bounds
                                                     ofView:_emojiButton
                                              preferredEdge:NSRectEdgeMinY
                                                   stickers:stickers
                                                initialMode:-1
                                              onSelectEmoji:^(NSString *emoji) {
        [weakSelf _insertText:emoji atCaret:YES focus:YES];
    }
                                            onSelectSticker:canSendSticker ? ^(WAStickerItem *sticker) {
        WAComposerView *s = weakSelf;
        if (!s || !sticker) return;
        WAMessage *reply = s->_replyTarget;
        s.replyTarget = nil;
        if ([s.navigator respondsToSelector:@selector(sendSticker:replyTo:)]) {
            [s.navigator sendSticker:sticker replyTo:reply];
        }
    } : nil
                                           onToggleFavorite:^(WAStickerItem *sticker) {
        WAComposerView *s = weakSelf;
        if (s && [s.navigator respondsToSelector:@selector(toggleFavoriteSticker:)]) {
            [s.navigator toggleFavoriteSticker:sticker];
        }
    }
                                          onRequestDownload:^(WAStickerItem *sticker) {
        WAComposerView *s = weakSelf;
        if (s && [s.navigator respondsToSelector:@selector(requestDownloadSticker:)]) {
            [s.navigator requestDownloadSticker:sticker];
        }
    }
                                            onCreateSticker:canCreateSticker ? ^(NSString *filePath) {
        WAComposerView *s = weakSelf;
        if (!s || !filePath.length) return;
        WAMessage *reply = s->_replyTarget;
        s.replyTarget = nil;
        if ([s.navigator respondsToSelector:@selector(createStickerFromFilePath:replyTo:)]) {
            [s.navigator createStickerFromFilePath:filePath replyTo:reply];
        }
    } : nil
                                           onRemoveStickers:canRemoveStickers ? ^(NSArray<WAStickerItem *> *removed) {
        WAComposerView *s = weakSelf;
        if (s && removed.count && [s.navigator respondsToSelector:@selector(removeStickers:)]) {
            [s.navigator removeStickers:removed];
        }
    } : nil];
}

- (void)startVoiceNoteRecording {
    if (self.isRecordingVoiceNote) return;
    [self clearPendingAttachment];
    [self stopTypingPresence];
    if (_editingTarget) [self cancelEditing];
    if (!_recordBar) {
        _recordBar = [[WAComposerRecordBar alloc] initWithFrame:NSZeroRect];
        _recordBar.hidden = YES;
        __weak typeof(self) weakSelf = self;
        _recordBar.onFinished = ^(NSString *path, uint32_t sec, NSData *wf) {
            WAComposerView *s = weakSelf;
            if (!s) return;
            [s _updateSendButtonAndPlaceholder]; [s _recalculatePreferredHeightAndNotify:YES];
            if ([s.navigator respondsToSelector:@selector(sendPTTAudioAtPath:durationSec:waveform:)]) [s.navigator sendPTTAudioAtPath:path durationSec:sec waveform:wf];
        };
        _recordBar.onCancelled = ^{ WAComposerView *s = weakSelf; [s _updateSendButtonAndPlaceholder]; [s _recalculatePreferredHeightAndNotify:YES]; };
        _recordBar.onError = ^(NSString *e) { WAComposerView *s = weakSelf; [s _updateSendButtonAndPlaceholder]; [s _recalculatePreferredHeightAndNotify:YES]; };
        [_contentView addSubview:_recordBar];
    }
    NSString *dir = _recordingOutputDirectory.length ? _recordingOutputDirectory : [NSTemporaryDirectory() stringByAppendingPathComponent:@"wa-ptt"];
    NSError *err = nil;
    if ([_recordBar startRecordingToDirectory:dir error:&err]) [self _recalculatePreferredHeightAndNotify:YES];
}

- (void)cancelVoiceNoteRecording {
    if (!self.isRecordingVoiceNote) return;
    [_recordBar cancelRecording];
    [self _updateSendButtonAndPlaceholder];
    [self _recalculatePreferredHeightAndNotify:YES];
}

- (void)_dispatchAttachedFilePath:(NSString *)path {
    if (!path.length) return;
    if (self.onAttachFile) { self.onAttachFile(path); return; }
    NSString *cap = [self.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self.navigator sendMediaAtPath:path caption:cap.length ? cap : nil];
    if (self.text.length > 0 && !_editingTarget) [self clearInput];
}

- (void)_showAttachMenu {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Attach"];
    NSMenuItem *pv = [[NSMenuItem alloc] initWithTitle:@"Photo or Video" action:@selector(_attachPhotoVideoAction:) keyEquivalent:@""];
    pv.target = self; [menu addItem:pv];
    NSMenuItem *doc = [[NSMenuItem alloc] initWithTitle:@"Document" action:@selector(_attachDocumentAction:) keyEquivalent:@""];
    doc.target = self; [menu addItem:doc];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0.0, -4.0) inView:_attachButton];
}

- (void)_attachPhotoVideoAction:(id)sender { [self _openAttachPanelWithTitle:@"Attach Photo or Video"]; }
- (void)_attachDocumentAction:(id)sender { [self _openAttachPanelWithTitle:@"Attach Document"]; }
- (void)attachFileAction:(nullable id)sender { [self _openAttachPanelWithTitle:@"Attach Media or Document"]; }

- (void)_openAttachPanelWithTitle:(NSString *)title {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES; panel.canChooseDirectories = NO; panel.allowsMultipleSelection = NO;
    panel.prompt = @"Send"; panel.title = title;
    __weak typeof(self) weakSelf = self;
    void (^done)(NSModalResponse) = ^(NSModalResponse res) { WAComposerView *s = weakSelf; if (s && res == NSModalResponseOK) [s _dispatchAttachedFilePath:panel.URL.path]; };
    if (self.window) [panel beginSheetModalForWindow:self.window completionHandler:done];
    else [panel beginWithCompletionHandler:done];
}

- (BOOL)canHandleAttachmentPasteFromPasteboard:(NSPasteboard *)pasteboard {
    return WAComposerPasteboardHasAttachment(pasteboard);
}

- (BOOL)handlePasteFromPasteboard:(NSPasteboard *)pasteboard {
    if (!pasteboard) return NO;
    NSArray<NSString *> *filePaths = WAComposerReadableFilePathsFromPasteboard(pasteboard);
    if (filePaths.count == 1) {
        [self _stagePendingAttachmentAtPath:filePaths[0] ownedByComposer:NO isPastedImage:NO width:0 height:0];
        [self focusInput];
        return YES;
    }
    if (filePaths.count > 1) {
        for (NSString *p in filePaths) [self _dispatchAttachedFilePath:p];
        return YES;
    }

    NSString *outDir = _mediaOutputDirectory.length ? _mediaOutputDirectory : [NSTemporaryDirectory() stringByAppendingPathComponent:@"wa-sent"];
    int32_t imgW = 0, imgH = 0;
    NSString *savedPath = WAComposerWritePastedImageFromPasteboard(pasteboard, outDir, &imgW, &imgH);
    if (!savedPath.length) return NO;
    [self _stagePendingAttachmentAtPath:savedPath ownedByComposer:YES isPastedImage:YES width:imgW height:imgH];
    [self focusInput];
    return YES;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (WAComposerReadableFilePathsFromPasteboard(sender.draggingPasteboard).count > 0) { _dragHighlighted = YES; [self _updateSendButtonAndPlaceholder]; return NSDragOperationCopy; }
    return NSDragOperationNone;
}
- (void)draggingExited:(nullable id<NSDraggingInfo>)sender { _dragHighlighted = NO; [self _updateSendButtonAndPlaceholder]; }
- (void)draggingEnded:(id<NSDraggingInfo>)sender { _dragHighlighted = NO; [self _updateSendButtonAndPlaceholder]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    _dragHighlighted = NO; [self _updateSendButtonAndPlaceholder];
    NSArray<NSString *> *paths = WAComposerReadableFilePathsFromPasteboard(sender.draggingPasteboard);
    for (NSString *p in paths) [self _dispatchAttachedFilePath:p];
    return paths.count > 0;
}

#pragma mark - NSTextViewDelegate

- (void)textDidChange:(NSNotification *)notification { [self _handleTextChanged]; }

- (BOOL)textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    if (commandSelector == @selector(insertNewline:)) {
        NSEvent *ev = [NSApp currentEvent];
        if (ev && MCEffectiveModifiers(ev) == NSEventModifierFlagShift) {
            [textView insertNewlineIgnoringFieldEditor:nil];
            [self _recalculatePreferredHeightAndNotify:YES];
            return YES;
        }
        [self sendCurrentMessage];
        return YES;
    }
    if (commandSelector == @selector(cancelOperation:)) {
        if (_pendingAttachmentPath.length) { [self clearPendingAttachment]; return YES; }
        if (_editingTarget) { [self cancelEditing]; return YES; }
        if (_replyTarget) { self.replyTarget = nil; return YES; }
    }
    if (commandSelector == @selector(moveUp:) && [self _tryUpArrowQuickEdit]) {
        return YES;
    }
    return NO;
}

@end
