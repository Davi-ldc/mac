// Pure C/CoreGraphics WhatsApp design tokens (colors, typography, reconciled layout metrics).
// Zero AppKit imports: safe for render, layout, and headless tests alike.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    CGFloat r;
    CGFloat g;
    CGFloat b;
    CGFloat a;
    uint32_t hex; // 0xRRGGBB
} WAColorToken;

typedef struct {
    CGFloat size;
    CGFloat weight; // Matches NSFontWeight scale (-0.4..+0.62)
    CGFloat lineHeight;
    CGFloat tracking;
    BOOL monospacedDigits;
} WATextStyle;

typedef struct {
    // Brand & status accents (WhatsApp green #25D366 + read-tick blue #53BDEB)
    WAColorToken accent;
    WAColorToken accentHover;
    WAColorToken accentPressed;
    WAColorToken accentSubtle;
    WAColorToken unreadBadge;
    WAColorToken unreadBadgeMuted;
    WAColorToken readTick;
    WAColorToken sentTick;
    WAColorToken statusWarning;
    WAColorToken statusPillWarningBg;
    WAColorToken statusPillErrorBg;

    // Window, sidebar, header, and timeline surfaces
    WAColorToken bgWindow;
    WAColorToken bgSidebar;
    WAColorToken bgSidebarSelected;
    WAColorToken bgSidebarHover;
    WAColorToken bgHeader;
    WAColorToken bgChatCanvas;
    WAColorToken bgBubbleOutgoing;
    WAColorToken bgBubbleIncoming;
    WAColorToken bgBubbleSystem;
    WAColorToken bgDatePill;
    WAColorToken bgReplyStripeOutgoing;
    WAColorToken bgReplyStripeIncoming;
    WAColorToken bgReplySurface;
    WAColorToken bgReactionPill;
    WAColorToken bgSearchPill;
    WAColorToken bgElevated;
    WAColorToken bgRail;
    WAColorToken bgRailActive;
    WAColorToken bgHoverAction;
    WAColorToken bgDestructive;
    WAColorToken separator;
    WAColorToken bubbleBorder;
    WAColorToken focusRing;

    // Text hierarchy
    WAColorToken textPrimary;
    WAColorToken textSecondary;
    WAColorToken textMuted;
    WAColorToken textBubbleMeta;
    WAColorToken textOnAccent;
    WAColorToken textLink;
    WAColorToken textError;
    WAColorToken textOnline;
} WAColorPalette;

typedef struct {
    WATextStyle title;
    WATextStyle headerTitle;
    WATextStyle headerSubtitle;
    WATextStyle chatName;
    WATextStyle messageBody;
    WATextStyle messageMeta;
    WATextStyle preview;
    WATextStyle sectionHeader;
    WATextStyle pill;
    WATextStyle senderName;
    WATextStyle timestamp;
    WATextStyle searchField;
    WATextStyle keyCap;
} WATypographyScale;

typedef struct {
    CGFloat minSidebarWidth;
    CGFloat sidebarWidth;
    CGFloat maxSidebarWidth;

    CGFloat headerHeight;
    CGFloat chatRowHeight;
    CGFloat searchHitRowHeight;
    CGFloat sectionHeaderHeight;

    CGFloat avatarSize;
    CGFloat headerAvatarSize;
    NSUInteger avatarDecodePx;

    CGFloat composerMinHeight;
    CGFloat composerMaxHeight;

    CGFloat bubbleMaxWidthRatio;
    CGFloat bubbleMinWidth;
    CGFloat bubbleRadius;
    CGFloat bubblePaddingH;
    CGFloat bubblePaddingV;
    CGFloat bubbleRowSpacing;
    CGFloat bubbleGroupedSpacing;
    CGFloat railWidth;
    CGFloat inspectorWidth;
} WALayoutMetrics;

/// Constructs a color token from 0xRRGGBB and alpha (0..1).
WAColorToken WAColorHex(uint32_t rgbHex, CGFloat alpha);

/// Creates an sRGB CGColorRef for CoreGraphics/CoreText drawing. Caller releases with CGColorRelease.
CGColorRef WAColorCreateCG(WAColorToken token) CF_RETURNS_RETAINED;

/// WhatsApp primary green accent (#25D366).
WAColorToken WAThemeAccentToken(void);

/// Authentic WhatsApp macOS Dark palette.
const WAColorPalette *WAThemeDarkPalette(void);

/// Authentic WhatsApp macOS Light palette.
const WAColorPalette *WAThemeLightPalette(void);

/// Returns dark or light palette based on appearance flag.
const WAColorPalette *WAThemePaletteForDark(BOOL isDark);

/// Canonical WhatsApp macOS typography scale.
const WATypographyScale *WAThemeTypography(void);

/// Reconciled WhatsApp macOS layout metrics.
const WALayoutMetrics *WAThemeMetrics(void);

/// Deterministic readable contact/sender accent color derived from a JID hash.
WAColorToken WAAvatarColorForJID(NSString * _Nullable jid);

NS_ASSUME_NONNULL_END
