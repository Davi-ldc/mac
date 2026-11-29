// Native macOS WhatsApp Multi-Device pairing view (pure-CG QR code, 3s throttled focus auto-retry, phone linking).
#import "ui/pairing.h"

#import "ui/controls.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>
#include <time.h>

static const int64_t kWAPairingAutoRetryThrottleMs = 3000;

static int64_t WAPairingNowMonotonicMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
}

static void WAPairingDrawRoundedRect(CGContextRef ctx,
                                     CGRect rect,
                                     CGFloat radius,
                                     WAColorToken fill,
                                     BOOL drawBorder,
                                     WAColorToken border,
                                     CGFloat borderWidth) {
    if (rect.size.width <= 0.0 || rect.size.height <= 0.0) return;
    CGFloat r = MIN(radius, MIN(rect.size.width, rect.size.height) * 0.5);
    CGColorRef fillCG = WAColorCreateCG(fill);
    MCFillRoundedRect(ctx, rect, r, fillCG);
    CGColorRelease(fillCG);
    if (drawBorder && borderWidth > 0.0) {
        CGColorRef strokeCG = WAColorCreateCG(border);
        MCStrokeRoundedRect(ctx, rect, r, borderWidth, strokeCG);
        CGColorRelease(strokeCG);
    }
}

#pragma mark - WAPairingView

@interface WAPairingView () <NSTextFieldDelegate>
@end

@implementation WAPairingView {
    WAStore *_store;
    NSString *_lastQRString;
    WAQRMatrix *_qrMatrix;
    BOOL _showPhoneSection;
    int64_t _lastRetryMs;

    WAButton *_retryButton;
    WAButton *_togglePhoneButton;
    NSTextField *_phoneField;
    WAButton *_getCodeButton;
}

@synthesize qrMatrix = _qrMatrix;

- (BOOL)retryButtonVisible {
    return _retryButton != nil && !_retryButton.hidden;
}

- (BOOL)showingRetryButton {
    return self.retryButtonVisible;
}

- (void)triggerRetry {
    _lastRetryMs = WAPairingNowMonotonicMs();
    [self.navigator retryConnection];
}

- (void)autoRetryIfDisconnected {
    if (self.hidden || self.hiddenOrHasHiddenAncestor || !self.window) return;
    if (_qrMatrix != nil || _store.qrCode.length > 0) return;
    if (_store.connectionState != WAConnectionDisconnected &&
        _store.connectionState != WAConnectionStreamReplaced) {
        return;
    }
    if (_store.connectionState == WAConnectionDisconnected && !_store.statusMessage.length) {
        return;
    }
    int64_t now = WAPairingNowMonotonicMs();
    if (_lastRetryMs > 0 && (now - _lastRetryMs) < kWAPairingAutoRetryThrottleMs) return;
    [self triggerRetry];
}

