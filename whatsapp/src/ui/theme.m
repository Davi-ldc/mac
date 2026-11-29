// Authentic WhatsApp dark/light palettes, typography scale, and reconciled layout metrics.
#import "ui/theme.h"

WAColorToken WAColorHex(uint32_t rgbHex, CGFloat alpha) {
    CGFloat r = (CGFloat)((rgbHex >> 16) & 0xFF) / 255.0;
    CGFloat g = (CGFloat)((rgbHex >> 8) & 0xFF) / 255.0;
    CGFloat b = (CGFloat)(rgbHex & 0xFF) / 255.0;
    return (WAColorToken){r, g, b, alpha, rgbHex & 0xFFFFFFu};
}

CGColorRef WAColorCreateCG(WAColorToken token) {
    static CGColorSpaceRef sRGB = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sRGB = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    });
    CGFloat components[4] = {token.r, token.g, token.b, token.a};
    return CGColorCreate(sRGB, components);
}

WAColorToken WAThemeAccentToken(void) {
    return WAColorHex(0x25D366, 1.0);
}

const WAColorPalette *WAThemeDarkPalette(void) {
    static WAColorPalette palette;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        palette.accent = WAColorHex(0x25D366, 1.0);
        palette.accentHover = WAColorHex(0x2EE371, 1.0);
        palette.accentPressed = WAColorHex(0x1DB954, 1.0);
        palette.accentSubtle = WAColorHex(0x25D366, 0.18);
        palette.unreadBadge = WAColorHex(0x25D366, 1.0);
        palette.unreadBadgeMuted = WAColorHex(0x667781, 1.0);
        palette.readTick = WAColorHex(0x53BDEB, 1.0);
        palette.sentTick = WAColorHex(0x8696A0, 1.0);
        palette.statusWarning = WAColorHex(0xF59E0B, 1.0);
        palette.statusPillWarningBg = WAColorHex(0xF59E0B, 0.18);
        palette.statusPillErrorBg = WAColorHex(0xF15C6D, 0.18);

        palette.bgWindow = WAColorHex(0x0A0A0A, 1.0);
        palette.bgSidebar = WAColorHex(0x232323, 1.0);
        palette.bgSidebarSelected = WAColorHex(0x343434, 1.0);
        palette.bgSidebarHover = WAColorHex(0x2C2C2C, 1.0);
        palette.bgHeader = WAColorHex(0x161616, 0.94);
        palette.bgChatCanvas = WAColorHex(0x0A0A0A, 1.0);
        palette.bgBubbleOutgoing = WAColorHex(0x2B5241, 1.0);
        palette.bgBubbleIncoming = WAColorHex(0x2B2D2E, 1.0);
        palette.bgBubbleSystem = WAColorHex(0x181919, 0.96);
        palette.bgDatePill = WAColorHex(0x181919, 0.96);
        palette.bgReplyStripeOutgoing = WAColorHex(0x25D366, 1.0);
        palette.bgReplyStripeIncoming = WAColorHex(0x53BDEB, 1.0);
        palette.bgReplySurface = WAColorHex(0x000000, 0.22);
        palette.bgReactionPill = WAColorHex(0x262829, 1.0);
        palette.bgSearchPill = WAColorHex(0x333333, 1.0);
        palette.bgElevated = WAColorHex(0x282A2B, 1.0);
        palette.bgRail = WAColorHex(0x1C1C1C, 1.0);
        palette.bgRailActive = WAColorHex(0x383838, 1.0);
        palette.bgHoverAction = WAColorHex(0x313334, 1.0);
        palette.bgDestructive = WAColorHex(0xF15C6D, 1.0);
        palette.separator = WAColorHex(0x2F3030, 1.0);
        palette.bubbleBorder = WAColorHex(0xFFFFFF, 0.06);
        palette.focusRing = WAColorHex(0x25D366, 0.55);

        palette.textPrimary = WAColorHex(0xECEFEF, 1.0);
        palette.textSecondary = WAColorHex(0xA6ACAF, 1.0);
        palette.textMuted = WAColorHex(0x848B8F, 1.0);
        palette.textBubbleMeta = WAColorHex(0xFFFFFF, 0.62);
        palette.textOnAccent = WAColorHex(0x0B141A, 1.0);
        palette.textLink = WAColorHex(0x53BDEB, 1.0);
        palette.textError = WAColorHex(0xF15C6D, 1.0);
        palette.textOnline = WAColorHex(0x25D366, 1.0);
    });
    return &palette;
}

