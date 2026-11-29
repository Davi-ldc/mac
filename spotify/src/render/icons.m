// Semantic Light/Dark colors, Liquid Glass container helper, typography, and artwork rendering.
#import "render/icons_internal.h"

#import "mc_view.h"

#import <math.h>

#pragma mark - Semantic macOS Colors

NSColor *SPAccentColor(void) {
    static NSColor *c = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        c = [NSColor colorWithSRGBRed:0x1D / 255.0 green:0xB9 / 255.0 blue:0x54 / 255.0 alpha:1.0];
    });
    return c;
}

NSColor *SPAccentHoverColor(void) {
    static NSColor *c = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        c = [NSColor colorWithSRGBRed:0x1E / 255.0 green:0xD7 / 255.0 blue:0x60 / 255.0 alpha:1.0];
    });
    return c;
}

NSColor *SPAccentPressedColor(void) {
    static NSColor *c = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        c = [NSColor colorWithSRGBRed:0x16 / 255.0 green:0x9C / 255.0 blue:0x46 / 255.0 alpha:1.0];
    });
    return c;
}

NSColor *SPOnAccentColor(void) {
    static NSColor *c = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        c = [NSColor colorWithSRGBRed:0.0 green:0.0 blue:0.0 alpha:1.0];
    });
    return c;
}

// Spotifly is stock SwiftUI: every surface is the system's own, in either appearance.
NSColor *SPChromeBackgroundColor(void) { return NSColor.windowBackgroundColor; }
NSColor *SPWindowBackgroundColor(void) { return NSColor.windowBackgroundColor; }
NSColor *SPSidebarBackgroundColor(void) { return NSColor.windowBackgroundColor; }
NSColor *SPLabelColor(void) { return NSColor.labelColor; }
NSColor *SPSecondaryLabelColor(void) { return NSColor.secondaryLabelColor; }
NSColor *SPTertiaryLabelColor(void) { return NSColor.tertiaryLabelColor; }
NSColor *SPSeparatorColor(void) { return NSColor.separatorColor; }
NSColor *SPQuaternaryFillColor(void) { return NSColor.quaternaryLabelColor; }

NSColor *SPHoverFillColor(void) {
    static NSColor *c = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        c = [NSColor colorWithName:@"SPHoverFill" dynamicProvider:^NSColor *(NSAppearance *appearance) {
            return [NSColor colorWithWhite:SPIsDarkAppearance(appearance) ? 1.0 : 0.0 alpha:0.06];
        }];
    });
    return c;
}

NSColor *SPSelectedRowFillColor(void) { return NSColor.unemphasizedSelectedContentBackgroundColor; }
NSColor *SPHeartRedColor(void) { return NSColor.systemRedColor; }
NSColor *SPCardSurfaceColor(void) { return NSColor.controlBackgroundColor; }

BOOL SPIsDarkAppearance(NSAppearance *appearance) {
    return MCAppearanceIsDark(appearance);
}

NSColor *SPNSColor(SPColorToken token) {
    return [NSColor colorWithSRGBRed:token.r green:token.g blue:token.b alpha:token.a];
}

NSFont *SPNSFont(SPTextStyle style) {
    if (style.monospacedDigits) {
        return [NSFont monospacedDigitSystemFontOfSize:style.size weight:style.weight];
    }
    return [NSFont systemFontOfSize:style.size weight:style.weight];
}

static NSParagraphStyle *SPCachedParagraphStyle(NSLineBreakMode lineBreak, NSTextAlignment alignment) {
    static NSMutableDictionary<NSNumber *, NSParagraphStyle *> *cache = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    NSNumber *key = @(((NSInteger)lineBreak << 4) | (NSInteger)alignment);
    NSParagraphStyle *style = cache[key];
    if (!style) {
        NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
        p.lineBreakMode = lineBreak;
        p.alignment = alignment;
        style = [p copy];
        cache[key] = style;
    }
    return style;
}

NSDictionary<NSAttributedStringKey, id> *SPSemanticTextAttributes(SPTextStyle style,
                                                                  NSColor *color,
                                                                  NSLineBreakMode lineBreak,
                                                                  NSTextAlignment alignment) {
    NSFont *font = SPNSFont(style);
    NSParagraphStyle *para = SPCachedParagraphStyle(lineBreak, alignment);
    if (fabs(style.tracking) > 0.001) {
        return @{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: color ?: NSColor.labelColor,
            NSParagraphStyleAttributeName: para,
            NSKernAttributeName: @(style.tracking),
        };
    }
    return @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color ?: NSColor.labelColor,
        NSParagraphStyleAttributeName: para,
    };
}