- (instancetype)initWithFrame:(NSRect)frame
                        store:(WAStore *)store
                    navigator:(nullable id<WANavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _store = store;
    _navigator = navigator;
    _showPhoneSection = NO;
    _lastRetryMs = 0;

    __weak typeof(self) weakSelf = self;

    _retryButton = [[WAButton alloc] initWithFrame:NSZeroRect
                                             title:@"Retry Connection"
                                              icon:WAIconQR
                                           hasIcon:NO
                                             style:WAButtonStyleAccent];
    _retryButton.onPress = ^{
        [weakSelf triggerRetry];
    };
    _retryButton.hidden = YES;
    [self addSubview:_retryButton];

    _togglePhoneButton = [[WAButton alloc] initWithFrame:NSZeroRect
                                                   title:@"Link with phone number"
                                                    icon:WAIconPhone
                                                 hasIcon:YES
                                                   style:WAButtonStylePlain];
    _togglePhoneButton.onPress = ^{
        WAPairingView *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_showPhoneSection = !strongSelf->_showPhoneSection;
        strongSelf->_togglePhoneButton.title = strongSelf->_showPhoneSection
            ? @"Hide phone number linking"
            : @"Link with phone number";
        [strongSelf layoutSubcomponents];
        [strongSelf setNeedsDisplay:YES];
        if (strongSelf->_showPhoneSection) {
            [strongSelf.window makeFirstResponder:strongSelf->_phoneField];
        }
    };
    [self addSubview:_togglePhoneButton];

    _phoneField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    _phoneField.placeholderString = @"+1 555 123 4567";
    _phoneField.font = [NSFont monospacedDigitSystemFontOfSize:13.5 weight:NSFontWeightRegular];
    _phoneField.bezeled = YES;
    _phoneField.bezelStyle = NSTextFieldRoundedBezel;
    _phoneField.focusRingType = NSFocusRingTypeDefault;
    _phoneField.delegate = self;
    _phoneField.target = self;
    _phoneField.action = @selector(submitPhonePairing:);
    _phoneField.hidden = YES;
    [self addSubview:_phoneField];

    _getCodeButton = [[WAButton alloc] initWithFrame:NSZeroRect
                                               title:@"Get Code"
                                                icon:WAIconForward
                                             hasIcon:NO
                                               style:WAButtonStyleAccent];
    _getCodeButton.onPress = ^{
        [weakSelf submitPhonePairing:nil];
    };
    _getCodeButton.hidden = YES;
    [self addSubview:_getCodeButton];

    [_store addObserver:self];

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self
           selector:@selector(handleFocusNotification:)
               name:NSApplicationDidBecomeActiveNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleFocusNotification:)
               name:NSWindowDidBecomeKeyNotification
             object:nil];

    [self refreshFromStore];
    [self layoutSubcomponents];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_store removeObserver:self];
}

- (void)handleFocusNotification:(NSNotification *)note {
    if (note.object && [note.object isKindOfClass:[NSWindow class]] && note.object != self.window) {
        return;
    }
    [self autoRetryIfDisconnected];
}

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)isOpaque {
    return YES;
}

typedef struct {
    CGRect card;
    CGRect logoRect;
    CGRect titleRect;
    CGRect stepsRect;
    CGRect qrFrame;
    CGRect toggleRect;
    CGRect phoneFieldRect;
    CGRect getCodeRect;
    CGRect codePillRect;
    CGRect statusRect;
    BOOL phoneVisible;
    BOOL hasPairCode;
} WAPairingLayout;

