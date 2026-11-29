// Pure CoreGraphics vector SF-Symbol renderer (zero CoreSVG overhead).
#import "render/icons_internal.h"

#import <math.h>

#pragma mark - Pure CoreGraphics Vector SF-Symbol Renderer (Zero CoreSVG Overhead)

static void SPAddRoundedRectPath(CGContextRef ctx, CGRect r, CGFloat rad) {
    CGPathRef p = CGPathCreateWithRoundedRect(r, rad, rad, NULL);
    CGContextAddPath(ctx, p);
    CGPathRelease(p);
}

static void SPStrokeRoundedRect(CGContextRef ctx, CGRect r, CGFloat rad) {
    SPAddRoundedRectPath(ctx, r, rad);
    CGContextStrokePath(ctx);
}

static void SPFillRoundedRect(CGContextRef ctx, CGRect r, CGFloat rad) {
    SPAddRoundedRectPath(ctx, r, rad);
    CGContextFillPath(ctx);
}

void SPDrawVectorSymbolInContext(CGContextRef ctx,
                                        NSString *sym,
                                        CGRect rect,
                                        CGFloat pointSize,
                                        NSFontWeight weight,
                                        NSColor *color) {
    if (!ctx || !sym.length || CGRectIsEmpty(rect)) return;
    CGFloat box = MIN(rect.size.width, rect.size.height);
    if (box <= 0.5) return;
    CGFloat s = (pointSize > 1.0) ? MIN(box, pointSize * 1.12) : box;

    NSGraphicsContext *nsCtx = NSGraphicsContext.currentContext;
    BOOL flipped = (nsCtx && nsCtx.CGContext == ctx) ? nsCtx.isFlipped : (CGContextGetCTM(ctx).d < 0.0);

    CGContextSaveGState(ctx);
    CGFloat ox = CGRectGetMidX(rect) - s * 0.5;
    CGFloat oy = CGRectGetMidY(rect) - s * 0.5;
    CGContextTranslateCTM(ctx, ox, oy);
    CGContextScaleCTM(ctx, s / 24.0, s / 24.0);
    if (!flipped) {
        CGContextTranslateCTM(ctx, 0.0, 24.0);
        CGContextScaleCTM(ctx, 1.0, -1.0);
    }

    NSColor *fg = color ?: NSColor.labelColor;
    CGColorRef cg = fg.CGColor;
    CGContextSetStrokeColorWithColor(ctx, cg);
    CGContextSetFillColorWithColor(ctx, cg);
    CGFloat lw = (weight >= NSFontWeightSemibold) ? 2.15 : ((weight >= NSFontWeightMedium) ? 1.95 : 1.80);
    CGContextSetLineWidth(ctx, lw);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    if ([sym isEqualToString:@"house.fill"]) {
        // Filled SF Symbol house with crisp roof overhang and clean door cutout
        CGContextMoveToPoint(ctx, 12.0, 3.0);
        CGContextAddLineToPoint(ctx, 21.5, 11.2);
        CGContextAddLineToPoint(ctx, 19.0, 11.2);
        CGContextAddLineToPoint(ctx, 19.0, 20.0);
        CGContextAddQuadCurveToPoint(ctx, 19.0, 21.0, 18.0, 21.0);
        CGContextAddLineToPoint(ctx, 14.2, 21.0);
        CGContextAddLineToPoint(ctx, 14.2, 15.0);
        CGContextAddQuadCurveToPoint(ctx, 14.2, 14.0, 13.2, 14.0);
        CGContextAddLineToPoint(ctx, 10.8, 14.0);
        CGContextAddQuadCurveToPoint(ctx, 9.8, 14.0, 9.8, 15.0);
        CGContextAddLineToPoint(ctx, 9.8, 21.0);
        CGContextAddLineToPoint(ctx, 6.0, 21.0);
        CGContextAddQuadCurveToPoint(ctx, 5.0, 21.0, 5.0, 20.0);
        CGContextAddLineToPoint(ctx, 5.0, 11.2);
        CGContextAddLineToPoint(ctx, 2.5, 11.2);
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
    } else if ([sym isEqualToString:@"magnifyingglass"]) {
        CGContextAddEllipseInRect(ctx, CGRectMake(3.5, 3.5, 13.0, 13.0));
        CGContextMoveToPoint(ctx, 14.8, 14.8);
        CGContextAddLineToPoint(ctx, 20.5, 20.5);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"text.line.first.and.arrowtriangle.forward"]) {
        // Queue SF Symbol: small play triangle top-left + 3 horizontal lines
        CGContextMoveToPoint(ctx, 3.2, 4.2);
        CGContextAddLineToPoint(ctx, 8.2, 7.0);
        CGContextAddLineToPoint(ctx, 3.2, 9.8);
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
        CGContextMoveToPoint(ctx, 11.0, 7.0);
        CGContextAddLineToPoint(ctx, 20.8, 7.0);
        CGContextMoveToPoint(ctx, 3.5, 13.0);
        CGContextAddLineToPoint(ctx, 20.8, 13.0);
        CGContextMoveToPoint(ctx, 3.5, 18.5);
        CGContextAddLineToPoint(ctx, 20.8, 18.5);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"list.bullet"]) {
        CGContextFillEllipseInRect(ctx, CGRectMake(3.2, 5.9, 2.2, 2.2));
        CGContextFillEllipseInRect(ctx, CGRectMake(3.2, 10.9, 2.2, 2.2));
        CGContextFillEllipseInRect(ctx, CGRectMake(3.2, 15.9, 2.2, 2.2));
        CGContextMoveToPoint(ctx, 8.4, 7.0);
        CGContextAddLineToPoint(ctx, 20.6, 7.0);
        CGContextMoveToPoint(ctx, 8.4, 12.0);
        CGContextAddLineToPoint(ctx, 20.6, 12.0);
        CGContextMoveToPoint(ctx, 8.4, 17.0);
        CGContextAddLineToPoint(ctx, 20.6, 17.0);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"hifispeaker.2.fill"] || [sym isEqualToString:@"hifispeaker.2"]) {
        BOOL filled = [sym isEqualToString:@"hifispeaker.2.fill"];
        if (filled) {
            // Even-odd fill produces true transparent tweeter/woofer cutouts without kCGBlendModeClear.
            SPAddRoundedRectPath(ctx, CGRectMake(13.2, 2.8, 7.6, 14.0), 1.8);
            CGContextAddEllipseInRect(ctx, CGRectMake(16.0, 5.0, 2.0, 2.0));
            CGContextAddEllipseInRect(ctx, CGRectMake(15.0, 9.8, 4.0, 4.0));
            CGContextAddEllipseInRect(ctx, CGRectMake(16.3, 11.1, 1.4, 1.4));

            SPAddRoundedRectPath(ctx, CGRectMake(3.2, 5.4, 9.0, 15.8), 2.0);
            CGContextAddEllipseInRect(ctx, CGRectMake(6.6, 7.6, 2.2, 2.2));
            CGContextAddEllipseInRect(ctx, CGRectMake(5.4, 13.0, 4.6, 4.6));
            CGContextAddEllipseInRect(ctx, CGRectMake(6.9, 14.5, 1.6, 1.6));
            CGContextEOFillPath(ctx);
        } else {
            CGContextSetLineWidth(ctx, 1.5);
            SPStrokeRoundedRect(ctx, CGRectMake(13.2, 2.8, 7.6, 14.0), 1.8);
            CGContextFillEllipseInRect(ctx, CGRectMake(16.1, 5.2, 1.8, 1.8));
            CGContextAddEllipseInRect(ctx, CGRectMake(15.2, 10.0, 3.6, 3.6));
            CGContextStrokePath(ctx);

            SPStrokeRoundedRect(ctx, CGRectMake(3.2, 5.4, 9.0, 15.8), 2.0);
            CGContextFillEllipseInRect(ctx, CGRectMake(6.7, 7.8, 2.0, 2.0));
            CGContextAddEllipseInRect(ctx, CGRectMake(5.5, 13.1, 4.4, 4.4));
            CGContextStrokePath(ctx);
        }
    } else if ([sym isEqualToString:@"hifispeaker.fill"]) {
        SPAddRoundedRectPath(ctx, CGRectMake(5.8, 2.6, 12.4, 18.8), 2.4);
        CGContextAddEllipseInRect(ctx, CGRectMake(10.6, 5.4, 2.8, 2.8));
        CGContextAddEllipseInRect(ctx, CGRectMake(8.6, 11.4, 6.8, 6.8));
        CGContextAddEllipseInRect(ctx, CGRectMake(10.8, 13.6, 2.4, 2.4));
        CGContextEOFillPath(ctx);
    } else if ([sym isEqualToString:@"hifispeaker.slash"] || [sym isEqualToString:@"hifispeaker"]) {
        CGContextSetLineWidth(ctx, 1.65);
        SPStrokeRoundedRect(ctx, CGRectMake(6.2, 2.8, 11.6, 18.4), 2.2);
        CGContextFillEllipseInRect(ctx, CGRectMake(10.6, 5.8, 2.8, 2.8));
        CGContextAddEllipseInRect(ctx, CGRectMake(8.8, 11.8, 6.4, 6.4));
        CGContextStrokePath(ctx);
        if ([sym isEqualToString:@"hifispeaker.slash"]) {
            CGContextSetLineWidth(ctx, lw);
            CGContextMoveToPoint(ctx, 3.5, 3.5);
            CGContextAddLineToPoint(ctx, 20.5, 20.5);
            CGContextStrokePath(ctx);
        }
    } else if ([sym isEqualToString:@"heart.fill"] || [sym isEqualToString:@"heart"] || [sym isEqualToString:@"heart.slash"]) {
        CGContextMoveToPoint(ctx, 12.0, 20.4);
        CGContextAddCurveToPoint(ctx, 4.2, 15.0, 2.8, 10.0, 5.0, 6.6);
        CGContextAddCurveToPoint(ctx, 6.8, 3.9, 10.4, 4.4, 12.0, 7.0);
        CGContextAddCurveToPoint(ctx, 13.6, 4.4, 17.2, 3.9, 19.0, 6.6);
        CGContextAddCurveToPoint(ctx, 21.2, 10.0, 19.8, 15.0, 12.0, 20.4);
        CGContextClosePath(ctx);
        if ([sym isEqualToString:@"heart.fill"]) {
            CGContextFillPath(ctx);
        } else {
            CGContextStrokePath(ctx);
            if ([sym isEqualToString:@"heart.slash"]) {
                CGContextMoveToPoint(ctx, 3.5, 3.5);
                CGContextAddLineToPoint(ctx, 20.5, 20.5);
                CGContextStrokePath(ctx);
            }
        }
    } else if ([sym isEqualToString:@"music.note.list"]) {
        // 3 horizontal playlist lines on left + beamed eighth note on right
        CGContextMoveToPoint(ctx, 3.0, 6.5);
        CGContextAddLineToPoint(ctx, 13.0, 6.5);
        CGContextMoveToPoint(ctx, 3.0, 11.5);
        CGContextAddLineToPoint(ctx, 11.5, 11.5);
        CGContextMoveToPoint(ctx, 3.0, 16.5);
        CGContextAddLineToPoint(ctx, 10.0, 16.5);
        CGContextMoveToPoint(ctx, 16.0, 16.5);
        CGContextAddLineToPoint(ctx, 16.0, 6.5);
        CGContextAddLineToPoint(ctx, 21.0, 5.2);
        CGContextAddLineToPoint(ctx, 21.0, 9.0);
        CGContextStrokePath(ctx);
        CGContextFillEllipseInRect(ctx, CGRectMake(12.2, 14.8, 4.8, 3.8));
    } else if ([sym isEqualToString:@"opticaldisc"]) {
        CGContextAddEllipseInRect(ctx, CGRectMake(3.0, 3.0, 18.0, 18.0));
        CGContextAddEllipseInRect(ctx, CGRectMake(9.2, 9.2, 5.6, 5.6));
        CGContextStrokePath(ctx);
        CGContextFillEllipseInRect(ctx, CGRectMake(11.0, 11.0, 2.0, 2.0));
    } else if ([sym isEqualToString:@"mic.fill"]) {
        SPFillRoundedRect(ctx, CGRectMake(8.6, 3.0, 6.8, 10.8), 3.4);
        CGContextAddArc(ctx, 12.0, 10.6, 6.0, 0.0, M_PI, 0);
        CGContextMoveToPoint(ctx, 12.0, 16.6);
        CGContextAddLineToPoint(ctx, 12.0, 20.8);
        CGContextMoveToPoint(ctx, 8.2, 20.8);
        CGContextAddLineToPoint(ctx, 15.8, 20.8);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"chevron.left"]) {
        CGContextMoveToPoint(ctx, 15.0, 5.0);
        CGContextAddLineToPoint(ctx, 8.2, 12.0);
        CGContextAddLineToPoint(ctx, 15.0, 19.0);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"chevron.right"]) {
        CGContextMoveToPoint(ctx, 9.0, 5.0);
        CGContextAddLineToPoint(ctx, 15.8, 12.0);
        CGContextAddLineToPoint(ctx, 9.0, 19.0);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"xmark"]) {
        CGContextMoveToPoint(ctx, 6.0, 6.0);
        CGContextAddLineToPoint(ctx, 18.0, 18.0);
        CGContextMoveToPoint(ctx, 18.0, 6.0);
        CGContextAddLineToPoint(ctx, 6.0, 18.0);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"xmark.circle.fill"]) {
        // Filled disc with single-contour rounded-cap X cutout via even-odd fill.
        CGContextAddEllipseInRect(ctx, CGRectMake(2.4, 2.4, 19.2, 19.2));
        const CGFloat c = 12.0;
        const CGFloat a = 3.4;
        const CGFloat r = 1.05;
        const CGFloat q = r * (CGFloat)M_SQRT1_2;
        CGContextMoveToPoint(ctx, c, c - 2.0 * q);
        CGContextAddLineToPoint(ctx, c + a - q, c - a - q);
        CGContextAddArc(ctx, c + a, c - a, r, -3.0 * M_PI_4, M_PI_4, 0);
        CGContextAddLineToPoint(ctx, c + 2.0 * q, c);
        CGContextAddLineToPoint(ctx, c + a + q, c + a - q);
        CGContextAddArc(ctx, c + a, c + a, r, -M_PI_4, 3.0 * M_PI_4, 0);
        CGContextAddLineToPoint(ctx, c, c + 2.0 * q);
        CGContextAddLineToPoint(ctx, c - a + q, c + a + q);
        CGContextAddArc(ctx, c - a, c + a, r, M_PI_4, 5.0 * M_PI_4, 0);
        CGContextAddLineToPoint(ctx, c - 2.0 * q, c);
        CGContextAddLineToPoint(ctx, c - a - q, c - a + q);
        CGContextAddArc(ctx, c - a, c - a, r, 3.0 * M_PI_4, 7.0 * M_PI_4, 0);
        CGContextClosePath(ctx);
        CGContextEOFillPath(ctx);
    } else if ([sym isEqualToString:@"play.fill"]) {
        CGContextMoveToPoint(ctx, 6.5, 4.4);
        CGContextAddLineToPoint(ctx, 19.6, 12.0);
        CGContextAddLineToPoint(ctx, 6.5, 19.6);
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
    } else if ([sym isEqualToString:@"pause.fill"]) {
        SPFillRoundedRect(ctx, CGRectMake(5.8, 4.5, 4.4, 15.0), 1.3);
        SPFillRoundedRect(ctx, CGRectMake(13.8, 4.5, 4.4, 15.0), 1.3);
    } else if ([sym isEqualToString:@"forward.fill"]) {
        CGContextMoveToPoint(ctx, 3.0, 5.8);
        CGContextAddLineToPoint(ctx, 12.2, 12.0);
        CGContextAddLineToPoint(ctx, 3.0, 18.2);
        CGContextClosePath(ctx);
        CGContextMoveToPoint(ctx, 12.2, 5.8);
        CGContextAddLineToPoint(ctx, 21.4, 12.0);
        CGContextAddLineToPoint(ctx, 12.2, 18.2);
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
    } else if ([sym isEqualToString:@"backward.fill"]) {
        CGContextMoveToPoint(ctx, 21.0, 5.8);
        CGContextAddLineToPoint(ctx, 11.8, 12.0);
        CGContextAddLineToPoint(ctx, 21.0, 18.2);
        CGContextClosePath(ctx);
        CGContextMoveToPoint(ctx, 11.8, 5.8);
        CGContextAddLineToPoint(ctx, 2.6, 12.0);
        CGContextAddLineToPoint(ctx, 11.8, 18.2);
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
    } else if ([sym isEqualToString:@"forward.end.fill"]) {
        CGContextMoveToPoint(ctx, 4.4, 5.2);
        CGContextAddLineToPoint(ctx, 15.8, 12.0);
        CGContextAddLineToPoint(ctx, 4.4, 18.8);
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
        SPFillRoundedRect(ctx, CGRectMake(16.8, 5.2, 2.8, 13.6), 1.2);
    } else if ([sym isEqualToString:@"backward.end.fill"]) {
        SPFillRoundedRect(ctx, CGRectMake(4.4, 5.2, 2.8, 13.6), 1.2);
        CGContextMoveToPoint(ctx, 19.6, 5.2);
        CGContextAddLineToPoint(ctx, 8.2, 12.0);
        CGContextAddLineToPoint(ctx, 19.6, 18.8);
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
    } else if ([sym isEqualToString:@"shuffle"]) {
        CGContextMoveToPoint(ctx, 3.0, 7.2);
        CGContextAddCurveToPoint(ctx, 9.5, 7.2, 11.5, 16.8, 18.5, 16.8);
        CGContextMoveToPoint(ctx, 3.0, 16.8);
        CGContextAddCurveToPoint(ctx, 9.5, 16.8, 11.5, 7.2, 18.5, 7.2);
        CGContextMoveToPoint(ctx, 16.5, 4.6);
        CGContextAddLineToPoint(ctx, 20.5, 7.2);
        CGContextAddLineToPoint(ctx, 16.5, 9.8);
        CGContextMoveToPoint(ctx, 16.5, 14.2);
        CGContextAddLineToPoint(ctx, 20.5, 16.8);
        CGContextAddLineToPoint(ctx, 16.5, 19.4);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"repeat"] || [sym isEqualToString:@"repeat.1"]) {
        CGContextMoveToPoint(ctx, 4.0, 10.5);
        CGContextAddLineToPoint(ctx, 4.0, 8.2);
        CGContextAddQuadCurveToPoint(ctx, 4.0, 6.5, 6.2, 6.5);
        CGContextAddLineToPoint(ctx, 19.2, 6.5);
        CGContextMoveToPoint(ctx, 16.6, 4.0);
        CGContextAddLineToPoint(ctx, 19.8, 6.5);
        CGContextAddLineToPoint(ctx, 16.6, 9.0);

        CGContextMoveToPoint(ctx, 20.0, 13.5);
        CGContextAddLineToPoint(ctx, 20.0, 15.8);
        CGContextAddQuadCurveToPoint(ctx, 20.0, 17.5, 17.8, 17.5);
        CGContextAddLineToPoint(ctx, 4.8, 17.5);
        CGContextMoveToPoint(ctx, 7.4, 15.0);
        CGContextAddLineToPoint(ctx, 4.2, 17.5);
        CGContextAddLineToPoint(ctx, 7.4, 20.0);
        CGContextStrokePath(ctx);
        if ([sym isEqualToString:@"repeat.1"]) {
            CGContextSetLineWidth(ctx, 1.8);
            CGContextMoveToPoint(ctx, 12.2, 9.5);
            CGContextAddLineToPoint(ctx, 12.2, 14.8);
            CGContextMoveToPoint(ctx, 10.8, 10.7);
            CGContextAddLineToPoint(ctx, 12.2, 9.5);
            CGContextStrokePath(ctx);
        }
    } else if ([sym isEqualToString:@"speaker.slash.fill"] || [sym isEqualToString:@"speaker.slash"]) {
        if ([sym isEqualToString:@"speaker.slash.fill"]) {
            // Split horn along |x - y| = 2.0 so the slash passes through a crisp transparent gap.
            CGContextMoveToPoint(ctx, 10.47, 8.47);
            CGContextAddLineToPoint(ctx, 14.4, 5.2);
            CGContextAddLineToPoint(ctx, 14.4, 12.4);
            CGContextClosePath(ctx);

            CGContextMoveToPoint(ctx, 6.0, 9.2);
            CGContextAddLineToPoint(ctx, 7.2, 9.2);
            CGContextAddLineToPoint(ctx, 14.4, 16.4);
            CGContextAddLineToPoint(ctx, 14.4, 18.8);
            CGContextAddLineToPoint(ctx, 9.6, 14.8);
            CGContextAddLineToPoint(ctx, 6.0, 14.8);
            CGContextClosePath(ctx);
            CGContextFillPath(ctx);
        } else {
            CGContextSetLineWidth(ctx, 1.7);
            CGContextMoveToPoint(ctx, 6.0, 9.2);
            CGContextAddLineToPoint(ctx, 9.6, 9.2);
            CGContextAddLineToPoint(ctx, 14.4, 5.2);
            CGContextAddLineToPoint(ctx, 14.4, 18.8);
            CGContextAddLineToPoint(ctx, 9.6, 14.8);
            CGContextAddLineToPoint(ctx, 6.0, 14.8);
            CGContextClosePath(ctx);
            CGContextStrokePath(ctx);
        }
        CGContextSetLineWidth(ctx, lw);
        CGContextMoveToPoint(ctx, 4.2, 4.2);
        CGContextAddLineToPoint(ctx, 19.8, 19.8);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"speaker.fill"] ||
               [sym isEqualToString:@"speaker"] ||
               [sym isEqualToString:@"speaker.wave.1.fill"] ||
               [sym isEqualToString:@"speaker.wave.1"] ||
               [sym isEqualToString:@"speaker.wave.2.fill"] ||
               [sym isEqualToString:@"speaker.wave.2"] ||
               [sym isEqualToString:@"speaker.wave.3.fill"] ||
               [sym isEqualToString:@"speaker.wave.3"]) {
        BOOL filled = [sym hasSuffix:@".fill"];
        CGContextMoveToPoint(ctx, 3.0, 9.2);
        CGContextAddLineToPoint(ctx, 6.8, 9.2);
        CGContextAddLineToPoint(ctx, 11.4, 5.2);
        CGContextAddLineToPoint(ctx, 11.4, 18.8);
        CGContextAddLineToPoint(ctx, 6.8, 14.8);
        CGContextAddLineToPoint(ctx, 3.0, 14.8);
        CGContextClosePath(ctx);
        if (filled) {
            CGContextFillPath(ctx);
        } else {
            CGContextSetLineWidth(ctx, 1.65);
            CGContextStrokePath(ctx);
        }

        int waves = 0;
        if ([sym hasPrefix:@"speaker.wave.1"]) waves = 1;
        else if ([sym hasPrefix:@"speaker.wave.2"]) waves = 2;
        else if ([sym hasPrefix:@"speaker.wave.3"]) waves = 3;
        CGContextSetLineWidth(ctx, 1.7);
        if (waves >= 1) {
            CGContextAddArc(ctx, 12.2, 12.0, 3.2, -0.72, 0.72, 0);
            CGContextStrokePath(ctx);
        }
        if (waves >= 2) {
            CGContextAddArc(ctx, 12.2, 12.0, 6.2, -0.78, 0.78, 0);
            CGContextStrokePath(ctx);
        }
        if (waves >= 3) {
            CGContextAddArc(ctx, 12.2, 12.0, 9.0, -0.82, 0.82, 0);
            CGContextStrokePath(ctx);
        }
    } else if ([sym isEqualToString:@"gearshape"]) {
        CGContextSetLineWidth(ctx, 1.65);
        CGContextAddEllipseInRect(ctx, CGRectMake(9.1, 9.1, 5.8, 5.8));
        CGContextAddEllipseInRect(ctx, CGRectMake(5.7, 5.7, 12.6, 12.6));
        CGContextStrokePath(ctx);
        CGContextSetLineWidth(ctx, 2.4);
        for (int i = 0; i < 8; i++) {
            double a = (double)i * M_PI_4;
            CGContextMoveToPoint(ctx, 12.0 + cos(a) * 6.8, 12.0 + sin(a) * 6.8);
            CGContextAddLineToPoint(ctx, 12.0 + cos(a) * 9.1, 12.0 + sin(a) * 9.1);
        }
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"plus"]) {
        CGContextMoveToPoint(ctx, 12.0, 4.8);
        CGContextAddLineToPoint(ctx, 12.0, 19.2);
        CGContextMoveToPoint(ctx, 4.8, 12.0);
        CGContextAddLineToPoint(ctx, 19.2, 12.0);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"ellipsis"]) {
        CGContextFillEllipseInRect(ctx, CGRectMake(4.0, 10.4, 3.2, 3.2));
        CGContextFillEllipseInRect(ctx, CGRectMake(10.4, 10.4, 3.2, 3.2));
        CGContextFillEllipseInRect(ctx, CGRectMake(16.8, 10.4, 3.2, 3.2));
    } else if ([sym isEqualToString:@"checkmark"]) {
        CGContextMoveToPoint(ctx, 4.8, 12.6);
        CGContextAddLineToPoint(ctx, 9.8, 17.6);
        CGContextAddLineToPoint(ctx, 19.4, 6.8);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"arrow.clockwise"]) {
        CGContextAddArc(ctx, 12.0, 12.6, 6.8, 0.08 * M_PI, 1.70 * M_PI, 0);
        CGContextStrokePath(ctx);
        // Arrowhead seated on the leading clockwise tip at (16.0, 7.1)
        CGContextMoveToPoint(ctx, 15.9, 3.6);
        CGContextAddLineToPoint(ctx, 16.2, 7.2);
        CGContextAddLineToPoint(ctx, 12.6, 7.4);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"arrow.down.to.line"]) {
        CGContextMoveToPoint(ctx, 12.0, 4.0);
        CGContextAddLineToPoint(ctx, 12.0, 15.8);
        CGContextMoveToPoint(ctx, 7.5, 11.6);
        CGContextAddLineToPoint(ctx, 12.0, 16.2);
        CGContextAddLineToPoint(ctx, 16.5, 11.6);
        CGContextMoveToPoint(ctx, 5.0, 19.8);
        CGContextAddLineToPoint(ctx, 19.0, 19.8);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"arrow.up.arrow.down"]) {
        CGContextMoveToPoint(ctx, 7.6, 19.4);
        CGContextAddLineToPoint(ctx, 7.6, 4.8);
        CGContextMoveToPoint(ctx, 4.2, 8.4);
        CGContextAddLineToPoint(ctx, 7.6, 4.8);
        CGContextAddLineToPoint(ctx, 11.0, 8.4);

        CGContextMoveToPoint(ctx, 16.4, 4.6);
        CGContextAddLineToPoint(ctx, 16.4, 19.2);
        CGContextMoveToPoint(ctx, 13.0, 15.6);
        CGContextAddLineToPoint(ctx, 16.4, 19.2);
        CGContextAddLineToPoint(ctx, 19.8, 15.6);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"sidebar.right"] || [sym isEqualToString:@"sidebar.left"]) {
        CGContextSetLineWidth(ctx, 1.65);
        SPStrokeRoundedRect(ctx, CGRectMake(2.8, 4.4, 18.4, 15.2), 2.8);
        BOOL right = [sym isEqualToString:@"sidebar.right"];
        CGFloat divX = right ? 15.2 : 8.8;
        CGContextMoveToPoint(ctx, divX, 4.6);
        CGContextAddLineToPoint(ctx, divX, 19.4);
        CGFloat lx0 = right ? 17.0 : 4.8;
        CGFloat lx1 = right ? 19.2 : 7.0;
        CGContextMoveToPoint(ctx, lx0, 8.2);
        CGContextAddLineToPoint(ctx, lx1, 8.2);
        CGContextMoveToPoint(ctx, lx0, 11.4);
        CGContextAddLineToPoint(ctx, lx1, 11.4);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"person.circle.fill"]) {
        CGContextAddEllipseInRect(ctx, CGRectMake(2.4, 2.4, 19.2, 19.2));
        CGContextAddEllipseInRect(ctx, CGRectMake(8.8, 5.8, 6.4, 6.4));
        const CGFloat r = 8.8;
        const CGFloat a0 = 0.72;
        CGFloat rx = 12.0 + r * (CGFloat)cos(a0);
        CGFloat lx = 12.0 - r * (CGFloat)cos(a0);
        CGFloat sy = 12.0 + r * (CGFloat)sin(a0);
        CGContextMoveToPoint(ctx, lx, sy);
        CGContextAddQuadCurveToPoint(ctx, 12.0, 10.8, rx, sy);
        CGContextAddArc(ctx, 12.0, 12.0, r, a0, M_PI - a0, 0);
        CGContextClosePath(ctx);
        CGContextEOFillPath(ctx);
    } else if ([sym isEqualToString:@"person.fill"]) {
        CGContextFillEllipseInRect(ctx, CGRectMake(8.2, 3.8, 7.6, 7.6));
        CGContextMoveToPoint(ctx, 4.4, 19.2);
        CGContextAddQuadCurveToPoint(ctx, 4.4, 20.4, 5.8, 20.4);
        CGContextAddLineToPoint(ctx, 18.2, 20.4);
        CGContextAddQuadCurveToPoint(ctx, 19.6, 20.4, 19.6, 19.2);
        CGContextAddCurveToPoint(ctx, 19.4, 14.6, 15.8, 13.0, 12.0, 13.0);
        CGContextAddCurveToPoint(ctx, 8.2, 13.0, 4.6, 14.6, 4.4, 19.2);
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
    } else if ([sym isEqualToString:@"square.stack"]) {
        CGContextSetLineWidth(ctx, 1.65);
        SPStrokeRoundedRect(ctx, CGRectMake(6.2, 6.2, 13.6, 13.6), 2.4);
        CGContextMoveToPoint(ctx, 4.2, 15.5);
        CGContextAddLineToPoint(ctx, 4.2, 5.6);
        CGContextAddQuadCurveToPoint(ctx, 4.2, 4.2, 5.6, 4.2);
        CGContextAddLineToPoint(ctx, 15.5, 4.2);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"laptopcomputer"]) {
        CGContextSetLineWidth(ctx, 1.6);
        SPStrokeRoundedRect(ctx, CGRectMake(4.5, 5.0, 15.0, 10.5), 1.6);
        CGContextMoveToPoint(ctx, 2.2, 18.0);
        CGContextAddLineToPoint(ctx, 21.8, 18.0);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"iphone"]) {
        CGContextSetLineWidth(ctx, 1.6);
        SPStrokeRoundedRect(ctx, CGRectMake(7.0, 3.0, 10.0, 18.0), 2.2);
        CGContextMoveToPoint(ctx, 10.5, 18.5);
        CGContextAddLineToPoint(ctx, 13.5, 18.5);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"ipad"]) {
        CGContextSetLineWidth(ctx, 1.6);
        SPStrokeRoundedRect(ctx, CGRectMake(5.0, 3.2, 14.0, 17.6), 2.0);
        CGContextMoveToPoint(ctx, 10.2, 18.4);
        CGContextAddLineToPoint(ctx, 13.8, 18.4);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"tv"]) {
        CGContextSetLineWidth(ctx, 1.6);
        SPStrokeRoundedRect(ctx, CGRectMake(3.0, 4.8, 18.0, 12.2), 2.0);
        CGContextMoveToPoint(ctx, 8.2, 19.6);
        CGContextAddLineToPoint(ctx, 15.8, 19.6);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"gamecontroller.fill"]) {
        CGContextMoveToPoint(ctx, 7.2, 7.2);
        CGContextAddLineToPoint(ctx, 16.8, 7.2);
        CGContextAddCurveToPoint(ctx, 20.2, 7.2, 21.6, 10.6, 21.2, 15.2);
        CGContextAddCurveToPoint(ctx, 20.9, 17.8, 18.6, 18.6, 16.8, 16.6);
        CGContextAddQuadCurveToPoint(ctx, 15.4, 15.2, 14.2, 15.2);
        CGContextAddLineToPoint(ctx, 9.8, 15.2);
        CGContextAddQuadCurveToPoint(ctx, 8.6, 15.2, 7.2, 16.6);
        CGContextAddCurveToPoint(ctx, 5.4, 18.6, 3.1, 17.8, 2.8, 15.2);
        CGContextAddCurveToPoint(ctx, 2.4, 10.6, 3.8, 7.2, 7.2, 7.2);
        CGContextClosePath(ctx);
        // D-pad cutout
        CGContextMoveToPoint(ctx, 7.12, 9.3);
        CGContextAddLineToPoint(ctx, 8.48, 9.3);
        CGContextAddLineToPoint(ctx, 8.48, 10.72);
        CGContextAddLineToPoint(ctx, 9.9, 10.72);
        CGContextAddLineToPoint(ctx, 9.9, 12.08);
        CGContextAddLineToPoint(ctx, 8.48, 12.08);
        CGContextAddLineToPoint(ctx, 8.48, 13.5);
        CGContextAddLineToPoint(ctx, 7.12, 13.5);
        CGContextAddLineToPoint(ctx, 7.12, 12.08);
        CGContextAddLineToPoint(ctx, 5.7, 12.08);
        CGContextAddLineToPoint(ctx, 5.7, 10.72);
        CGContextAddLineToPoint(ctx, 7.12, 10.72);
        CGContextClosePath(ctx);
        // Action button cutouts
        CGContextAddEllipseInRect(ctx, CGRectMake(16.0, 9.3, 1.9, 1.9));
        CGContextAddEllipseInRect(ctx, CGRectMake(14.1, 11.4, 1.9, 1.9));
        CGContextEOFillPath(ctx);
    } else if ([sym isEqualToString:@"car.fill"]) {
        CGContextMoveToPoint(ctx, 8.0, 5.4);
        CGContextAddLineToPoint(ctx, 16.0, 5.4);
        CGContextAddQuadCurveToPoint(ctx, 17.2, 5.4, 17.7, 6.5);
        CGContextAddLineToPoint(ctx, 19.2, 10.4);
        CGContextAddQuadCurveToPoint(ctx, 20.6, 10.8, 20.6, 12.2);
        CGContextAddLineToPoint(ctx, 20.6, 16.2);
        CGContextAddQuadCurveToPoint(ctx, 20.6, 17.2, 19.8, 17.2);
        CGContextAddLineToPoint(ctx, 19.8, 18.8);
        CGContextAddQuadCurveToPoint(ctx, 19.8, 19.6, 18.8, 19.6);
        CGContextAddLineToPoint(ctx, 17.2, 19.6);
        CGContextAddQuadCurveToPoint(ctx, 16.2, 19.6, 16.2, 18.8);
        CGContextAddLineToPoint(ctx, 16.2, 17.2);
        CGContextAddLineToPoint(ctx, 7.8, 17.2);
        CGContextAddLineToPoint(ctx, 7.8, 18.8);
        CGContextAddQuadCurveToPoint(ctx, 7.8, 19.6, 6.8, 19.6);
        CGContextAddLineToPoint(ctx, 5.2, 19.6);
        CGContextAddQuadCurveToPoint(ctx, 4.2, 19.6, 4.2, 18.8);
        CGContextAddLineToPoint(ctx, 4.2, 17.2);
        CGContextAddQuadCurveToPoint(ctx, 3.4, 17.2, 3.4, 16.2);
        CGContextAddLineToPoint(ctx, 3.4, 12.2);
        CGContextAddQuadCurveToPoint(ctx, 3.4, 10.8, 4.8, 10.4);
        CGContextAddLineToPoint(ctx, 6.3, 6.5);
        CGContextAddQuadCurveToPoint(ctx, 6.8, 5.4, 8.0, 5.4);
        CGContextClosePath(ctx);
        // Windshield + headlights cutouts
        CGContextMoveToPoint(ctx, 7.8, 6.9);
        CGContextAddLineToPoint(ctx, 16.2, 6.9);
        CGContextAddLineToPoint(ctx, 17.5, 10.4);
        CGContextAddLineToPoint(ctx, 6.5, 10.4);
        CGContextClosePath(ctx);
        CGContextAddEllipseInRect(ctx, CGRectMake(5.3, 12.4, 2.6, 2.6));
        CGContextAddEllipseInRect(ctx, CGRectMake(16.1, 12.4, 2.6, 2.6));
        CGContextEOFillPath(ctx);
    } else if ([sym isEqualToString:@"applewatch"]) {
        SPFillRoundedRect(ctx, CGRectMake(8.8, 2.2, 6.4, 3.2), 1.1);
        SPFillRoundedRect(ctx, CGRectMake(8.8, 18.6, 6.4, 3.2), 1.1);
        SPFillRoundedRect(ctx, CGRectMake(18.2, 8.2, 1.5, 3.4), 0.65);
        CGContextSetLineWidth(ctx, 1.85);
        SPStrokeRoundedRect(ctx, CGRectMake(6.4, 6.0, 11.2, 12.0), 2.6);
    } else if ([sym isEqualToString:@"command"]) {
        CGContextSetLineWidth(ctx, 1.7);
        CGContextMoveToPoint(ctx, 9.0, 6.5);
        CGContextAddArc(ctx, 6.5, 6.5, 2.5, 0.0, M_PI_2, 1);
        CGContextAddLineToPoint(ctx, 17.5, 9.0);
        CGContextAddArc(ctx, 17.5, 6.5, 2.5, M_PI_2, M_PI, 1);
        CGContextAddLineToPoint(ctx, 15.0, 17.5);
        CGContextAddArc(ctx, 17.5, 17.5, 2.5, M_PI, -M_PI_2, 1);
        CGContextAddLineToPoint(ctx, 6.5, 15.0);
        CGContextAddArc(ctx, 6.5, 17.5, 2.5, -M_PI_2, 0.0, 1);
        CGContextClosePath(ctx);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"trash"]) {
        CGContextSetLineWidth(ctx, 1.65);
        CGContextMoveToPoint(ctx, 4.5, 6.5);
        CGContextAddLineToPoint(ctx, 19.5, 6.5);
        CGContextMoveToPoint(ctx, 9.0, 6.5);
        CGContextAddLineToPoint(ctx, 9.0, 4.2);
        CGContextAddLineToPoint(ctx, 15.0, 4.2);
        CGContextAddLineToPoint(ctx, 15.0, 6.5);
        CGContextMoveToPoint(ctx, 6.5, 6.5);
        CGContextAddLineToPoint(ctx, 7.4, 19.6);
        CGContextAddLineToPoint(ctx, 16.6, 19.6);
        CGContextAddLineToPoint(ctx, 17.5, 6.5);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"pencil"]) {
        CGContextSetLineWidth(ctx, 1.7);
        CGContextMoveToPoint(ctx, 5.0, 19.0);
        CGContextAddLineToPoint(ctx, 7.2, 13.8);
        CGContextAddLineToPoint(ctx, 16.8, 4.2);
        CGContextAddLineToPoint(ctx, 19.8, 7.2);
        CGContextAddLineToPoint(ctx, 10.2, 16.8);
        CGContextClosePath(ctx);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"link"]) {
        CGContextSetLineWidth(ctx, 1.75);
        CGContextMoveToPoint(ctx, 9.2, 14.8);
        CGContextAddLineToPoint(ctx, 14.8, 9.2);
        CGContextStrokePath(ctx);
        SPStrokeRoundedRect(ctx, CGRectMake(4.0, 10.5, 8.2, 8.2), 3.6);
        SPStrokeRoundedRect(ctx, CGRectMake(11.8, 5.3, 8.2, 8.2), 3.6);
    } else if ([sym isEqualToString:@"dot.radiowaves.left.and.right"]) {
        CGContextFillEllipseInRect(ctx, CGRectMake(10.0, 10.0, 4.0, 4.0));
        CGContextSetLineWidth(ctx, 1.65);
        CGContextAddArc(ctx, 12.0, 12.0, 5.4, -0.75, 0.75, 0);
        CGContextStrokePath(ctx);
        CGContextAddArc(ctx, 12.0, 12.0, 8.6, -0.82, 0.82, 0);
        CGContextStrokePath(ctx);
        CGContextAddArc(ctx, 12.0, 12.0, 5.4, M_PI - 0.75, M_PI + 0.75, 0);
        CGContextStrokePath(ctx);
        CGContextAddArc(ctx, 12.0, 12.0, 8.6, M_PI - 0.82, M_PI + 0.82, 0);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"exclamationmark.triangle.fill"]) {
        CGContextMoveToPoint(ctx, 12.0, 19.6);
        CGContextAddArcToPoint(ctx, 21.2, 19.6, 12.0, 3.6, 2.2);
        CGContextAddArcToPoint(ctx, 12.0, 3.6, 2.8, 19.6, 2.0);
        CGContextAddArcToPoint(ctx, 2.8, 19.6, 21.2, 19.6, 2.2);
        CGContextClosePath(ctx);
        SPAddRoundedRectPath(ctx, CGRectMake(10.95, 8.6, 2.1, 5.4), 1.05);
        CGContextAddEllipseInRect(ctx, CGRectMake(10.85, 15.2, 2.3, 2.3));
        CGContextEOFillPath(ctx);
    } else if ([sym isEqualToString:@"exclamationmark.triangle"]) {
        CGContextSetLineWidth(ctx, 1.7);
        CGContextMoveToPoint(ctx, 12.0, 4.0);
        CGContextAddLineToPoint(ctx, 20.5, 19.2);
        CGContextAddLineToPoint(ctx, 3.5, 19.2);
        CGContextClosePath(ctx);
        CGContextMoveToPoint(ctx, 12.0, 9.5);
        CGContextAddLineToPoint(ctx, 12.0, 14.2);
        CGContextStrokePath(ctx);
        CGContextFillEllipseInRect(ctx, CGRectMake(10.9, 15.8, 2.2, 2.2));
    } else if ([sym isEqualToString:@"arrow.up.right"]) {
        CGContextMoveToPoint(ctx, 6.5, 17.5);
        CGContextAddLineToPoint(ctx, 17.5, 6.5);
        CGContextMoveToPoint(ctx, 9.2, 6.5);
        CGContextAddLineToPoint(ctx, 17.5, 6.5);
        CGContextAddLineToPoint(ctx, 17.5, 14.8);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"square.and.arrow.up"]) {
        CGContextSetLineWidth(ctx, 1.65);
        CGContextMoveToPoint(ctx, 12.0, 14.5);
        CGContextAddLineToPoint(ctx, 12.0, 4.0);
        CGContextMoveToPoint(ctx, 8.2, 7.6);
        CGContextAddLineToPoint(ctx, 12.0, 3.8);
        CGContextAddLineToPoint(ctx, 15.8, 7.6);
        CGContextMoveToPoint(ctx, 8.0, 9.8);
        CGContextAddLineToPoint(ctx, 5.2, 9.8);
        CGContextAddLineToPoint(ctx, 5.2, 19.6);
        CGContextAddLineToPoint(ctx, 18.8, 19.6);
        CGContextAddLineToPoint(ctx, 18.8, 9.8);
        CGContextAddLineToPoint(ctx, 16.0, 9.8);
        CGContextStrokePath(ctx);
    } else if ([sym isEqualToString:@"doc.on.doc"]) {
        CGContextSetLineWidth(ctx, 1.6);
        SPStrokeRoundedRect(ctx, CGRectMake(8.0, 7.5, 10.5, 13.0), 1.8);
        CGContextMoveToPoint(ctx, 6.0, 16.5);
        CGContextAddLineToPoint(ctx, 5.2, 16.5);
        CGContextAddLineToPoint(ctx, 5.2, 4.5);
        CGContextAddLineToPoint(ctx, 14.5, 4.5);
        CGContextAddLineToPoint(ctx, 14.5, 5.8);
        CGContextStrokePath(ctx);
    } else {
        // Default / music.note
        CGContextMoveToPoint(ctx, 9.2, 16.8);
        CGContextAddLineToPoint(ctx, 9.2, 6.0);
        CGContextAddLineToPoint(ctx, 18.6, 4.4);
        CGContextAddLineToPoint(ctx, 18.6, 14.6);
        CGContextStrokePath(ctx);
        CGContextFillEllipseInRect(ctx, CGRectMake(5.2, 14.8, 5.0, 4.0));
        CGContextFillEllipseInRect(ctx, CGRectMake(14.6, 12.8, 5.0, 4.0));
    }

    CGContextRestoreGState(ctx);
}