NSDictionary<NSAttributedStringKey, id> *SPTextAttributes(SPTextStyle style,
                                                          SPColorToken color,
                                                          NSLineBreakMode lineBreak,
                                                          NSTextAlignment alignment) {
    return SPSemanticTextAttributes(style, SPNSColor(color), lineBreak, alignment);
}

#pragma mark - SF Symbol Name Mapping

NSString *SPSFSymbolNameForIcon(SPIconName icon) {
    switch (icon) {
        case SPIconHome: return @"house.fill";
        case SPIconSearch: return @"magnifyingglass";
        case SPIconHeart: return @"heart";
        case SPIconHeartFilled: return @"heart.fill";
        case SPIconAlbum: return @"opticaldisc";
        case SPIconArtist: return @"mic.fill";
        case SPIconPlaylist: return @"music.note.list";
        case SPIconBack: return @"chevron.left";
        case SPIconForward: return @"chevron.right";
        case SPIconClose: return @"xmark";
        case SPIconPlay: return @"play.fill";
        case SPIconPause: return @"pause.fill";
        case SPIconNext: return @"forward.fill";
        case SPIconPrevious: return @"backward.fill";
        case SPIconShuffle: return @"shuffle";
        case SPIconRepeat: return @"repeat";
        case SPIconRepeatOne: return @"repeat.1";
        case SPIconSpeaker: return @"speaker.wave.3.fill";
        case SPIconSpeakerMed: return @"speaker.wave.2.fill";
        case SPIconSpeakerLow: return @"speaker.wave.1.fill";
        case SPIconSpeakerMute: return @"speaker.fill";
        case SPIconDevices: return @"hifispeaker.2.fill";
        case SPIconDevicesOutline: return @"hifispeaker.2";
        case SPIconQueue: return @"text.line.first.and.arrowtriangle.forward";
        case SPIconSettings: return @"gearshape";
        case SPIconPlus: return @"plus";
        case SPIconMore: return @"ellipsis";
        case SPIconCheck: return @"checkmark";
        case SPIconMusicNote: return @"music.note";
        case SPIconRefresh: return @"arrow.clockwise";
        case SPIconScrollToCurrent: return @"arrow.down.to.line";
        case SPIconInspector: return @"sidebar.right";
        case SPIconSidebarLeft: return @"sidebar.left";
        case SPIconShare: return @"square.and.arrow.up";
        case SPIconProfile: return @"person.circle.fill";
        case SPIconPersonFill: return @"person.fill";
        case SPIconSquareStack: return @"square.stack";
        case SPIconLaptop: return @"laptopcomputer";
        case SPIconPhone: return @"iphone";
        case SPIconTablet: return @"ipad";
        case SPIconTV: return @"tv";
        case SPIconCopy: return @"doc.on.doc";
        case SPIconArrowUpRight: return @"arrow.up.right";
        case SPIconCommand: return @"command";
        case SPIconTrash: return @"trash";
        case SPIconPencil: return @"pencil";
        case SPIconLink: return @"link";
        case SPIconRadio: return @"dot.radiowaves.left.and.right";
        case SPIconExclamation: return @"exclamationmark.triangle";
    }
    return @"music.note";
}

#pragma mark - Duration Formatting

NSString *SPFormatDurationMs(int64_t ms) {
    if (ms < 0) ms = 0;
    int64_t totalSec = ms / 1000;
    int64_t hours = totalSec / 3600;
    int64_t mins = (totalSec % 3600) / 60;
    int64_t secs = totalSec % 60;
    if (hours > 0) {
        return [NSString stringWithFormat:@"%lld:%02lld:%02lld", hours, mins, secs];
    }
    return [NSString stringWithFormat:@"%lld:%02lld", mins, secs];
}

NSString *SPFormatTotalDurationMs(int64_t totalMs) {
    if (totalMs <= 0) return @"0 min";
    int64_t totalMin = (totalMs + 30000) / 60000;
    if (totalMin < 1) totalMin = 1;
    int64_t hrs = totalMin / 60;
    int64_t mins = totalMin % 60;
    if (hrs > 0) {
        return mins > 0
            ? [NSString stringWithFormat:@"%lld hr %lld min", hrs, mins]
            : [NSString stringWithFormat:@"%lld hr", hrs];
    }
    return [NSString stringWithFormat:@"%lld min", mins];
}