- (WAPairingLayout)computeLayoutForBounds:(CGRect)bounds {
    WAPairingLayout L;
    memset(&L, 0, sizeof(L));

    BOOL hasPairCode = (_store.pairCode.length > 0);
    BOOL phoneVisible = _showPhoneSection || hasPairCode;
    L.hasPairCode = hasPairCode;
    L.phoneVisible = phoneVisible;

    CGFloat availW = MAX(320.0, bounds.size.width - 36.0);
    CGFloat cardW = MIN(460.0, availW);
    CGFloat maxCardH = MAX(380.0, bounds.size.height - 32.0);
    BOOL compact = (bounds.size.height < 580.0) || (phoneVisible && hasPairCode && bounds.size.height < 640.0);

    CGFloat topPad = compact ? 14.0 : 22.0;
    CGFloat logoSize = compact ? 38.0 : 46.0;
    CGFloat titleGap = compact ? 8.0 : 12.0;
    CGFloat titleH = 22.0;
    CGFloat stepsGap = compact ? 4.0 : 6.0;
    CGFloat stepsH = 34.0;
    CGFloat qrGap = compact ? 8.0 : 12.0;
    CGFloat toggleGap = compact ? 8.0 : 12.0;
    CGFloat toggleH = 26.0;
    CGFloat phoneGap = compact ? 6.0 : 10.0;
    CGFloat phoneH = 30.0;
    CGFloat codeGap = compact ? 6.0 : 10.0;
    CGFloat codeH = compact ? 42.0 : 48.0;
    CGFloat statusGap = compact ? 6.0 : 10.0;
    CGFloat statusH = 28.0;
    CGFloat bottomPad = compact ? 10.0 : 14.0;

    CGFloat fixedH = topPad + logoSize + titleGap + titleH + stepsGap + stepsH + qrGap +
                     toggleGap + toggleH +
                     (phoneVisible ? (phoneGap + phoneH) : 0.0) +
                     (hasPairCode ? (codeGap + codeH) : 0.0) +
                     statusGap + statusH + bottomPad;

    CGFloat desiredQR = 220.0;
    if (phoneVisible && hasPairCode) {
        desiredQR = compact ? 160.0 : 184.0;
    } else if (phoneVisible && compact) {
        desiredQR = 184.0;
    }
    CGFloat maxQRByHeight = MAX(148.0, floor(maxCardH - fixedH));
    CGFloat maxQRByWidth = MAX(148.0, floor(cardW - 64.0));
    CGFloat qrSize = MAX(148.0, MIN(desiredQR, MIN(maxQRByHeight, maxQRByWidth)));

    CGFloat cardH = MIN(maxCardH, fixedH + qrSize);
    CGFloat cardX = floor((bounds.size.width - cardW) * 0.5);
    CGFloat cardY = floor(MAX(16.0, (bounds.size.height - cardH) * 0.5));
    L.card = CGRectMake(cardX, cardY, cardW, cardH);

    CGFloat y = cardY + topPad;
    L.logoRect = CGRectMake(floor(CGRectGetMidX(L.card) - logoSize * 0.5), y, logoSize, logoSize);
    y = CGRectGetMaxY(L.logoRect) + titleGap;

    L.titleRect = CGRectMake(cardX + 20.0, y, cardW - 40.0, titleH);
    y = CGRectGetMaxY(L.titleRect) + stepsGap;

    L.stepsRect = CGRectMake(cardX + 28.0, y, cardW - 56.0, stepsH);
    y = CGRectGetMaxY(L.stepsRect) + qrGap;

    L.qrFrame = CGRectMake(floor(CGRectGetMidX(L.card) - qrSize * 0.5), y, qrSize, qrSize);
    y = CGRectGetMaxY(L.qrFrame) + toggleGap;

    CGFloat toggleW = MIN(cardW - 40.0, MAX(190.0, [_togglePhoneButton preferredWidth]));
    L.toggleRect = CGRectMake(floor(CGRectGetMidX(L.card) - toggleW * 0.5), y, toggleW, toggleH);
    y = CGRectGetMaxY(L.toggleRect);

    if (phoneVisible) {
        y += phoneGap;
        CGFloat sidePad = (cardW < 380.0) ? 20.0 : 36.0;
        CGFloat innerX = cardX + sidePad;
        CGFloat innerW = cardW - sidePad * 2.0;
        CGFloat btnW = 90.0;
        CGFloat fieldW = MAX(120.0, innerW - btnW - 10.0);
        L.phoneFieldRect = CGRectMake(innerX, y, fieldW, phoneH);
        L.getCodeRect = CGRectMake(innerX + fieldW + 10.0, y, btnW, phoneH);
        y = CGRectGetMaxY(L.phoneFieldRect);
    }

    if (hasPairCode) {
        y += codeGap;
        CGFloat codeSide = (cardW < 380.0) ? 28.0 : 56.0;
        L.codePillRect = CGRectMake(cardX + codeSide, y, cardW - codeSide * 2.0, codeH);
        y = CGRectGetMaxY(L.codePillRect);
    }

    CGFloat statusY = MAX(y + statusGap, CGRectGetMaxY(L.card) - bottomPad - statusH);
    L.statusRect = CGRectMake(cardX + 20.0, statusY, cardW - 40.0, statusH);
    return L;
}

- (void)layout {
    [super layout];
    [self layoutSubcomponents];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self layoutSubcomponents];
}