const WAColorPalette *WAThemeLightPalette(void) {
    static WAColorPalette palette;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        palette.accent = WAColorHex(0x25D366, 1.0);
        palette.accentHover = WAColorHex(0x2EE371, 1.0);
        palette.accentPressed = WAColorHex(0x1DB954, 1.0);
        palette.accentSubtle = WAColorHex(0x25D366, 0.14);
        palette.unreadBadge = WAColorHex(0x25D366, 1.0);
        palette.unreadBadgeMuted = WAColorHex(0xA3B1B9, 1.0);
        palette.readTick = WAColorHex(0x53BDEB, 1.0);
        palette.sentTick = WAColorHex(0x667781, 1.0);
        palette.statusWarning = WAColorHex(0xF59E0B, 1.0);
        palette.statusPillWarningBg = WAColorHex(0xF59E0B, 0.16);
        palette.statusPillErrorBg = WAColorHex(0xF15C6D, 0.14);

        palette.bgWindow = WAColorHex(0xFFFFFF, 1.0);
        palette.bgSidebar = WAColorHex(0xFFFFFF, 1.0);
        palette.bgSidebarSelected = WAColorHex(0xF0F2F5, 1.0);
        palette.bgSidebarHover = WAColorHex(0xF5F6F6, 1.0);
        palette.bgHeader = WAColorHex(0xF5F6F6, 1.0);
        palette.bgChatCanvas = WAColorHex(0xEFEAE2, 1.0);
        palette.bgBubbleOutgoing = WAColorHex(0xD9FDD3, 1.0);
        palette.bgBubbleIncoming = WAColorHex(0xFFFFFF, 1.0);
        palette.bgBubbleSystem = WAColorHex(0xFFFFFF, 0.94);
        palette.bgDatePill = WAColorHex(0xFFFFFF, 0.94);
        palette.bgReplyStripeOutgoing = WAColorHex(0x00A884, 1.0);
        palette.bgReplyStripeIncoming = WAColorHex(0x027EB5, 1.0);
        palette.bgReplySurface = WAColorHex(0x000000, 0.05);
        palette.bgReactionPill = WAColorHex(0xFFFFFF, 1.0);
        palette.bgSearchPill = WAColorHex(0xF0F2F5, 1.0);
        palette.bgElevated = WAColorHex(0xFFFFFF, 1.0);
        palette.bgRail = WAColorHex(0xF0F2F5, 1.0);
        palette.bgRailActive = WAColorHex(0xE4E6E8, 1.0);
        palette.bgHoverAction = WAColorHex(0xFFFFFF, 1.0);
        palette.bgDestructive = WAColorHex(0xD93025, 1.0);
        palette.separator = WAColorHex(0x000000, 0.09);
        palette.bubbleBorder = WAColorHex(0x000000, 0.06);
        palette.focusRing = WAColorHex(0x25D366, 0.50);

        palette.textPrimary = WAColorHex(0x111B21, 1.0);
        palette.textSecondary = WAColorHex(0x667781, 1.0);
        palette.textMuted = WAColorHex(0x8696A0, 1.0);
        palette.textBubbleMeta = WAColorHex(0x667781, 1.0);
        palette.textOnAccent = WAColorHex(0xFFFFFF, 1.0);
        palette.textLink = WAColorHex(0x027EB5, 1.0);
        palette.textError = WAColorHex(0xEA0038, 1.0);
        palette.textOnline = WAColorHex(0x00A884, 1.0);
    });
    return &palette;
}

const WAColorPalette *WAThemePaletteForDark(BOOL isDark) {
    return isDark ? WAThemeDarkPalette() : WAThemeLightPalette();
}

const WATypographyScale *WAThemeTypography(void) {
    static const WATypographyScale scale = {
        .title          = {17.0, 0.30, 22.0, -0.2, NO},
        .headerTitle    = {14.5, 0.40, 19.0, -0.1, NO},
        .headerSubtitle = {12.0, 0.00, 15.0,  0.0, NO},
        .chatName       = {14.0, 0.30, 19.0, -0.1, NO},
        .messageBody    = {13.5, 0.00, 18.5,  0.0, NO},
        .messageMeta    = {11.0, 0.00, 14.0,  0.0, YES},
        .preview        = {12.5, 0.00, 17.0,  0.0, NO},
        .sectionHeader  = {11.0, 0.30, 14.0,  0.2, NO},
        .pill           = {11.0, 0.23, 14.0,  0.0, NO},
        .senderName     = {12.5, 0.30, 16.0,  0.0, NO},
        .timestamp      = {11.5, 0.00, 15.0,  0.0, YES},
        .searchField    = {13.0, 0.00, 17.0,  0.0, NO},
        .keyCap         = {11.5, 0.23, 14.0,  0.0, YES},
    };
    return &scale;
}

const WALayoutMetrics *WAThemeMetrics(void) {
    static const WALayoutMetrics metrics = {
        .minSidebarWidth = 240.0,
        .sidebarWidth = 310.0,
        .maxSidebarWidth = 420.0,

        .headerHeight = 56.0,
        .chatRowHeight = 70.0,
        .searchHitRowHeight = 58.0,
        .sectionHeaderHeight = 28.0,

        .avatarSize = 48.0,
        .headerAvatarSize = 36.0,
        .avatarDecodePx = 88,

        .composerMinHeight = 46.0,
        .composerMaxHeight = 184.0,

        .bubbleMaxWidthRatio = 0.68,
        .bubbleMinWidth = 72.0,
        .bubbleRadius = 12.0,
        .bubblePaddingH = 10.0,
        .bubblePaddingV = 7.0,
        .bubbleRowSpacing = 10.0,
        .bubbleGroupedSpacing = 3.0,
        .railWidth = 204.0,
        .inspectorWidth = 310.0,
    };
    return &metrics;
}

WAColorToken WAAvatarColorForJID(NSString *jid) {
    static const uint32_t kPalette[] = {
        0x00A884, // teal green
        0x53BDEB, // sky blue
        0xE542A3, // magenta
        0xF59E0B, // amber
        0x8B5CF6, // violet
        0xEF4444, // coral red
        0x10B981, // emerald
        0x3B82F6, // cobalt
        0xEC4899, // rose
        0x14B8A6, // cyan teal
    };
    static const size_t kCount = sizeof(kPalette) / sizeof(kPalette[0]);
    if (!jid.length) return WAColorHex(kPalette[0], 1.0);
    // FNV-1a 32-bit hash over UTF-8 bytes for stable cross-launch coloring.
    uint32_t h = 2166136261u;
    const char *s = jid.UTF8String;
    if (s) {
        while (*s) {
            h ^= (uint8_t)(*s++);
            h *= 16777619u;
        }
    }
    return WAColorHex(kPalette[h % kCount], 1.0);
}