#pragma mark - Artwork & Liked Songs Drawing

void SPDrawArtworkSemantic(CGContextRef ctx,
                           CGImageRef image,
                           CGRect rect,
                           CGFloat radius,
                           BOOL circular,
                           NSString *placeholderSymbol,
                           CGFloat symbolSize,
                           CGFloat shadowRadius) {
    if (!ctx || CGRectIsEmpty(rect)) return;

    CGFloat r = circular ? MIN(rect.size.width, rect.size.height) * 0.5 : radius;
    CGPathRef clipPath = CGPathCreateWithRoundedRect(rect, r, r, NULL);
    BOOL drawShadow = (image != NULL && shadowRadius > 0.0);

    // Subtle macOS drop shadow under loaded card artwork (matching Spotifly Artwork.card shadowRadius: 2).
    if (drawShadow) {
        CGContextSaveGState(ctx);
        NSColor *shadowCol = [NSColor colorWithWhite:0.0 alpha:0.28];
        CGContextSetShadowWithColor(ctx, CGSizeMake(0.0, 1.5), shadowRadius * 2.0, shadowCol.CGColor);
        CGContextSetFillColorWithColor(ctx, [NSColor colorWithWhite:0.0 alpha:0.01].CGColor);
        CGContextAddPath(ctx, clipPath);
        CGContextFillPath(ctx);
        CGContextRestoreGState(ctx);
    }

    CGContextSaveGState(ctx);
    CGContextAddPath(ctx, clipPath);
    CGContextClip(ctx);

    if (image) {
        NSGraphicsContext *nsCtx = NSGraphicsContext.currentContext;
        BOOL flipped = (nsCtx && nsCtx.CGContext == ctx) ? nsCtx.isFlipped : (CGContextGetCTM(ctx).d < 0.0);
        CGFloat iw = (CGFloat)CGImageGetWidth(image);
        CGFloat ih = (CGFloat)CGImageGetHeight(image);
        CGRect drawRect = rect;
        if (iw > 0 && ih > 0) {
            CGFloat scale = MAX(rect.size.width / iw, rect.size.height / ih);
            CGFloat dw = iw * scale;
            CGFloat dh = ih * scale;
            drawRect = CGRectMake(CGRectGetMidX(rect) - dw * 0.5,
                                  CGRectGetMidY(rect) - dh * 0.5,
                                  dw,
                                  dh);
        }
        if (flipped) {
            CGContextTranslateCTM(ctx, 0, CGRectGetMinY(rect) + CGRectGetMaxY(rect));
            CGContextScaleCTM(ctx, 1.0, -1.0);
        }
        CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
        CGContextDrawImage(ctx, drawRect, image);
    } else {
        CGContextSetFillColorWithColor(ctx, SPQuaternaryFillColor().CGColor);
        CGContextFillRect(ctx, rect);
        if (placeholderSymbol.length) {
            CGFloat sym = symbolSize > 0.0 ? symbolSize : MAX(12.0, MIN(rect.size.width, rect.size.height) * 0.34);
            SPDrawVectorSymbolInContext(ctx, placeholderSymbol, rect, sym, NSFontWeightRegular, SPSecondaryLabelColor());
        }
    }

    CGContextRestoreGState(ctx);
    if (drawShadow) {
        NSColor *rim = SPIsDarkAppearance(nil)
            ? [NSColor colorWithWhite:1.0 alpha:0.07]
            : [NSColor colorWithWhite:0.0 alpha:0.07];
        CGContextSetStrokeColorWithColor(ctx, rim.CGColor);
        CGContextSetLineWidth(ctx, 0.5);
        CGContextAddPath(ctx, clipPath);
        CGContextStrokePath(ctx);
    }
    CGPathRelease(clipPath);
}

void SPDrawRoundedArtwork(CGContextRef ctx,
                          CGImageRef image,
                          CGRect rect,
                          CGFloat radius,
                          BOOL circular,
                          SPColorToken placeholderBg,
                          SPColorToken placeholderIcon) {
    (void)placeholderBg;
    (void)placeholderIcon;
    SPDrawArtworkSemantic(ctx, image, rect, radius, circular, circular ? @"person.fill" : @"music.note", 0.0, 0.0);
}