- (BOOL)shouldShowRetryControl {
    if (_qrMatrix != nil) return NO;
    WAConnectionState st = _store.connectionState;
    if (st == WAConnectionLoggedOut || st == WAConnectionStreamReplaced) return YES;
    if (st == WAConnectionDisconnected) {
        return _store.statusMessage.length > 0;
    }
    return NO;
}

- (void)layoutSubcomponents {
    WAPairingLayout L = [self computeLayoutForBounds:self.bounds];
    BOOL showRetry = [self shouldShowRetryControl];
    _retryButton.hidden = !showRetry;
    if (showRetry) {
        BOOL isTimeout = [_store.statusMessage isEqualToString:@"qr_timeout"];
        _retryButton.title = isTimeout ? @"Refresh QR" : @"Retry Connection";
        CGFloat btnW = MIN(L.qrFrame.size.width - 24.0, MAX(112.0, [_retryButton preferredWidth] + 10.0));
        CGFloat btnH = 28.0;
        _retryButton.frame = CGRectMake(floor(CGRectGetMidX(L.qrFrame) - btnW * 0.5),
                                        floor(CGRectGetMidY(L.qrFrame) + 26.0),
                                        btnW, btnH);
    }
    _togglePhoneButton.frame = L.toggleRect;
    _phoneField.hidden = !L.phoneVisible;
    _getCodeButton.hidden = !L.phoneVisible;
    if (L.phoneVisible) {
        _phoneField.frame = L.phoneFieldRect;
        _getCodeButton.frame = L.getCodeRect;
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (pt.y <= 44.0 && self.window) {
        if (event.clickCount == 2) {
            NSString *action = [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
            if ([action isEqualToString:@"Minimize"]) {
                [self.window performMiniaturize:self];
            } else if (![action isEqualToString:@"None"]) {
                [self.window performZoom:self];
            }
            return;
        }
        [self.window performWindowDragWithEvent:event];
        return;
    }
    [super mouseDown:event];
}

- (void)submitPhonePairing:(nullable id)sender {
    NSString *raw = [_phoneField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!raw.length) return;
    [self.navigator requestPairPhone:raw];
}

- (void)refreshFromStore {
    NSString *qr = _store.qrCode;
    if (![qr isEqualToString:_lastQRString]) {
        _lastQRString = [qr copy];
        _qrMatrix = qr.length ? [WAQRMatrix encodeString:qr] : nil;
    }
    if (_store.pairCode.length > 0 && !_showPhoneSection) {
        _showPhoneSection = YES;
        _togglePhoneButton.title = @"Hide phone number linking";
    }
    [self layoutSubcomponents];
    [self setNeedsDisplay:YES];
}

- (void)storeChanged:(WAChange *)change {
    if (!change || change.isEmpty) return;
    if (change.connectionChanged) {
        [self refreshFromStore];
    }
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
    [_retryButton setNeedsDisplay:YES];
    [_togglePhoneButton setNeedsDisplay:YES];
    [_getCodeButton setNeedsDisplay:YES];
}

- (void)drawWhatsAppMarkInContext:(CGContextRef)ctx rect:(CGRect)rect {
    CGColorRef greenCG = WAColorCreateCG(WAThemeAccentToken());

    CGContextSaveGState(ctx);
    CGContextSetFillColorWithColor(ctx, greenCG);
    CGContextFillEllipseInRect(ctx, rect);

    // Subtle classic chat-bubble tail at bottom-left
    CGContextBeginPath(ctx);
    CGFloat cx = CGRectGetMinX(rect);
    CGFloat by = CGRectGetMaxY(rect);
    CGContextMoveToPoint(ctx, cx + rect.size.width * 0.16, by - rect.size.height * 0.22);
    CGContextAddLineToPoint(ctx, cx + 1.0, by - 1.0);
    CGContextAddLineToPoint(ctx, cx + rect.size.width * 0.34, by - rect.size.height * 0.08);
    CGContextClosePath(ctx);
    CGContextFillPath(ctx);
    CGContextRestoreGState(ctx);
    CGColorRelease(greenCG);

    CGColorRef whiteCG = WAColorCreateCG(WAColorHex(0xFFFFFF, 1.0));
    WADrawIcon(ctx, WAIconPhone, CGRectInset(rect, rect.size.width * 0.24, rect.size.height * 0.24), whiteCG);
    CGColorRelease(whiteCG);
}

- (NSString *)statusCaptionText {
    NSString *raw = _store.statusMessage;
    if (raw.length > 0) {
        if ([raw isEqualToString:@"qr_timeout"]) {
            return @"QR code expired — click Refresh QR to generate a new code";
        }
        if ([raw isEqualToString:@"qr_client_outdated"]) {
            return @"WhatsApp protocol version outdated — update wa-core";
        }
        if ([raw hasPrefix:@"connect for qr:"] || [raw hasPrefix:@"connect:"] || [raw hasPrefix:@"reconnect:"]) {
            return @"Unable to reach WhatsApp — retrying automatically";
        }
        return raw;
    }
    switch (_store.connectionState) {
        case WAConnectionDisconnected:
            return @"Disconnected — starting WhatsApp helper…";
        case WAConnectionConnecting:
            return @"Connecting to WhatsApp…";
        case WAConnectionQR:
            return _qrMatrix ? @"Scan QR code with WhatsApp on your phone" : @"Generating QR code…";
        case WAConnectionConnected:
            return @"Connected — syncing conversations…";
        case WAConnectionLoggedOut:
            return @"Logged out — scan a new QR code to link";
        case WAConnectionStreamReplaced:
            return @"Session replaced on another device — click Retry Connection";
    }
    return @"Waiting for WhatsApp…";
}

- (NSString *)qrPlaceholderHeading {
    if (_store.connectionState == WAConnectionConnecting) return @"Connecting…";
    if (_store.connectionState == WAConnectionQR) return @"Generating QR code…";
    if (_store.connectionState == WAConnectionConnected) return @"Syncing chats…";
    if (_store.connectionState == WAConnectionLoggedOut) return @"Session logged out";
    if (_store.connectionState == WAConnectionStreamReplaced) return @"Session replaced";
    if ([_store.statusMessage isEqualToString:@"qr_timeout"]) return @"QR code expired";
    if (_store.statusMessage.length > 0) return @"Couldn’t connect";
    return @"Connecting…";
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *palette = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    const WALayoutMetrics *metrics = WAThemeMetrics();
    WATextMeasureEngine *textEngine = [WATextMeasureEngine sharedEngine];
    CGRect bounds = self.bounds;

    // Backdrop
    CGColorRef bgCG = WAColorCreateCG(palette->bgWindow);
    CGContextSetFillColorWithColor(ctx, bgCG);
    CGContextFillRect(ctx, CGRectIntersection(dirtyRect, bounds));
    CGColorRelease(bgCG);

    // Centered elevated onboarding card
    WAPairingLayout L = [self computeLayoutForBounds:bounds];
    WAPairingDrawRoundedRect(ctx, L.card, 18.0, palette->bgElevated, YES, palette->separator, 1.0);

    // Brand mark
    [self drawWhatsAppMarkInContext:ctx rect:L.logoRect];

    CGColorRef primaryCG = WAColorCreateCG(palette->textPrimary);
    CGColorRef secondaryCG = WAColorCreateCG(palette->textSecondary);

    // Title
    [textEngine drawSingleLineText:@"Link WhatsApp Native"
                         inContext:ctx
                              rect:L.titleRect
                             style:typo->title
                             color:primaryCG
                         alignment:NSTextAlignmentCenter];

    // Clear 3-step instructions
    NSString *steps = @"Open WhatsApp on your phone → Linked Devices → Link a Device";
    [textEngine drawWrappedText:steps
                      inContext:ctx
                           rect:L.stepsRect
                          style:typo->preview
                         italic:NO
                      alignment:NSTextAlignmentCenter
                          color:secondaryCG];

    // Responsive white rounded QR frame
    CGRect qrFrame = L.qrFrame;
    WAPairingDrawRoundedRect(ctx, qrFrame, metrics->bubbleRadius, WAColorHex(0xFFFFFF, 1.0), YES, palette->separator, 1.0);

    if (_qrMatrix) {
        CGColorRef darkMod = WAColorCreateCG(WAColorHex(0x111B21, 1.0));
        CGColorRef lightMod = WAColorCreateCG(WAColorHex(0xFFFFFF, 1.0));
        WADrawQRMatrix(ctx, _qrMatrix, CGRectInset(qrFrame, 10.0, 10.0), darkMod, lightMod);
        CGColorRelease(darkMod);
        CGColorRelease(lightMod);
    } else {
        BOOL showRetry = [self shouldShowRetryControl];
        CGFloat iconOffsetY = showRetry ? -42.0 : -30.0;
        CGRect qrIconRect = CGRectMake(floor(CGRectGetMidX(qrFrame) - 20.0),
                                       floor(CGRectGetMidY(qrFrame) + iconOffsetY),
                                       40.0, 40.0);
        CGColorRef qrMuted = WAColorCreateCG(WAColorHex(0x8696A0, 1.0));
        WADrawIcon(ctx, showRetry ? WAIconAlert : WAIconQR, qrIconRect, qrMuted);
        [textEngine drawSingleLineText:[self qrPlaceholderHeading]
                             inContext:ctx
                                  rect:CGRectMake(qrFrame.origin.x + 12.0, CGRectGetMaxY(qrIconRect) + 8.0, qrFrame.size.width - 24.0, 16.0)
                                 style:typo->preview
                                 color:qrMuted
                             alignment:NSTextAlignmentCenter];
        CGColorRelease(qrMuted);
    }

    // Large monospaced pairing code display when received
    if (L.hasPairCode) {
        CGRect codePill = L.codePillRect;
        WAPairingDrawRoundedRect(ctx, codePill, 10.0, palette->bgSearchPill, YES, palette->accent, 1.25);

        CGFloat fontSize = (codePill.size.height < 46.0) ? 21.0 : 24.0;
        NSFont *monoFont = [NSFont monospacedSystemFontOfSize:fontSize weight:NSFontWeightBold];
        NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
        para.alignment = NSTextAlignmentCenter;
        NSDictionary *attrs = @{
            NSFontAttributeName: monoFont,
            NSForegroundColorAttributeName: MCColorFromHex(palette->textPrimary.hex, palette->textPrimary.a),
            NSKernAttributeName: @(3.0),
            NSParagraphStyleAttributeName: para,
        };
        CGFloat textH = fontSize + 6.0;
        [_store.pairCode drawInRect:CGRectMake(codePill.origin.x,
                                               codePill.origin.y + floor((codePill.size.height - textH) * 0.5),
                                               codePill.size.width,
                                               textH)
                     withAttributes:attrs];
    }

    // Live connection status / error text at bottom of card (wrapped and centered up to 2 lines)
    NSString *status = [self statusCaptionText];
    BOOL isError = (_store.connectionState == WAConnectionLoggedOut ||
                    _store.connectionState == WAConnectionStreamReplaced ||
                    [self shouldShowRetryControl]);
    CGColorRef statusCG = WAColorCreateCG(isError ? palette->textError : palette->textMuted);
    [textEngine drawWrappedText:status
                      inContext:ctx
                           rect:L.statusRect
                          style:typo->messageMeta
                         italic:NO
                      alignment:NSTextAlignmentCenter
                          color:statusCG];
    CGColorRelease(statusCG);

    CGColorRelease(primaryCG);
    CGColorRelease(secondaryCG);
}

@end