NSImage *SPSFSymbolImage(NSString *symbolName, CGFloat pointSize, NSFontWeight weight, NSColor *tintColor) {
    if (!symbolName.length) return nil;
    CGFloat pt = MAX(8.0, pointSize);
    CGFloat sz = MAX(12.0, ceil(pt + 2.0));
    NSString *sym = [symbolName copy];
    NSColor *col = tintColor;
    NSImage *img = [NSImage imageWithSize:NSMakeSize(sz, sz)
                                  flipped:YES
                           drawingHandler:^BOOL(NSRect dstRect) {
        CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
        if (!ctx) return NO;
        // Template images use opaque alpha coverage; AppKit applies the dynamic tint color.
        SPDrawVectorSymbolInContext(ctx, sym, dstRect, pt, weight, col ?: NSColor.blackColor);
        return YES;
    }];
    img.template = (tintColor == nil);
    return img;
}

void SPDrawSFSymbol(NSString *symbolName, CGRect rect, CGFloat pointSize, NSFontWeight weight, NSColor *color) {
    if (!symbolName.length || CGRectIsEmpty(rect)) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    SPDrawVectorSymbolInContext(ctx, symbolName, rect, pointSize, weight, color ?: NSColor.labelColor);
}

void SPDrawIconSemantic(SPIconName icon, CGRect rect, CGFloat pointSize, NSFontWeight weight, NSColor *color) {
    SPDrawSFSymbol(SPSFSymbolNameForIcon(icon), rect, pointSize, weight, color);
}

void SPDrawIcon(CGContextRef ctx, SPIconName icon, CGRect rect, SPColorToken color) {
    if (!ctx || CGRectIsEmpty(rect)) return;
    CGFloat pt = MAX(9.0, MIN(rect.size.width, rect.size.height) * 0.85);
    SPDrawVectorSymbolInContext(ctx, SPSFSymbolNameForIcon(icon), rect, pt, NSFontWeightRegular, SPNSColor(color));
}

NSImage *SPIconImage(SPIconName icon, CGFloat pointSize, SPColorToken color) {
    return SPSFSymbolImage(SPSFSymbolNameForIcon(icon), pointSize, NSFontWeightRegular, SPNSColor(color));
}