void SPDrawLikedSongsTile(CGContextRef ctx, CGRect rect, CGFloat radius, BOOL purpleStyle) {
    if (!ctx || CGRectIsEmpty(rect)) return;
    CGContextSaveGState(ctx);
    CGFloat r = MIN(radius, MIN(rect.size.width, rect.size.height) * 0.5);
    CGPathRef path = CGPathCreateWithRoundedRect(rect, r, r, NULL);
    CGContextAddPath(ctx, path);
    CGContextClip(ctx);

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    (void)purpleStyle;
    // Spotifly's favourites tile: pink to red, top leading to bottom trailing.
    CGFloat comps[8] = {1.0, 0.56, 0.64, 1.0, 0.88, 0.14, 0.37, 1.0};
    CGFloat locs[2] = {0.0, 1.0};
    CGGradientRef grad = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
    CGContextDrawLinearGradient(ctx, grad,
                                CGPointMake(CGRectGetMinX(rect), CGRectGetMinY(rect)),
                                CGPointMake(CGRectGetMaxX(rect), CGRectGetMaxY(rect)),
                                0);
    CGGradientRelease(grad);
    CGColorSpaceRelease(cs);
    CGPathRelease(path);

    CGFloat heartPt = MIN(rect.size.width, rect.size.height) * 0.42;
    SPDrawVectorSymbolInContext(ctx, @"heart.fill", rect, heartPt, NSFontWeightSemibold, NSColor.whiteColor);
    CGContextRestoreGState(ctx);
}

void SPDrawProfileAvatar(CGContextRef ctx,
                         CGImageRef image,
                         NSString *displayName,
                         CGRect rect) {
    if (!ctx || CGRectIsEmpty(rect)) return;
    if (image) {
        SPDrawArtworkSemantic(ctx, image, rect, rect.size.width * 0.5, YES, @"person.fill", 0.0, 0.0);
        return;
    }

    CGContextSaveGState(ctx);
    CGPathRef circle = CGPathCreateWithEllipseInRect(rect, NULL);
    CGContextAddPath(ctx, circle);
    CGContextClip(ctx);

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGFloat comps[8] = {
        0x22 / 255.0, 0xCC / 255.0, 0x5E / 255.0, 1.0,
        0x17 / 255.0, 0x9E / 255.0, 0x47 / 255.0, 1.0,
    };
    CGFloat locs[2] = {0.0, 1.0};
    CGGradientRef grad = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
    CGContextDrawLinearGradient(ctx, grad,
                                CGPointMake(CGRectGetMidX(rect), CGRectGetMinY(rect)),
                                CGPointMake(CGRectGetMidX(rect), CGRectGetMaxY(rect)),
                                0);
    CGGradientRelease(grad);
    CGColorSpaceRelease(cs);
    CGPathRelease(circle);

    NSString *trimmed = [displayName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *initials = trimmed.length >= 2
        ? [[trimmed substringToIndex:2] uppercaseString]
        : (trimmed.length == 1 ? [trimmed uppercaseString] : @"?");
    CGFloat fontSize = MAX(9.0, round(rect.size.width * 0.40));
    SPTextStyle ts = {fontSize, NSFontWeightSemibold, fontSize + 2.0, 0.0, NO};
    NSDictionary *attrs = SPSemanticTextAttributes(ts, NSColor.whiteColor, NSLineBreakByClipping, NSTextAlignmentCenter);
    NSSize sz = [initials sizeWithAttributes:attrs];
    [initials drawInRect:NSMakeRect(rect.origin.x,
                                    floor(CGRectGetMidY(rect) - sz.height * 0.5),
                                    rect.size.width,
                                    ceil(sz.height))
          withAttributes:attrs];
    CGContextRestoreGState(ctx);
}

#pragma mark - Liquid Glass Container

NSView *SPCreateGlassSurfaceView(NSRect frame,
                                 CGFloat cornerRadius,
                                 SPGlassSurfaceRole role,
                                 NSView *contentView) {
    MCGlassSurfaceRole mcRole = MCGlassSurfaceRegular;
    if (role == SPGlassSurfaceSidebar) {
        mcRole = MCGlassSurfaceSidebar;
    } else if (role == SPGlassSurfaceControl) {
        mcRole = MCGlassSurfaceControl;
    }
    return MCCreateGlassSurface(frame, cornerRadius, mcRole, contentView);
}

NSView *SPCreateGlassContainerView(NSRect frame, CGFloat cornerRadius, NSView *contentView) {
    return SPCreateGlassSurfaceView(frame, cornerRadius, SPGlassSurfaceRegular, contentView);
}

void SPUpdateGlassContainerCornerRadius(NSView *glassContainer, CGFloat cornerRadius) {
    MCUpdateGlassCornerRadius(glassContainer, cornerRadius);
}
